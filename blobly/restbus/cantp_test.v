module restbus

import blobly.candb
import blobly.canlog
import blobly.isotp
import blobly.project
import blobly.transport
import os

// A classic bus whose database carries three messages by CAN TP: Status comes every 100 ms
// though the database gives it no cycle, List — 100 bytes — now and then, and Ask is the ECU
// under test's.
const tp_dbc = 'VERSION ""
BU_: SUT Body
BO_ 528 Status: 16 Body
 SG_ Level : 0|16@1+ (1,0) [0|65535] "" SUT
 SG_ Mode : 64|8@1+ (1,0) [0|255] "" SUT
BO_ 529 Status_FC: 8 SUT
 SG_ StatusFlow : 0|8@1+ (1,0) [0|255] "" Body
BO_ 544 Ask: 12 SUT
 SG_ Wanted : 0|16@1+ (1,0) [0|65535] "" Body
BO_ 545 Ask_FC: 8 Body
 SG_ AskFlow : 0|8@1+ (1,0) [0|255] "" SUT
BO_ 560 List: 100 Body
 SG_ Page : 0|8@1+ (1,0) [0|255] "" SUT
BO_ 561 List_FC: 8 SUT
 SG_ ListFlow : 0|8@1+ (1,0) [0|255] "" Body
BO_ 576 Tick: 2 Body
 SG_ Beat : 0|8@1+ (1,0) [0|255] "" SUT
BA_DEF_ BO_ "GenMsgCycleTime" INT 0 65535;
BA_DEF_ BO_ "CanTpFcFrameId" HEX 0 4294967295;
BA_DEF_DEF_ "GenMsgCycleTime" 0;
BA_DEF_DEF_ "CanTpFcFrameId" 2147483647;
BA_ "GenMsgCycleTime" BO_ 576 100;
BA_ "CanTpFcFrameId" BO_ 528 529;
BA_ "CanTpFcFrameId" BO_ 544 545;
BA_ "CanTpFcFrameId" BO_ 560 561;
'

// lists is when the bus carries List, and the page each holds.
const lists = [[1.33, 1], [1.37, 2], [2.91, 3]]

fn status_payload() []u8 {
	mut p := []u8{len: 16}
	p[0] = 0x34
	p[1] = 0x12
	p[8] = 7
	return p
}

fn list_payload(page int) []u8 {
	mut p := []u8{len: 100, init: u8(0x20 + index)}
	p[0] = u8(page)
	return p
}

// transfer is a message's CAN TP transfer as a log of the bus holds it: its First Frame at
// `at`, the receiver's Flow Control on `fc` a millisecond later, then the Consecutive Frames a
// millisecond apart.
fn transfer(id u32, fc u32, payload []u8, at f64) []canlog.LogEntry {
	mut o := isotp.outgoing(payload, 't') or { panic(err) }
	mut es := [
		canlog.LogEntry{
			t_s:   at
			iface: 'can1'
			frame: transport.CanFrame{
				id:   id
				data: o.start(0)
			}
		},
	]
	flow := [u8(0x30), 0, 0, 0, 0, 0, 0, 0]
	es << canlog.LogEntry{
		t_s:   at + 0.001
		iface: 'can1'
		frame: transport.CanFrame{
			id:   fc
			data: flow
		}
	}
	o.flow(flow, 1)
	for i, data in o.poll(2) {
		es << canlog.LogEntry{
			t_s:   at + 0.002 + f64(i) * 0.001
			iface: 'can1'
			frame: transport.CanFrame{
				id:   id
				data: data
			}
		}
	}
	return es
}

// carried writes the database and a recording of the bus from 1.0 s to 4.0 s to a folder of its
// own, and returns it.
fn carried(name string) string {
	dir := os.join_path(os.vtmp_dir(), 'restbus_cantp_${name}_${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir) or { panic(err) }
	os.write_file(os.join_path(dir, 'body.dbc'), tp_dbc) or { panic(err) }
	mut es := []canlog.LogEntry{}
	for i in 0 .. 31 {
		at := 1.0 + f64(i) * 0.1
		es << canlog.LogEntry{
			t_s:   at
			iface: 'can1'
			frame: transport.CanFrame{
				id:   576
				data: [u8(0), 0]
			}
		}
		if i < 30 {
			es << transfer(528, 529, status_payload(), at + 0.02)
		}
	}
	for l in lists {
		es << transfer(560, 561, list_payload(int(l[1])), l[0])
	}
	for at in [1.5, 2.5] {
		es << transfer(544, 545, []u8{len: 12, init: 0x11}, at)
	}
	es.sort(a.t_s < b.t_s)
	os.write_file(os.join_path(dir, 'drive.log'), es.map(canlog.format_line(it)).join('\n') + '\n') or {
		panic(err)
	}
	return dir
}

fn tp_sources(dir string) []Source {
	return [
		Source{'body', candb.load_dbc_file(os.join_path(dir, 'body.dbc')) or { panic(err) }},
	]
}

// A message carried by CAN TP is read once per transfer, whole: its cycle is its transfers',
// its values its payload's, and the Flow Control frames are nobody's message.
fn test_a_carried_message_is_read_whole() {
	dir := carried('cover')
	defer {
		os.rmdir_all(dir) or {}
	}
	r := cover_file(os.join_path(dir, 'drive.log'), Options{
		under_test: ['SUT']
		sources:    tp_sources(dir)
		learn:      true
	})!
	b := r.buses[0]
	// 30 transfers of three frames, 3 of fifteen and 2 of two, and a Flow Control each
	assert b.tp_frames == 139 && b.tp_flow == 35
	assert b.frames == 31 + 139 + 35
	status := b.streams.filter(it.name == 'Status')[0]
	assert status.frames == 30 && status.owner == .others
	assert status.timing.period_ms > 99 && status.timing.period_ms < 101
	assert b.streams.filter(it.name == 'Ask')[0].frames == 2
	assert b.streams.filter(it.name == 'Ask')[0].owner == .ours
	assert b.streams.map(it.name).filter(it.ends_with('_FC')) == []
	// a Flow Control frame that came is no message never recorded
	assert b.missing.map(it.name) == []
	assert r.lines(false).any(it.contains('by CAN TP: 139 frames of messages longer than a frame, each message read whole; 35 Flow Control frames'))
	// Status learns the cycle it came on and the values its payload held; List, on no cycle, is
	// the track's; nothing is learned of a Flow Control frame or of the ECU under test's
	assert b.learnt.messages == [
		project.LearnedMsg{
			message:  'Status'
			cycle_ms: 100
			values:   [project.LearnedValue{'Level', 4660.0}, project.LearnedValue{'Mode', 7.0}]
		},
		project.LearnedMsg{
			message: 'List'
			track:   true
		},
	]
	assert b.learnt.tracked == [Tracked{560, false, 560, false, true}]
	// the track holds each List as its sender's fifteen frames, where its transfer began (the
	// recording begins at 1.0 s), and its file gives each back whole
	assert b.track.frames.len == lists.len * 15
	assert b.track.frames.all(it.id == 560 && !it.ext && it.data.len == 8)
	read, past := project.track_of(b.track.to_log('can1'), b.track.span_ms / 1000.0)
	assert past == 0
	whole, cut := read.rejoined(candb.parse_dbc(tp_dbc)!)
	assert cut == 0 && whole.frames.len == lists.len
	for i, l in lists {
		f := whole.frames[i]
		at := (l[0] - 1.0) * 1000
		assert f.at_ms - at < 0.002 && at - f.at_ms < 0.002, '${f.at_ms}'
		assert f.id == 560 && !f.ext && f.tp && f.data == list_payload(int(l[1]))
	}
}

// A transfer cut short is no occurrence, and a CAN-FD frame on a carried message's id is the
// message itself.
fn test_what_is_not_a_whole_transfer() {
	db := candb.parse_dbc(tp_dbc)!
	mut m := new_meter(db, ['SUT'])
	whole := transfer(528, 529, status_payload(), 1.0)
	// its last Consecutive Frame never came; the next transfer is whole
	for e in whole[..whole.len - 1] {
		m.add(e.frame, e.t_s)
	}
	for e in transfer(528, 529, status_payload(), 1.1) {
		m.add(e.frame, e.t_s)
	}
	m.add(transport.CanFrame{ id: 528, fd: true, data: status_payload() }, 1.2)
	// a transfer nobody answered: its message was recorded all the same
	m.add(transfer(560, 561, list_payload(1), 1.3)[0].frame, 1.3)
	b := m.done('can1', '', 'body')
	assert b.streams.filter(it.name == 'Status')[0].frames == 2
	assert b.tp_frames == 6 && b.tp_flow == 2
	assert 'List' !in b.missing.map(it.name) && 'Ask' in b.missing.map(it.name)
}

// Two messages that carry each other's Flow Control: a Flow Control on one's id is not that
// message recorded.
fn test_a_flow_control_is_not_the_message_on_its_id() {
	db := candb.parse_dbc('BU_: SUT Body\nBO_ 1792 Req: 16 SUT\nBO_ 1800 Resp: 16 Body\nBA_DEF_ BO_ "CanTpFcFrameId" HEX 0 4294967295;\nBA_ "CanTpFcFrameId" BO_ 1792 1800;\nBA_ "CanTpFcFrameId" BO_ 1800 1792;\n')!
	mut m := new_meter(db, ['SUT'])
	for e in transfer(1792, 1800, status_payload(), 1.0) {
		m.add(e.frame, e.t_s)
	}
	b := m.done('can1', '', 'body')
	assert b.tp_flow == 1 && b.missing.map(it.name) == ['Resp']
}

module sim

import blobly.candb
import blobly.project

// Event states a cycle its row's track replaces; Guard is protected (Profile 1 over its payload)
// and states none; Tick stays on its cycle
const track_dbc = 'BU_: Body
BO_ 256 Event: 2 Body
 SG_ Kind : 0|8@1+ (1,0) [0|255] "" X
 SG_ Arg : 8|8@1+ (1,0) [0|255] "" X
BO_ 257 Guard: 4 Body
 SG_ G_CRC : 0|8@1+ (1,0) [0|255] "" X
 SG_ G_Counter : 8|4@1+ (1,0) [0|15] "" X
 SG_ G_Value : 16|16@1+ (1,0) [0|65535] "" X
BO_ 258 Tick: 1 Body
 SG_ T : 0|8@1+ (1,0) [0|255] "" X
BA_DEF_ BO_ "GenMsgCycleTime" INT 0 60000;
BA_DEF_DEF_ "GenMsgCycleTime" 0;
BA_ "GenMsgCycleTime" BO_ 256 50;
BA_ "GenMsgCycleTime" BO_ 258 500;
BA_ "E2ECrcSignal" BO_ 257 "G_CRC";
BA_ "E2ECounterSignal" BO_ 257 "G_Counter";
BA_ "E2EProfile" BO_ 257 "P01";
BA_ "E2EDataId" BO_ 257 68;
'

const track_profile = 'track: { file: t.log, span_s: 1 }
messages:
  - message: Event
    track: true
  - message: Guard
    track: true
'

const two_events = '(0.100000) b 100#0105
(0.400000) b 100#0200
'

// tracked_engine is the Body node as the profile's row database gives it, with the track `log`.
fn tracked_engine(log string) Engine {
	db := candb.parse_dbc(track_dbc) or { panic(err) }
	l, _ := project.parse_learned(track_profile) or { panic(err) }
	t, _ := project.track_of(log, l.track_s)
	mut e := Engine{
		ecus: [from_project(l.apply(db), project.NodeCfg{ name: 'Body' })]
	}
	e.attach_track(t)
	return e
}

// sent_of is the frames of `id` the engine hands out stepped at each of `times`, as ms and payload.
fn sent_of(mut e Engine, id u32, times []f64) []string {
	mut out := []string{}
	for t in times {
		for f in e.due_frames(t) {
			if f.id == id {
				out << '${int(t)} ${f.data.hex()}'
			}
		}
	}
	return out
}

fn every(step f64, to f64) []f64 {
	mut out := []f64{}
	for t := 0.0; t <= to; t += step {
		out << t
	}
	return out
}

fn test_a_tracked_message_is_sent_at_its_occurrences_and_the_span_over_again() {
	db := candb.parse_dbc(track_dbc)!
	assert ecu_from_dbc(db, 'Body').messages[0].period_ms == 50
	mut e := tracked_engine(two_events)
	assert e.ecus[0].messages[0].period_ms == 0
	assert e.track.len == 2
	mut frames := []string{}
	for t in every(10, 2500) {
		for f in e.due_frames(t) {
			frames << '${int(t)} ${f.id:x} ${f.data.hex()}'
		}
	}
	assert frames.filter(it.contains(' 100 ')) == ['100 100 0105', '400 100 0200', '1100 100 0105',
		'1400 100 0200', '2100 100 0105', '2400 100 0200']
	// a message the track does not send keeps its cycle; one it holds no occurrence of is not sent
	assert frames.filter(it.contains(' 102 ')).len == 6
	assert frames.filter(it.contains(' 101 ')).len == 0
	// the node sends both on its own, so neither is counted as never sent
	assert unsent_note(e.ecus[0]) == ''
	assert unsent_note(ecu_from_dbc(db, 'Body')).contains('Guard')
}

fn test_the_next_occurrence_bounds_the_loops_wait() {
	mut e := tracked_engine(two_events)
	e.due_frames(0)
	assert e.next_due_ms()? == 100
	e.due_frames(100)
	assert e.next_due_ms()? == 400
	e.due_frames(400)
	assert e.next_due_ms()? == 500 // Tick's cycle; the track's next pass begins at 1100
}

fn test_a_recorded_payload_is_protected_afresh_and_takes_a_value_set() {
	// recorded with its sender's checksum and counter, which this node replaces with its own
	mut e := tracked_engine('(0.100000) b 101#AB0F3412\n(0.300000) b 101#CD0E7856\n(0.200000) b 100#0105\n')
	mut guard := [][]u8{}
	for t in every(10, 2990) {
		for f in e.due_frames(t) {
			if f.id == 0x101 {
				guard << f.data
			}
		}
	}
	assert guard.len == 6
	for n, d in guard {
		assert d[2..] == if n % 2 == 0 { [u8(0x34), 0x12] } else { [u8(0x78), 0x56] }, 'send ${n}'
		assert d[1] == u8(n), 'send ${n}: the counter is this node\'s'
		crc := p01_crc_bytes(d, 0, 68, '', d[1] & 0x0F) or { panic(err) }
		assert d[0] == crc, 'send ${n}'
	}
	// a generator of the node, and then a value a script holds, are written over the recorded payload
	mut s := tracked_engine(two_events)
	s.ecus[0].messages[0].signals = [SimSignal{'Kind', gen_const(7)}, SimSignal{'Arg', gen_const(8)}]
	s.ecus[0].messages[0].set = [SetValue{'Arg', 9}]
	assert sent_of(mut s, 0x100, every(10, 400)) == ['100 0709', '400 0709']
	// in one pass, the multiplexor first: a generator's signal on the page a set value selects
	// is written, though the recorded payload selects another
	mut paged := candb.parse_dbc('BU_: Body\nBO_ 256 Paged: 2 Body\n SG_ Page M : 0|8@1+ (1,0) [0|255] "" X\n SG_ A m0 : 8|8@1+ (1,0) [0|255] "" X\n SG_ B m1 : 8|8@1+ (1,0) [0|255] "" X\n')!
	paged.messages[0] = candb.Message{
		...paged.messages[0]
		by_track: true
	}
	trk, _ := project.track_of(two_events, 1)
	mut pe := Engine{
		ecus: [from_project(paged, project.NodeCfg{ name: 'Body' })]
	}
	pe.attach_track(trk)
	pe.ecus[0].messages[0].signals = [SimSignal{'A', gen_const(20)}]
	pe.ecus[0].messages[0].set = [SetValue{'Page', 0}]
	assert sent_of(mut pe, 0x100, every(10, 100)) == ['100 0014']
}

fn test_a_stalled_loop_goes_on_from_where_it_is_and_sends_no_burst() {
	mut e := tracked_engine(two_events)
	e.due_frames(0)
	// 4.9 s late: the occurrence it finds is sent once, and the track goes on from there
	assert sent_of(mut e, 0x100, [5000.0]) == ['5000 0105']
	assert sent_of(mut e, 0x100, [5290.0, 5300, 5990, 6000]) == ['5300 0200', '6000 0105']
	// every message moves on by the same time, so two messages keep their order and spacing
	mut two := tracked_engine('(0.100000) b 100#0105\n(0.150000) b 101#AB0F3412\n')
	two.due_frames(0)
	mut order := []string{}
	for t in [400.0, 440, 450, 1390, 1400, 1450] {
		for f in two.due_frames(t) {
			if f.id != 0x102 {
				order << '${int(t)} ${f.id:x}'
			}
		}
	}
	assert order == ['400 100', '450 101', '1400 100', '1450 101']
	// within the tolerance an occurrence keeps its place: 150 ms late, the next still at 400
	mut k := tracked_engine(two_events)
	assert sent_of(mut k, 0x100, [0.0, 250, 390, 400]) == ['250 0105', '400 0200']
	// occurrences recorded back to back are sent a bounded number to a pass
	mut log := ''
	for i in 0 .. 20 {
		log += '(0.1000${i:02}) b 100#${i:02X}00\n'
	}
	mut b := tracked_engine(log)
	b.due_frames(0)
	assert sent_of(mut b, 0x100, [101.0]).len == 16
	assert sent_of(mut b, 0x100, [101.0]).len == 4
	assert sent_of(mut b, 0x100, [101.0]).len == 0
	// but the occurrences of one time go out whole: the clock holds a time, so a rebuilt engine
	// would take what a step left of them for sent
	mut same := tracked_engine('(0.100000) b 100#0000\n'.repeat(20) + '(0.100001) b 100#0100\n')
	same.due_frames(0)
	assert sent_of(mut same, 0x100, [101.0]).len == 20
	assert sent_of(mut same, 0x100, [101.0]) == ['101 0100']
}

fn test_a_rebuilt_engine_goes_on_in_its_track() {
	mut a := tracked_engine(two_events)
	assert sent_of(mut a, 0x100, [0.0, 100, 250]) == ['100 0105']
	mut c := Carry{}
	a.save_state(mut c)
	mut b := tracked_engine(two_events)
	b.restore_state(c)
	assert sent_of(mut b, 0x100, [260.0, 400, 1100]) == ['400 0200', '1100 0105']
	// an occurrence still to come when the engine was rebuilt is not lost to the time between
	mut late := tracked_engine(two_events)
	for at in [0.0, 100, 250, 399] {
		late.due_frames(at)
	}
	mut cl := Carry{}
	late.save_state(mut cl)
	mut next := tracked_engine(two_events)
	next.restore_state(cl)
	assert sent_of(mut next, 0x100, [401.0]) == ['401 0200']
	// the clock is the row's, whatever the engine holds: one that joins with other occurrences
	// goes on where the track stands, in the pass it is in
	mut other := tracked_engine('(0.100000) b 100#0105\n(0.300000) b 100#0300\n')
	other.restore_state(c)
	assert sent_of(mut other, 0x100, [260.0, 300, 1100]) == ['300 0300', '1100 0105']
	// with nothing carried the track starts at the first step
	mut fresh := tracked_engine(two_events)
	assert sent_of(mut fresh, 0x100, [260.0, 350, 360]) == ['360 0105']
	// the row's clock runs with no node on that sends by the track: one switched on joins it
	db := candb.parse_dbc(track_dbc)!
	l, _ := project.parse_learned(track_profile)!
	t, _ := project.track_of(two_events, l.track_s)
	mut idle := Engine{}
	idle.attach_track(t)
	idle.due_frames(0)
	idle.due_frames(250)
	mut ci := Carry{}
	idle.save_state(mut ci)
	mut joined := tracked_engine(two_events)
	joined.restore_state(ci)
	assert sent_of(mut joined, 0x100, [260.0, 400, 1100]) == ['400 0200', '1100 0105']
	// of two nodes that send a message, the first sends each occurrence, once
	mut both := Engine{
		ecus: [from_project(l.apply(db), project.NodeCfg{ name: 'Body' }),
			from_project(l.apply(db), project.NodeCfg{ name: 'Body' })]
	}
	both.attach_track(t)
	assert sent_of(mut both, 0x100, every(10, 400)) == ['100 0105', '400 0200']
	assert both.ecus[0].messages[0].send_n == 2 && both.ecus[1].messages[0].send_n == 0
}

fn test_a_payload_recorded_at_another_length_is_sent_at_the_databases() {
	mut e := tracked_engine('(0.100000) b 100#01\n(0.200000) b 100#010203\n(0.300000) b 100#0405\n')
	assert e.take_notes() == [
		'Event: 2 of its 3 recorded frames are not the 2 bytes its database gives it, and are sent at that length',
	]
	assert sent_of(mut e, 0x100, every(100, 300)) == ['100 0100', '200 0102', '300 0405']
	// a short payload is completed as the message starts on the page it selects itself
	mut paged := candb.parse_dbc('BU_: Body\nBO_ 256 Paged: 2 Body\n SG_ Page M : 0|8@1+ (1,0) [0|255] "" X\n SG_ A m0 : 8|8@1+ (1,0) [0|255] "" X\n SG_ B m1 : 8|8@1+ (1,0) [0|255] "" X\nBA_DEF_ SG_ "GenSigStartValue" INT 0 255;\nBA_ "GenSigStartValue" SG_ 256 A 10;\nBA_ "GenSigStartValue" SG_ 256 B 20;\n')!
	paged.messages[0] = candb.Message{
		...paged.messages[0]
		by_track: true
	}
	trk, _ := project.track_of('(0.100000) b 100#01\n(0.200000) b 100#00\n', 1)
	mut pe := Engine{
		ecus: [from_project(paged, project.NodeCfg{ name: 'Body' })]
	}
	pe.attach_track(trk)
	assert sent_of(mut pe, 0x100, every(100, 200)) == ['100 0114', '200 000a']
}

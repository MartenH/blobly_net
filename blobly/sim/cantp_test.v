module sim

import blobly.candb
import blobly.isotp
import blobly.project
import blobly.transport

const cantp_dbc = @VMODROOT + '/dbc/cantp_demo.dbc'

fn tp_db() candb.Database {
	return candb.load_dbc_file(cantp_dbc) or { panic(err) }
}

fn tp_engine(nodes []string) Engine {
	db := tp_db()
	return Engine{
		ecus: nodes.map(ecu_from_dbc(db, it))
	}
}

// on_id is the frames of `frames` on 11-bit id `id`, as hex.
fn on_id(frames []transport.CanFrame, id u32) []string {
	return frames.filter(it.id == id && !it.extended).map(it.data.hex())
}

fn fc_frame(id u32, bs u8, stmin u8) transport.CanFrame {
	return transport.CanFrame{
		id:   id
		data: [u8(0x30), bs, stmin, 0, 0, 0, 0, 0]
	}
}

// A message its database says is carried goes out as a First Frame, and the rest once its
// receiver's Flow Control is read.
fn test_a_carried_message_is_a_first_frame_and_what_flow_control_clears() {
	mut e := tp_engine(['Body'])
	first := e.due_frames(0)
	assert on_id(first, 0x100).len == 1, 'a message that is not carried goes out as itself'
	assert on_id(first, 0x210) == ['1010341200000000']
	ff := first.filter(it.id == 0x210)[0]
	assert ff.format_stated && !ff.fd, 'a CAN TP frame is stated classic'
	assert e.due_frames(1).len == 0, 'nothing more until the Flow Control'
	assert e.on_frame(fc_frame(0x211, 0, 0)).len == 0
	assert e.next_due_ms() or { -1.0 } == 1.0, 'the Consecutive Frames are due at once'
	rest := e.due_frames(2)
	assert on_id(rest, 0x210) == ['21000007000000ef', '22beadde00000000']
	// what a receiver rejoins is the message with its start values
	mut r := isotp.Incoming{}
	mut got := []u8{}
	for f in [first.filter(it.id == 0x210)[0], rest[0], rest[1]] {
		took := r.feed(f.data, 0)
		if took.done {
			got = took.payload.clone()
		}
	}
	m := tp_db().message_named('Body_Status') or { panic('no Body_Status') }
	assert got == m.initial(none)
	// the next period's message goes out the same way
	assert on_id(e.due_frames(100), 0x210) == ['1010341200000000']
}

// With no Flow Control the message ends at its First Frame, said once, and no period's message
// starts while one is still awaited.
fn test_an_unanswered_first_frame() {
	mut e := tp_engine(['Body'])
	mut firsts := []f64{}
	for t := 0; t <= 2600; t += 10 {
		for f in e.due_frames(f64(t)) {
			if f.id == 0x210 {
				assert f.data[0] == 0x10
				firsts << f64(t)
			}
		}
	}
	assert firsts == [0.0, 1000, 2000]
	notes := e.take_notes()
	assert notes.len == 1
	assert notes[0] == 'Body_Status: no Flow Control within 1000 ms of its First Frame'
}

// A message of at most seven bytes is one Single Frame.
fn test_a_short_carried_message_is_a_single_frame() {
	mut e := tp_engine(['Dash'])
	frames := e.due_frames(0)
	assert on_id(frames, 0x240) == ['0503ddccbbaa0000']
	assert e.ctp_tx.len == 1, 'Dash_Info awaits its Flow Control; the Single Frame awaits nothing'
}

// The node that sends a message's Flow Control frame answers that message's First Frames, with
// the block size and STmin its database states, and again after each block.
fn test_a_first_frame_is_answered_with_flow_control() {
	mut e := tp_engine(['Body'])
	e.due_frames(0)
	// the ECU under test's 30-byte message: Body's Ecu_Request_FC states block size 2, STmin 5
	e.on_frame(transport.CanFrame{
		id:   0x220
		data: [u8(0x10), 30, 1, 2, 3, 4, 5, 6]
	})
	assert e.next_due_ms() or { -1.0 } == 0.0
	assert on_id(e.due_frames(1), 0x221) == ['3002050000000000']
	e.on_frame(transport.CanFrame{
		id:   0x220
		data: [u8(0x21), 7, 8, 9, 10, 11, 12, 13]
	})
	assert on_id(e.due_frames(2), 0x221).len == 0
	e.on_frame(transport.CanFrame{
		id:   0x220
		data: [u8(0x22), 14, 15, 16, 17, 18, 19, 20]
	})
	assert on_id(e.due_frames(3), 0x221) == ['3002050000000000'], 'the block is over'
	e.on_frame(transport.CanFrame{
		id:   0x220
		data: [u8(0x23), 21, 22, 23, 24, 25, 26, 27]
	})
	e.on_frame(transport.CanFrame{
		id:   0x220
		data: [u8(0x24), 28, 29, 30, 0, 0, 0, 0]
	})
	assert on_id(e.due_frames(4), 0x221).len == 0, 'the message is whole'
	assert e.ctp_rx.len == 0
	assert e.take_notes().len == 0
}

// The Flow Control frame is an answer alone: never sent on a cycle, and not counted as a message
// the node never sends.
fn test_a_flow_control_frame_is_never_sent_on_its_own() {
	mut e := tp_engine(['Body'])
	for t := 0; t <= 1000; t += 10 {
		assert on_id(e.due_frames(f64(t)), 0x221).len == 0
		assert on_id(e.due_frames(f64(t)), 0x231).len == 0
	}
	body := ecu_from_dbc(tp_db(), 'Body')
	assert unsent_note(body) == ''
	assert cantp_note(body).starts_with('by CAN TP, where the bus is classic: sends 1 of its messages as a First Frame')
	assert cantp_note(body).contains('answers the First Frames of 2 messages with Flow Control')
	assert cantp_note(ecu_from_dbc(candb.load_dbc_file(@VMODROOT + '/dbc/nm_attrs.dbc') or {
		panic(err)
	}, 'Door')) == ''
}

// A reception whose Consecutive Frames stop is given up after N_Cr, said once.
fn test_a_reception_whose_frames_stop_is_given_up() {
	mut e := tp_engine(['Body'])
	e.due_frames(0)
	e.on_frame(fc_frame(0x211, 0, 0))
	e.on_frame(transport.CanFrame{
		id:   0x220
		data: [u8(0x10), 30, 1, 2, 3, 4, 5, 6]
	})
	e.due_frames(1)
	e.take_notes()
	assert e.ctp_rx.len == 1
	e.due_frames(990)
	assert e.ctp_rx.len == 1
	e.due_frames(1001)
	assert e.ctp_rx.len == 0
	notes := e.take_notes()
	assert notes.len == 1 && notes[0].starts_with('Ecu_Request_FC: a message it answers was given up')
	assert notes[0].contains('stopped for 1000 ms')
}

// A message between two of its own nodes: the First Frame, the Flow Control and the Consecutive
// Frames all go on the wire, a hop a step, at the STmin the Flow Control states.
fn test_a_carried_message_between_two_of_its_own_nodes() {
	mut e := tp_engine(['Body', 'Dash'])
	mut wire := []string{}
	mut at := []f64{}
	for t := 0; t <= 20; t++ {
		for f in e.due_frames(f64(t)) {
			if f.id == 0x230 || f.id == 0x231 {
				wire << '${f.id:X} ${f.data.hex()}'
				at << f64(t)
			}
		}
	}
	assert wire == ['230 1014f40100000000', '231 3000020000000000', '230 2100000000000000',
		'230 2200000040e20100']
	assert at == [0.0, 1, 2, 4], 'a hop a step, then the STmin of 2 ms'
	assert e.ctp_tx.all(it.id != 0x230) && e.ctp_rx.len == 0
	assert e.take_notes().filter(it.contains('Dash_Info')).len == 0
}

// A `drop` fault on the Flow Control frame keeps the node from answering.
fn test_a_dropped_flow_control_frame_answers_nothing() {
	mut e := tp_engine(['Body'])
	for mut m in e.ecus[0].messages {
		if m.msg.name == 'Ecu_Request_FC' {
			m.fault = Fault{
				kind: .drop
			}
		}
	}
	e.due_frames(0)
	e.on_frame(transport.CanFrame{
		id:   0x220
		data: [u8(0x10), 12, 1, 2, 3, 4, 5, 6]
	})
	assert on_id(e.due_frames(1), 0x221).len == 0
	assert e.ctp_rx.len == 0
	// armed between the First Frame and the step that would send its Flow Control: held back too
	for mut m in e.ecus[0].messages {
		m.fault = Fault{}
	}
	e.on_frame(transport.CanFrame{
		id:   0x220
		data: [u8(0x10), 12, 1, 2, 3, 4, 5, 6]
	})
	for mut m in e.ecus[0].messages {
		if m.msg.name == 'Ecu_Request_FC' {
			m.fault = Fault{
				kind: .drop
			}
		}
	}
	assert on_id(e.due_frames(2), 0x221).len == 0
}

// On a row that goes out CAN-FD the message is the one frame it is.
fn test_on_an_fd_row_a_carried_message_is_one_frame() {
	transport.replace_wire_policy_rows([], map[string]transport.Framing{}, {
		'inproc:sim_cantp_fd': {
			'FD': transport.Framing{
				fd: true
			}
		}
	})
	defer {
		transport.clear_wire_framing()
	}
	mut e := tp_engine(['Body'])
	e.iface = 'inproc:sim_cantp_fd'
	e.row = 'FD'
	frames := e.due_frames(0).filter(it.id == 0x210)
	assert frames.len == 1 && frames[0].data.len == 16
	assert e.ctp_tx.len == 0
	// and the ECU's own, one CAN-FD frame, is no First Frame whatever its first bytes are
	mut whole := []u8{len: 12}
	whole[0] = 0x10
	whole[1] = 8
	e.on_frame(transport.CanFrame{ id: 0x220, data: whole, fd: true })
	whole[0] = 0x21
	e.on_frame(transport.CanFrame{ id: 0x220, data: whole, fd: true })
	assert e.ctp_rx.len == 0 && on_id(e.due_frames(1), 0x221).len == 0
}

// Two messages naming each other's id, the usual ISO-TP pair: each is carried, and its id
// carries the other's Flow Control besides. The node sends its own and answers the other's.
fn test_a_message_that_is_carried_and_answers() {
	db := candb.parse_dbc('BU_: A B\nBO_ 1792 Req: 12 A\n SG_ Q : 0|8@1+ (1,0) [0|255] "" B\nBO_ 1800 Resp: 12 B\n SG_ R : 0|8@1+ (1,0) [0|255] "" A\nBA_DEF_ BO_ "GenMsgCycleTime" INT 0 65535;\nBA_DEF_ BO_ "CanTpFcFrameId" HEX 0 4294967295;\nBA_ "GenMsgCycleTime" BO_ 1800 100;\nBA_ "CanTpFcFrameId" BO_ 1792 1800;\nBA_ "CanTpFcFrameId" BO_ 1800 1792;\n') or {
		panic(err)
	}
	resp := db.message_named('Resp') or { panic('no Resp') }
	assert resp.tp.carried && resp.tp.answers && !resp.tp.flow_only()
	ecu := ecu_from_dbc(db, 'B')
	assert unsent_note(ecu) == ''
	mut e := Engine{
		ecus: [ecu]
	}
	assert on_id(e.due_frames(0), 0x708) == ['100c000000000000'], 'its own message, on its cycle'
	e.on_frame(transport.CanFrame{
		id:   0x700
		data: [u8(0x10), 12, 1, 2, 3, 4, 5, 6]
	})
	assert on_id(e.due_frames(1), 0x708) == ['3000000000000000'], 'and the other\'s Flow Control'
}

// A rebuilt engine carries a message on: the Flow Control read after the rebuild clears it.
fn test_a_rebuild_carries_a_message_on() {
	mut e := tp_engine(['Body'])
	e.due_frames(0)
	mut next := e.carried()
	next.ecus = tp_engine(['Body']).ecus
	next.on_frame(fc_frame(0x211, 0, 0))
	assert on_id(next.due_frames(1), 0x210).len == 3, 'two Consecutive Frames, and the rebuilt node\'s own first send'
}

// Ending the engine's transfers ends its CAN TP where it stands.
fn test_ending_the_connections_ends_can_tp() {
	mut e := tp_engine(['Body'])
	e.due_frames(0)
	e.on_frame(transport.CanFrame{
		id:   0x220
		data: [u8(0x10), 30, 1, 2, 3, 4, 5, 6]
	})
	assert e.ctp_tx.len == 1 && e.ctp_rx.len == 1 && e.ctp_out.len == 1
	e.end_connections(fn (f transport.CanFrame) bool {
		return true
	})
	assert e.ctp_tx.len == 0 && e.ctp_rx.len == 0 && e.ctp_out.len == 0
}

// A fault or a value on a Flow Control frame: only drop takes effect, so the rest is refused.
fn test_faults_and_values_on_a_flow_control_frame() {
	t := FaultTarget{
		channel: 'CAN1'
		iface:   'inproc:sim_cantp_fault'
		db:      tp_db()
		nodes:   [project.NodeCfg{
			name: 'Body'
		}]
	}
	defer {
		clear_all()
	}
	t.arm('Body', 'Ecu_Request_FC', 'drop', 0, '') or { assert false, err.msg() }
	t.arm('Body', 'Ecu_Request_FC', 'out_of_range', 0, '') or {
		assert err.msg().contains('only drop applies')
		t.set_signal('Body', 'Ecu_Request_FC', 'Ecu_Request_FCS', 1) or {
			assert err.msg().contains('would change nothing')
			fc := t.db.message_named('Ecu_Request_FC') or { panic('no Ecu_Request_FC') }
			assert fault_offer(t.nodes[0], fc, []E2e{}, []).kinds == [FaultKind.none_, .drop]
			return
		}
	}
	assert false, 'a refusal was owed'
}

// A Consecutive Frame the bus does not take ends its message, said once.
fn test_a_refused_consecutive_frame_ends_the_message() {
	mut e := tp_engine(['Body'])
	e.due_frames(0)
	e.on_frame(fc_frame(0x211, 0, 0))
	mut out := &FrameBox{}
	e.step(1, fn [mut out] (f transport.CanFrame) bool {
		out.frames << f
		return f.id != 0x210
	})
	assert on_id(out.frames, 0x210).len == 1, 'nothing more of it after the frame refused'
	assert e.ctp_tx.len == 0
	assert e.take_notes() == ['Body_Status: the bus did not take one of its Consecutive Frames']
}

// A drop fault armed while a reception is going on keeps its next Flow Control back too, and a
// Single Frame on the id ends the reception in progress.
fn test_a_reception_in_progress_ends() {
	mut e := tp_engine(['Body'])
	e.due_frames(0)
	ff := transport.CanFrame{
		id:   0x220
		data: [u8(0x10), 30, 1, 2, 3, 4, 5, 6]
	}
	e.on_frame(ff)
	assert on_id(e.due_frames(1), 0x221) == ['3002050000000000']
	for mut m in e.ecus[0].messages {
		if m.msg.name == 'Ecu_Request_FC' {
			m.fault = Fault{
				kind: .drop
			}
		}
	}
	for seq in [u8(0x21), 0x22] {
		e.on_frame(transport.CanFrame{
			id:   0x220
			data: [seq, 1, 2, 3, 4, 5, 6, 7]
		})
	}
	assert on_id(e.due_frames(2), 0x221).len == 0 && e.ctp_rx.len == 0
	for mut m in e.ecus[0].messages {
		m.fault = Fault{}
	}
	e.on_frame(ff)
	assert e.ctp_rx.len == 1
	e.on_frame(transport.CanFrame{
		id:   0x220
		data: [u8(0x01), 9, 0, 0, 0, 0, 0, 0]
	})
	assert e.ctp_rx.len == 0
}

// A change of a message still going out is sent once that transfer has ended.
fn test_a_change_waits_for_the_transfer_before_it() {
	db := candb.parse_dbc('BU_: A B\nBO_ 768 Ev: 12 A\n SG_ S : 0|8@1+ (1,0) [0|255] "" B\nBO_ 769 Ev_FC: 8 B\n SG_ T : 0|8@1+ (1,0) [0|255] "" A\nBA_DEF_ BO_ "GenMsgSendType" ENUM "cyclic","spontaneous";\nBA_DEF_ BO_ "CanTpFcFrameId" HEX 0 4294967295;\nBA_ "GenMsgSendType" BO_ 768 1;\nBA_ "CanTpFcFrameId" BO_ 768 769;\n') or {
		panic(err)
	}
	mut e := Engine{
		ecus: [ecu_from_dbc(db, 'A')]
	}
	e.due_frames(0)
	e.ecus[0].messages[0].set = [SetValue{ signal: 'S', value: 1.0 }]
	assert on_id(e.due_frames(10), 0x300) == ['100c010000000000']
	// changed again while the first still awaits its Flow Control: nothing yet
	e.ecus[0].messages[0].set = [SetValue{ signal: 'S', value: 2.0 }]
	assert on_id(e.due_frames(30), 0x300).len == 0
	// and the loop sleeps until the transfer's own deadline, not on the change it owes
	assert e.next_due_ms() or { -1.0 } == 1010.0
	e.on_frame(fc_frame(0x301, 0, 0))
	got := on_id(e.due_frames(40), 0x300)
	assert got == ['2100000000000000', '100c020000000000'], 'the rest of the first, then the change'
}

// A carried message its row's track sends goes out by CAN TP too, with the recorded payload.
fn test_a_tracked_carried_message_is_sent_by_can_tp() {
	db := candb.parse_dbc('BU_: A B\nBO_ 560 List: 12 A\n SG_ Page : 0|8@1+ (1,0) [0|255] "" B\nBO_ 561 List_FC: 8 B\n SG_ T : 0|8@1+ (1,0) [0|255] "" A\nBA_DEF_ BO_ "CanTpFcFrameId" HEX 0 4294967295;\nBA_ "CanTpFcFrameId" BO_ 560 561;\n') or {
		panic(err)
	}
	l, _ := project.parse_learned('track: { file: t.log, span_s: 1 }\nmessages:\n  - message: List\n    track: true\n') or {
		panic(err)
	}
	assert l.unapplied(db) == []
	// the track holds each transfer as its sender's frames; the second is 9 bytes, not the 12
	// the database gives the message
	t, _ := project.track_of('(0.100000) b 230#100C030102030405\n(0.100000) b 230#21060708090A0B00\n(0.300000) b 230#1009A1A2A3A4A5A6\n(0.300000) b 230#21A7A8A900000000\n',
		l.track_s)
	whole, cut := t.rejoined(db)
	assert cut == 0 && whole.frames.len == 2
	mut e := Engine{
		ecus: [from_project(l.apply(db), project.NodeCfg{ name: 'A' })]
	}
	e.attach_track(whole)
	assert on_id(e.due_frames(0), 0x230).len == 0
	assert on_id(e.due_frames(100), 0x230) == ['100c030102030405']
	e.on_frame(fc_frame(0x231, 0, 0))
	assert on_id(e.due_frames(101), 0x230) == ['21060708090a0b00']
	// sent at its recorded length
	assert on_id(e.due_frames(300), 0x230) == ['1009a1a2a3a4a5a6']
	e.on_frame(fc_frame(0x231, 0, 0))
	assert on_id(e.due_frames(301), 0x230) == ['21a7a8a900000000']
	assert e.take_notes() == []
}

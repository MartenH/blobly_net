module sim

import blobly.candb
import blobly.j1939
import blobly.project
import blobly.transport

// asked_node is ECU `name` sending `message` of the J1939 demo database every `period` ms (0: on
// no cycle).
fn asked_node(name string, message string, period int) SimEcu {
	db := candb.load_dbc_file(@VMODROOT + '/dbc/j1939_demo.dbc') or { panic(err) }
	return SimEcu{
		name:     name
		messages: [SimMessage{
			msg:       db.message_named(message) or { panic('no ${message}') }
			period_ms: period
		}]
	}
}

// request is a J1939 Request for `group`, from address `sa` to `da`.
fn request(group u32, da u8, sa u8) transport.CanFrame {
	return transport.CanFrame{
		id:       j1939.compose(6, j1939.pgn_request, da, sa)
		extended: true
		data:     [u8(group), u8(group >> 8), u8(group >> 16)]
	}
}

fn test_a_node_answers_a_request_for_a_group_it_sends() {
	mut e := Engine{
		ecus: [asked_node('Engine', 'EEC1', 0)]
	}
	eec1 := e.ecus[0].messages[0].msg
	// on no cycle it sends nothing on its own
	assert e.due_frames(0).len == 0 && e.due_frames(100).len == 0
	// asked of its address: sent once at the next step, which the loop is woken for
	assert e.on_frame(request(0xF004, 0x00, 0xF9)).len == 0
	assert e.next_due_ms() or { -1 } == 100.0
	out := e.due_frames(105)
	assert out.len == 1 && out[0].id == eec1.id && out[0].extended && out[0].data.len == 8
	assert e.due_frames(110).len == 0
	assert e.next_due_ms() or { -1 } == -1
	// asked of every node, twice before a step: one answer
	e.on_frame(request(0xF004, 0xFF, 0xF9))
	e.on_frame(request(0xF004, 0xFF, 0x31))
	assert e.due_frames(200).len == 1
	// asked of another address, for another group, as a remote frame, or with a byte short:
	// nothing
	e.on_frame(request(0xF004, 0x21, 0xF9))
	e.on_frame(request(0xFEF1, 0x00, 0xF9))
	e.on_frame(transport.CanFrame{
		...request(0xF004, 0x00, 0xF9)
		rtr: true
	})
	e.on_frame(transport.CanFrame{
		...request(0xF004, 0x00, 0xF9)
		data: [u8(0x04), 0xF0]
	})
	assert e.due_frames(300).len == 0
}

// A 29-bit message its database does not declare J1939 has no parameter group to be asked for.
fn test_a_message_not_declared_j1939_answers_no_request() {
	db := candb.parse_dbc('BU_: Engine
BO_ 2364539904 EEC1: 8 Engine
 SG_ EngSpeed : 24|16@1+ (0.125,0) [0|8031.875] "rpm" X
')!
	mut e := Engine{
		ecus: [ecu_from_dbc(db, 'Engine')]
	}
	assert !e.ecus[0].messages[0].msg.j1939
	e.on_frame(request(0xF004, 0x00, 0xF9))
	assert e.due_frames(5).len == 0
	assert !unsent_note(e.ecus[0]).contains('Request')
}

fn test_an_answer_leaves_the_cycle_where_it_was() {
	mut e := Engine{
		ecus: [asked_node('Engine', 'EEC1', 100)]
	}
	mut at := []int{}
	for t := 0; t <= 200; t += 5 {
		if t == 30 {
			e.on_frame(request(0xF004, 0x00, 0xF9))
		}
		for _ in e.due_frames(f64(t)) {
			at << t
		}
	}
	assert at == [0, 30, 100, 200]
}

// Cfg is a group with a destination (PDU1, 0xEF00) Body sends from 0x21, in one frame.
const cfg_dbc = 'BU_: Body
BO_ 2565799969 Cfg: 8 Body
 SG_ Mode : 0|8@1+ (1,0) [0|255] "" X
BA_DEF_ BO_ "VFrameFormat" ENUM "StandardCAN","ExtendedCAN","reserved","J1939PG";
BA_DEF_DEF_ "VFrameFormat" "J1939PG";
'

fn cfg_engine() Engine {
	db := candb.parse_dbc(cfg_dbc) or { panic(err) }
	return Engine{
		ecus: [ecu_from_dbc(db, 'Body')]
	}
}

// A group with a destination (PDU1) is answered to who asked; asked of every node, or by two
// nodes before a step answers, to every node.
fn test_a_group_with_a_destination_is_answered_to_who_asked() {
	mut e := cfg_engine()
	e.on_frame(request(0xEF00, 0x21, 0xF9))
	assert e.due_frames(5).map(it.id) == [u32(0x18EFF921)]
	e.on_frame(request(0xEF00, 0xFF, 0xF9))
	assert e.due_frames(10).map(it.id) == [u32(0x18EFFF21)]
	e.on_frame(request(0xEF00, 0x21, 0xF9))
	e.on_frame(request(0xEF00, 0x21, 0x31))
	assert e.due_frames(15).map(it.id) == [u32(0x18EFFF21)]
	// and its own sends go where the database says, as before
	assert e.ecus[0].messages[0].build(0).id == 0x18EF0021
}

fn test_what_a_request_leaves_unanswered() {
	// a response rule that answers the Request with the message: the answer is the rule's
	ask := request(0xEF00, 0x21, 0xF9)
	mut ruled := cfg_engine()
	ruled.ecus[0].rules << ResponseRule{
		req_id:   ask.id
		resp_id:  0x18EF0021
		resp_ext: true
	}
	assert ruled.on_frame(ask).len == 1
	assert ruled.due_frames(5).len == 0
	// a node with no address has none to be answered at
	mut e := cfg_engine()
	e.on_frame(request(0xEF00, 0x21, 0xFE))
	assert e.due_frames(5).len == 0
	// an engine whose loop ends or parks forgets what it has yet to answer
	e.on_frame(ask)
	e.end_connections(fn (f transport.CanFrame) bool {
		return true
	})
	assert e.due_frames(10).len == 0
}

// A message past eight bytes is answered as its transfer: a connection to who asked, or a BAM.
fn test_a_long_message_is_answered_as_its_transfer() {
	mut one := Engine{
		ecus: [asked_node('Body', 'PropA_Cfg', 0)]
	}
	one.on_frame(request(0xEF00, 0x21, 0xF9))
	rts := one.due_frames(5)
	assert rts.len == 1 && rts[0].data[0] == j1939.cm_rts && rts[0].data[5..8] == [u8(0), 0xEF, 0]
	to := j1939.decompose(rts[0].id)
	assert to.pgn() == j1939.pgn_tp_cm && to.da() == 0xF9 && to.sa == 0x21
	one.end_connections(fn (f transport.CanFrame) bool {
		return true
	})
	// a group with no destination (PDU2) goes to every node, whoever asked
	mut all := Engine{
		ecus: [asked_node('Body', 'BodyStatus', 0)]
	}
	all.on_frame(request(0xFF10, 0x21, 0xF9))
	mut frames := []transport.CanFrame{}
	for t := 0; t <= 200; t += 5 {
		frames << all.due_frames(f64(t))
	}
	assert frames.len == 4 && frames[0].data[0] == j1939.cm_bam
	assert j1939.decompose(frames[0].id).da() == 0xFF
}

// Two long groups one node asks for go one connection after the other: the second answer waits
// until the first connection, which nobody answers here, has ended at its wait. A group of one
// frame asked for meanwhile is answered at once.
fn test_an_answer_waits_for_the_connection_to_its_requester() {
	db := candb.parse_dbc('BU_: Body
BO_ 2565799969 CfgA: 16 Body
 SG_ A : 0|8@1+ (1,0) [0|255] "" X
BO_ 2563768353 CfgB: 16 Body
 SG_ B : 0|8@1+ (1,0) [0|255] "" X
BO_ 2563833889 CfgC: 8 Body
 SG_ C : 0|8@1+ (1,0) [0|255] "" X
BA_DEF_ BO_ "VFrameFormat" ENUM "StandardCAN","ExtendedCAN","reserved","J1939PG";
BA_DEF_DEF_ "VFrameFormat" "J1939PG";
')!
	mut e := Engine{
		ecus: [ecu_from_dbc(db, 'Body')]
	}
	e.on_frame(request(0xEF00, 0x21, 0xF9))
	e.on_frame(request(0xD000, 0x21, 0xF9))
	mut rts := []string{}
	mut short := []string{}
	for ms := 5; ms <= 1500; ms += 5 {
		for f in e.due_frames(f64(ms)) {
			if j1939.pgn(f.id) == j1939.pgn_tp_cm && f.data[0] == j1939.cm_rts {
				rts << '${ms} ${f.data[6]:02x}'
			} else if f.id == 0x18D1F921 {
				short << '${ms}'
			}
		}
		if ms == 10 {
			// the answer that waits does not keep the loop awake
			assert e.next_due_ms() or { -1 } != 10.0
			e.on_frame(request(0xD100, 0x21, 0xF9))
		}
	}
	assert short == ['15']
	assert rts.len == 2 && rts[0] == '5 ef' && rts[1].ends_with(' d0'), rts.str()
	assert rts[1].int() > 1250
	e.end_connections(fn (f transport.CanFrame) bool {
		return true
	})
}

// tracked_eec1 is Engine sending EEC1 by its row's track: 11.. at 100 ms, 22.. at 400 ms, in a
// span of a second; with `twice`, a second node listing the message besides.
fn tracked_eec1(twice bool) Engine {
	db := candb.parse_dbc('BU_: Engine
BO_ 2364539904 EEC1: 8 Engine
 SG_ EngSpeed : 24|16@1+ (0.125,0) [0|8031.875] "rpm" X
BA_DEF_ BO_ "VFrameFormat" ENUM "StandardCAN","ExtendedCAN","reserved","J1939PG";
BA_DEF_DEF_ "VFrameFormat" "J1939PG";
') or { panic(err) }
	l, _ := project.parse_learned('track: { file: t.log, span_s: 1 }
messages:
  - message: EEC1
    track: true
') or { panic(err) }
	t, _ := project.track_of('(0.100000) b 0CF00400#1111111111111111
(0.400000) b 0CF00400#2222222222222222
', l.track_s)
	ecu := from_project(l.apply(db), project.NodeCfg{ name: 'Engine' })
	mut e := Engine{
		ecus: [ecu]
	}
	if twice {
		e.ecus << SimEcu{
			name:     'Second'
			messages: ecu.messages.clone()
		}
	}
	e.attach_track(t)
	return e
}

// A message its row's track sends is answered with the occurrence it sent last: the first, asked
// before any.
fn test_a_tracked_message_is_answered_with_its_last_occurrence() {
	mut e := tracked_eec1(false)
	mut sent := []string{}
	for ms := 0; ms <= 450; ms += 10 {
		if ms in [50, 250] {
			e.on_frame(request(0xF004, 0x00, 0xF9))
		}
		for f in e.due_frames(f64(ms)) {
			sent << '${ms} ${f.data[0]:02x}'
		}
	}
	assert sent == ['50 11', '100 11', '250 11', '400 22']
	// a rebuilt engine answers with what the track had sent last
	mut c := Carry{}
	e.save_state(mut c)
	mut next := tracked_eec1(false)
	next.restore_state(c)
	next.on_frame(request(0xF004, 0x00, 0xF9))
	assert next.due_frames(460).map(it.data[0]) == [u8(0x22)]
	// and in a later pass, before the message's first occurrence there, with its final one
	for ms := 460; ms <= 1050; ms += 10 {
		e.due_frames(f64(ms))
	}
	mut cl := Carry{}
	e.save_state(mut cl)
	mut later := tracked_eec1(false)
	later.restore_state(cl)
	later.on_frame(request(0xF004, 0x00, 0xF9))
	assert later.due_frames(1060).map(it.data[0]) == [u8(0x22)]
	// of two nodes listing the message, the one the track sends it from answers
	mut two := tracked_eec1(true)
	two.on_frame(request(0xF004, 0x00, 0xF9))
	assert two.due_frames(10).map(it.data[0]) == [u8(0x11)]
}

fn test_a_j1939_message_never_sent_on_its_own_is_said_to_answer_a_request() {
	note := unsent_note(asked_node('Engine', 'EEC1', 0))
	assert note == '1 of its 1 messages are never sent, with no cycle to send them on (EEC1); a J1939 message is sent when a Request (PGN 0xEA00) asks for its group'
}

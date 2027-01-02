module restbus

import os
import blobly.candb
import blobly.canlog
import blobly.isotp
import blobly.project
import blobly.sim
import blobly.transport

// Bench is a bus's log being written: exchanges a tenth of a second apart.
struct Bench {
mut:
	t  f64 = 1.0
	es []canlog.LogEntry
}

fn (mut b Bench) put(id u32, data []u8, fd bool) {
	b.t += 0.001
	b.es << canlog.LogEntry{
		t_s:   b.t
		iface: 'can1'
		frame: transport.CanFrame{
			id:   id
			data: data
			fd:   fd
		}
	}
}

// says puts a message on `id` as its sender's classic frames, Flow Control on `fc` where long.
fn (mut b Bench) says(id u32, fc u32, msg []u8) {
	if msg.len <= 7 {
		mut d := [u8(msg.len)]
		d << msg
		for d.len < 8 {
			d << 0xCC
		}
		b.put(id, d, false)
		return
	}
	for i, d in isotp.carried_frames(msg) or { panic(err) } {
		b.put(id, d, false)
		if i == 0 {
			b.put(fc, [u8(0x30), 0, 0, 0xCC, 0xCC, 0xCC, 0xCC, 0xCC], false)
		}
	}
}

fn (mut b Bench) asks(rx u32, tx u32, req []u8, resp []u8) {
	b.t += 0.1
	b.says(rx, tx, req)
	b.says(tx, rx, resp)
}

const vin = 'YV1AB12C3D4567890'

fn vin_answer() []u8 {
	mut v := [u8(0x62), 0xF1, 0x90]
	v << vin.bytes()
	return v
}

fn demo_db() candb.Database {
	return candb.load_dbc_file(os.join_path(@VMODROOT, 'dbc', 'diag_demo.dbc')) or { panic(err) }
}

fn read_of(db candb.Database, b Bench) BusReport {
	mut m := new_learning_meter(db, ['Gateway'])
	for e in b.es {
		m.add(e.frame, e.t_s)
	}
	return m.done('can1', '', 'demo')
}

// The databases alone say who answers whom: by DiagConnection, else by who receives the request;
// a functional request reaches its receivers. What they answer with is not in a database.
fn test_the_databases_state_the_servers() {
	nodes, notes := diagnostics(demo_db(), ['Gateway'], project.Channel{}, DiagRead{})
	assert nodes == [
		project.NodeCfg{
			name: 'Door'
			uds:  project.UdsCfg{
				rx:         0x730
				tx:         0x738
				functional: 0x732
			}
		},
		project.NodeCfg{
			name: 'Seat'
			uds:  project.UdsCfg{
				rx:         0x731
				tx:         0x739
				functional: 0x732
			}
		},
	]
	assert notes == [
		'Door answers the diagnostic requests Gateway sends it (Gateway_Door_Req 0x730, answered on Door_Gateway_Resp 0x738): its databases state no DID, DTC or routine, so a request for one is refused; list them in its `uds:`',
		'Seat answers the diagnostic requests Gateway sends it (Gateway_Seat_Req 0x731, answered on Seat_Gateway_Resp 0x739): its databases state no DID, DTC or routine, so a request for one is refused; list them in its `uds:`',
	]
	// the ECU under test asked by another node is its own business
	none_, said := diagnostics(demo_db(), ['Door'], project.Channel{}, DiagRead{})
	assert none_ == [] && said == []
}

fn test_a_request_with_no_answer_or_several_is_said() {
	db := candb.parse_dbc('BU_: E A B\nBO_ 1 Q: 8 E\n SG_ X : 0|8@1+ (1,0) [0|0] "" A,B\nBO_ 2 RA: 8 A\nBO_ 3 RB: 8 B\nBO_ 4 Q2: 8 E\nBA_DEF_ BO_ "DiagRequest" ENUM "No","Yes";\nBA_DEF_ BO_ "DiagResponse" ENUM "No","Yes";\nBA_ "DiagRequest" BO_ 1 1;\nBA_ "DiagRequest" BO_ 4 1;\nBA_ "DiagResponse" BO_ 2 1;\nBA_ "DiagResponse" BO_ 3 1;\n')!
	nodes, notes := diagnostics(db, ['E'], project.Channel{}, DiagRead{})
	assert nodes == []
	assert notes == ['diagnostic request Q (0x001): its answer may be RA or RB',
		'diagnostic request Q2 (0x004): no DiagResponse message of another node is its answer']
}

// two messages naming each other's id for their Flow Control are a pair, and an answer whose Flow
// Control comes elsewhere is said
fn test_can_tp_pairs_a_request_with_its_answer() {
	base := 'BU_: E A B\nBO_ 1 Q: 64 E\nBO_ 2 RA: 64 A\nBO_ 3 RB: 64 B\nBA_DEF_ BO_ "DiagRequest" ENUM "No","Yes";\nBA_DEF_ BO_ "DiagResponse" ENUM "No","Yes";\nBA_DEF_ BO_ "CanTpFcFrameId" HEX 0 2147483647;\nBA_ "DiagRequest" BO_ 1 1;\nBA_ "DiagResponse" BO_ 2 1;\nBA_ "DiagResponse" BO_ 3 1;\nBA_ "CanTpFcFrameId" BO_ 1 3;\n'
	nodes, notes := diagnostics(candb.parse_dbc(base + 'BA_ "CanTpFcFrameId" BO_ 3 1;\n')!,
		['E'], project.Channel{}, DiagRead{})
	assert nodes.map(it.name) == ['B'] && notes.len == 1
	_, said := diagnostics(candb.parse_dbc(base + 'BA_ "CanTpFcFrameId" BO_ 3 9;\n')!, ['E'],
		project.Channel{}, DiagRead{})
	assert said.len == 2 && said[1].contains('comes on 0x009')
}

// A recording gives what each node answered with, and the server set up from it answers so.
fn test_a_recording_gives_the_answers() {
	db := demo_db()
	mut b := Bench{}
	b.asks(0x730, 0x738, [u8(0x10), 3], [u8(0x50), 3, 0, 50, 1, 0xF4])
	b.asks(0x730, 0x738, [u8(0x22), 0xF1, 0x90], vin_answer())
	b.asks(0x730, 0x738, [u8(0x22), 0x01, 0x10], [u8(0x62), 0x01, 0x10, 5, 0])
	b.asks(0x730, 0x738, [u8(0x22), 0x01, 0x10], [u8(0x62), 0x01, 0x10, 7, 1])
	b.asks(0x730, 0x738, [u8(0x22), 0x01, 0x10], [u8(0x62), 0x01, 0x10, 7, 1])
	b.asks(0x730, 0x738, [u8(0x22), 0x09, 0x09], [u8(0x7F), 0x22, 0x31])
	b.asks(0x730, 0x738, [u8(0x19), 2, 0xFF], [u8(0x59), 2, 0xFF, 0xC1, 0x21, 0, 0x09])
	b.asks(0x730, 0x738, [u8(0x31), 1, 2, 3], [u8(0x71), 1, 2, 3, 0x55])
	b.asks(0x730, 0x738, [u8(0x23), 0x11, 0x10, 1], [u8(0x63), 0xAB])
	// a request every node answers
	b.t += 0.1
	b.says(0x732, 0, [u8(0x22), 0x01, 0x11])
	b.says(0x738, 0, [u8(0x62), 0x01, 0x11, 1])
	b.says(0x739, 0, [u8(0x62), 0x01, 0x11, 2])
	r := read_of(db, b)
	nodes, notes := diagnostics(db, ['Gateway'], project.Channel{}, r.diag)
	assert nodes.map(it.name) == ['Door', 'Seat']
	door := nodes[0].uds or { panic('no uds') }
	assert door.functional == 0x732 && door.tx_dl == 0
	assert door.dids == [project.DidCfg{ id: 0xF190, text: vin },
		project.DidCfg{ id: 0x0110, bytes: [u8(7), 1] }, project.DidCfg{ id: 0x0111, bytes: [u8(1)] }]
	assert door.dtcs == [project.DtcCfg{ code: 0xC12100, status: 0x09 }]
	assert door.routines.len == 1 && door.routines[0].id == 0x0203
	start := door.routines[0].start or { panic('no start') }
	assert start == [u8(0x55)]
	seat := nodes[1].uds or { panic('no uds') }
	assert seat.dids == [project.DidCfg{ id: 0x0111, bytes: [u8(2)] }]
	assert notes[0].ends_with(': 3 DIDs, 1 DTC, 1 routine from the recording')
	// memory reads are not served
	assert notes[1] == 'Door: 1 of the 8 different requests recorded are answered otherwise than they were (23 11 10 01)', notes.str()
	assert notes[2].ends_with(': 1 DID from the recording') && notes.len == 3
	assert sim.validate_uds(nodes) == []
	// an answer is neither a cycle nor the track's to send
	assert r.learnt.messages == []
	assert r.learnt.tracked == []
}

// With nothing stated, a recording still tells the pairs on messages whose senders the database
// names; ids it does not define are only said. Traffic that merely looks like a request is none.
fn test_pairs_the_database_does_not_state() {
	db := candb.parse_dbc('BU_: Gateway Door\nBO_ 1840 Q: 8 Gateway\nBO_ 1848 R: 8 Door\nBO_ 16 Busy: 8 Door\nBO_ 17 Cmd: 8 Gateway\n')!
	mut b := Bench{}
	b.asks(0x730, 0x738, [u8(0x22), 0xF1, 0x90], vin_answer())
	b.asks(0x7E0, 0x7E8, [u8(0x3E), 0], [u8(0x7E), 0])
	b.put(17, [u8(3), 0x22, 1, 2, 0, 0, 0, 0], false)
	b.put(16, [u8(4), 0x62, 1, 2, 9, 0, 0, 0], false)
	b.put(17, [u8(0x90), 0x22, 1, 2, 0, 0, 0, 0], false)
	r := read_of(db, b)
	nodes, notes := diagnostics(db, ['Gateway'], project.Channel{}, r.diag)
	assert nodes.map(it.name) == ['Door']
	u := nodes[0].uds or { panic('no uds') }
	assert u.rx == 0x730 && u.tx == 0x738 && u.functional == 0
	assert notes.last() == 'recorded diagnostics on 0x7E0 / 0x7E8 are not set up: the databases do not say who sends both'
}

// Answers in CAN-FD frames set the server's frame length, on a row that carries CAN-FD.
fn test_answers_in_fd_frames() {
	db := demo_db()
	mut b := Bench{}
	b.put(0x730, [u8(3), 0x22, 0xF1, 0x90], false)
	mut d := [u8(0), 20]
	d << vin_answer()
	for d.len < 24 {
		d << 0xCC
	}
	b.put(0x738, d, true)
	r := read_of(db, b)
	nodes, _ := diagnostics(db, ['Gateway'], project.Channel{ fd: true }, r.diag)
	u := nodes[0].uds or { panic('no uds') }
	assert u.tx_dl == 24 && u.dids.len == 1
	classic, _ := diagnostics(db, ['Gateway'], project.Channel{}, r.diag)
	assert (classic[0].uds or { panic('no uds') }).tx_dl == 0
}

// The project a create makes holds the servers and reads back with them.
fn test_a_created_project_holds_the_servers() {
	dir := os.join_path(os.vtmp_dir(), 'restbus_diag_${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	mut b := Bench{}
	b.asks(0x730, 0x738, [u8(0x22), 0xF1, 0x90], vin_answer())
	os.write_file(os.join_path(dir, 'drive.log'), b.es.map(canlog.format_line(it)).join('\n') +
		'\n')!
	plan := Plan{
		under_test: ['Gateway']
		buses:      [
			BusPlan{
				databases: [os.join_path(@VMODROOT, 'dbc', 'diag_demo.dbc')]
			},
		]
	}
	made := create(plan, dir)!
	assert made.project.channels[0].nodes.map(it.name) == ['Door', 'Seat']
	assert made.notes.filter(it.contains('answers the diagnostic requests')).len == 2
	learned := create(Plan{ ...plan, recording: os.join_path(dir, 'drive.log') }, dir)!
	// left out: no node, with a recording or without, and the nodes that go unanswered said
	for rec in ['', os.join_path(dir, 'drive.log')] {
		quiet := create(Plan{ ...plan, diagnostics: false, recording: rec }, dir)!
		assert quiet.project.channels[0].nodes == []
		assert !quiet.project.channels[0].builtin_uds
		assert quiet.notes.filter(it.contains('diagnos')) == [
			'diag_demo: diagnostics left out: the requests the ECU under test sends Door, Seat get no answer',
		]
	}
	back := project.parse(learned.project.to_yaml())!
	assert back.notes == [] && back.under_test == ['Gateway']
	u := back.channels[0].nodes[0].uds or { panic('no uds') }
	assert u.rx == 0x730 && u.tx == 0x738 && u.dids.map(it.text) == [vin]
}

// A file-wide cycle reaches the answers too. One the database marks as an answer is not sent on
// it; one it does not mark is, and that is said.
fn test_an_answer_with_no_server_is_not_sent_on_the_default_cycle() {
	dir := os.join_path(os.vtmp_dir(), 'restbus_cyc_${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	cycle := '\nBA_DEF_ BO_ "GenMsgCycleTime" INT 0 10000;\nBA_DEF_DEF_ "GenMsgCycleTime" 100;\n'
	db_file := os.join_path(dir, 'cabin.dbc')
	os.write_file(db_file, os.read_file(os.join_path(@VMODROOT, 'dbc', 'diag_demo.dbc'))! + cycle)!
	mut plan := Plan{
		under_test:  ['Gateway']
		diagnostics: false
		buses:       [BusPlan{
			databases: [db_file]
		}]
	}
	made := create(plan, dir)!
	assert !made.notes.any(it.contains('which it answers on')), '${made.notes}'
	mut door := sim.from_project(candb.load_dbc_file(db_file)!, project.NodeCfg{ name: 'Door' })
	assert door.messages.filter(it.sends()).map(it.msg.name) == ['Door_State']
	// nothing marked: found in the recording alone
	os.write_file(db_file, four + cycle)!
	mut b := Bench{}
	b.asks(0x730, 0x738, [u8(0x22), 0xF1, 0x90], vin_answer())
	plan.recording = os.join_path(dir, 'drive.log')
	os.write_file(plan.recording, b.es.map(canlog.format_line(it)).join('\n') + '\n')!
	said := create(plan, dir)!.notes.filter(it.contains('which it answers on'))
	assert said.len == 1 && said[0].starts_with('cabin: Door sends R, which it answers on, every 100 ms'), '${said}'
}

fn uds_of(nodes []project.NodeCfg, name string) project.UdsCfg {
	for n in nodes {
		if n.name == name {
			return n.uds or { panic('no uds') }
		}
	}
	panic('no node ${name}')
}

const four = 'BU_: Gateway Door Lamp Tele\nBO_ 1840 Q: 8 Gateway\nBO_ 1848 R: 8 Door\nBO_ 1841 TQ: 8 Tele\nBO_ 1849 LR: 8 Lamp\nBO_ 1842 All: 8 Gateway\n'

// Another tester asking the same thing of another node: its answer is not one to our request.
fn test_another_tester_s_answers_are_not_ours() {
	db := candb.parse_dbc(four)!
	mut b := Bench{}
	b.asks(0x730, 0x738, [u8(0x22), 0xF1, 0x90], vin_answer())
	b.asks(0x731, 0x739, [u8(0x22), 0xF1, 0x90], [u8(0x62), 0xF1, 0x90, 1])
	nodes, notes := diagnostics(db, ['Gateway'], project.Channel{}, read_of(db, b).diag)
	assert nodes.map(it.name) == ['Door'] && notes.len == 1, notes.str()
	assert uds_of(nodes, 'Door').rx == 0x730 && uds_of(nodes, 'Door').functional == 0
}

// One node asked on its own id and on one sent to every node, which it alone answers.
fn test_a_node_asked_on_two_ids() {
	db := candb.parse_dbc(four)!
	mut b := Bench{}
	b.asks(0x730, 0x738, [u8(0x22), 0xF1, 0x90], vin_answer())
	b.asks(0x730, 0x738, [u8(0x10), 3], [u8(0x50), 3, 0, 50, 1, 0xF4])
	for _ in 0 .. 5 {
		b.asks(0x732, 0x738, [u8(0x3E), 0], [u8(0x7E), 0])
	}
	nodes, notes := diagnostics(db, ['Gateway'], project.Channel{}, read_of(db, b).diag)
	u := uds_of(nodes, 'Door')
	assert u.rx == 0x730 && u.functional == 0x732 && u.dids.len == 1
	assert notes.len == 2 && notes[1].contains('All 0x732, a second request id'), notes.str()
}

// Of two ids sent to every node, the one the recording shows is served and the other said.
fn test_two_functional_ids() {
	db := candb.parse_dbc('BU_: E A\nBO_ 1 Q: 8 E\n SG_ X : 0|8@1+ (1,0) [0|0] "" A\nBO_ 2 R: 8 A\nBO_ 5 F1: 8 E\n SG_ Y : 0|8@1+ (1,0) [0|0] "" A\nBO_ 6 F2: 8 E\n SG_ Z : 0|8@1+ (1,0) [0|0] "" A\nBA_DEF_ BO_ "DiagRequest" ENUM "No","Yes";\nBA_DEF_ BO_ "DiagResponse" ENUM "No","Yes";\nBA_DEF_ BO_ "DiagState" ENUM "No","Yes";\nBA_ "DiagRequest" BO_ 1 1;\nBA_ "DiagResponse" BO_ 2 1;\nBA_ "DiagState" BO_ 5 1;\nBA_ "DiagState" BO_ 6 1;\n')!
	mut b := Bench{}
	b.asks(6, 2, [u8(0x22), 1, 0x11], [u8(0x62), 1, 0x11, 1])
	mut m := new_learning_meter(db, ['E'])
	for e in b.es {
		m.add(e.frame, e.t_s)
	}
	nodes, notes := diagnostics(db, ['E'], project.Channel{}, m.done('can1', '', 'x').diag)
	u := uds_of(nodes, 'A')
	assert u.rx == 1 && u.functional == 6 && u.dids.len == 1
	assert notes.filter(it.contains('F1 0x005')).len == 1, notes.str()
}

// An identifier polled while it moves leaves room for one read once, late; and an answer counts
// from when it began, however long it takes.
fn test_a_long_recording() {
	db := demo_db()
	mut b := Bench{}
	for i in 0 .. 1200 {
		b.asks(0x730, 0x738, [u8(0x22), 1, 0x10], [u8(0x62), 1, 0x10, u8(i >> 8), u8(i)])
	}
	b.asks(0x730, 0x738, [u8(0x22), 0xF1, 0x90], vin_answer())
	mut long := [u8(0x62), 1, 0x12]
	long << []u8{len: 2000, init: 7}
	b.says(0x730, 0x738, [u8(0x22), 1, 0x12])
	for i, d in isotp.carried_frames(long)! {
		b.t += if i == 0 { 0.0 } else { 0.02 }
		b.put(0x738, d, false)
	}
	nodes, notes := diagnostics(db, ['Gateway'], project.Channel{}, read_of(db, b).diag)
	assert uds_of(nodes, 'Door').dids.map(it.id) == [u32(0x0110), 0xF190, 0x0112]
	assert !notes.any(it.contains('otherwise')), notes.str()
}

// A trouble code cleared in the recording is not served.
fn test_a_cleared_trouble_code_is_gone() {
	db := demo_db()
	list := [u8(0x19), 2, 0xFF]
	mut b := Bench{}
	b.asks(0x730, 0x738, list, [u8(0x59), 2, 0xFF, 0xC1, 0x21, 0, 9])
	b.asks(0x730, 0x738, [u8(0x14), 0xFF, 0xFF, 0xFF], [u8(0x54)])
	b.asks(0x730, 0x738, list, [u8(0x59), 2, 0xFF, 0xC1, 0x22, 0, 8])
	nodes, notes := diagnostics(db, ['Gateway'], project.Channel{}, read_of(db, b).diag)
	assert uds_of(nodes, 'Door').dtcs == [project.DtcCfg{ code: 0xC12200, status: 8 }]
	assert !notes.any(it.contains('otherwise')), notes.str()
}

// Tester present sent while the server works on a request does not take the request's place.
fn test_tester_present_during_a_long_answer() {
	db := demo_db()
	mut b := Bench{}
	b.asks(0x730, 0x738, [u8(0x31), 1, 2, 3], [u8(0x7F), 0x31, 0x78])
	b.says(0x730, 0x738, [u8(0x3E), 0x80])
	b.says(0x738, 0x730, [u8(0x71), 1, 2, 3, 0x55])
	nodes, _ := diagnostics(db, ['Gateway'], project.Channel{}, read_of(db, b).diag)
	assert uds_of(nodes, 'Door').routines.map(it.id) == [u32(0x0203)]
}

// A request longer than one frame goes to one node: its id is the node's own.
fn test_the_id_a_long_request_came_on_is_the_node_s_own() {
	db := candb.parse_dbc(four)!
	mut b := Bench{}
	b.asks(0x732, 0x738, [u8(0x3E), 0], [u8(0x7E), 0])
	b.asks(0x732, 0x738, [u8(0x10), 3], [u8(0x50), 3, 0, 50, 1, 0xF4])
	b.asks(0x730, 0x738, [u8(0x2E), 1, 0x11, 1, 2, 3, 4, 5, 6, 7], [u8(0x6E), 1, 0x11])
	nodes, _ := diagnostics(db, ['Gateway'], project.Channel{}, read_of(db, b).diag)
	u := uds_of(nodes, 'Door')
	assert u.rx == 0x730 && u.functional == 0x732
}

// Where the recording shows another node answering than the databases state, it is right.
fn test_the_recording_overrules_a_stated_pair() {
	db := demo_db()
	mut b := Bench{}
	b.asks(0x730, 0x739, [u8(0x22), 1, 0x10], [u8(0x62), 1, 0x10, 5])
	nodes, notes := diagnostics(db, ['Gateway'], project.Channel{}, read_of(db, b).diag)
	assert nodes.map(it.name) == ['Seat']
	assert notes[0].contains('the recording shows Seat_Gateway_Resp 0x739 (Seat)'), notes.str()
}

// A functional request with no receiver named reaches every node with a server.
fn test_a_functional_request_with_no_receivers() {
	text := os.read_file(os.join_path(@VMODROOT, 'dbc', 'diag_demo.dbc'))!
	db := candb.parse_dbc(text.replace('"" Door,Seat', '"" Vector__XXX'))!
	nodes, _ := diagnostics(db, ['Gateway'], project.Channel{}, DiagRead{})
	assert nodes.map((it.uds or { panic('no uds') }).functional) == [u64(0x732), 0x732]
}

// A `uds:` block has no word for the width of its ids, so a small 29-bit one is not set up.
fn test_a_small_29_bit_id_is_said() {
	db := candb.parse_dbc('BU_: E A\nBO_ 2147485488 Q: 8 E\n SG_ X : 0|8@1+ (1,0) [0|0] "" A\nBO_ 2564485368 R: 8 A\nBA_DEF_ BO_ "DiagRequest" ENUM "No","Yes";\nBA_DEF_ BO_ "DiagResponse" ENUM "No","Yes";\nBA_ "DiagRequest" BO_ 2147485488 1;\nBA_ "DiagResponse" BO_ 2564485368 1;\n')!
	nodes, notes := diagnostics(db, ['E'], project.Channel{}, DiagRead{})
	assert nodes == [] && notes.len == 1 && notes[0].contains('29-bit id'), notes.str()
}

// Of two nodes' answers to one request, one still working does not void the other's, begun before.
fn test_one_node_s_pending_leaves_another_s_answer() {
	db := demo_db()
	mut b := Bench{}
	b.says(0x732, 0, [u8(0x22), 0xF1, 0x90])
	for i, d in isotp.carried_frames(vin_answer())! {
		b.put(0x738, d, false)
		if i == 0 {
			b.says(0x739, 0, [u8(0x7F), 0x22, 0x78])
		}
	}
	b.says(0x739, 0, [u8(0x62), 0xF1, 0x90, 9])
	nodes, _ := diagnostics(db, ['Gateway'], project.Channel{}, read_of(db, b).diag)
	assert uds_of(nodes, 'Door').dids.map(it.text) == [vin]
	assert uds_of(nodes, 'Seat').dids.len == 1
}

// An id every node is asked on is the server's functional one before a second of the node's own.
fn test_a_second_request_id_does_not_take_the_functional_one_s_place() {
	text := os.read_file(os.join_path(@VMODROOT, 'dbc', 'diag_demo.dbc'))!
	db := candb.parse_dbc(text.replace('BO_ 1842 Gateway_All_Req', 'BO_ 1843 Second: 8 Gateway\n\nBO_ 1842 Gateway_All_Req') +
		'BA_ "DiagRequest" BO_ 1843 1;\nBA_ "DiagConnection" BO_ 1843 3;\n')!
	nodes, notes := diagnostics(db, ['Gateway'], project.Channel{}, DiagRead{})
	assert uds_of(nodes, 'Door').functional == 0x732
	assert notes.any(it.contains('Second 0x733 are not answered')), notes.str()
}

// Two nodes asked the same at once: the databases say whose answer is whose.
fn test_two_nodes_asked_the_same_at_once() {
	db := demo_db()
	mut b := Bench{}
	b.says(0x730, 0, [u8(0x22), 1, 0x10])
	b.says(0x731, 0, [u8(0x22), 1, 0x10])
	b.says(0x739, 0, [u8(0x62), 1, 0x10, 2])
	b.says(0x738, 0, [u8(0x62), 1, 0x10, 1])
	nodes, _ := diagnostics(db, ['Gateway'], project.Channel{}, read_of(db, b).diag)
	assert uds_of(nodes, 'Door').dids[0].bytes == [u8(1)]
	assert uds_of(nodes, 'Seat').dids[0].bytes == [u8(2)]
}

// Two cyclic messages that count in their first bytes look like a request and its answer once in
// a while: neither is diagnostics, and the other node's is still learned.
fn test_a_counting_message_is_no_answer() {
	db := candb.parse_dbc(four)!
	mut b := Bench{}
	for i in 0 .. 600 {
		b.t += 0.02
		b.put(0x730, [u8(1), u8(i), 0, 0, 0, 0, 0, 0], false)
		b.put(0x738, [u8(1), u8(i + 0x40), 0, 0, 0, 0, 0, 0], false)
	}
	r := read_of(db, b)
	assert r.diag.pairs.len > 0
	nodes, notes := diagnostics(db, ['Gateway'], project.Channel{}, r.diag)
	assert nodes == [] && notes == []
	assert r.learnt.messages.map(it.message) == ['R']
}

// A request that asks for no answer holds nothing back, and one answer that follows another
// node's is no proof that both were asked.
fn test_a_suppressed_request_and_a_stray_answer() {
	db := candb.parse_dbc(four.replace('BO_ 1841 TQ: 8 Tele', 'BO_ 1841 TQ: 8 Gateway'))!
	mut b := Bench{}
	b.asks(0x730, 0x738, [u8(0x3E), 0], [u8(0x7E), 0])
	b.says(0x731, 0, [u8(0x85), 0x82])
	b.asks(0x731, 0x739, [u8(0x3E), 0], [u8(0x7E), 0])
	nodes, _ := diagnostics(db, ['Gateway'], project.Channel{}, read_of(db, b).diag)
	assert uds_of(nodes, 'Door').rx == 0x730 && uds_of(nodes, 'Lamp').rx == 0x731
	assert uds_of(nodes, 'Lamp').functional == 0
	// the request to Lamp is missing from the recording
	mut c := Bench{}
	c.asks(0x730, 0x738, [u8(0x3E), 0], [u8(0x7E), 0])
	c.says(0x739, 0, [u8(0x7E), 0])
	only, _ := diagnostics(db, ['Gateway'], project.Channel{}, read_of(db, c).diag)
	assert only.map(it.name) == ['Door'] && uds_of(only, 'Door').rx == 0x730
}

// The id the recording shows a node asked on is its own, before a stated one never used.
fn test_a_recorded_request_id_before_a_stated_one_never_used() {
	text := os.read_file(os.join_path(@VMODROOT, 'dbc', 'diag_demo.dbc'))!
	db := candb.parse_dbc(text.replace('BO_ 1842 Gateway_All_Req', 'BO_ 1872 Real: 8 Gateway\n\nBO_ 1842 Gateway_All_Req'))!
	mut b := Bench{}
	b.asks(0x750, 0x738, [u8(0x22), 1, 0x10], [u8(0x62), 1, 0x10, 5])
	nodes, _ := diagnostics(db, ['Gateway'], project.Channel{}, read_of(db, b).diag)
	assert uds_of(nodes, 'Door').rx == 0x750
}

// both_asked is `four` with every request the ECU under test's.
fn both_asked() string {
	return four.replace('BO_ 1841 TQ: 8 Tele', 'BO_ 1841 TQ: 8 Gateway')
}

// A node's answer is still its own after another's came and tester present was sent.
fn test_a_slower_node_s_answer_after_tester_present() {
	db := demo_db()
	mut b := Bench{}
	b.asks(0x732, 0x738, [u8(0x22), 0xF1, 0x90], [u8(0x62), 0xF1, 0x90, 1])
	b.says(0x739, 0, [u8(0x7F), 0x22, 0x78])
	b.says(0x732, 0, [u8(0x3E), 0x80])
	b.says(0x739, 0, [u8(0x62), 0xF1, 0x90, 9])
	nodes, _ := diagnostics(db, ['Gateway'], project.Channel{}, read_of(db, b).diag)
	assert uds_of(nodes, 'Seat').dids.map(it.id) == [u32(0xF190)]
}

// One node answering a request on two ids does not make it a request to every node.
fn test_one_node_answering_on_two_ids() {
	db := candb.parse_dbc(four.replace('BO_ 1848 ', 'BO_ 1592 R2: 8 Door\n\nBO_ 1848 '))!
	mut b := Bench{}
	b.asks(0x730, 0x738, [u8(0x22), 1, 0x10], [u8(0x62), 1, 0x10, 5])
	b.asks(0x730, 0x738, [u8(0x22), 1, 0x11], [u8(0x62), 1, 0x11, 5])
	b.asks(0x730, 0x638, [u8(0x22), 1, 0x12], [u8(0x62), 1, 0x12, 5])
	nodes, _ := diagnostics(db, ['Gateway'], project.Channel{}, read_of(db, b).diag)
	u := uds_of(nodes, 'Door')
	assert u.rx == 0x730 && u.tx == 0x738 && u.functional == 0 && u.dids.len == 2
}

// Tester present to every node, which nobody answers, does not claim one node's answer to its own.
fn test_a_quiet_tester_present_claims_no_answer() {
	db := candb.parse_dbc(both_asked())!
	mut b := Bench{}
	for _ in 0 .. 3 {
		b.says(0x732, 0, [u8(0x3E), 0x80])
		b.asks(0x731, 0x739, [u8(0x3E), 0], [u8(0x7E), 0])
	}
	nodes, _ := diagnostics(db, ['Gateway'], project.Channel{}, read_of(db, b).diag)
	assert uds_of(nodes, 'Lamp').rx == 0x731
}

// A node the car does not have, asked the same before, does not cost the one that answers.
fn test_an_absent_node_asked_the_same() {
	db := candb.parse_dbc(both_asked())!
	mut b := Bench{}
	for _ in 0 .. 3 {
		b.says(0x731, 0, [u8(0x22), 0xF1, 0x90])
		b.t += 2
		b.asks(0x730, 0x738, [u8(0x22), 0xF1, 0x90], [u8(0x62), 0xF1, 0x90, 1])
		b.t += 2
	}
	nodes, _ := diagnostics(db, ['Gateway'], project.Channel{}, read_of(db, b).diag)
	assert nodes.map(it.name) == ['Door'] && uds_of(nodes, 'Door').rx == 0x730
	// asked at once, nothing tells the two apart, and that is said
	mut c := Bench{}
	c.says(0x731, 0, [u8(0x22), 0xF1, 0x90])
	c.says(0x730, 0, [u8(0x22), 0xF1, 0x90])
	c.says(0x738, 0, [u8(0x62), 0xF1, 0x90, 1])
	none_, notes := diagnostics(db, ['Gateway'], project.Channel{}, read_of(db, c).diag)
	assert none_ == [] && notes.len == 1 && notes[0].contains('0x738'), notes.str()
}

// A tester's day, at random, of a bus whose database states no pair: each node there is gets its
// own ids, and nothing but its own values; one that is not there gets no server.
fn test_a_random_tester_against_what_really_answered() {
	db := candb.parse_dbc(both_asked())!
	names := ['Door', 'Lamp']
	for seed in u32(1) .. 200 {
		mut x := seed * 2654435761
		mut rnd := fn [mut x] (n u32) u32 {
			x ^= x << 13
			x ^= x >> 17
			x ^= x << 5
			return x % n
		}
		absent := int(rnd(4)) // 0 or 1: that node; else none
		mut b := Bench{}
		mut asked := [0, 0]
		for _ in 0 .. 40 {
			b.t += 0.2 + f64(rnd(20)) / 10
			did := u8(rnd(3))
			node := int(rnd(2))
			rx, tx := u32(0x730 + node), u32(0x738 + node)
			val := u8(0x40 + node)
			there := node != absent
			match rnd(6) {
				0 {
					b.says(0x732, 0, [u8(0x3E), 0x80])
				}
				1 { // asked of every node, one slower than the other and tester present between
					b.says(0x732, 0, [u8(0x22), 1, did])
					for n in [node, 1 - node] {
						if n == absent {
							continue
						}
						if n != node {
							b.says(0x738 + u32(n), 0, [u8(0x7F), 0x22, 0x78])
							b.says(0x732, 0, [u8(0x3E), 0x80])
							b.t += 1
						}
						b.says(0x738 + u32(n), 0, [u8(0x62), 1, did, u8(0x40 + n)])
					}
				}
				2 {
					b.says(rx, 0, [u8(0x3E), 0])
					if there {
						b.says(tx, 0, [u8(0x7E), 0])
					}
				}
				3 {
					b.says(rx, 0, [u8(0x85), 0x82])
				}
				4 { // works on it a while
					b.says(rx, 0, [u8(0x22), 1, did])
					if there {
						b.says(tx, 0, [u8(0x7F), 0x22, 0x78])
						b.t += 2
						b.says(tx, 0, [u8(0x62), 1, did, val])
						asked[node]++
					}
				}
				else {
					b.says(rx, 0, [u8(0x22), 1, did])
					if there {
						b.says(tx, 0, [u8(0x62), 1, did, val])
						asked[node]++
					}
				}
			}
		}
		nodes, notes := diagnostics(db, ['Gateway'], project.Channel{}, read_of(db, b).diag)
		for n, name in names {
			if n == absent {
				assert !nodes.any(it.name == name), 'seed ${seed}'
				continue
			}
			if asked[n] == 0 {
				continue
			}
			u := uds_of(nodes, name)
			own := 0x730 + u64(n)
			assert u.tx == 0x738 + u64(n), 'seed ${seed}: ${u} ${notes}'
			if absent in [0, 1] && u.rx == 0x732 {
				// alone on the bus, nothing tells which of its two ids was meant for every node
				assert u.functional == own, 'seed ${seed}: ${u} ${notes}'
			} else {
				assert u.rx == own && u.functional in [u64(0), 0x732], 'seed ${seed}: ${u} ${notes}'
			}
			assert u.dids.len > 0 && u.dids.all(it.bytes == [u8(0x40 + n)]), 'seed ${seed}: ${u.dids}'
		}
	}
}

// A copy of the answers on an id the database does not define is not a second node answering.
fn test_a_mirrored_answer() {
	db := candb.parse_dbc(four)!
	mut b := Bench{}
	for i in 0 .. 3 {
		b.asks(0x730, 0x738, [u8(0x22), 1, u8(i)], [u8(0x62), 1, u8(i), 5])
		b.says(0x758, 0, [u8(0x62), 1, u8(i), 5])
	}
	nodes, _ := diagnostics(db, ['Gateway'], project.Channel{}, read_of(db, b).diag)
	u := uds_of(nodes, 'Door')
	assert u.rx == 0x730 && u.functional == 0 && u.dids.len == 3
}

// One connection number on every message tells no answer from another: the receiver does.
fn test_a_connection_every_message_shares() {
	db := candb.parse_dbc('BU_: E A B\nBO_ 1 Q: 8 E\n SG_ X : 0|8@1+ (1,0) [0|0] "" A\nBO_ 2 RA: 8 A\nBO_ 3 RB: 8 B\nBA_DEF_ BO_ "DiagRequest" ENUM "No","Yes";\nBA_DEF_ BO_ "DiagResponse" ENUM "No","Yes";\nBA_DEF_ BO_ "DiagConnection" INT 0 9;\nBA_ "DiagRequest" BO_ 1 1;\nBA_ "DiagResponse" BO_ 2 1;\nBA_ "DiagResponse" BO_ 3 1;\nBA_ "DiagConnection" BO_ 1 0;\nBA_ "DiagConnection" BO_ 2 0;\nBA_ "DiagConnection" BO_ 3 0;\n')!
	nodes, _ := diagnostics(db, ['E'], project.Channel{}, DiagRead{})
	assert nodes.map(it.name) == ['A']
}

// Ids that would be the J1939 transport protocol's carry diagnostics on a bus that is not J1939.
fn test_29_bit_ids_of_no_j1939_bus() {
	q, a := u32(0x18EC1020), u32(0x18EC2010)
	db := candb.parse_dbc('BU_: Gateway Door\nBO_ ${u64(q) | 0x80000000} Q: 8 Gateway\nBO_ ${u64(a) | 0x80000000} R: 8 Door\n')!
	mut b := Bench{}
	b.asks(q, a, [u8(0x22), 1, 0x10], [u8(0x62), 1, 0x10, 5])
	b.es = b.es.map(canlog.LogEntry{
		...it
		frame: transport.CanFrame{
			...it.frame
			extended: true
		}
	})
	r := read_of(db, b)
	nodes, _ := diagnostics(db, ['Gateway'], project.Channel{}, r.diag)
	assert uds_of(nodes, 'Door').rx == q && uds_of(nodes, 'Door').dids.len == 1
	assert r.learnt.tracked == []
}

// Several DIDs read at once are each learned, and the server answers the same read.
fn test_several_dids_read_at_once() {
	db := candb.parse_dbc(four)!
	mut both := vin_answer()
	both << [u8(0xF1), 0x87, 1, 2, 3]
	mut b := Bench{}
	b.asks(0x730, 0x738, [u8(0x22), 0xF1, 0x90, 0xF1, 0x87], both)
	b.asks(0x730, 0x738, [u8(0x22), 1, 0x10, 1, 0x11, 1, 0x12], [u8(0x62), 1, 0x10, 7, 1, 0x12,
		9])
	nodes, notes := diagnostics(db, ['Gateway'], project.Channel{}, read_of(db, b).diag)
	u := uds_of(nodes, 'Door')
	assert u.dids.map(it.id) == [u32(0xF190), 0xF187, 0x0110, 0x0112]
	assert u.dids[0].text == vin && u.dids[1].bytes == [u8(1), 2, 3]
	assert !notes.any(it.contains('answered otherwise')), notes.str()
	// a value that holds the next identifier: its size tells, where it was read alone
	req, resp := [u8(0x22), 1, 0x10, 1, 0x11], [u8(0x62), 1, 0x10, 9, 1, 0x11, 1, 0x11, 5]
	assert did_records(req, resp, map[u32]int{}).len == 0
	assert did_records(req, resp, {
		u32(0x0110): 3
	}).map(it.data) == [[u8(9), 1, 0x11], [u8(5)]]
}

// What the database calls a diagnostic answer is never learned, whoever it answered.
fn test_a_stated_answer_to_another_tester_is_not_learned() {
	db := demo_db()
	mut b := Bench{}
	b.asks(0x6F0, 0x738, [u8(0x22), 1, 0x10], [u8(0x62), 1, 0x10, 5])
	assert read_of(db, b).learnt.tracked == []
}

// A code no longer listed under a mask has lost the mask's bits, and is still stored by the rest.
fn test_a_code_that_stopped_failing_is_still_stored() {
	db := demo_db()
	mut b := Bench{}
	b.asks(0x730, 0x738, [u8(0x19), 2, 0xFF], [u8(0x59), 2, 0xFF, 0x12, 0x34, 0x56, 9, 0x12, 0x34,
		0x57, 1])
	b.asks(0x730, 0x738, [u8(0x19), 2, 1], [u8(0x59), 2, 0xFF])
	nodes, _ := diagnostics(db, ['Gateway'], project.Channel{}, read_of(db, b).diag)
	d := uds_of(nodes, 'Door').dtcs
	assert d.len == 1 && d[0].code == 0x123456 && d[0].status == 8
}

const conn_defs = 'BA_DEF_ BO_ "DiagRequest" ENUM "No","Yes";\nBA_DEF_ BO_ "DiagResponse" ENUM "No","Yes";\nBA_DEF_ BO_ "DiagConnection" INT 0 9;\n'

// A request another ECU under test answers gets no simulated server, and nothing is said of it.
fn test_two_ecus_under_test_asking_each_other() {
	db := candb.parse_dbc('BU_: E F C\nBO_ 1 Q: 8 E\n SG_ X : 0|8@1+ (1,0) [0|0] "" F,C\nBO_ 2 RF: 8 F\nBO_ 3 RC: 8 C\n${conn_defs}BA_ "DiagRequest" BO_ 1 1;\nBA_ "DiagResponse" BO_ 2 1;\nBA_ "DiagResponse" BO_ 3 1;\nBA_ "DiagConnection" BO_ 1 1;\nBA_ "DiagConnection" BO_ 2 1;\nBA_ "DiagConnection" BO_ 3 2;\n')!
	nodes, notes := diagnostics(db, ['E', 'F'], project.Channel{}, DiagRead{})
	assert nodes == [] && notes == []
}

// A response that names another connection is no answer, though its node receives the request.
fn test_a_response_of_another_connection() {
	db := candb.parse_dbc('BU_: E C\nBO_ 1 Q1: 8 E\n SG_ X : 0|8@1+ (1,0) [0|0] "" C\nBO_ 4 Q2: 8 E\n SG_ X : 0|8@1+ (1,0) [0|0] "" C\nBO_ 3 RC: 8 C\n${conn_defs}BA_ "DiagRequest" BO_ 1 1;\nBA_ "DiagRequest" BO_ 4 1;\nBA_ "DiagResponse" BO_ 3 1;\nBA_ "DiagConnection" BO_ 1 1;\nBA_ "DiagConnection" BO_ 4 2;\nBA_ "DiagConnection" BO_ 3 2;\n')!
	nodes, notes := diagnostics(db, ['E'], project.Channel{}, DiagRead{})
	assert uds_of(nodes, 'C').rx == 4 && uds_of(nodes, 'C').functional == 0
	assert notes.any(it.contains('diagnostic request Q1 (0x001): no DiagResponse'))
}

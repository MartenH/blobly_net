module player

import blobly.candb
import blobly.canlog
import blobly.j1939
import blobly.transport

fn rec(t f64, id u32, data []u8) canlog.LogEntry {
	return canlog.LogEntry{
		t_s:   t
		iface: 'can0'
		frame: cf(id, data)
	}
}

fn cf(id u32, data []u8) transport.CanFrame {
	return transport.CanFrame{
		id:       id
		extended: id > 0x7FF
		data:     data
	}
}

// A tester and an ECU on 0x7E0/0x7E8: a session change, a read answered in several frames with
// its flow control, and tester-present alone on a functional id. Each is ISO-TP and the two
// answering each other are a pair; a cyclic signal message beside them is not.
fn test_diagnostics_are_found_and_signals_are_not() {
	mut s := IsotpSpot{}
	mut t := 0.0
	mut counter := u8(0)
	for i in 0 .. 40 {
		// a signal message: a 4-bit counter in byte 0, a value after it
		s.add(cf(0x100, [counter, u8(i * 7), 0x40, 0, 0, 0, 0, 0]), t)
		counter = (counter + 1) & 0x0F
		t += 0.01
	}
	s.add(cf(0x7E0, [u8(0x02), 0x10, 0x03, 0xAA, 0xAA, 0xAA, 0xAA, 0xAA]), t)
	s.add(cf(0x7E8, [u8(0x06), 0x50, 0x03, 0x00, 0x32, 0x01, 0xF4, 0xAA]), t + 0.005)
	s.add(cf(0x7E0, [u8(0x03), 0x22, 0xF1, 0x90, 0xAA, 0xAA, 0xAA, 0xAA]), t + 0.1)
	s.add(cf(0x7E8, [u8(0x10), 0x14, 0x62, 0xF1, 0x90, 0x57, 0x30, 0x4C]), t + 0.105)
	s.add(cf(0x7E0, [u8(0x30), 0x00, 0x00, 0xAA, 0xAA, 0xAA, 0xAA, 0xAA]), t + 0.106)
	s.add(cf(0x7E8, [u8(0x21), 0x30, 0x30, 0x30, 0x30, 0x34, 0x33, 0x32]), t + 0.107)
	s.add(cf(0x7E8, [u8(0x22), 0x31, 0x33, 0x34, 0x35, 0x36, 0x37, 0x38]), t + 0.108)
	s.add(cf(0x7DF, [u8(0x02), 0x3E, 0x80, 0, 0, 0, 0, 0]), t + 2)
	got := s.found()
	assert got.ids == ['0x7DF', '0x7E0', '0x7E8']
	assert got.pairs == ['0x7E0 / 0x7E8']
	assert got.ranges == [IdRange{0x7DF, 0x7DF}, IdRange{0x7E0, 0x7E0}, IdRange{0x7E8, 0x7E8}]
	assert got.note() == 'ISO-TP on ids the database does not define, replayed blind beside the live ECU: 0x7DF, 0x7E0, 0x7E8 (answering each other: 0x7E0 / 0x7E8) — add 0x7DF, 0x7E0, 0x7E8 to `withhold:` to leave them out'
	assert IsotpFound{}.note() == ''
}

// 29-bit normal fixed addressing pairs by a negative answer as well; a frame on an id that is not
// ISO-TP framing takes the id out, and J1939's own transport protocol is never read.
fn test_what_takes_an_id_out() {
	mut s := IsotpSpot{}
	s.add(cf(0x18DA10F1, [u8(0x02), 0x27, 0x01, 0, 0, 0, 0, 0]), 0)
	s.add(cf(0x18DAF110, [u8(0x03), 0x7F, 0x27, 0x33, 0, 0, 0, 0]), 0.01)
	// looks like a Single Frame with a service, then a byte no ISO-TP frame starts with
	s.add(cf(0x300, [u8(0x02), 0x10, 0x01]), 0)
	s.add(cf(0x300, [u8(0x45), 0x10, 0x01]), 0.1)
	// a flow control with a status ISO 15765-2 does not define
	s.add(cf(0x301, [u8(0x35), 0x00, 0x00]), 0)
	// a flow control or a consecutive frame too short to be one
	s.add(cf(0x306, [u8(0x30)]), 0)
	s.add(cf(0x307, [u8(0x31), 0x00]), 0)
	s.add(cf(0x308, [u8(0x10), 0x09, 0x22, 0xF1, 0x90, 0, 0, 0]), 0)
	s.add(cf(0x308, [u8(0x21)]), 0.01)
	// a Single Frame longer than its frame
	s.add(cf(0x302, [u8(0x07), 0x22, 0xF1]), 0)
	// a First Frame of a length a Single Frame holds
	s.add(cf(0x303, [u8(0x10), 0x05, 0x22, 0xF1, 0x90, 0, 0, 0]), 0)
	// an empty frame
	s.add(cf(0x304, []u8{}), 0)
	// J1939 transport protocol: a CTS and a data packet
	s.add(cf(j1939.compose(7, j1939.pgn_tp_cm, 0x00, 0xF9), [u8(0x11), 2, 1, 0xFF, 0xFF, 0x00,
		0xEF, 0x00]), 0)
	s.add(cf(j1939.compose(7, j1939.pgn_tp_dt, 0x00, 0xF9), [u8(0x01), 0x22, 0, 0, 0, 0, 0, 0]),
		0)
	// an answer to nobody's request is still ISO-TP, and pairs with nothing
	s.add(cf(0x305, [u8(0x02), 0x7E, 0x00]), 0)
	got := s.found()
	assert got.ids == ['0x305', '0x18DA10F1', '0x18DAF110']
	assert got.pairs == ['0x18DA10F1 / 0x18DAF110']
}

// An answer long after the request is not paired with it.
fn test_an_answer_pairs_within_p2_star() {
	mut s := IsotpSpot{}
	s.add(cf(0x7E0, [u8(0x02), 0x10, 0x03]), 0)
	s.add(cf(0x7E8, [u8(0x02), 0x50, 0x03]), 6)
	assert s.found().pairs == []
	// an id answering on itself is no pair
	mut one := IsotpSpot{}
	one.add(cf(0x7E0, [u8(0x02), 0x10, 0x03]), 0)
	one.add(cf(0x7E0, [u8(0x02), 0x50, 0x03]), 0.01)
	assert one.found().ids == ['0x7E0']
	assert one.found().pairs == []
}

// A replay reads only the ids its database does not define, and not those withheld: a defined
// diagnostic answer is the database's, and a listed one is already left out.
fn test_a_replay_says_what_its_database_does_not_define() {
	db := candb.parse_dbc('BU_: Ecu Tester
BO_ 2024 Answer: 8 Ecu
 SG_ A : 0|8@1+ (1,0) [0|255] "" Tester
') or { panic(err) }
	entries := [
		rec(0.0, 0x7E0, [u8(0x02), 0x10, 0x03, 0, 0, 0, 0, 0]),
		rec(0.01, 0x7E8, [u8(0x06), 0x50, 0x03, 0x00, 0x32, 0x01, 0xF4, 0]),
		rec(0.5, 0x7DF, [u8(0x02), 0x3E, 0x80, 0, 0, 0, 0, 0]),
	]
	r := build_multi(entries, [BusSpec{
		src: 'can0'
		dst: 'inproc:rest'
		db:  db
	}]).buses[0].report
	assert r.isotp.ids == ['0x7DF', '0x7E0']
	listed := build_multi(entries, [
		BusSpec{
			src:      'can0'
			dst:      'inproc:rest'
			db:       db
			withhold: [IdRange{0x7DF, 0x7DF}]
		},
	]).buses[0].report
	assert listed.isotp.ids == ['0x7E0']
	log := canlog.from_entries(entries)
	_, sub := subtract(&log, log.all(), db, [], true)
	assert sub.isotp.ids == ['0x7DF', '0x7E0']
	assert census_sel(&log, log.all(), db).isotp.ids == ['0x7DF', '0x7E0']
}

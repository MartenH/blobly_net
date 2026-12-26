module uds

// TestClock is a clock the test moves.
@[heap]
struct TestClock {
mut:
	t i64 = 1000
}

// Wire is the owner of the simulated signals: Speed as the application sends it, and as a server's
// controls leave it.
@[heap]
struct Wire {
mut:
	fb     i64 = 7 // what the application sends
	unsent bool // no frame has carried it yet
	held   bool
	at     i64
	torque ?i64
}

pub fn (w &Wire) held(signal string) ?i64 {
	if signal == 'Speed' {
		return if w.held { w.at } else { none }
	}
	return w.torque
}

pub fn (mut w Wire) hold(signal string, value i64) {
	if signal == 'Speed' {
		w.held = true
		w.at = value
	} else {
		w.torque = value
	}
}

pub fn (mut w Wire) give_back(signal string, own bool) {
	if signal == 'Speed' {
		w.held = false
	} else {
		w.torque = none
	}
}

// app_server is a node with an async and a sync routine and one controlled signal: 0x0201 needs
// nothing past the extended session, 0x0202 security 1, Speed (DID 0xF1A0, u16, 0..250) likewise
// nothing and Torque (0xF1A2, i8, -10..10) security 1.
fn app_server(now &TestClock, mut w Wire) Server {
	mut s := server_from(ServerSpec{
		dids:          [
			DidSpec{
				id:     0xF1A0
				source: .live
				signal: 'Speed'
				data:   [u8(0), 0]
				fields: [
					FieldSpec{ width: 2 },
				]
			},
			DidSpec{
				id:     0xF1A1
				source: .live
				signal: 'Speed'
				data:   [u8(0), 0]
				fields: [
					FieldSpec{ width: 2 },
				]
			},
			DidSpec{
				id:     0xF1A2
				source: .live
				signal: 'Torque'
				data:   [u8(0)]
				fields: [
					FieldSpec{ width: 1, signed: true },
				]
			},
		]
		routines:      [
			RoutineSpec{ id: 0x0201, gate: GateSpec{ sessions: in_extended | in_safety }, start_in: 1, start_out: 2 },
			RoutineSpec{ id: 0x0202, gate: GateSpec{ sessions: in_extended, level: 1 }, async: true, stop: true, results: true, results_out: 2 },
			RoutineSpec{ id: 0x0203, gate: GateSpec{ sessions: in_extended }, async: true, stop: true, results: true },
		]
		controls:      [
			ControlSpec{ did: 0xF1A0, signal: 'Speed', params: 0x0F, gate: GateSpec{ sessions: in_extended }, hi: 250, dflt: 30 },
			ControlSpec{ did: 0xF1A2, signal: 'Torque', params: 0x09, gate: GateSpec{ sessions: in_extended | in_safety, level: 1 }, lo: -10, hi: 10 },
		]
		reference_key: true
		serves_reset:  true
		s3_ms:         5000
	})
	s.clock = fn [now] () i64 {
		return now.t
	}
	s.signal_value = fn [w] (name string) ?LiveValue {
		return if name == 'Speed' && !w.unsent { live_int(w.fb) } else { none }
	}
	s.taken = w
	return s
}

fn unlock(mut s Server) {
	seed := s.handle([u8(0x27), 0x01])
	mut key := [u8(0x27), 0x02]
	key << security_key(seed[2..])
	assert s.handle(key) == [u8(0x67), 0x02]
}

const extended = [u8(0x10), 0x03]
const run_0203 = [u8(0x31), 0x01, 0x02, 0x03]
const stop_0203 = [u8(0x31), 0x02, 0x02, 0x03]
const ask_0203 = [u8(0x31), 0x03, 0x02, 0x03]
const read_speed = [u8(0x22), 0xF1, 0xA0]

// until a frame has carried the signal the ECU sends its default, which a freeze holds and 0x22 reads
fn test_a_control_before_the_first_frame_goes_by_the_default() {
	mut w := &Wire{
		unsent: true
	}
	mut s := app_server(&TestClock{}, mut w)
	assert s.handle(read_speed) == [u8(0x62), 0xF1, 0xA0, 0, 30]
	assert s.handle([u8(0x22), 0xF1, 0xA1]) == [u8(0x62), 0xF1, 0xA1, 0, 30]
	s.handle(extended)
	assert s.handle([u8(0x2F), 0xF1, 0xA0, 0x00]) == [u8(0x6F), 0xF1, 0xA0, 0x00, 0, 30]
	assert s.handle([u8(0x2F), 0xF1, 0xA0, 0x02]) == [u8(0x6F), 0xF1, 0xA0, 0x02, 0, 30]
	assert w.held && w.at == 30
}

fn test_a_described_sync_routine_is_done_at_its_start() {
	mut w := &Wire{}
	mut s := app_server(&TestClock{}, mut w)
	// the default session is not one of its own
	assert s.handle([u8(0x31), 0x01, 0x02, 0x01, 0x05]) == [u8(0x7F), 0x31, 0x31]
	s.handle(extended)
	assert s.handle([u8(0x31), 0x01, 0x02, 0x01, 0x05]) == [u8(0x71), 0x01, 0x02, 0x01, 0x02, 0,
		0]
	assert s.handle([u8(0x31), 0x01, 0x02, 0x01, 0x05])[0] == 0x71 // and may run again
	assert s.handle([u8(0x31), 0x01, 0x02, 0x01]) == [u8(0x7F), 0x31, 0x13]
	assert s.handle([u8(0x31), 0x02, 0x02, 0x01]) == [u8(0x7F), 0x31, 0x12] // no stop declared
	assert s.handle([u8(0x31), 0x03, 0x02, 0x01]) == [u8(0x7F), 0x31, 0x12] // and no results
	assert s.handle([u8(0x31), 0x04, 0x02, 0x01]) == [u8(0x7F), 0x31, 0x12]
	assert s.handle([u8(0x31), 0x01, 0x02]) == [u8(0x7F), 0x31, 0x13]
	assert s.handle([u8(0x31)]) == [u8(0x7F), 0x31, 0x13]
	assert s.handle([u8(0x31), 0x01, 0x04, 0x00]) == [u8(0x7F), 0x31, 0x31] // not declared
}

fn test_a_described_async_routine_runs_until_it_is_stopped() {
	mut w := &Wire{}
	mut s := app_server(&TestClock{}, mut w)
	s.handle(extended)
	assert s.handle(ask_0203) == [u8(0x7F), 0x31, 0x24]
	assert s.handle(stop_0203) == [u8(0x7F), 0x31, 0x24]
	assert s.handle(run_0203) == [u8(0x71), 0x01, 0x02, 0x03, 0x01]
	assert s.handle(run_0203) == [u8(0x7F), 0x31, 0x24]
	assert s.handle(ask_0203) == [u8(0x71), 0x03, 0x02, 0x03, 0x01]
	assert s.handle(stop_0203) == [u8(0x71), 0x02, 0x02, 0x03, 0x03]
	assert s.handle(ask_0203) == [u8(0x71), 0x03, 0x02, 0x03, 0x03]
	assert s.handle(stop_0203) == [u8(0x7F), 0x31, 0x24]
	// a session entry stops it, and its results are still there to ask for; a reset forgets it
	assert s.handle(run_0203)[4] == 0x01
	s.handle(extended)
	assert s.handle(ask_0203) == [u8(0x71), 0x03, 0x02, 0x03, 0x03]
	assert s.handle([u8(0x11), 0x01]) == [u8(0x51), 0x01]
	s.handle(extended)
	assert s.handle(ask_0203) == [u8(0x7F), 0x31, 0x24]
}

// a start and a stop are answered whatever the suppress bit asks, as the board's are after its
// responsePending; a results request honours it, a refusal never does
fn test_a_routines_suppress_bit() {
	mut w := &Wire{}
	mut s := app_server(&TestClock{}, mut w)
	s.handle(extended)
	assert s.handle([u8(0x31), 0x83, 0x02, 0x03]) == [u8(0x7F), 0x31, 0x24]
	assert s.handle([u8(0x31), 0x81, 0x02, 0x03]) == run_answer(0x01, 0x01)
	assert s.handle([u8(0x31), 0x83, 0x02, 0x03]) == []u8{}
	assert s.handle([u8(0x31), 0x82, 0x02, 0x03]) == run_answer(0x02, 0x03)
}

fn run_answer(sub u8, info u8) []u8 {
	return [u8(0x71), sub, 0x02, 0x03, info]
}

// the level a routine needs: 0x33 without it; its relock — another entry of the session, a
// deAuthenticate, the end of the connection — stops it
fn test_a_routine_needs_its_level() {
	mut w := &Wire{}
	mut s := app_server(&TestClock{}, mut w)
	run := [u8(0x31), 0x01, 0x02, 0x02]
	ask := [u8(0x31), 0x03, 0x02, 0x02]
	s.handle(extended)
	assert s.handle(run) == [u8(0x7F), 0x31, 0x33]
	unlock(mut s)
	assert s.handle(run) == [u8(0x71), 0x01, 0x02, 0x02, 0x01]
	assert s.handle(run_0203)[4] == 0x01
	assert s.handle(ask) == [u8(0x71), 0x03, 0x02, 0x02, 0x01, 0, 0]
	s.relock(1)
	assert s.handle(ask) == [u8(0x7F), 0x31, 0x33]
	assert s.handle(ask_0203)[4] == 0x01 // needs no level: it runs on
	unlock(mut s)
	assert s.handle(ask) == [u8(0x71), 0x03, 0x02, 0x02, 0x03, 0, 0]
}

fn test_a_control_takes_the_signal_and_gives_it_back() {
	mut w := &Wire{}
	mut s := app_server(&TestClock{}, mut w)
	assert s.handle([u8(0x2F), 0xF1, 0xA0, 0x00]) == [u8(0x7F), 0x2F, 0x7F] // the default session
	s.handle(extended)
	assert s.handle(read_speed) == [u8(0x62), 0xF1, 0xA0, 0, 7]
	assert s.handle([u8(0x2F), 0xF1, 0xA0, 0x03, 0, 200]) == [u8(0x6F), 0xF1, 0xA0, 0x03, 0, 200]
	assert w.held && w.at == 200
	// every DID of the signal reads what is sent
	assert s.handle([u8(0x22), 0xF1, 0xA0, 0xF1, 0xA1]) == [u8(0x62), 0xF1, 0xA0, 0, 200, 0xF1,
		0xA1, 0, 200]
	assert s.handle([u8(0x2F), 0xF1, 0xA0, 0x01]) == [u8(0x6F), 0xF1, 0xA0, 0x01, 0, 30]
	assert w.at == 30
	assert s.handle([u8(0x2F), 0xF1, 0xA0, 0x00]) == [u8(0x6F), 0xF1, 0xA0, 0x00, 0, 7]
	assert !w.held
	// a freeze holds what is sent now — the application's value, held to the signal's range
	w.fb = 9
	assert s.handle([u8(0x2F), 0xF1, 0xA0, 0x02]) == [u8(0x6F), 0xF1, 0xA0, 0x02, 0, 9]
	w.fb = 10
	assert s.handle(read_speed) == [u8(0x62), 0xF1, 0xA0, 0, 9]
	s.handle([u8(0x2F), 0xF1, 0xA0, 0x00])
	w.fb = 400
	assert s.handle([u8(0x2F), 0xF1, 0xA0, 0x02]) == [u8(0x6F), 0xF1, 0xA0, 0x02, 0, 250]
	// and a freeze of a controlled one the value it is controlled at
	s.handle([u8(0x2F), 0xF1, 0xA0, 0x03, 0, 60])
	assert s.handle([u8(0x2F), 0xF1, 0xA0, 0x02]) == [u8(0x6F), 0xF1, 0xA0, 0x02, 0, 60]
}

fn test_a_control_refuses_in_the_boards_order() {
	mut w := &Wire{}
	mut s := app_server(&TestClock{}, mut w)
	s.handle(extended)
	assert s.handle([u8(0x2F), 0xF1, 0xA0]) == [u8(0x7F), 0x2F, 0x13]
	assert s.handle([u8(0x2F), 0xF1, 0xA1, 0x00]) == [u8(0x7F), 0x2F, 0x31] // no control of its own
	assert s.handle([u8(0x2F), 0xF1, 0xA0, 0x04]) == [u8(0x7F), 0x2F, 0x31]
	assert s.handle([u8(0x2F), 0xF1, 0xA0, 0x03, 5]) == [u8(0x7F), 0x2F, 0x13]
	assert s.handle([u8(0x2F), 0xF1, 0xA0, 0x02, 0]) == [u8(0x7F), 0x2F, 0x13]
	assert s.handle([u8(0x2F), 0xF1, 0xA0, 0x03, 0, 251]) == [u8(0x7F), 0x2F, 0x31]
	assert s.handle([u8(0x2F), 0xF1, 0xA2, 0x03, 5]) == [u8(0x7F), 0x2F, 0x33]
	unlock(mut s)
	assert s.handle([u8(0x2F), 0xF1, 0xA2, 0x01]) == [u8(0x7F), 0x2F, 0x31] // a parameter not served
	assert s.handle([u8(0x2F), 0xF1, 0xA2, 0x03, 0xF5]) == [u8(0x7F), 0x2F, 0x31] // -11
	assert s.handle([u8(0x2F), 0xF1, 0xA2, 0x03, 0xF6]) == [u8(0x6F), 0xF1, 0xA2, 0x03, 0xF6]
	assert !w.held
	// a functional request takes nothing over
	assert s.handle_functional([u8(0x2F), 0xF1, 0xA0, 0x03, 0, 5]) == []u8{}
	assert !w.held
}

// what ends a control: the default session, a reset, S3 — with no request to notice it either —,
// and for one that needs a level every session entry and the level's relock
fn test_what_returns_a_control_to_the_ecu() {
	mut now := &TestClock{}
	mut w := &Wire{}
	mut s := app_server(now, mut w)
	hold := [u8(0x2F), 0xF1, 0xA0, 0x03, 0, 200]
	for end in [[u8(0x10), 0x01], [u8(0x11), 0x01], [u8(0x10), 0x04]] {
		s.handle(extended)
		assert s.handle(hold)[0] == 0x6F
		s.handle(extended) // needs no level: the same session again leaves it
		assert w.held
		s.handle(end) // 0x04 is not one of its sessions
		assert !w.held, end.hex()
	}
	s.handle(extended)
	s.handle(hold)
	now.t += 5000
	s.idle()
	assert w.held
	now.t += 1
	s.idle()
	assert !w.held && s.session == 1

	s.handle(extended)
	unlock(mut s)
	torque := [u8(0x2F), 0xF1, 0xA2, 0x03, 5]
	assert s.handle(torque)[0] == 0x6F
	assert s.handle(hold)[0] == 0x6F
	s.relock(1)
	assert w.held
	assert s.handle([u8(0x22), 0xF1, 0xA2]) == [u8(0x62), 0xF1, 0xA2, 0]
	unlock(mut s)
	s.handle(torque)
	s.handle(extended)
	assert w.held
	assert s.handle([u8(0x22), 0xF1, 0xA2]) == [u8(0x62), 0xF1, 0xA2, 0]
}

// a project's own `uds:` declarations answer for the identifiers they share with the description
fn test_a_projects_declaration_wins() {
	mut w := &Wire{}
	mut s := app_server(&TestClock{}, mut w)
	s.declare_routine(0x0203, 1, [u8(0x55)])
	s.declare_io(0xF1A0, 1)
	s.handle(extended)
	assert s.handle(run_0203) == [u8(0x71), 0x01, 0x02, 0x03, 0x55]
	assert s.handle([u8(0x31), 0x81, 0x02, 0x03]) == []u8{}
	assert s.handle(stop_0203) == [u8(0x7F), 0x31, 0x12]
	assert s.handle([u8(0x2F), 0xF1, 0xA0, 0x03, 9])[0] == 0x6F
	assert !w.held
	assert s.handle([u8(0x31), 0x01, 0x02, 0x01, 0x05])[0] == 0x71 // the description's others stand
}

// an answer the carrier cannot take is refused before anything is taken over or started
fn test_no_answer_past_the_carrier() {
	mut w := &Wire{}
	mut s := app_server(&TestClock{}, mut w)
	s.spec.max_response = 5
	s.handle(extended)
	assert s.handle([u8(0x2F), 0xF1, 0xA0, 0x03, 0, 9]) == [u8(0x7F), 0x2F, 0x14]
	assert !w.held
	assert s.handle([u8(0x31), 0x01, 0x02, 0x01, 0x05]) == [u8(0x7F), 0x31, 0x14]
	assert s.handle(run_0203)[0] == 0x71
}

// the levels a description's routines and controls need are served for them alone
fn test_a_level_named_by_a_routine_or_a_control_is_served() {
	assert ServerSpec{}.security_mask() == 0
	assert ServerSpec{
		routines: [RoutineSpec{ gate: GateSpec{ level: 2 } }]
		controls: [ControlSpec{ gate: GateSpec{ level: 3 } }]
	}.security_mask() == 0x06
}

module uds

import blobly.transport

// FakeClock is a clock the test moves.
@[heap]
struct FakeClock {
mut:
	t i64 = 1000
}

// a node with one write-gated DID and the reference key, on a clock the test moves
fn gated(now &FakeClock) Server {
	mut s := server_from(ServerSpec{
		dids:              [
			DidSpec{
				id:       0x0102
				data:     [u8(0)]
				writable: true
				write:    GateSpec{
					sessions: in_extended
					level:    1
				}
			},
		]
		reference_key:     true
		serves_reset:      true
		security_attempts: 2
		security_delay_ms: 3000
		s3_ms:             5000
	})
	s.clock = fn [now] () i64 {
		return now.t
	}
	return s
}

fn test_wrong_keys_lock_the_level_out_for_the_delay() {
	mut now := &FakeClock{}
	mut s := gated(now)
	assert s.handle([u8(0x10), 0x03])[0] == 0x50
	assert s.handle([u8(0x27), 0x01])[0] == 0x67
	assert s.handle([u8(0x27), 0x02, 0, 0, 0, 0]) == [u8(0x7F), 0x27, 0x35]
	assert s.handle([u8(0x27), 0x01])[0] == 0x67
	assert s.handle([u8(0x27), 0x02, 0, 0, 0, 0]) == [u8(0x7F), 0x27, 0x36] // the last allowed
	assert s.handle([u8(0x27), 0x01]) == [u8(0x7F), 0x27, 0x37]
	now.t += 2999
	assert s.handle([u8(0x27), 0x01]) == [u8(0x7F), 0x27, 0x37]
	now.t += 1
	seed := s.handle([u8(0x27), 0x01])
	assert seed[0] == 0x67
	mut key := [u8(0x27), 0x02]
	key << security_key(seed[2..])
	assert s.handle(key) == [u8(0x67), 0x02]
	assert s.handle([u8(0x27), 0x02, 0, 0, 0]) == [u8(0x7F), 0x27, 0x13]
	// a seed drawn before its level's lockout began (on the board, over the other transport) buys no
	// key during it: 0x37 after the sequence check, the key not judged, the seed spent (comm/uds)
	s.handle([u8(0x10), 0x03])
	seed2 := s.handle([u8(0x27), 0x01])
	s.sa_delay_until[0] = now.t + 1000
	mut key2 := [u8(0x27), 0x02]
	key2 << security_key(seed2[2..])
	assert s.handle(key2) == [u8(0x7F), 0x27, 0x37]
	assert s.unlocked == 0 && s.sa_since[0] == 0
	assert s.handle(key2) == [u8(0x7F), 0x27, 0x24]
}

fn test_s3_ends_a_quiet_session() {
	mut now := &FakeClock{}
	mut s := gated(now)
	assert s.handle([u8(0x10), 0x03])[0] == 0x50
	now.t += 4000
	assert s.handle([u8(0x3E), 0x00]) == [u8(0x7E), 0x00] // kept alive
	now.t += 4000
	assert s.handle([u8(0x2E), 0x01, 0x02, 0x05]) == [u8(0x7F), 0x2E, 0x33] // still extended
	now.t += 5001
	assert s.handle([u8(0x2E), 0x01, 0x02, 0x05]) == [u8(0x7F), 0x2E, 0x31] // back in default
}

// adjust_io takes IO DID 0x1234 to 5 in the extended session
fn adjust_io(mut s Server) {
	assert s.handle([u8(0x10), 0x03])[0] == 0x50
	assert s.handle([u8(0x2F), 0x12, 0x34, 0x03, 0x05])[0] == 0x6F
	assert s.handle([u8(0x22), 0x12, 0x34]) == [u8(0x62), 0x12, 0x34, 0x05]
}

fn test_a_described_server_returns_io_control_on_default_reset_and_s3() {
	mut now := &FakeClock{}
	mut s := gated(now)
	s.declare_io(0x1234, 1)
	adjust_io(mut s)
	assert s.handle([u8(0x10), 0x01])[0] == 0x50
	assert s.handle([u8(0x22), 0x12, 0x34]) == [u8(0x62), 0x12, 0x34, 0x00]
	adjust_io(mut s)
	assert s.handle([u8(0x11), 0x01])[0] == 0x51
	assert s.handle([u8(0x22), 0x12, 0x34]) == [u8(0x62), 0x12, 0x34, 0x00]
	adjust_io(mut s)
	now.t += 5001 // past S3
	assert s.handle([u8(0x22), 0x12, 0x34]) == [u8(0x62), 0x12, 0x34, 0x00]
}

// a channel whose carrier is gone
struct GoneChannel {
	iface string
	tx_id u32
	rx_id u32
}

fn (mut c GoneChannel) send(_ []u8) ! {
	return error('bus is closed')
}

fn (mut c GoneChannel) recv(_ int) ![]u8 {
	return error('bus is closed')
}

fn (mut c GoneChannel) close() {}

fn (mut c GoneChannel) diagnostics() transport.BusDiagnostics {
	return transport.BusDiagnostics{}
}

// a tester cut off by a bus that fails is one gone quiet: S3 ends what it left
fn test_s3_runs_through_a_failed_bus() {
	mut now := &FakeClock{}
	mut s := gated(now)
	s.declare_io(0x1234, 1)
	adjust_io(mut s)
	mut link := NodeLink{
		phys: GoneChannel{}
	}
	now.t += 5001
	mut why := ''
	s.serve_step(mut link, 0) or { why = err.msg() }
	assert why == 'bus is closed' // for its loop to back off by
	assert s.session == 1
	assert s.io_held.len == 0
}

fn test_suppressed_positive_answers_are_withheld() {
	mut now := &FakeClock{}
	mut s := gated(now)
	assert s.handle([u8(0x10), 0x83]) == []u8{}
	assert s.session == 3
	assert s.handle([u8(0x3E), 0x80]) == []u8{}
	assert s.handle([u8(0x3E), 0x81]) == [u8(0x7F), 0x3E, 0x12]
}

fn test_a_reset_between_wrong_keys_costs_the_delay() {
	mut now := &FakeClock{}
	mut s := gated(now)
	assert s.handle([u8(0x10), 0x03])[0] == 0x50
	assert s.handle([u8(0x27), 0x01])[0] == 0x67
	assert s.handle([u8(0x27), 0x02, 0, 0, 0, 0]) == [u8(0x7F), 0x27, 0x35]
	assert s.handle([u8(0x11), 0x01]) == [u8(0x51), 0x01]
	assert s.handle([u8(0x10), 0x03])[0] == 0x50
	assert s.handle([u8(0x27), 0x01]) == [u8(0x7F), 0x27, 0x37]
}

// a reset after a lockout that has ended still costs the full delay (comm/uds reset_state: the
// count kept is the wrong keys since the last correct key), after which the attempts come again; a
// correct key clears it, and the next reset does not wait
fn test_a_reset_after_an_ended_lockout_costs_the_delay() {
	mut now := &FakeClock{}
	mut s := gated(now)
	assert s.handle([u8(0x10), 0x03])[0] == 0x50
	assert s.handle([u8(0x27), 0x01])[0] == 0x67
	assert s.handle([u8(0x27), 0x02, 0, 0, 0, 0]) == [u8(0x7F), 0x27, 0x35]
	assert s.handle([u8(0x27), 0x01])[0] == 0x67
	assert s.handle([u8(0x27), 0x02, 0, 0, 0, 0]) == [u8(0x7F), 0x27, 0x36]
	now.t += 3000 // the lockout has ended
	assert s.handle([u8(0x27), 0x01])[0] == 0x67
	assert s.handle([u8(0x11), 0x01]) == [u8(0x51), 0x01]
	assert s.handle([u8(0x10), 0x03])[0] == 0x50
	assert s.handle([u8(0x27), 0x01]) == [u8(0x7F), 0x27, 0x37], 'a reset after an ended lockout was free'
	now.t += 3000
	assert s.handle([u8(0x27), 0x01])[0] == 0x67
	assert s.handle([u8(0x27), 0x02, 0, 0, 0, 0]) == [u8(0x7F), 0x27, 0x35] // the attempts again
	seed := s.handle([u8(0x27), 0x01])
	assert seed[0] == 0x67
	mut key := [u8(0x27), 0x02]
	key << security_key(seed[2..])
	assert s.handle(key) == [u8(0x67), 0x02]
	assert s.handle([u8(0x11), 0x01]) == [u8(0x51), 0x01]
	assert s.handle([u8(0x10), 0x03])[0] == 0x50
	assert s.handle([u8(0x27), 0x01])[0] == 0x67, 'a reset after a correct key waited'
}

// a reset after an ended lockout and more wrong keys: after its delay the level has its full
// attempts, as a target restoring a saturated count grants them (comm/uds sa_restart)
fn test_a_reset_after_an_ended_lockout_grants_the_attempts_after_its_delay() {
	mut now := &FakeClock{}
	mut s := gated(now)
	assert s.handle([u8(0x10), 0x03])[0] == 0x50
	assert s.handle([u8(0x27), 0x01])[0] == 0x67
	assert s.handle([u8(0x27), 0x02, 0, 0, 0, 0]) == [u8(0x7F), 0x27, 0x35]
	assert s.handle([u8(0x27), 0x01])[0] == 0x67
	assert s.handle([u8(0x27), 0x02, 0, 0, 0, 0]) == [u8(0x7F), 0x27, 0x36]
	now.t += 3000 // the lockout has ended
	assert s.handle([u8(0x27), 0x01])[0] == 0x67
	assert s.handle([u8(0x27), 0x02, 0, 0, 0, 0]) == [u8(0x7F), 0x27, 0x35]
	assert s.handle([u8(0x11), 0x01]) == [u8(0x51), 0x01]
	assert s.handle([u8(0x10), 0x03])[0] == 0x50
	assert s.handle([u8(0x27), 0x01]) == [u8(0x7F), 0x27, 0x37]
	now.t += 3000
	assert s.handle([u8(0x27), 0x01])[0] == 0x67
	assert s.handle([u8(0x27), 0x02, 0, 0, 0, 0]) == [u8(0x7F), 0x27, 0x35], 'the reset kept a used attempt'
	assert s.handle([u8(0x27), 0x01])[0] == 0x67
	assert s.handle([u8(0x27), 0x02, 0, 0, 0, 0]) == [u8(0x7F), 0x27, 0x36]
}

// a delay is its level's (comm/uds): level 2's lockout refuses its own seed and not level 1's, and a
// reset with level 2 counted delays level 2 alone
fn test_a_delay_is_the_level_s_own() {
	mut now := &FakeClock{}
	mut s := server_from(ServerSpec{
		dids:              [
			DidSpec{
				id:       0x0102
				data:     [u8(0)]
				writable: true
				write:    GateSpec{
					sessions: in_extended
					level:    1
				}
			},
			DidSpec{
				id:       0x0103
				data:     [u8(0)]
				writable: true
				write:    GateSpec{
					sessions: in_extended
					level:    2
				}
			},
		]
		reference_key:     true
		serves_reset:      true
		security_attempts: 2
		security_delay_ms: 3000
	})
	s.clock = fn [now] () i64 {
		return now.t
	}
	assert s.handle([u8(0x10), 0x03])[0] == 0x50
	assert s.handle([u8(0x27), 0x03])[0] == 0x67
	assert s.handle([u8(0x27), 0x04, 0, 0, 0, 0]) == [u8(0x7F), 0x27, 0x35]
	assert s.handle([u8(0x27), 0x03])[0] == 0x67
	assert s.handle([u8(0x27), 0x04, 0, 0, 0, 0]) == [u8(0x7F), 0x27, 0x36]
	assert s.handle([u8(0x27), 0x03]) == [u8(0x7F), 0x27, 0x37]
	assert s.handle([u8(0x27), 0x01])[0] == 0x67, "level 2's lockout delayed level 1"
	now.t += 3000
	assert s.handle([u8(0x11), 0x01]) == [u8(0x51), 0x01]
	assert s.handle([u8(0x10), 0x03])[0] == 0x50
	assert s.handle([u8(0x27), 0x03]) == [u8(0x7F), 0x27, 0x37], 'a reset with level 2 counted was free'
	assert s.handle([u8(0x27), 0x01])[0] == 0x67, 'a reset with level 2 counted delayed level 1'
}

// a reset during a running lockout restarts that level's delay: 0x37 still when the first delay
// would have ended, a seed once a whole delay has run from the reset
fn test_a_reset_during_a_lockout_restarts_its_delay() {
	mut now := &FakeClock{}
	mut s := gated(now)
	assert s.handle([u8(0x10), 0x03])[0] == 0x50
	assert s.handle([u8(0x27), 0x01])[0] == 0x67
	assert s.handle([u8(0x27), 0x02, 0, 0, 0, 0]) == [u8(0x7F), 0x27, 0x35]
	assert s.handle([u8(0x27), 0x01])[0] == 0x67
	assert s.handle([u8(0x27), 0x02, 0, 0, 0, 0]) == [u8(0x7F), 0x27, 0x36]
	now.t += 1500
	assert s.handle([u8(0x11), 0x01]) == [u8(0x51), 0x01]
	assert s.handle([u8(0x10), 0x03])[0] == 0x50
	now.t += 1600 // the first delay is over, the one the reset started is not
	assert s.handle([u8(0x27), 0x01]) == [u8(0x7F), 0x27, 0x37], 'a reset ended the lockout early'
	now.t += 1500
	assert s.handle([u8(0x27), 0x01])[0] == 0x67
}

fn test_a_functional_security_access_is_ignored_but_keeps_the_session() {
	mut now := &FakeClock{}
	mut s := gated(now)
	assert s.handle([u8(0x10), 0x03])[0] == 0x50
	now.t += 4000
	assert s.handle_functional([u8(0x27), 0x01]) == []u8{}
	assert s.seed_lvl == 0
	now.t += 4000
	assert s.handle([u8(0x2E), 0x01, 0x02, 0x05]) == [u8(0x7F), 0x2E, 0x33] // still extended
}

fn test_a_read_longer_than_the_carrier_is_refused() {
	mut s := server_from(ServerSpec{
		dids:         [DidSpec{
			id:   0x0100
			data: []u8{len: 32}
		}]
		max_response: 100
	})
	mut req := [u8(0x22)]
	for _ in 0 .. 3 {
		req << [u8(0x01), 0x00]
	}
	assert s.handle(req) == [u8(0x7F), 0x22, 0x14] // 1 + 3 * 34 = 103
	assert s.handle([u8(0x22), 0x01, 0x00, 0x01, 0x00])[0] == 0x62
}

fn test_a_duplicate_did_serves_the_first_declaration() {
	mut s := server_from(ServerSpec{
		dids: [DidSpec{
			id:   0x0100
			data: [u8(1)]
		}, DidSpec{
			id:   0x0100
			data: [u8(2)]
			read: GateSpec{
				level: 1
			}
		}]
	})
	assert s.handle([u8(0x22), 0x01, 0x00]) == [u8(0x62), 0x01, 0x00, 0x01]
}

fn test_an_ignored_functional_request_after_s3_still_ends_the_session() {
	mut now := &FakeClock{}
	mut s := gated(now)
	assert s.handle([u8(0x10), 0x03])[0] == 0x50
	now.t += 6000 // past S3
	assert s.handle_functional([u8(0x27), 0x01]) == []u8{}
	now.t += 1000 // within S3 of the ignored request: it did not revive the session
	assert s.handle([u8(0x2E), 0x01, 0x02, 0x05]) == [u8(0x7F), 0x2E, 0x31] // back in default
}

// emb#403: a writable DID takes a record of exactly its size — shorter or longer is 0x13 and the
// DID keeps its value and size — and the length is checked after the session (0x31) and the
// security level (0x33).
fn test_a_write_takes_a_record_of_exactly_the_dids_size() {
	mut now := &FakeClock{}
	mut s := server_from(ServerSpec{
		dids:          [
			DidSpec{
				id:       0x0102
				data:     [u8(0x12), 0x34]
				writable: true
				write:    GateSpec{
					sessions: in_extended
					level:    1
				}
			},
		]
		reference_key: true
	})
	s.clock = fn [now] () i64 {
		return now.t
	}
	short := [u8(0x2E), 0x01, 0x02, 0xAA]
	long := [u8(0x2E), 0x01, 0x02, 0xAA, 0xBB, 0xCC]
	assert s.handle(short) == [u8(0x7F), 0x2E, 0x31] // default session: not writable here
	assert s.handle(long) == [u8(0x7F), 0x2E, 0x31]
	assert s.handle([u8(0x10), 0x03])[0] == 0x50
	assert s.handle(short) == [u8(0x7F), 0x2E, 0x33] // locked
	assert s.handle(long) == [u8(0x7F), 0x2E, 0x33]
	seed := s.handle([u8(0x27), 0x01])
	mut key := [u8(0x27), 0x02]
	key << security_key(seed[2..])
	assert s.handle(key) == [u8(0x67), 0x02]
	assert s.handle(short) == [u8(0x7F), 0x2E, 0x13]
	assert s.handle(long) == [u8(0x7F), 0x2E, 0x13]
	// no record at all: refused before the gates, as comm/uds refuses a request under four bytes
	assert s.handle([u8(0x2E), 0x01, 0x02]) == [u8(0x7F), 0x2E, 0x13]
	assert s.handle([u8(0x22), 0x01, 0x02]) == [u8(0x62), 0x01, 0x02, 0x12, 0x34]
	assert s.dids[0x0102].len == 2
	assert s.handle([u8(0x2E), 0x01, 0x02, 0xCA, 0xFE]) == [u8(0x6E), 0x01, 0x02] // exact
	assert s.handle([u8(0x22), 0x01, 0x02]) == [u8(0x62), 0x01, 0x02, 0xCA, 0xFE]
}

// A parameter's record is held to its width before its range (0x31), and a refused one leaves
// the value and the coded status as they were.
fn test_a_parameter_write_checks_its_width_before_its_range() {
	mut s := server_from(ServerSpec{
		dids: [
			DidSpec{
				id:           0x0200
				source:       .param
				data:         [u8(0), 10]
				writable:     true
				fields:       [FieldSpec{
					width:  2
					ranged: true
					min:    0
					max:    100
				}]
				status_index: 0
			},
			DidSpec{
				id:     0x0201
				source: .param_status
				data:   [u8(0)]
			},
		]
	})
	assert s.handle([u8(0x2E), 0x02, 0x00, 0x01]) == [u8(0x7F), 0x2E, 0x13]
	assert s.handle([u8(0x2E), 0x02, 0x00, 0x00, 0x00, 0x05]) == [u8(0x7F), 0x2E, 0x13]
	assert s.handle([u8(0x2E), 0x02, 0x00, 0x01, 0x00]) == [u8(0x7F), 0x2E, 0x31] // 256 > 100
	assert s.handle([u8(0x22), 0x02, 0x00, 0x02, 0x01]) == [u8(0x62), 0x02, 0x00, 0x00, 0x0A,
		0x02, 0x01, 0x00]
	assert s.handle([u8(0x2E), 0x02, 0x00, 0x00, 0x32]) == [u8(0x6E), 0x02, 0x00]
	assert s.handle([u8(0x22), 0x02, 0x00, 0x02, 0x01]) == [u8(0x62), 0x02, 0x00, 0x00, 0x32,
		0x02, 0x01, 0x01]
}

// A writable DID past comm/uds's 32-byte cell takes no record, not even one of its own size.
fn test_a_writable_did_past_the_cell_takes_no_record() {
	mut s := server_from(ServerSpec{
		dids: [DidSpec{
			id:       0x0300
			data:     []u8{len: 33}
			writable: true
		}]
	})
	mut req := [u8(0x2E), 0x03, 0x00]
	req << []u8{len: 33, init: 0x41}
	assert s.handle(req) == [u8(0x7F), 0x2E, 0x13]
}

fn test_a_live_value_is_held_to_its_field() {
	u8f := FieldSpec{
		width: 1
	}
	i16f := FieldSpec{
		width:  2
		signed: true
	}
	u64f := FieldSpec{
		width: 8
	}
	i64f := FieldSpec{
		width:  8
		signed: true
	}
	boolf := FieldSpec{
		width:   1
		boolean: true
	}
	// past i64's range, an unsigned 64-bit field keeps every bit
	assert live_field_bytes(LiveValue{ bits: max_u64 - 1 }, u64f) == [u8(0xFF), 0xFF, 0xFF, 0xFF,
		0xFF, 0xFF, 0xFF, 0xFE]
	assert live_field_bytes(live_int(-1), i64f) == [u8(0xFF), 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
		0xFF]
	assert live_field_bytes(live_int(min_i64), i64f) == [u8(0x80), 0, 0, 0, 0, 0, 0, 0]
	assert live_field_bytes(live_int(-2), i16f) == [u8(0xFF), 0xFE]
	// held to what the width holds
	assert live_field_bytes(live_int(300), u8f) == [u8(0xFF)]
	assert live_field_bytes(live_int(-1), u8f) == [u8(0)]
	assert live_field_bytes(LiveValue{ bits: max_u64 }, i64f) == [u8(0x7F), 0xFF, 0xFF, 0xFF,
		0xFF, 0xFF, 0xFF, 0xFF]
	assert live_field_bytes(live_int(-40000), i16f) == [u8(0x80), 0]
	assert live_field_bytes(live_int(40000), i16f) == [u8(0x7F), 0xFF]
	// a bool is 1 for any nonzero value
	assert live_field_bytes(live_int(2), boolf) == [u8(1)]
	assert live_field_bytes(live_int(0), boolf) == [u8(0)]
}

fn test_a_live_did_answers_a_value_past_i64() {
	mut s := server_from(ServerSpec{
		dids: [
			DidSpec{
				id:     0x0101
				source: .live
				data:   []u8{len: 8}
				signal: 'Odo'
				fields: [FieldSpec{
					width: 8
				}]
			},
		]
	})
	s.signal_value = fn (name string) ?LiveValue {
		return LiveValue{
			bits: 0x8000_0000_0000_0001
		}
	}
	assert s.handle([u8(0x22), 0x01, 0x01]) == [u8(0x62), 0x01, 0x01, 0x80, 0, 0, 0, 0, 0, 0, 1]
}

// with no [uds] services table 0x2F runs where blobly_emb's default row puts it (extended,
// programming), so a control is refused in the default session and returned by any other entry
fn test_a_described_server_without_a_table_gates_io_control_as_the_default_row() {
	mut s := server_from(ServerSpec{
		dids: [DidSpec{
			id:   0x0100
			data: [u8(0)]
		}]
	})
	s.declare_io(0x1234, 1)
	assert s.handle([u8(0x2F), 0x12, 0x34, 0x03, 0x05]) == [u8(0x7F), 0x2F, 0x7F]
	assert s.handle([u8(0x10), 0x03])[0] == 0x50
	assert s.handle([u8(0x2F), 0x12, 0x34, 0x03, 0x06])[0] == 0x6F
	assert s.handle([u8(0x10), 0x04])[0] == 0x50
	assert s.handle([u8(0x22), 0x12, 0x34]) == [u8(0x62), 0x12, 0x34, 0x00]
}

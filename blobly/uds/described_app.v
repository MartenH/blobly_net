// described_app.v — what a described server answers for the parts of an ECU its application would
// perform: 0x31 on the routines the description declares and 0x2F on the live signals it lets a
// tester take over. The gates, the order of the negative responses, the answers and what ends a
// control or a routine are blobly_emb comm/uds's (routine.v, io_control.v). There is no
// application here, so a synchronous routine has done its work when its start is answered, an
// asynchronous one runs until it is stopped, and the records behind the routineInfo byte are
// zeros; a project's `uds:` block (io_memory.v) answers in place of either where it declares the
// same identifier.
module uds

import math

// routineInfo: what a routine's answer says of it (blobly_emb comm/uds routine.v).
pub const routine_running = u8(1)
pub const routine_done = u8(2)
pub const routine_stopped = u8(3)
pub const routine_failed = u8(4)

// RoutineSpec is one routine a description declares.
pub struct RoutineSpec {
pub:
	id          u16
	gate        GateSpec
	async       bool // it runs after its start is answered
	stop        bool // 02 is served
	results     bool // 03 is served
	start_in    int  // the record a start carries
	start_out   int  // the records the answers to a start and a results request carry
	results_out int
}

// ControlSpec is the 0x2F control of a live signal: the DID a tester names it by, which 0x22 reads
// it by too, the parameters served (bit p for parameter p, bit 0 always), and the values it may
// take.
pub struct ControlSpec {
pub:
	did    u16
	signal string
	params u8
	gate   GateSpec
	lo     i64
	hi     i64
	dflt   i64
}

// RoutineState is what a server knows of a routine: whether a start was accepted since power-on,
// and the routineInfo it has now.
struct RoutineState {
mut:
	accepted bool
	info     u8
}

// SignalControls is where the signals testers have taken over stand, by signal: one place for every
// server of an ECU, as the ECU has one.
pub interface SignalControls {
	// the value a tester holds `signal` at, none while the ECU has it
	held(signal string) ?i64
mut:
	hold(signal string, value i64)
	// gives `signal` back to the ECU; `own`: only where the server asking held it last
	give_back(signal string, own bool)
}

// OwnControls is a server's own, where nobody sends its signals.
struct OwnControls {
mut:
	at map[string]i64
}

fn (c &OwnControls) held(signal string) ?i64 {
	return c.at[signal] or { return none }
}

fn (mut c OwnControls) hold(signal string, value i64) {
	c.at[signal] = value
}

fn (mut c OwnControls) give_back(signal string, _ bool) {
	c.at.delete(signal)
}

// d_routine is 0x31 on a described server.
fn (mut s Server) d_routine(req []u8) []u8 {
	if req.len < 2 {
		return neg(0x31, 0x13)
	}
	sub := req[1] & 0x7F
	suppress := req[1] & 0x80 != 0
	if sub < routine_start || sub > routine_results {
		return neg(0x31, 0x12)
	}
	if req.len < 4 {
		return neg(0x31, 0x13)
	}
	id := u16(req[2]) << 8 | u16(req[3])
	if id in s.routine_ids {
		mut plain := req.clone()
		plain[1] = sub
		resp := s.routine_control(plain)
		return if suppress && resp[0] != 0x7F { []u8{} } else { resp }
	}
	i := s.routine_of(id)
	if i < 0 || !in_mask(s.spec.routines[i].gate.sessions, s.session) {
		return neg(0x31, 0x31)
	}
	r := s.spec.routines[i]
	if r.gate.level != 0 && s.unlocked != r.gate.level {
		return neg(0x31, 0x33)
	}
	if (sub == routine_stop && !r.stop) || (sub == routine_results && !r.results) {
		return neg(0x31, 0x12)
	}
	if req.len != 4 + if sub == routine_start { r.start_in } else { 0 } {
		return neg(0x31, 0x13)
	}
	out := match sub {
		routine_start { r.start_out }
		routine_results { r.results_out }
		else { 0 }
	}
	st := s.routine_state[i]
	in_sequence := match sub {
		routine_start { st.info != routine_running }
		routine_stop { st.info == routine_running }
		else { st.accepted }
	}
	if !in_sequence {
		return neg(0x31, 0x24)
	}
	if sub == routine_start {
		s.routine_state[i] = RoutineState{} // the run before is over, whatever comes of this start
	}
	if 5 + out > s.spec.resp_cap() {
		return neg(0x31, 0x14)
	}
	if sub == routine_start {
		s.routine_state[i] = RoutineState{
			accepted: true
			info:     if r.async { routine_running } else { routine_done }
		}
	} else if sub == routine_stop {
		s.routine_state[i].info = routine_stopped
	} else if suppress {
		return []u8{}
	}
	// a start and a stop are answered whatever the suppress bit: the board answers them
	// responsePending first, which lifts the suppression (ISO 14229-1)
	mut resp := [u8(0x71), sub, req[2], req[3], s.routine_state[i].info]
	resp << []u8{len: out}
	return resp
}

fn (s &Server) routine_of(id u16) int {
	for i, r in s.spec.routines {
		if r.id == id {
			return i
		}
	}
	return -1
}

// d_io_control is 0x2F on a described server.
fn (mut s Server) d_io_control(req []u8) []u8 {
	if req.len < 4 {
		return neg(0x2F, 0x13)
	}
	id := u16(req[1]) << 8 | u16(req[2])
	if id in s.io_start {
		return s.io_control(req)
	}
	i := s.control_of_did(id)
	if i < 0 || !in_mask(s.spec.controls[i].gate.sessions, s.session) {
		return neg(0x2F, 0x31)
	}
	c := s.spec.controls[i]
	if c.gate.level != 0 && s.unlocked != c.gate.level {
		return neg(0x2F, 0x33)
	}
	d := s.did_spec(id) or { return neg(0x2F, 0x31) }
	f := d.fields[0]
	param := req[3]
	if param <= io_short_term_adjustment
		&& req.len != 4 + if param == io_short_term_adjustment { f.width } else { 0 } {
		return neg(0x2F, 0x13)
	}
	if param > io_short_term_adjustment || c.params & (u8(1) << param) == 0 {
		return neg(0x2F, 0x31)
	}
	if 4 + f.width > s.spec.resp_cap() {
		return neg(0x2F, 0x14)
	}
	match param {
		io_return_control {
			s.taken.give_back(c.signal, false)
		}
		io_reset_to_default {
			s.taken.hold(c.signal, c.dflt)
		}
		io_freeze_current_state {
			s.taken.hold(c.signal, s.published(i))
		}
		else {
			v := field_int(f, req[4..])
			if v < c.lo || v > c.hi {
				return neg(0x2F, 0x31)
			}
			s.taken.hold(c.signal, v)
		}
	}
	mut resp := [u8(0x6F), req[1], req[2], param]
	resp << live_field_bytes(live_int(s.published(i)), f)
	return resp
}

fn (s &Server) control_of_did(id u16) int {
	for i, c in s.spec.controls {
		if c.did == id {
			return i
		}
	}
	return -1
}

// controlled is the value a tester holds `signal` at, none while the ECU has it.
fn (s &Server) controlled(signal string) ?i64 {
	if !s.spec.controls.any(it.signal == signal) {
		return none
	}
	return s.taken.held(signal)
}

// published is the value control `i`'s signal is sent with: the tester's while it holds the
// signal, else the application's within the range the signal is sent in.
fn (mut s Server) published(i int) i64 {
	c := s.spec.controls[i]
	if v := s.controlled(c.signal) {
		return v
	}
	d := s.did_spec(c.did) or { return c.dflt }
	s.refresh_live(d)
	now := s.dids[c.did] or { return c.dflt }
	if d.fields.len != 1 || now.len != d.fields[0].width {
		return c.dflt
	}
	return math.max(c.lo, math.min(c.hi, field_int(d.fields[0], now)))
}

// end_access is what an entry of `session`, or (`session` 0) the relock of `level` — with `others`
// of every level but it, a grant —, takes back from a tester, comm/uds's rule: the controls that
// need a level it relocks or a session it leaves out, and a routine still running, stopped by any
// session entry and by the relock of its level.
fn (mut s Server) end_access(level u8, others bool, session u8) {
	if s.io_ends(level, others, session) {
		s.return_io_control()
	}
	for c in s.spec.controls {
		ends := if session != 0 {
			session == 1 || c.gate.level != 0 || !in_mask(c.gate.sessions, session)
		} else {
			relocked(c.gate.level, level, others)
		}
		if ends {
			s.taken.give_back(c.signal, true)
		}
	}
	for i, r in s.spec.routines {
		if s.routine_state[i].info == routine_running
			&& (session != 0 || relocked(r.gate.level, level, others)) {
			s.routine_state[i].info = routine_stopped
		}
	}
}

// relocked: whether what needs level `need` ends when `level` is relocked — `others`: when every
// level but `level` is.
fn relocked(need u8, level u8, others bool) bool {
	return if others { need != 0 && need != level } else { level != 0 && need == level }
}

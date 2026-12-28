// server.v — a native-V UDS server (responder), the twin of sut/uds_server.py.
// It rides an isotp.Channel (e.g. the software ISO-TP over the in-process bus), so
// a simulated ECU can answer diagnostic requests with no Python and no kernel
// ISO-TP. Mirrors uds_server.py: 0x10 session control, 0x22 RDBI (DID table),
// 0x3E tester present (and 0xF186, 0x2F, 0x23, 0x3D and 0x31: io_memory.v); unknown service/DID →
// negative response. Also 0x11 (the diagnostic state
// back to power-on), 0x19 01/02/0A (the DTC table: count, by status mask, all) and 03/04/06 (its
// snapshots and extended data, shaped as blobly_emb's fault memory answers them), 0x14 (clears it)
// and 0x85 (acknowledged — this server records no faults, so there is nothing to suspend), and
// suppress-positive-response on every sub-function service but 0x19, whose answer is its report.
// Not 0x28: nothing here gates the simulated ECU's traffic, and an acknowledgement it does not
// act on would be a lie a test could pass on.
module uds

import blobly.isotp

pub struct Server {
pub mut:
	dids     map[u16][]u8 // ReadDataByIdentifier table (0x22/0x2E)
	dtcs     []Dtc        // ReadDTCInformation table (0x19 01/02/0A), cleared by 0x14
	// the IO DIDs 0x2F controls, each one's start value (its current value is in dids), and the
	// memory ranges 0x23/0x3D reach (io_memory.v); empty = the service is not supported
	io_start map[u16][]u8
	memory   []MemRange
	// the routine controls 0x31 answers, each one's record by `id << 8 | control`, and the routines
	// any is declared of (io_memory.v); empty = the service is not supported
	routines    map[u32][]u8
	routine_ids map[u16]bool
	// what a described server knows of the routines and controls its description declares, by their
	// place in it (described_app.v)
	routine_state []RoutineState
	// the IO DIDs a tester holds (a 0x2F other than returnControlToECU, not yet returned): a
	// live one reads the held value rather than its signal
	io_held map[u16]bool
	// each DTC's snapshot DID values, captured when the server serves its first request: a freeze
	// frame is history, so a later 0x2E to one of its DIDs must not rewrite it
	snap_vals  map[u32]map[u16][]u8
	snap_taken bool
	session  u8 = 1
	sec_seed []u8 // last seed handed out (0x27 request seed)
	seed_lvl u8   // the security level sec_seed (or, authenticating, auth_challenge) was handed out for
	// the 0x29 challenge outstanding on a described server that authenticates (described.v d_auth)
	auth_challenge []u8
	unlocked u8   // the security level granted (0x27 valid key accepted), 0 = locked
	// the DTC status bits the server maintains: a 0x19 mask is ANDed with it, and it is the
	// availability mask the answers carry (blobly_emb's fault memory: 0x7F, no warning lamp)
	avail u8 = 0xFF
	// built from a description (server_from, described.v): gates, the service table, 0x27 and
	// parameters as the description states them. false = the fixture, which gates nothing.
	described bool
	spec      ServerSpec
	// a live DID's signal value, for a described server whose owner simulates the signal; nil or
	// none = the DID keeps its zeros
	signal_value fn (name string) ?LiveValue = unsafe { nil }
	// where the signals testers take over by 0x2F stand (described_app.v): the owner's that sends
	// them, else the server's own
	taken SignalControls = &OwnControls{}
	// the described server's clock in ms (S3, the 0x27 lockout); nil = time.ticks()
	clock          fn () i64 = unsafe { nil }
	last_rx_ms     i64
	rx_seen        bool  // last_rx_ms holds a request's time (a clock may start at 0)
	sa_failed      [8]int // wrong keys per level
	sa_since       [8]int // wrong keys per level since its last correct key, rising to the limit
	sa_delay_until [8]i64 // per level: a level's lockout delays only its own seed
	sa_state       u32 // the seed generator
}

// Dtc is one stored fault: a 3-byte UDS DTC code and its status byte.
//
// A table rather than a constant because simulated ECUs have to differ — the point of running
// several is that a tester can tell them apart, and two ECUs reporting the same fault set is
// indistinguishable from one.
pub struct Dtc {
pub:
	code   u32 // 24-bit DTC (e.g. 0x123456)
	status u8 = 0x09 // status-of-DTC byte; 0x09 = confirmed + testFailed
	// its snapshot (0x19 03/04): the DIDs of record 0x01, their values captured from the server's
	// own table when it serves its first request (Server.take_snapshots); none = no snapshot stored
	snapshot []u16
	// its extended data (0x19 06), blobly_emb's records: 0x01 occurrences, 0x02 aging,
	// 0x03 failed cycles
	occurrence    u16
	aging         u8
	failed_cycles u8
}

// default_dtcs is what the built-in server has always reported, kept so an unconfigured
// server behaves exactly as before.
pub const default_dtcs = [
	Dtc{
		code:          0x123456
		status:        0x09
		snapshot:      [u16(0xF195), 0xF18C]
		occurrence:    3
		failed_cycles: 1
	},
	Dtc{
		code:   0xABCDEF
		status: 0x08
		aging:  2
	},
]

// server_security_seed is the demo seed the simulated server returns for any
// level; paired with uds.security_key() (XOR 0xFF) as the shared test secret.
const server_security_seed = [u8(0x11), 0x22, 0x33, 0x44]

// default_server returns a server populated like sut/uds_server.py (VIN forces a
// multi-frame ISO-TP response).
pub fn default_server() Server {
	return Server{
		dids: {
			u16(0xF190): 'BLOBLYNETV0SUT001'.bytes() // VIN, 17 bytes -> multi-frame
			u16(0xF18C): 'SN-0001'.bytes()           // ECU serial number
			u16(0xF195): [u8(0x01), 0x00]            // software version 1.00
		}
		dtcs: default_dtcs.clone()
	}
}

// handle computes the UDS response for one request PDU (pure; no I/O). A sub-function service
// with suppress-positive-response set (bit 7) is served on its sub-function without the bit, and
// its positive response is withheld; a refusal is still answered (ISO 14229-1). 0x29 judges the bit
// itself (d_auth), as blobly_emb's server does: 05 always answers (the challenge is the answer) and
// so does 06 (the board's responsePending lifts the suppression); 00 honours it. So does a
// described server's 0x31 (d_routine), a routine's start and stop answered for the same reason.
pub fn (mut s Server) handle(req []u8) []u8 {
	if req.len == 0 {
		return []
	}
	if !s.snap_taken {
		s.take_snapshots()
	}
	_, subfn := echo_of(req) // the client's list: one answer to which services carry a sub-function
	if subfn && req[0] != sid_read_dtc_information && req[0] != sid_authentication
		&& !(s.described && req[0] == sid_routine_control) && req.len > 1 && req[1] & 0x80 != 0 {
		mut plain := req.clone()
		plain[1] &= 0x7F
		resp := s.answer(plain)
		return if resp.len > 0 && resp[0] == 0x7F { resp } else { []u8{} }
	}
	return s.answer(req)
}

fn (mut s Server) answer(req []u8) []u8 {
	if s.described {
		return s.answer_described(req)
	}
	sid := req[0]
	match sid {
		0x10 { // DiagnosticSessionControl
			session := if req.len > 1 { req[1] } else { u8(1) }
			s.session = session
			// ISO 14229-1: every session transition locks the server again
			s.unlocked = 0
			s.sec_seed = []u8{}
			if session == 1 {
				s.return_io_control()
			}
			return [u8(0x50), session, 0x00, 0x32, 0x01, 0xF4] // + default P2 timings
		}
		0x22 { // ReadDataByIdentifier
			if req.len < 3 {
				return neg(sid, 0x13) // incorrectMessageLengthOrInvalidFormat
			}
			if req.len % 2 == 0 {
				return neg(sid, 0x13)
			}
			// each it has, in the request's order, a later one it does not have left out; without the
			// first it refuses, since a tester here knows an answer by its first DID (correlate.v)
			mut resp := [u8(0x62)]
			for at := 1; at < req.len; at += 2 {
				did := (u16(req[at]) << 8) | u16(req[at + 1])
				data := s.dids[did] or { s.session_did(did) or {
					if at == 1 {
						break
					}
					continue
				} }
				if resp.len + 2 + data.len > s.spec.resp_cap() {
					return neg(sid, 0x14) // responseTooLong, for the carrier it answers on
				}
				resp << [req[at], req[at + 1]]
				resp << data
			}
			return if resp.len > 1 { resp } else { neg(sid, 0x31) } // requestOutOfRange
		}
		0x2E { // WriteDataByIdentifier
			if req.len < 3 {
				return neg(sid, 0x13)
			}
			did := (u16(req[1]) << 8) | u16(req[2])
			if _ := s.session_did(did) {
				return neg(sid, 0x31) // the active session is read, never written
			}
			if !s.io_sized(did, req.len - 3) {
				return neg(sid, 0x13)
			}
			s.dids[did] = req[3..].clone()
			return [u8(0x6E), req[1], req[2]]
		}
		0x27 { // SecurityAccess — odd sub = request seed, even sub = send key
			sub := if req.len > 1 { req[1] } else { u8(0) }
			if sub == 0 {
				return neg(sid, 0x12) // subFunctionNotSupported
			}
			// level L is requestSeed 2L-1 / sendKey 2L
			level := u8((int(sub) + 1) / 2)
			if sub % 2 == 1 { // requestSeed
				mut resp := [u8(0x67), sub]
				if s.unlocked == level {
					// ISO 14229-1: an unlocked level answers its own seed all zero, and expects no key
					// — and any seed handed out before is no longer outstanding
					s.sec_seed = []u8{}
					resp << []u8{len: server_security_seed.len}
					return resp
				}
				s.sec_seed = server_security_seed.clone()
				s.seed_lvl = level
				resp << s.sec_seed
				return resp
			}
			// sendKey: for the level whose seed is outstanding, validated against the demo algorithm
			if s.sec_seed.len == 0 || s.seed_lvl != level {
				return neg(sid, 0x24) // requestSequenceError
			}
			key := if req.len > 2 { req[2..].clone() } else { []u8{} }
			if key == security_key(s.sec_seed) {
				s.unlocked = level
				s.sec_seed = []u8{}
				return [u8(0x67), sub]
			}
			s.sec_seed = []u8{} // a refused key ends its seed: the next key needs a new one
			return neg(sid, 0x35) // invalidKey
		}
		0x14, 0x19, 0x85 {
			return s.answer_dtc(req)
		}
		0x3E { // TesterPresent
			return [u8(0x7E), 0x00]
		}
		0x2F {
			return if s.io_start.len > 0 { s.io_control(req) } else { neg(sid, 0x11) }
		}
		0x23 {
			return if s.memory.len > 0 { s.read_memory(req) } else { neg(sid, 0x11) }
		}
		0x3D {
			return if s.memory.len > 0 { s.write_memory(req) } else { neg(sid, 0x11) }
		}
		0x31 {
			return if s.routines.len > 0 { s.routine_control(req) } else { neg(sid, 0x11) }
		}
		0x11 { // ECUReset: the diagnostic state back to power-on (a simulated ECU has no core to restart)
			if req.len < 2 {
				return neg(sid, 0x13)
			}
			if req[1] < 1 || req[1] > 3 {
				return neg(sid, 0x12)
			}
			if req.len != 2 {
				return neg(sid, 0x13)
			}
			s.session = 1
			s.unlocked = 0
			s.sec_seed = []u8{}
			s.return_io_control()
			return [u8(0x51), req[1]]
		}
		else {
			return neg(sid, 0x11) // serviceNotSupported
		}
	}
}

// serve answers requests on a channel until `stop` is signalled. No duration: a server that
// lived for a fixed number of milliseconds was a test synchronised by the clock -- on a machine
// busy enough, the client's exchanges outlasted it and its last replies came from nobody
// (#191). And no exit on a receive error: a timeout is a poll, and a malformed or stale frame
// is the tester's problem, not a reason for the ECU to leave -- which is also what the two
// production loops that do this job do (cmd/script/run.v, cmd/blobly_net/workers.v), and what
// keeps this free of any one channel's spelling of "timeout". The GUI drives its own loop on
// its own thread; this one is for a spawned server whose owner says when it is done.
// `stop` is checked between requests, so the server leaves within one receive poll; give each
// server its own, cap 1, and signalling it never blocks (closing it works too). It is read
// without being taken, so a software channel's segmented answer can ask it as well and abandon
// the transfer rather than finish it (#347).
pub fn (mut s Server) serve(mut ch isotp.Channel, stop chan bool) {
	stopped := fn [stop] () bool {
		return stop.len > 0 || stop.closed
	}
	// installed for this serve only: the caller's own hook is put back on the way out
	mut prev := stopped
	if mut ch is isotp.SoftChannel {
		prev = ch.stop_requested
		ch.stop_requested = stopped
	}
	for {
		if stopped() {
			if mut ch is isotp.SoftChannel {
				ch.stop_requested = prev
			}
			// taken, as the select this replaced took it, so `stop` can serve again
			select {
				_ := <-stop {}
				else {}
			}
			return
		}
		req := ch.recv(50) or {
			s.idle()
			continue
		}
		resp := s.handle(req)
		if resp.len > 0 {
			ch.send(resp) or {}
		}
	}
}

// answer_dtc answers the fault memory's services: 0x19 01/02/0A (count, by status mask, all) and
// 03/04/06 (snapshots, extended data), 0x85 (acknowledged) and 0x14 (a clear — which empties the
// fixture's table, and puts a described server's DTCs back to their power-on status, since its
// faults are declared and stay).
fn (mut s Server) answer_dtc(req []u8) []u8 {
	sid := req[0]
	match sid {
		0x19 { // ReadDTCInformation: 0x01 count, 0x02 by status mask, 0x0A supported
			sub := if req.len > 1 { req[1] } else { u8(0) }
			if sub == 0x03 || sub == 0x04 || sub == 0x06 {
				return s.dtc_records(req)
			}
			if sub != 0x01 && sub != 0x02 && sub != 0x0A {
				return neg(sid, 0x12) // subFunctionNotSupported (bit 7 too: 0x19 has no suppress)
			}
			if req.len != if sub == 0x0A { 2 } else { 3 } {
				return neg(sid, 0x13) // incorrectMessageLengthOrInvalidFormat
			}
			if sub == 0x0A { // reportSupportedDTC: every DTC, whole status
				mut all := [u8(0x59), 0x0A, s.avail]
				for d in s.dtcs {
					all << [u8((d.code >> 16) & 0xFF), u8((d.code >> 8) & 0xFF), u8(d.code & 0xFF), d.status]
				}
				return all
			}
			mask := req[2] & s.avail
			if sub == 0x01 { // reportNumberOfDTCByStatusMask
				n := s.dtcs.filter(it.status & mask != 0).len
				return [u8(0x59), 0x01, s.avail, 0x01, u8(n >> 8), u8(n)]
			}
			// [0x59, 0x02, statusAvailabilityMask, {DTC hi/mid/lo, status}...]
			mut resp := [u8(0x59), 0x02, s.avail]
			for d in s.dtcs {
				if d.status & mask == 0 {
					continue // the tester asked for a status this fault does not have
				}
				resp << u8((d.code >> 16) & 0xFF)
				resp << u8((d.code >> 8) & 0xFF)
				resp << u8(d.code & 0xFF)
				resp << d.status
			}
			return resp
		}
		0x85 { // ControlDTCSetting: 0x01 on, 0x02 off
			if req.len < 2 {
				return neg(sid, 0x13)
			}
			if req[1] != 0x01 && req[1] != 0x02 {
				return neg(sid, 0x12)
			}
			return [u8(0xC5), req[1]]
		}
		0x14 { // ClearDiagnosticInformation: a group (0xFFFFFF = all) or one DTC
			if req.len != 4 {
				return neg(sid, 0x13)
			}
			group := u32(req[1]) << 16 | u32(req[2]) << 8 | u32(req[3])
			if s.described {
				return s.clear_described(group)
			}
			if group == 0xFFFFFF {
				s.dtcs.clear()
			} else if s.dtcs.any(it.code == group) {
				s.dtcs = s.dtcs.filter(it.code != group)
			} else {
				return neg(sid, 0x31)
			}
			return [u8(0x54)]
		}
		else {
			return neg(sid, 0x11)
		}
	}
}

fn neg(sid u8, nrc u8) []u8 {
	return [u8(negative_response_sid), sid, nrc]
}

// take_snapshots captures every DTC's snapshot DIDs from the table as it stands; a DID the
// table does not hold has nothing to capture and is left out.
fn (mut s Server) take_snapshots() {
	for d in s.dtcs {
		mut vals := map[u16][]u8{}
		for id in d.snapshot {
			if v := s.dids[id] {
				vals[id] = v.clone()
			}
		}
		s.snap_vals[d.code] = vals.clone()
	}
	s.snap_taken = true
}

// dtc_records answers 0x19 03 / 04 / 06 the way blobly_emb's fault memory does: one snapshot
// record (0x01) per DTC that has one, extended data records 0x01 .. 0x03, 0xFF for all, an unknown
// DTC or record number out of range.
fn (mut s Server) dtc_records(req []u8) []u8 {
	sub := req[1]
	if sub == 0x03 {
		if req.len != 2 {
			return neg(0x19, 0x13)
		}
		mut out := [u8(0x59), 0x03]
		for d in s.dtcs {
			if (s.snap_vals[d.code] or { map[u16][]u8{} }).len > 0 {
				out << [u8(d.code >> 16), u8(d.code >> 8), u8(d.code), 0x01]
			}
		}
		return out
	}
	if req.len != 6 {
		return neg(0x19, 0x13)
	}
	code := u32(req[2]) << 16 | u32(req[3]) << 8 | u32(req[4])
	rec := req[5]
	mut found := -1
	for i, d in s.dtcs {
		if d.code == code {
			found = i
		}
	}
	if found < 0 {
		return neg(0x19, 0x31)
	}
	d := s.dtcs[found]
	mut out := [u8(0x59), sub, req[2], req[3], req[4], d.status]
	if sub == 0x04 {
		if rec != 0x01 && rec != 0xFF {
			return neg(0x19, 0x31)
		}
		// the values captured, in the order the DTC lists its DIDs
		vals := (s.snap_vals[d.code] or { map[u16][]u8{} }).clone()
		snap := d.snapshot.filter(it in vals)
		if snap.len > 0 {
			// a count that does not fit one byte is sent as 0, "not stated": the DIDs run to the end
			out << [u8(0x01), if snap.len > 255 { u8(0) } else { u8(snap.len) }]
			for id in snap {
				out << [u8(id >> 8), u8(id)]
				out << vals[id]
			}
		}
		return out
	}
	if rec != 0xFF && (rec < 1 || rec > 3) {
		return neg(0x19, 0x31)
	}
	if rec == 0xFF || rec == 1 {
		out << [u8(0x01), u8(d.occurrence >> 8), u8(d.occurrence)]
	}
	if rec == 0xFF || rec == 2 {
		out << [u8(0x02), d.aging]
	}
	if rec == 0xFF || rec == 3 {
		out << [u8(0x03), d.failed_cycles]
	}
	return out
}

// Which ids a database does not define carry ISO-TP — diagnostics, as a rule — so a replay's
// report can say so before a run plays a recorded tester and recorded answers beside the live ECU
// (#734). A recording does not say what a frame is, so this reads the frames: an id is ISO-TP
// when every frame on it is a well-formed ISO-TP frame and one of them shows what only ISO-TP
// does — a First Frame followed by its first Consecutive Frame, a Flow Control, or a Single Frame
// carrying a diagnostic service. Cyclic signal data breaks the framing within a few frames.
module player

import blobly.isotp
import blobly.j1939
import blobly.transport

// IsotpFound is what a recording's frames showed: the ids that carry ISO-TP and the pairs of
// them seen answering each other (a request and its answer, a First Frame and its Flow Control),
// each a width-bearing label (`0x7E0`, `0x18DA00F1`), and the ids as `withhold:` entries.
pub struct IsotpFound {
pub:
	ids    []string
	pairs  []string // `0x7E0 / 0x7E8`, the lower id first
	ranges []IdRange
}

struct SpotId {
mut:
	bad     bool // a frame on the id that is not ISO-TP
	service bool // a Single or First Frame carrying a diagnostic service or its answer
	ff      bool // a First Frame waiting for its first Consecutive Frame
	multi   bool // a First Frame followed by its first Consecutive Frame
	fc      bool // a Flow Control
}

// IsotpSpot reads one bus's frames, in recorded order, for ISO-TP.
pub struct IsotpSpot {
mut:
	ids map[u64]SpotId
	// the last request seen and the last First Frame, which an answer on another id pairs with
	req     u64
	req_sid u8
	req_t   f64 = -1
	ff      u64
	ff_t    f64 = -1
	pairs   map[u64]bool // the lower key << 32 | the higher
}

// a diagnostic answer comes within P2*, the longest a server may take (5 s); a Flow Control
// within N_Bs (1 s)
const spot_answer_s = 5.0
const spot_fc_s = 1.0

// add reads frame `f`, recorded at `t_s`. A remote frame and J1939's own transport protocol are
// not ISO-TP and are left alone.
pub fn (mut s IsotpSpot) add(f transport.CanFrame, t_s f64) {
	if f.rtr {
		return
	}
	if f.extended && j1939.pgn(f.id) in [j1939.pgn_tp_cm, j1939.pgn_tp_dt] {
		return
	}
	k := key(f.id, f.extended)
	mut st := s.ids[k] or { SpotId{} }
	defer {
		s.ids[k] = st
	}
	if st.bad {
		return
	}
	if f.data.len == 0 {
		st.bad = true
		return
	}
	match f.data[0] >> 4 {
		0 {
			pl := isotp.single_frame(f.data) or {
				st.bad = true
				return
			}
			if pl.len > 0 && s.service(k, pl, t_s) {
				st.service = true
			}
		}
		1 {
			n, at := isotp.first_frame_length(f.data) or {
				st.bad = true
				return
			}
			if n <= 7 || at >= f.data.len {
				st.bad = true
				return
			}
			st.ff = true
			s.ff = k
			s.ff_t = t_s
			if s.service(k, f.data[at..], t_s) {
				st.service = true
			}
		}
		2 {
			if f.data.len < 2 {
				st.bad = true
				return
			}
			if st.ff && f.data[0] & 0x0F == 1 {
				st.multi = true
			}
			st.ff = false
		}
		3 {
			isotp.parse_flow_control(f.data) or {
				st.bad = true
				return
			}
			st.fc = true
			if s.ff_t >= 0 && s.ff != k && t_s - s.ff_t <= spot_fc_s {
				s.pair(s.ff, k)
			}
		}
		else {
			st.bad = true
		}
	}
}

// service notes a message's first bytes `pl` on id `k`: a request is remembered, an answer to the
// last one on another id pairs the two. True for either.
fn (mut s IsotpSpot) service(k u64, pl []u8, t_s f64) bool {
	sid := pl[0]
	if is_request_sid(sid) {
		s.req = k
		s.req_sid = sid
		s.req_t = t_s
		return true
	}
	asked := if sid == 0x7F {
		if pl.len < 2 {
			return false
		}
		pl[1]
	} else {
		sid - 0x40
	}
	if sid != 0x7F && (sid < 0x40 || !is_request_sid(asked)) {
		return false
	}
	if s.req_t >= 0 && s.req != k && s.req_sid == asked && t_s - s.req_t <= spot_answer_s {
		s.pair(s.req, k)
	}
	return true
}

// pair notes that ids `a` and `b` answered each other, whichever asked.
fn (mut s IsotpSpot) pair(a u64, b u64) {
	s.pairs[if a < b { (a << 32) | b } else { (b << 32) | a }] = true
}

// is_request_sid says whether `sid` opens a UDS (ISO 14229) or OBD (SAE J1979) request.
pub fn is_request_sid(sid u8) bool {
	return (sid >= 0x01 && sid <= 0x0A) || sid in [u8(0x10), 0x11, 0x14, 0x19, 0x22, 0x23, 0x24,
		0x27, 0x28, 0x29, 0x2A, 0x2C, 0x2E, 0x2F, 0x31, 0x34, 0x35, 0x36, 0x37, 0x38, 0x3D, 0x3E,
		0x83, 0x84, 0x85, 0x86, 0x87]
}

// found is what the frames read so far showed.
pub fn (s &IsotpSpot) found() IsotpFound {
	mut keys := []u64{}
	mut spotted := map[u64]bool{}
	for k, st in s.ids {
		if !st.bad && (st.service || st.multi || st.fc) {
			keys << k
			spotted[k] = true
		}
	}
	keys.sort()
	mut pairs := []u64{}
	for p, _ in s.pairs {
		if (p >> 32) in spotted && (p & 0xFFFFFFFF) in spotted {
			pairs << p
		}
	}
	pairs.sort()
	return IsotpFound{
		ids:    keys.map(id_label(u32(it >> 1), it & 1 == 1))
		pairs:  pairs.map('${id_label(u32(it >> 33), (it >> 32) & 1 == 1)} / ${id_label(u32((it & 0xFFFFFFFF) >> 1),
			it & 1 == 1)}')
		ranges: keys.map(IdRange{u32(it >> 1), u32(it >> 1)})
	}
}

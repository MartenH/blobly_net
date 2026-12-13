module cyclerule

// Held is what a group of the grouped trace keeps of its frames once they leave the trace ring:
// its last accepted frames, the cycle measured over all of them, and whether a frame was refused
// since the last of them left. `T` is the trace's row: it has `seq` (its identity), `t_ms`,
// `run`, `imported`, and the verdicts `refused` and `missed`.
//
// Three accepted frames are kept though two are shown, so a refusal that comes after its frame
// left the ring (a send stalled while the ring turned over) can take the frame out and still show
// the two before it.
pub struct Held[T] {
pub mut:
	n       int // accepted frames held, newest first in last, prev, before
	last    T
	prev    T
	before  T
	cyc     Window
	refused bool // a frame refused since the newest accepted one
	// the newest refused frame of a group with no accepted frame held (n == 0); the grouped view
	// shows that, else `last` and with n > 1 `prev` before it
	refused_row T
	has_refused bool
mut:
	cyc_was  Window // cyc before `last` was measured
	can_undo bool   // cyc_was is that
}

// retire takes frame `r` as it leaves the ring, and answers the seq of a frame no longer held. A
// refused frame was never on the wire: it marks the group and changes nothing it measured.
pub fn (mut h Held[T]) retire(r T) ?u64 {
	if r.refused {
		h.refused = true
		if h.n == 0 {
			h.refused_row = r
			h.has_refused = true
		}
		return none
	}
	new_run := h.n > 0 && (h.last.run != r.run || h.last.imported != r.imported)
	h.cyc_was = h.cyc
	h.can_undo = true
	h.cyc = step(h.cyc, r.t_ms, new_run)
	mut gone := ?u64(none)
	if h.n == 3 {
		gone = h.before.seq
	}
	h.before = h.prev
	h.prev = h.last
	h.last = r
	if h.n < 3 {
		h.n++
	}
	h.refused = false
	return gone
}

// mark gives a verdict that came after its frame left the ring: no echo (`refused` false), or the
// driver's refusal, which marks the group and takes the frame out — out of the cycle too where it
// is the newest and the one measured last. Answers the seq of a frame no longer held.
pub fn (mut h Held[T]) mark(seq u64, refused bool) ?u64 {
	if !refused {
		if h.n >= 1 && h.last.seq == seq {
			h.last.missed = true
		} else if h.n >= 2 && h.prev.seq == seq {
			h.prev.missed = true
		} else if h.n >= 3 && h.before.seq == seq {
			h.before.missed = true
		}
		return none
	}
	if h.n >= 1 && h.last.seq == seq {
		h.refused = true
		if h.can_undo {
			h.cyc = h.cyc_was
			h.can_undo = false
		}
		if h.n == 1 {
			h.refused_row = h.last
			h.refused_row.refused = true
			h.has_refused = true
		}
		h.last = h.prev
		h.prev = h.before
		h.before = T{}
		h.n--
		return seq
	}
	if h.n >= 2 && h.prev.seq == seq {
		h.refused = true
		h.prev = h.before
		h.before = T{}
		h.n--
		return seq
	}
	if h.n >= 3 && h.before.seq == seq {
		h.refused = true
		h.before = T{}
		h.n--
		return seq
	}
	return none
}

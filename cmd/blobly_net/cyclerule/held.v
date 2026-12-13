module cyclerule

// Held is what a group of the grouped trace keeps of its frames once they leave the trace ring:
// its last accepted frames, the cycle measured over all of them, and the newest frame refused
// since the last of them. `T` is the trace's row: it has `seq` (its identity), `t_ms`,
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
	// a frame was refused since the newest accepted one: `refused_row`, the newest such. The
	// grouped view shows `prev` (n > 1), `last` (n > 0), then that.
	refused     bool
	refused_row T
mut:
	cyc_was  Window // cyc before `last` was measured
	can_undo bool   // cyc_was is that
}

// retire takes frame `r` as it leaves the ring, and answers the seq of a frame no longer held. A
// refused frame was never on the wire: it marks the group and changes nothing it measured.
pub fn (mut h Held[T]) retire(r T) ?u64 {
	if r.refused {
		h.refused = true
		h.refused_row = r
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
// driver's refusal, which marks the group and takes the frame out of what is shown and measured.
// Answers the seq of a frame no longer held.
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
		h.refuse(h.last)
		if h.can_undo {
			h.cyc = h.cyc_was
			h.can_undo = false
		} else if h.n >= 2 {
			h.cyc = without_newest(h.cyc, h.prev.t_ms)
		}
		h.last = h.prev
		h.prev = h.before
		h.before = T{}
		h.n--
		return seq
	}
	if h.n >= 2 && h.prev.seq == seq {
		h.refuse(h.prev)
		h.cyc = without(h.cyc, h.prev.t_ms, h.last.t_ms)
		// cyc_was ends at prev: undoable still where what it measured before prev is known
		if h.can_undo {
			if h.n >= 3 || h.cyc_was.count < 2 {
				h.cyc_was = without_newest(h.cyc_was, h.before.t_ms)
			} else {
				h.can_undo = false
			}
		}
		h.prev = h.before
		h.before = T{}
		h.n--
		return seq
	}
	if h.n >= 3 && h.before.seq == seq {
		h.refuse(h.before)
		h.cyc = without(h.cyc, h.before.t_ms, h.prev.t_ms)
		if h.can_undo {
			h.cyc_was = without(h.cyc_was, h.before.t_ms, h.prev.t_ms)
		}
		h.before = T{}
		h.n--
		return seq
	}
	return none
}

// refuse takes held frame `r`, refused late, as the group's refused frame unless a newer one is.
fn (mut h Held[T]) refuse(r T) {
	if !h.refused || r.seq > h.refused_row.seq {
		h.refused_row = r
		h.refused_row.refused = true
	}
	h.refused = true
}

// without is window `w` less a frame at `t` that is not its newest, `newer_t` the frame after it;
// a frame outside the window (before a restart) leaves it as it is.
fn without(w Window, t f64, newer_t f64) Window {
	if w.count < 2 || t < w.first_t || t >= w.last_t {
		return w
	}
	if t == w.first_t {
		return Window{newer_t, w.last_t, w.count - 1, 0}
	}
	return Window{w.first_t, w.last_t, w.count - 1, if w.second_t == t { 0 } else { w.second_t }}
}

// without_newest is window `w` less its newest frame, `older_t` the frame before it.
fn without_newest(w Window, older_t f64) Window {
	if w.count < 2 {
		return Window{}
	}
	n := w.count - 1
	return Window{w.first_t, older_t, n, if n < 3 || w.second_t == w.last_t { 0 } else { w.second_t }}
}

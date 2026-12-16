module cyclerule

// Held is what a group of the grouped trace keeps of its frames once they leave the trace ring:
// its last accepted frames, the cycle measured over all of them, and the newest frame refused
// since the last of them. `T` is the trace's row: it has `seq` (its identity), `t_ms` and
// `stamp_d` (its time is t_ms, its cadence is measured on t_ms + stamp_d — `at`), `run`,
// `imported`, and the verdicts `refused` and `missed`.
//
// Three accepted frames are kept though two are shown, so a refusal that comes after its frame
// left the ring (a send stalled while the ring turned over) can take the frame out and still show
// the two before it — measured again from the frames still held, which the window then grows
// from.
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
	h.cyc = step(h.cyc, r.t_ms + r.stamp_d, new_run)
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
		h.last = h.prev
		h.prev = h.before
	} else if h.n >= 2 && h.prev.seq == seq {
		h.refuse(h.prev)
		h.prev = h.before
	} else if h.n >= 3 && h.before.seq == seq {
		h.refuse(h.before)
	} else {
		return none
	}
	h.before = T{}
	h.n--
	h.remeasure()
	return seq
}


// refuse takes held frame `r`, refused late, as the group's refused frame unless a newer one is.
fn (mut h Held[T]) refuse(r T) {
	if !h.refused || r.seq > h.refused_row.seq {
		h.refused_row = r
		h.refused_row.refused = true
	}
	h.refused = true
}

// remeasure measures the cycle again over the accepted frames held, oldest first.
fn (mut h Held[T]) remeasure() {
	held := [h.before, h.prev, h.last]
	mut w := Window{}
	for i in 3 - h.n .. 3 {
		r := held[i]
		new_run := w.count > 0 && (held[i - 1].run != r.run || held[i - 1].imported != r.imported)
		w = step(w, r.t_ms + r.stamp_d, new_run)
	}
	h.cyc = w
}

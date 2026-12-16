module cyclerule

struct Row {
	seq      u64
	t_ms     f64
	stamp_d  f64
	run      u64
	imported bool
	data     int
mut:
	refused bool
	missed  bool
}

// shown is what the grouped view shows of `h`, oldest first (held_rows).
fn (h &Held[Row]) shown() []Row {
	mut s := match h.n {
		0 { []Row{} }
		1 { [h.last] }
		else { [h.prev, h.last] }
	}
	if h.refused {
		s << h.refused_row
	}
	return s
}

fn row(seq u64, t f64) Row {
	return Row{
		seq:  seq
		t_ms: t
		data: int(seq)
	}
}

fn test_the_last_two_accepted_frames_are_shown_and_every_one_measured() {
	mut h := Held[Row]{}
	for i in 0 .. 10 {
		h.retire(row(u64(i), f64(i) * 100))
	}
	s := h.shown()
	assert s.map(it.seq) == [u64(8), 9]
	assert cycle_ms(h.cyc)? == 100.0
}

fn test_retire_answers_the_frame_no_longer_held() {
	mut h := Held[Row]{}
	assert h.retire(row(0, 0)) == none
	assert h.retire(row(1, 10)) == none
	assert h.retire(row(2, 20)) == none
	assert h.retire(row(3, 30))? == 0
	assert h.retire(row(4, 40))? == 1
}

fn test_a_refused_frame_marks_the_group_until_an_accepted_one() {
	mut h := Held[Row]{}
	h.retire(row(0, 0))
	h.retire(row(1, 100))
	h.retire(Row{ ...row(2, 200), refused: true })
	assert h.refused
	assert h.shown().map(it.seq) == [u64(0), 1, 2]
	assert cycle_ms(h.cyc)? == 100.0
	h.retire(row(3, 300))
	assert !h.refused
	assert h.shown().map(it.seq) == [u64(1), 3]
	assert cycle_ms(h.cyc)? == 150.0
}

fn test_a_group_of_refused_frames_shows_the_newest() {
	mut h := Held[Row]{}
	h.retire(Row{ ...row(0, 0), refused: true })
	h.retire(Row{ ...row(1, 10), refused: true })
	s := h.shown()
	assert s.len == 1 && s[0].seq == 1 && s[0].refused
}

fn test_a_late_refusal_takes_the_newest_out_and_restores_the_two_before() {
	mut h := Held[Row]{}
	h.retire(row(0, 0))
	h.retire(row(1, 100))
	h.retire(row(2, 200))
	h.retire(row(3, 250)) // the stalled send, refused after it left the ring
	assert h.mark(3, true)? == 3
	assert h.refused
	assert h.shown().map(it.seq) == [u64(1), 2, 3]
	assert cycle_ms(h.cyc)? == 100.0
	h.retire(row(4, 300))
	assert h.shown().map(it.seq) == [u64(2), 4]
	assert cycle_ms(h.cyc)? == 100.0
}

fn test_a_late_refusal_of_an_older_frame_keeps_the_newest() {
	mut h := Held[Row]{}
	h.retire(row(0, 0))
	h.retire(row(1, 100))
	h.retire(row(2, 200))
	assert h.mark(1, true)? == 1
	assert h.shown().map(it.seq) == [u64(0), 2, 1]
	assert h.shown()[2].refused
	assert h.mark(7, true) == none // not held
}

fn test_a_late_refusal_of_the_only_frame_shows_it_refused() {
	mut h := Held[Row]{}
	h.retire(row(5, 0))
	h.mark(5, true)
	s := h.shown()
	assert h.n == 0 && s.len == 1 && s[0].seq == 5 && s[0].refused
	assert cycle_ms(h.cyc) == none
}

fn test_a_missed_echo_marks_its_held_frame() {
	mut h := Held[Row]{}
	h.retire(row(0, 0))
	h.retire(row(1, 100))
	assert h.mark(0, false) == none
	s := h.shown()
	assert s[0].missed && !s[1].missed
	assert !h.refused
}

fn test_a_new_run_restarts_the_cycle() {
	mut h := Held[Row]{}
	h.retire(row(0, 0))
	h.retire(row(1, 100))
	h.retire(Row{ ...row(2, 5000), run: 2 })
	assert h.cyc.count == 1
}

fn test_a_late_refusal_of_an_older_frame_leaves_its_interval_out() {
	mut h := Held[Row]{}
	h.retire(row(0, 0))
	h.retire(row(1, 100))
	h.retire(row(2, 200))
	h.mark(1, true)
	assert h.cyc.count == 2
	assert cycle_ms(h.cyc)? == 200.0
	// the newest refused too: one accepted frame is left, and nothing to measure
	h.mark(2, true)
	assert h.cyc.count == 1
	assert cycle_ms(h.cyc) == none
}

fn test_a_late_refusal_of_the_first_measured_frame_moves_the_window() {
	mut h := Held[Row]{}
	h.retire(row(0, 0))
	h.retire(row(1, 100))
	h.retire(row(2, 300))
	h.mark(0, true)
	assert h.cyc.first_t == 100.0
	assert cycle_ms(h.cyc)? == 200.0
	h.mark(2, true)
	assert h.cyc.count == 1
}

fn test_two_late_refusals_of_the_newest_each_take_one_frame_out() {
	mut h := Held[Row]{}
	for i in 0 .. 4 {
		h.retire(row(u64(i), f64(i) * 100))
	}
	h.mark(3, true)
	h.mark(2, true)
	assert h.shown().map(it.seq) == [u64(1), 3]
	assert h.cyc.count == 1
	h.retire(row(4, 400))
	assert cycle_ms(h.cyc)? == 300.0
}

fn test_every_held_frame_refused_late_leaves_nothing_measured() {
	mut h := Held[Row]{}
	h.retire(row(0, 0))
	h.retire(row(1, 100))
	h.retire(row(2, 200))
	h.mark(2, true)
	h.mark(1, true)
	h.mark(0, true)
	assert h.n == 0 && h.cyc.count == 0
	h.retire(row(3, 300))
	assert cycle_ms(h.cyc) == none
}

fn test_a_late_refusal_is_measured_by_frame_not_by_stamp() {
	mut h := Held[Row]{}
	h.retire(row(0, 0))
	h.retire(row(1, 100))
	h.retire(row(2, 100))
	h.mark(1, true)
	assert cycle_ms(h.cyc)? == 100.0
	mut g := Held[Row]{}
	g.retire(row(0, 0))
	g.retire(row(1, 0))
	g.retire(row(2, 100))
	g.mark(1, true)
	assert cycle_ms(g.cyc)? == 100.0
}

fn test_a_late_refusal_that_uncovers_a_gap_restarts_after_it() {
	mut h := Held[Row]{}
	for i, t in [0.0, 100, 600, 700] {
		h.retire(row(u64(i), t))
	}
	h.mark(1, true)
	assert cycle_ms(h.cyc)? == 100.0
}

fn srow(seq u64, t f64, d f64) Row {
	return Row{
		seq:     seq
		t_ms:    t
		stamp_d: d
		data:    int(seq)
	}
}

// A row is placed by t_ms and its cadence is measured on t_ms + stamp_d (#149): placements a
// moving estimate put 96 and 97 ms apart are frames 100 ms apart on the wire, and the cycle says so
// — retired, and measured again once a late refusal takes a frame out.
fn test_the_cycle_is_measured_on_the_steady_time() {
	mut h := Held[Row]{}
	h.retire(srow(0, 0, 0))
	h.retire(srow(1, 100, 0))
	h.retire(srow(2, 200, 0))
	h.retire(srow(3, 296, 4))
	assert cycle_ms(h.cyc) or { 0 } == 100
	mut g := Held[Row]{}
	g.retire(srow(0, 0, 0))
	g.retire(srow(1, 97, 3))
	g.retire(srow(2, 200, 0))
	g.retire(srow(3, 300, 0))
	g.mark(3, true) or { panic('not held') }
	assert cycle_ms(g.cyc) or { 0 } == 100
}

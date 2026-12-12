module restbus

import math

// gaps_of files `n` gaps of `ms`, every `wobble`-th one a tenth longer and the next a tenth
// shorter, as a busy bus delays a frame and the next catches up.
fn gaps_of(ms f64, n int, wobble int) Intervals {
	mut iv := Intervals{}
	for i in 0 .. n {
		d := if wobble > 0 && i % wobble == 0 {
			1.1
		} else if wobble > 0 && i % wobble == 1 {
			0.9
		} else {
			1.0
		}
		iv.add(ms * d / 1000)
	}
	return iv
}

fn test_a_steady_message_reads_its_period_as_measured() {
	t := gaps_of(20, 500, 0).timing()
	assert t.gaps == 500
	assert math.abs(t.period_ms - 20) < 1e-9, 'a bucket answers with the mean of its gaps: ${t.period_ms}'
	assert t.steady()
	jittered := gaps_of(10, 1000, 7).timing()
	assert math.abs(jittered.period_ms - 10) < 0.2
	assert jittered.steady()
}

fn test_a_message_sent_only_while_active_is_still_steady() {
	mut iv := gaps_of(10, 400, 0)
	for _ in 0 .. 8 {
		iv.add(3.0)
	}
	t := iv.timing()
	assert t.steady(), 'eight pauses among four hundred gaps'
	assert math.abs(t.period_ms - 10) < 1e-9
}

fn test_a_burst_now_and_then_is_steady_and_not_sent_on_a_cycle() {
	// thirty frames a millisecond apart, every half second, for ten seconds
	mut iv := Intervals{}
	for _ in 0 .. 20 {
		for _ in 0 .. 29 {
			iv.add(0.001)
		}
		iv.add(0.471)
	}
	t := iv.timing()
	assert t.steady() && math.abs(t.period_ms - 1) < 1e-9
	assert math.abs(t.on_ms - 580) < 1e-6, 'the time it came a millisecond apart: ${t.on_ms}'
	assert !t.periodic(10.0), 'at its period for a seventeenth of the recording'
	assert fit_of(0, t, 10.0) == .sporadic
	// a 45 ms message from a 10 ms task comes 40 and 50 ms apart by turns: all of it is its period
	mut turns := Intervals{}
	for i in 0 .. 200 {
		turns.add(if i % 2 == 0 { 0.04 } else { 0.05 })
	}
	by_turns := turns.timing()
	assert by_turns.steady() && math.abs(by_turns.period_ms - 45) < 1e-9
	assert math.abs(by_turns.on_ms - 9000) < 1e-6 && by_turns.periodic(10.5)
	// a message on its cycle from four seconds into a ten-second recording is on a cycle
	late := gaps_of(100, 60, 0).timing()
	assert late.periodic(10.0) && !late.periodic(13.0)
}

fn test_gaps_all_over_are_not_a_period() {
	mut iv := Intervals{}
	for i in 0 .. 60 {
		iv.add(0.004 * f64(1 + (i * 37) % 23))
	}
	assert !iv.timing().steady()
	few := gaps_of(50, steady_gaps - 1, 0).timing()
	assert !few.steady(), 'too few gaps to call it a period'
}

fn test_a_gap_below_zero_and_one_past_either_end_of_the_scale() {
	mut iv := Intervals{}
	iv.add(-0.5)
	iv.add(math.nan())
	iv.add(math.inf(1))
	assert iv.timing().gaps == 0
	iv.add(0.000001)
	iv.add(5000.0)
	t := iv.timing()
	assert t.gaps == 2
	assert t.high_ms == 5000000.0, 'the last bucket still answers with what it holds'
}

fn test_a_period_is_above_zero_and_inside_the_scale() {
	mut burst := Intervals{}
	for _ in 0 .. 10 {
		burst.add(0.0)
	}
	assert !burst.timing().steady(), 'frames of one timestamp have no period'
	mut slow := Intervals{}
	for i in 0 .. 10 {
		slow.add(if i % 2 == 0 { 200.0 } else { 2000.0 })
	}
	assert !slow.timing().steady(), 'the last bucket holds every longer gap alike'
}

fn test_fit_compares_the_cycle_sent_with_the_one_recorded() {
	at_20 := gaps_of(20, 100, 0).timing()
	assert fit_of(20, at_20, 2.0) == .right
	assert fit_of(23, at_20, 2.0) == .right, 'within a fifth of the cycle'
	assert fit_of(100, at_20, 2.0) == .differs
	assert fit_of(10, at_20, 2.0) == .differs
	assert fit_of(1000, Timing{}, 2.0) == .unjudged, 'one frame has no gap'
	assert fit_of(0, at_20, 2.0) == .periodic
	assert fit_of(0, Timing{}, 2.0) == .sporadic
	assert Fit.right.sent() && Fit.differs.sent() && Fit.unjudged.sent()
	assert !Fit.periodic.sent() && !Fit.sporadic.sent()
}

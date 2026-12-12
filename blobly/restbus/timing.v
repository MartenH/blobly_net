// restbus — a rest bus built from the databases and a recording (docs/rest_bus_design.md).
// This file: how often a message came, read from the gaps between its frames.
module restbus

import math

// The gaps are kept as a HISTOGRAM, not a list: a recording may be hours long and a list per
// message grows with it. The buckets are on a log scale, eight to an octave from 50 µs to past
// 100 s, and each holds how many gaps fell in it and their sum — so a bucket answers with the
// MEAN of what it holds, and a steady message's period comes out as measured, not as a bucket's
// edge.
const per_octave = 8
const shortest_s = 50e-6
const bucket_count = 168

// Intervals is the gaps between successive frames of one message.
pub struct Intervals {
mut:
	count [bucket_count]u64
	sum   [bucket_count]f64
	n     u64
}

fn bucket_of(gap_s f64) int {
	if gap_s <= shortest_s {
		return 0
	}
	b := int(math.log2(gap_s / shortest_s) * per_octave)
	return if b >= bucket_count { bucket_count - 1 } else { b }
}

// add files one gap, in seconds. A gap below zero is a clock that ran backwards, and one that
// is no number a timestamp that was none: neither is a gap.
pub fn (mut iv Intervals) add(gap_s f64) {
	if !(gap_s >= 0) || math.is_inf(gap_s, 1) {
		return
	}
	b := bucket_of(gap_s)
	iv.count[b]++
	iv.sum[b] += gap_s
	iv.n++
}

// bucket_at is the bucket holding the gap at quantile `q` (0..1) of the gaps in order.
fn (iv &Intervals) bucket_at(q f64) int {
	want := u64(q * f64(iv.n - 1) + 0.5) + 1
	mut seen := u64(0)
	for b in 0 .. bucket_count {
		seen += iv.count[b]
		if seen >= want {
			return b
		}
	}
	return bucket_count - 1
}

// mean_ms is the mean of the gaps in buckets lo..hi, in milliseconds; 0 where they hold none.
fn (iv &Intervals) mean_ms(lo int, hi int) f64 {
	mut n := u64(0)
	mut sum := 0.0
	for b in lo .. hi + 1 {
		if b >= 0 && b < bucket_count {
			n += iv.count[b]
			sum += iv.sum[b]
		}
	}
	return if n == 0 { 0.0 } else { sum * 1000 / f64(n) }
}

// sum_ms is the gaps in buckets lo..hi added up, in milliseconds.
fn (iv &Intervals) sum_ms(lo int, hi int) f64 {
	mut sum := 0.0
	for b in lo .. hi + 1 {
		if b >= 0 && b < bucket_count {
			sum += iv.sum[b]
		}
	}
	return sum * 1000
}

// Timing is how often a message came.
pub struct Timing {
pub:
	gaps      u64 // the gaps measured: one fewer than its frames
	period_ms f64 // the typical gap: the mean of the gaps within a quarter of the median one
	on_ms     f64 // how long it came at that gap: those gaps added up
	low_ms    f64 // a tenth of the gaps are shorter than this
	high_ms   f64 // a tenth of the gaps are longer than this
	// the long gaps lie past the last bucket, which holds every length from there on: their
	// spread is not measured
	open bool
}

// timing reads the gaps filed so far.
pub fn (iv &Intervals) timing() Timing {
	if iv.n == 0 {
		return Timing{}
	}
	mid := iv.bucket_at(0.5)
	lo := iv.bucket_at(0.1)
	hi := iv.bucket_at(0.9)
	// the gaps within a quarter of the median one: a 45 ms message from a 10 ms task comes 40 and
	// 50 ms apart by turns, and its period is their mean
	median := iv.mean_ms(mid - 1, mid + 1)
	from := bucket_of(0.75 * median / 1000)
	to := bucket_of(1.25 * median / 1000)
	return Timing{
		gaps:      iv.n
		period_ms: iv.mean_ms(from, to)
		on_ms:     iv.sum_ms(from, to)
		low_ms:    iv.mean_ms(lo, lo)
		high_ms:   iv.mean_ms(hi, hi)
		open:      hi == bucket_count - 1
	}
}

// steady_gaps is the fewest gaps a message is called periodic on.
pub const steady_gaps = 4

// steady is whether the message came on a period: eight gaps in ten within a quarter of the
// typical one, which is above zero and measured. A message sent on its period only while
// something is active still reads steady, its pauses being the few long gaps.
pub fn (t Timing) steady() bool {
	return t.gaps >= steady_gaps && t.period_ms > 0 && !t.open && t.low_ms >= 0.75 * t.period_ms
		&& t.high_ms <= 1.25 * t.period_ms
}

// presence is the share of its bus's recording a message came on its period for, to be one sent
// on a cycle.
pub const presence = 0.5

// periodic is whether the message was sent on a cycle over a recording of its bus `span_s`
// seconds long: steady, and at that period for at least half of it. A burst now and then — the
// pages of a list back to back, a message repeated while something is active — is steady too,
// and sent on its period throughout would be many times the traffic recorded.
pub fn (t Timing) periodic(span_s f64) bool {
	return t.steady() && t.on_ms >= presence * span_s * 1000
}

// Fit is how what the simulation sends of a message, from the database alone, compares with
// what a recording shows of it.
pub enum Fit {
	right    // sent on the database's cycle, which is the recorded one
	differs  // sent on the database's cycle; the recording shows another
	unjudged // sent on the database's cycle; recorded once, so there is no gap to compare
	periodic // never sent, the database giving it no cycle to send on; periodic in the recording
	sporadic // never sent, the database giving it no cycle to send on; not periodic in the recording
}

// cycle_tolerance is how far a recorded period may lie from the database's cycle and be it.
pub const cycle_tolerance = 0.2

// fit_of compares the cycle the simulation sends a message on (candb.Message.cyclic_period, 0
// for none) with how it came in a recording of its bus `span_s` seconds long.
pub fn fit_of(cycle_ms int, t Timing, span_s f64) Fit {
	if cycle_ms <= 0 {
		return if t.periodic(span_s) { .periodic } else { .sporadic }
	}
	if t.gaps == 0 {
		return .unjudged
	}
	off := math.abs(t.period_ms - f64(cycle_ms))
	return if off <= cycle_tolerance * f64(cycle_ms) { .right } else { .differs }
}

// sent is whether the simulation sends a message of this fit at all.
pub fn (f Fit) sent() bool {
	return f in [.right, .differs, .unjudged]
}

// words is the fit as the report says it.
pub fn (f Fit) words() string {
	return match f {
		.right { 'sends at the recorded cycle' }
		.differs { 'sends at another cycle than recorded' }
		.unjudged { 'sends on a cycle, recorded once' }
		.periodic { 'never sends, though periodic in the recording' }
		.sporadic { 'never sends, and not periodic in the recording' }
	}
}

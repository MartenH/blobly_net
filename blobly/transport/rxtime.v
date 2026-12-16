module transport

import time
import blobly.timebase

// RxClock is the process's one placement of received frames on the host's monotonic clock: the
// trace's rows and every script's frames ask it, so one frame has one time wherever it is read.
// A foreign clock's estimate is learned from every frame of its domain, whoever reads it.
struct RxClock {
mut:
	p timebase.Placer
}

__global (
	rx_clock shared RxClock
)

// received_at is when a received frame arrived, on the host's monotonic clock (time.sys_mono_now)
// in nanoseconds: its own receive stamp as timebase places it, or `host_ns`, the caller's receipt,
// where it carries none (a software bus) — so an unstamped frame's time is when THIS reader read
// it, and two readers of one such frame each have their own.
pub fn received_at(f CanFrame, host_ns i64) i64 {
	return received_times(f, host_ns).at
}

// RxTimes is a received frame's place (`at`, received_at's answer) and its STEADY time: on the
// same host timeline, but placed by its clock domain's first frame of the run, so the difference
// between two frames' steady times in one domain is exactly the difference between their raw
// stamps (timebase.Domain.steady). A cadence is measured on `steady`, a frame is placed beside
// others by `at`; for a frame with no stamp, or one on the host clock, they are one time.
pub struct RxTimes {
pub:
	at     i64
	steady i64
}

// received_times is received_at with the frame's steady time beside it, under one lock.
pub fn received_times(f CanFrame, host_ns i64) RxTimes {
	host_clock := on_host_clock(f.hw_domain)
	// placed once at ingress, the same for every reader
	if f.placed_ns != 0 {
		if f.hw_domain == '' || host_clock {
			return RxTimes{f.placed_ns, f.placed_ns}
		}
		mut st := f.placed_ns
		rlock rx_clock {
			st = rx_clock.p.steady(f.hw_domain, f.hw_ns) or { f.placed_ns }
		}
		return RxTimes{f.placed_ns, st}
	}
	if t := timebase.unestimated(f.hw_domain, f.hw_ns, host_ns, host_clock) {
		return RxTimes{t, t} // no estimate to read: no lock to take
	}
	mut at := host_ns
	mut st := host_ns
	lock rx_clock {
		at, st = rx_clock.p.place_steady(f.hw_domain, f.hw_ns, host_ns, host_clock)
	}
	return RxTimes{at, st}
}

// placed_at_ingress is a received frame with its place fixed (`placed_ns`) by the backend's own
// prompt receipt `host_ns`, before any reader has it queued: every reader then gives it that time,
// and a reader's delay never reaches the estimate.
pub fn placed_at_ingress(f CanFrame, host_ns i64) CanFrame {
	return CanFrame{
		...f
		placed_ns: received_at(f, host_ns)
	}
}

// received_now is received_at for a frame recv has just returned.
pub fn received_now(f CanFrame) i64 {
	return received_at(f, i64(time.sys_mono_now()))
}

// reset_receive_clock forgets every foreign clock's estimate: a new run opens its clocks again.
pub fn reset_receive_clock() {
	lock rx_clock {
		rx_clock.p.reset()
	}
}

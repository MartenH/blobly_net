module transport

import sync.stdatomic
import time

@[heap]
struct SlowOpenCount {
mut:
	closes i64
}

struct SlowOpenBus {
	ctl &SlowOpenCount
}

fn (mut b SlowOpenBus) send(_ CanFrame) ! {}

fn (mut b SlowOpenBus) recv(_ int) !CanFrame {
	return error('timeout')
}

fn (mut b SlowOpenBus) close() {
	stdatomic.add_i64(&b.ctl.closes, 1)
}

fn (mut b SlowOpenBus) health() BusHealth {
	return .unknown
}

fn (mut b SlowOpenBus) diagnostics() BusDiagnostics {
	return BusDiagnostics{}
}

fn (mut b SlowOpenBus) error_counters() ErrorCounters {
	return ErrorCounters{}
}

fn (mut b SlowOpenBus) reconcile_silence(_ bool) ! {}

// SlowOpening opens a SlowOpenBus after `ms` (or with `fails` set, opens nothing and says that),
// stopped once time.ticks() reaches `stop_at` (0: never). `held` is what an open holds while it
// lasts.
struct SlowOpening {
	ms      int
	ctl     &SlowOpenCount
	stop_at i64
	fails   string
	held    []u8
}

fn (o &SlowOpening) open() !Bus {
	if o.fails != '' {
		return error(o.fails)
	}
	time.sleep(o.ms * time.millisecond)
	return Bus(&SlowOpenBus{
		ctl: o.ctl
	})
}

fn (o &SlowOpening) stopped() bool {
	return o.stop_at > 0 && time.ticks() >= o.stop_at
}

// a stop ends the wait for a slow open within a poll, and the open that lands later is closed
fn test_a_stop_ends_a_slow_open_and_the_late_bus_is_closed() {
	ctl := &SlowOpenCount{}
	sw := time.new_stopwatch()
	mut why := 'opened'
	open_stoppable(&SlowOpening{
		ms:      400
		ctl:     ctl
		stop_at: time.ticks() + 50
	}) or { why = err.msg() }
	assert why == open_stopped_note, why
	assert sw.elapsed().milliseconds() < 200, 'the stop waited for the open'
	for _ in 0 .. 100 {
		if stdatomic.load_i64(&ctl.closes) > 0 {
			break
		}
		time.sleep(10 * time.millisecond)
	}
	assert stdatomic.load_i64(&ctl.closes) == 1, 'the late bus was leaked'
}

// unstopped, the open's bus and its error both come back as they were
fn test_an_unstopped_open_returns_its_bus_or_its_error() {
	ctl := &SlowOpenCount{}
	mut b := open_stoppable(&SlowOpening{
		ms:  30
		ctl: ctl
	}) or {
		assert false, 'open: ${err}'
		return
	}
	b.close()
	assert stdatomic.load_i64(&ctl.closes) == 1
	mut why := ''
	open_stoppable(&SlowOpening{
		ctl:   ctl
		fails: 'no such device'
	}) or { why = err.msg() }
	assert why == 'no such device'
}

// an interface named opens as open() does, and a stop asked first ends the wait at once
fn test_an_interface_named_opens_or_is_stopped() {
	never := fn () bool {
		return false
	}
	mut b := open_iface_stoppable('inproc:STOPPABLE_IFACE', never) or {
		assert false, 'open: ${err}'
		return
	}
	b.close()
	always := fn () bool {
		return true
	}
	mut why := 'opened'
	open_iface_stoppable('inproc:STOPPABLE_IFACE', always) or { why = err.msg() }
	assert why == open_stopped_note, why
	// unstoppable, it is open() itself, its error as open() says it
	why = ''
	open_iface_stoppable('nosuchscheme:STOPPABLE_IFACE', unsafe { nil }) or { why = err.msg() }
	mut want := ''
	open('nosuchscheme:STOPPABLE_IFACE') or { want = err.msg() }
	assert why != '' && why == want, why
}

// an open keeps nothing of what its Opening held once it is over, stopped or not
fn test_an_open_keeps_nothing_of_its_opening() {
	$if !gcboehm ? {
		println('stoppable open retention: skipped, no Boehm heap in this build')
		return
	}
	ctl := &SlowOpenCount{}
	one := fn [ctl] (stop_at i64) {
		mut b := open_stoppable(&SlowOpening{
			ctl:     ctl
			stop_at: stop_at
			held:    []u8{len: 16 * 1024}
		}) or { return }
		b.close()
	}
	for _ in 0 .. 10 {
		one(0)
	}
	gc_collect()
	before := u64(gc_memory_use())
	// half opened and closed, half stopped before the wait began, the late bus closed
	for i in 0 .. 200 {
		one(if i % 2 == 0 { i64(0) } else { i64(1) })
	}
	// every late bus closed: no open is still holding its Opening
	for _ in 0 .. 200 {
		if stdatomic.load_i64(&ctl.closes) >= 210 {
			break
		}
		time.sleep(time.millisecond)
	}
	assert stdatomic.load_i64(&ctl.closes) == 210
	gc_collect()
	grown := i64(u64(gc_memory_use()) - before)
	println('200 stoppable opens: the heap in use grew ${grown / 1024} KiB')
	// each Opening held 16 KiB: the bound keeps none of the 200
	assert grown < 1024 * 1024, '200 stoppable opens kept ${grown / 1024} KiB'
}

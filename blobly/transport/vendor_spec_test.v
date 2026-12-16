module transport

// BusyBus answers busy to its first `busy` sends (every send, below 0), then `fail` once it is
// set, else takes the frame; `tries` counts every send.
struct BusyBus {
mut:
	busy  int
	fail  string
	tries int
}

fn (mut b BusyBus) send(f CanFrame) ! {
	b.tries++
	if b.busy < 0 || b.tries <= b.busy {
		return busy_error('Test', f.id)
	}
	if b.fail != '' {
		return error(b.fail)
	}
}

fn (mut b BusyBus) recv(_ int) !CanFrame {
	return error('timeout')
}

fn (mut b BusyBus) close() {}

fn (mut b BusyBus) health() BusHealth {
	return .unknown
}

fn (mut b BusyBus) diagnostics() BusDiagnostics {
	return BusDiagnostics{}
}

fn (mut b BusyBus) error_counters() ErrorCounters {
	return ErrorCounters{}
}

fn (mut b BusyBus) reconcile_silence(_ bool) ! {}

// CountedCancel stops the wait once it has been asked `after` times; `held` is what its owner
// holds while it lasts.
@[heap]
struct CountedCancel {
	after int
	held  []u8
mut:
	asked int
}

fn (c &CountedCancel) cancelled() bool {
	mut m := unsafe { c }
	m.asked++
	return m.asked > c.after
}

// a full queue is waited out, attempt by attempt, until the frame goes
fn test_a_full_queue_is_waited_out_until_the_frame_goes() {
	mut inner := &BusyBus{
		busy: 3
	}
	mut b := Bus(inner)
	send_waiting_for_room(mut b, CanFrame{ id: 0x123 }, 10, no_cancel) or {
		assert false, 'send: ${err}'
		return
	}
	assert inner.tries == 4
}

// only "still busy" earns another attempt: a new failure is returned as itself
fn test_a_new_failure_while_waiting_is_returned_as_itself() {
	mut inner := &BusyBus{
		busy: 1
		fail: 'adapter unplugged'
	}
	mut b := Bus(inner)
	mut why := ''
	send_waiting_for_room(mut b, CanFrame{ id: 0x123 }, 10, no_cancel) or { why = err.msg() }
	assert why == 'adapter unplugged'
	assert inner.tries == 2
}

// the attempts spent, the last busy answer is the error
fn test_the_attempts_spent_the_wait_ends_busy() {
	mut inner := &BusyBus{
		busy: -1
	}
	mut b := Bus(inner)
	mut why := ''
	send_waiting_for_room(mut b, CanFrame{ id: 0x123 }, 3, no_cancel) or { why = err.msg() }
	assert is_backpressure(error(why)), why
	assert inner.tries == 4
}

// the cancel is asked before each further attempt and ends the wait when it answers true
fn test_a_cancel_ends_the_wait_between_attempts() {
	mut inner := &BusyBus{
		busy: -1
	}
	mut b := Bus(inner)
	c := &CountedCancel{
		after: 2
	}
	mut why := ''
	send_waiting_for_room(mut b, CanFrame{ id: 0x123 }, 50, c) or { why = err.msg() }
	assert is_backpressure(error(why)), why
	assert c.asked == 3
	assert inner.tries == 3
}

// a wait keeps nothing of its cancel once it is over
fn test_a_wait_keeps_nothing_of_its_cancel() {
	$if !gcboehm ? {
		println('send_waiting_for_room retention: skipped, no Boehm heap in this build')
		return
	}
	mut b := Bus(&BusyBus{
		busy: -1
	})
	for _ in 0 .. 100 {
		send_waiting_for_room(mut b, CanFrame{ id: 0x123 }, 5, &CountedCancel{
			held: []u8{len: 2048}
		}) or {}
	}
	gc_collect()
	before := u64(gc_memory_use())
	for _ in 0 .. 2000 {
		send_waiting_for_room(mut b, CanFrame{ id: 0x123 }, 5, &CountedCancel{
			held: []u8{len: 2048}
		}) or {}
	}
	gc_collect()
	grown := i64(u64(gc_memory_use()) - before)
	println('2000 cancelled waits: the heap in use grew ${grown / 1024} KiB')
	// each cancel held 2 KiB: the bound keeps none of the 2000
	assert grown < 1024 * 1024, '2000 cancelled waits kept ${grown / 1024} KiB'
}

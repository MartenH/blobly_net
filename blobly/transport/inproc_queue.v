module transport

import sync

// inproc_queue_first is the frames a subscriber's queue holds before it first grows.
const inproc_queue_first = 16

// InprocQueue is one in-process subscriber's frames in arrival order: a ring that doubles as
// frames back up, to inproc_queue_cap, so a subscriber that keeps up holds a few slots and not
// the most a burst may need (8192 frames, 1.1 MB, on every handle). It keeps its largest size,
// since a burst that came once comes again, and growing is its only allocation — made by the
// sender, under the hub's locks, once per size.
struct InprocQueue {
mut:
	mu     &sync.Mutex = sync.new_mutex()
	buf    []CanFrame
	head   int
	n      int
	closed bool
}

enum Popped {
	got
	empty
	closed
}

// push queues `f`; false when the queue is full or closed.
fn (mut q InprocQueue) push(f CanFrame) bool {
	q.mu.lock()
	if q.closed || q.n >= inproc_queue_cap {
		q.mu.unlock()
		return false
	}
	if q.n == q.buf.len {
		q.grow()
	}
	q.buf[(q.head + q.n) % q.buf.len] = f
	q.n++
	q.mu.unlock()
	return true
}

// grow doubles the ring, its frames moved to its start in order. Caller holds mu.
fn (mut q InprocQueue) grow() {
	mut size := if q.buf.len == 0 { inproc_queue_first } else { q.buf.len * 2 }
	if size > inproc_queue_cap {
		size = inproc_queue_cap
	}
	mut grown := []CanFrame{len: size}
	for i in 0 .. q.n {
		grown[i] = q.buf[(q.head + i) % q.buf.len]
	}
	q.buf = grown
	q.head = 0
}

// pop takes the oldest frame into `out`; a closed queue still gives what it holds first.
fn (mut q InprocQueue) pop(mut out CanFrame) Popped {
	q.mu.lock()
	if q.n == 0 {
		closed := q.closed
		q.mu.unlock()
		return if closed { .closed } else { .empty }
	}
	out = q.buf[q.head]
	q.buf[q.head] = CanFrame{} // the slot lets its payload go
	q.head = (q.head + 1) % q.buf.len
	q.n--
	q.mu.unlock()
	return .got
}

// close refuses every later push.
fn (mut q InprocQueue) close() {
	q.mu.lock()
	q.closed = true
	q.mu.unlock()
}

// slots is the frames the ring has room for now.
fn (mut q InprocQueue) slots() int {
	q.mu.lock()
	defer {
		q.mu.unlock()
	}
	return q.buf.len
}

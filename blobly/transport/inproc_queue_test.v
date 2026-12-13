module transport

fn qframe(i int) CanFrame {
	return CanFrame{
		id:   u32(i)
		data: [u8(i), u8(i >> 8)]
	}
}

// frames come out in the order they went in, across the ring's wrap and its growth
fn test_the_queue_keeps_order_as_it_grows() {
	mut q := InprocQueue{}
	mut out := CanFrame{}
	mut next := 0
	for i in 0 .. 1000 {
		assert q.push(qframe(i))
		// take one in three, so the ring wraps and grows with frames still in it
		if i % 3 == 0 {
			assert q.pop(mut out) == .got
			assert out.id == u32(next)
			next++
		}
	}
	for q.pop(mut out) == .got {
		assert out.id == u32(next)
		next++
	}
	assert next == 1000
}

// a subscriber that keeps up holds the first slots only; a backlog grows it to the cap and no
// further, where a sender's frame is dropped until one is taken
fn test_the_queue_grows_with_its_backlog_to_the_cap() {
	mut q := InprocQueue{}
	mut out := CanFrame{}
	for i in 0 .. 1000 {
		assert q.push(qframe(i))
		assert q.pop(mut out) == .got
	}
	assert q.slots() == inproc_queue_first
	for i in 0 .. inproc_queue_cap {
		assert q.push(qframe(i))
	}
	assert q.slots() == inproc_queue_cap
	assert !q.push(qframe(0))
	assert q.pop(mut out) == .got
	assert out.id == 0
	assert q.push(qframe(1))
	assert q.slots() == inproc_queue_cap
}

// a closed queue takes nothing more and gives what it holds before it says closed
fn test_a_closed_queue_drains_then_says_closed() {
	mut q := InprocQueue{}
	mut out := CanFrame{}
	assert q.pop(mut out) == .empty
	assert q.push(qframe(7))
	q.close()
	assert !q.push(qframe(8))
	assert q.pop(mut out) == .got
	assert out.id == 7
	assert q.pop(mut out) == .closed
}

// what a subscriber costs to open: the queue's slots come with its backlog, not at the open
fn test_a_subscriber_allocates_its_queue_as_frames_back_up() {
	$if !gcboehm ? {
		println('subscriber cost: skipped, no Boehm allocation counter in this build')
		return
	}
	mut least := u64(max_u64)
	for _ in 0 .. 3 {
		b0 := gc_heap_usage().total_bytes
		mut b := open('inproc:QCOST') or { panic(err) }
		used := gc_heap_usage().total_bytes - b0
		b.close()
		if used < least {
			least = used
		}
	}
	println('an in-process subscriber allocates ${least} bytes at its open')
	assert least < 16384, 'opening a subscriber allocated ${least} bytes'
}

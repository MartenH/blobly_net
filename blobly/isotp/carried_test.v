module isotp

// carry runs `payload` from an Outgoing to an Incoming stating `bs` and `stmin`, a millisecond a
// step, and returns the frames in wire order (the Flow Controls marked) and what came out.
fn carry(payload []u8, bs u8, stmin u8) ([]string, []u8, f64) {
	mut o := outgoing(payload, 'm') or { panic(err) }
	mut r := Incoming{
		bs:    bs
		stmin: stmin
	}
	mut wire := []string{}
	mut got := []u8{}
	mut now := 0.0
	mut pending := [o.start(now)]
	for step := 0; step < 100000; step++ {
		for f in pending {
			wire << f.hex()
			took := r.feed(f, now)
			if took.fc.len > 0 {
				wire << 'fc ' + took.fc.hex()
				o.flow(took.fc, now)
			}
			if took.done {
				got = took.payload.clone()
			}
		}
		if o.end() != .open {
			break
		}
		now += 1.0
		pending = o.poll(now)
	}
	assert o.end() == .done, o.detail
	return wire, got, now
}

fn bytes_of(n int) []u8 {
	return []u8{len: n, init: u8(index + 1)}
}

fn test_a_short_message_is_one_single_frame() {
	wire, got, _ := carry(bytes_of(5), 0, 0)
	assert wire == ['0501020304050000']
	assert got == bytes_of(5)
}

fn test_first_frame_flow_control_consecutive_frames() {
	wire, got, _ := carry(bytes_of(16), 0, 0)
	assert wire == ['1010010203040506', 'fc 3000000000000000', '210708090a0b0c0d',
		'220e0f1000000000']
	assert got == bytes_of(16)
}

// a block size asks for a Flow Control after each block, and the sender waits for it
fn test_block_size() {
	wire, got, _ := carry(bytes_of(30), 2, 0)
	assert got == bytes_of(30)
	assert wire.filter(it.starts_with('fc ')).len == 2
	assert wire[1] == 'fc 3002000000000000'
	assert wire[4] == 'fc 3002000000000000'
	assert wire.len == 7
}

// STmin spaces the Consecutive Frames: 4 of them 5 ms apart take 15 ms from the first
fn test_stmin_paces_the_consecutive_frames() {
	_, got, now := carry(bytes_of(30), 0, 5)
	assert got == bytes_of(30)
	assert now >= 16.0 && now <= 17.0, '${now}'
}

fn test_sequence_numbers_wrap() {
	wire, got, _ := carry(bytes_of(200), 0, 0)
	assert got == bytes_of(200)
	assert wire[17][..2] == '20', wire[17] // the 16th Consecutive Frame
}

fn test_no_flow_control_ends_the_message() {
	mut o := outgoing(bytes_of(16), 'm') or { panic(err) }
	o.start(0)
	assert o.poll(999).len == 0 && o.end() == .open
	assert o.due_ms() or { -1.0 } == 1000.0
	assert o.poll(1000).len == 0
	assert o.end() == .failed && o.detail.contains('no Flow Control')
	assert o.due_ms() == none
}

fn test_wait_overflow_and_strays() {
	mut o := outgoing(bytes_of(16), 'm') or { panic(err) }
	o.start(0)
	o.flow([u8(0x21), 1, 2, 3, 4, 5, 6, 7], 1) // not a Flow Control
	o.flow([u8(0x31), 0, 0], 500) // wait: the window starts again
	assert o.poll(1400).len == 0 && o.end() == .open
	o.flow([u8(0x30), 0, 0], 1401)
	assert o.poll(1401).len == 2 && o.end() == .done
	o.flow([u8(0x32), 0, 0], 1402) // none awaited
	assert o.end() == .done

	mut over := outgoing(bytes_of(16), 'm') or { panic(err) }
	over.start(0)
	over.flow([u8(0x32), 0, 0], 1)
	assert over.end() == .failed && over.detail.contains('overflow')

	mut stall := outgoing(bytes_of(16), 'm') or { panic(err) }
	stall.start(0)
	for i in 0 .. n_wft_max + 1 {
		stall.flow([u8(0x31), 0, 0], f64(i))
	}
	assert stall.end() == .failed && stall.detail.contains('asked to wait')
}

fn test_a_burst_is_bounded() {
	mut o := outgoing(bytes_of(400), 'm') or { panic(err) }
	o.start(0)
	o.flow([u8(0x30), 0, 0], 0)
	assert o.poll(0).len == carried_burst
	assert o.end() == .open && o.due_ms() or { -1.0 } == 0.0
}

fn test_what_no_message_carries() {
	outgoing([]u8{}, 'm') or {
		assert err.msg().contains('empty')
		outgoing([]u8{len: max_pdu + 1}, 'm') or {
			assert err.msg().contains('past')
			return
		}
	}
	assert false
}

fn test_the_receiver_gives_up() {
	mut r := Incoming{}
	// a Consecutive Frame with no transfer changes nothing
	assert r.feed([u8(0x21), 1, 2, 3, 4, 5, 6, 7], 0) == Took{}
	ff := [u8(0x10), 16, 1, 2, 3, 4, 5, 6]
	assert r.feed(ff, 0).fc.len == 8 && r.receiving()
	// out of sequence
	gap := r.feed([u8(0x22), 1, 2, 3, 4, 5, 6, 7], 1)
	assert gap.dropped.contains('came where 1 was due') && !r.receiving()
	// its frames stop
	r.feed(ff, 10)
	assert r.poll(1009) == '' && r.due_ms() or { -1.0 } == 1010.0
	assert r.poll(1010).contains('stopped') && !r.receiving()
	// another First Frame in its place
	r.feed(ff, 2000)
	again := r.feed(ff, 2001)
	assert again.dropped.contains('another First Frame') && again.fc.len == 8 && r.receiving()
	// a length past what a message carries is answered overflow
	mut big := Incoming{}
	over := big.feed([u8(0x10), 0, 0, 1, 0, 0, 1, 2], 0)
	assert over.fc[0] == 0x32 && !big.receiving()
	// a First Frame that states a Single Frame's length is none
	assert big.feed([u8(0x10), 5, 1, 2, 3, 4, 5, 6], 0) == Took{}
}

// STmin holds across a block's end: at a block size of 1 every Consecutive Frame is the last of
// its block, and the next still waits the separation out.
fn test_stmin_holds_across_blocks() {
	_, got, now := carry(bytes_of(30), 1, 5)
	assert got == bytes_of(30)
	assert now >= 16.0 && now <= 17.0, '${now}'
}

// A frame longer than a classic one is no part of a transfer.
fn test_a_frame_past_eight_bytes_is_not_read() {
	mut r := Incoming{}
	mut long := []u8{len: 12}
	long[0] = 0x10
	long[1] = 8
	assert r.feed(long, 0).fc.len == 0
	assert !r.receiving()
	assert r.feed([u8(0x10), 20, 1, 2, 3, 4, 5, 6], 0).fc.len == 8
	long[0] = 0x21
	took := r.feed(long, 1)
	assert !took.done && took.dropped == '' && r.receiving()
}

// A frame that comes after its deadline is no part of the transfer, whether or not a poll came
// between.
fn test_a_late_frame_is_no_answer() {
	mut o := outgoing(bytes_of(16), 'm') or { panic(err) }
	o.start(0)
	o.flow([u8(0x30), 0, 0, 0, 0, 0, 0, 0], 2000)
	assert o.end() == .failed && o.detail.contains('no Flow Control')
	mut r := Incoming{}
	r.feed([u8(0x10), 16, 1, 2, 3, 4, 5, 6], 0)
	late := r.feed([u8(0x21), 1, 2, 3, 4, 5, 6, 7], 2000)
	assert !late.done && late.dropped.contains('stopped') && !r.receiving()
}

// A Consecutive Frame that is not the last carries seven bytes.
fn test_a_short_consecutive_frame_gives_the_transfer_up() {
	mut r := Incoming{}
	r.feed([u8(0x10), 20, 1, 2, 3, 4, 5, 6], 0)
	short := r.feed([u8(0x21), 7], 1)
	assert short.dropped.contains('a Consecutive Frame of 2 bytes') && !r.receiving()
	// the last one may be as short as what is left
	r.feed([u8(0x10), 8, 1, 2, 3, 4, 5, 6], 2)
	last := r.feed([u8(0x21), 7, 8], 3)
	assert last.done && last.payload == [u8(1), 2, 3, 4, 5, 6, 7, 8]
}

// Where writing a frame took time, the separation counts from when it was out; and a message
// one of whose frames the bus did not take ends there.
fn test_wrote_and_abort() {
	mut o := outgoing(bytes_of(30), 'm') or { panic(err) }
	o.start(0)
	o.flow([u8(0x30), 0, 5, 0, 0, 0, 0, 0], 1)
	assert o.poll(1).len == 1
	o.wrote(9)
	assert o.poll(13).len == 0 && o.due_ms() or { -1.0 } == 14.0
	assert o.poll(14).len == 1
	o.abort('the bus did not take it')
	assert o.end() == .failed && o.detail == 'the bus did not take it'
	assert o.poll(100).len == 0
}

module isotp

import blobly.transport

fn log_frame(id u32, data []u8) transport.CanFrame {
	return transport.CanFrame{
		id:   id
		data: data
	}
}

fn long_payload(n int) []u8 {
	return []u8{len: n, init: u8(index + 1)}
}

// A message's frames as a log holds them rejoin into the message, at any length ISO-TP carries
// in classic frames, timed where the transfer began.
fn test_the_frames_of_a_message_rejoin_into_it() {
	for n in [1, 7, 8, 12, 100, 401, 4095] {
		frames := carried_frames(long_payload(n))!
		assert frames.all(it.len == 8)
		mut r := Rejoiner{}
		r.carry(0x230, false)
		r.answers_on(0x231, false)
		for i, data in frames {
			got, payload, began := r.take(log_frame(0x230, data), 50.0 + f64(i))
			if i < frames.len - 1 {
				assert got == .piece, '${n} bytes, frame ${i}'
			} else {
				assert got == .whole && payload == long_payload(n) && began == 50.0, '${n} bytes'
			}
		}
		assert r.begun == r.whole && r.begun == if n > 7 { 1 } else { 0 }
	}
	carried_frames([]u8{}) or { return }
	assert false
}

// A frame that begins nothing does not move a transfer's beginning; a Flow Control frame, a
// frame on another id and a CAN-FD frame are not the message's.
fn test_what_a_rejoiner_leaves_alone() {
	frames := carried_frames(long_payload(12))!
	mut r := Rejoiner{}
	assert r.idle()
	r.carry(0x230, false)
	r.answers_on(0x231, false)
	assert r.carries(0x230, false) && !r.carries(0x230, true) && !r.carries(0x231, false)
	mut got, _, _ := r.take(log_frame(0x230, frames[0]), 1000)
	assert got == .piece
	// a Single Frame of no length and a First Frame of a length a Single Frame carries
	got, _, _ = r.take(log_frame(0x230, [u8(0), 0, 0, 0, 0, 0, 0, 0]), 1001)
	assert got == .piece
	got, _, _ = r.take(log_frame(0x230, [u8(0x10), 5, 0, 0, 0, 0, 0, 0]), 1002)
	assert got == .piece
	got, _, _ = r.take(log_frame(0x231, [u8(0x30), 0, 0]), 1003)
	assert got == .flow
	got, _, _ = r.take(log_frame(0x300, [u8(0x10), 12, 0, 0, 0, 0, 0, 0]), 1003)
	assert got == .other
	got, _, _ = r.take(transport.CanFrame{ id: 0x230, fd: true, data: long_payload(12) },
		1003)
	assert got == .other
	whole, payload, began := r.take(log_frame(0x230, frames[1]), 1004)
	assert whole == .whole && payload == long_payload(12) && began == 1000.0
	// a transfer its receiver held with WAIT ends whole, however long it took
	r.take(log_frame(0x230, frames[0]), 5000)
	r.take(log_frame(0x231, [u8(0x31), 0, 0]), 5800)
	r.take(log_frame(0x231, [u8(0x30), 0, 0]), 6600)
	held, _, held_began := r.take(log_frame(0x230, frames[1]), 6610)
	assert held == .whole && held_began == 5000.0
	// a transfer another First Frame takes the place of was begun and is not whole
	r.take(log_frame(0x230, frames[0]), 2000)
	r.take(log_frame(0x230, frames[0]), 2100)
	r.take(log_frame(0x230, frames[1]), 2101)
	assert r.begun == 4 && r.whole == 3
}

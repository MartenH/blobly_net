module isotp

import blobly.transport

// rejoin.v — the messages a log of a bus carries by ISO-TP on identities its reader states,
// rejoined a frame at a time in the log's order: a recording's (restbus) and a rest bus's track
// file's (project.Track.rejoined). Classic data frames only: a CAN-FD frame on such an
// identity is the message itself, as a CAN-FD bus carries it, and a remote frame carries nothing.

// Rejoined is what a frame is to the transport on its bus.
pub enum Rejoined {
	other // not the transport's: the frame is what it is
	piece // a frame of a carried message that does not complete it
	whole // the frame that completes a carried message
	flow  // a Flow Control frame
}

// RejoinOpen is one carried identity's reception: the transfer in progress and when it began.
struct RejoinOpen {
mut:
	rx       Incoming
	start_ms f64
}

// Rejoiner rejoins the messages carried on the identities it is told (carry), and knows the
// identities their Flow Control comes on (answers_on).
pub struct Rejoiner {
mut:
	carried map[u64]int  // a carried message's identity -> its place in `open`
	flows   map[u64]bool // the identities Flow Control comes on
	open    []RejoinOpen
pub mut:
	begun int // the transfers a First Frame began
	whole int // of them, those that ended whole
}

fn rejoin_key(id u32, ext bool) u64 {
	return (u64(id) << 1) | u64(if ext { 1 } else { 0 })
}

// carry has the rejoiner rejoin the frames on an identity.
pub fn (mut r Rejoiner) carry(id u32, ext bool) {
	k := rejoin_key(id, ext)
	if k !in r.carried {
		r.carried[k] = r.open.len
		r.open << RejoinOpen{}
	}
}

// answers_on tells the rejoiner an identity Flow Control comes on.
pub fn (mut r Rejoiner) answers_on(id u32, ext bool) {
	r.flows[rejoin_key(id, ext)] = true
}

// carries is whether the frames on an identity are rejoined.
pub fn (r &Rejoiner) carries(id u32, ext bool) bool {
	return rejoin_key(id, ext) in r.carried
}

// told is the identities the rejoiner was told, as one text: equal for two rejoiners that read
// a bus alike.
pub fn (r &Rejoiner) told() string {
	mut carried := r.carried.keys()
	carried.sort()
	mut flows := r.flows.keys()
	flows.sort()
	return '${carried}/${flows}'
}

// idle is whether the rejoiner was told no identity: every frame is then what it is.
pub fn (r &Rejoiner) idle() bool {
	return r.open.len == 0 && r.flows.len == 0
}

// part is whether frame `f` is the transport's and not a message: a classic frame on an identity
// that carries a message (a First, Consecutive or Single Frame) or that Flow Control comes on.
// What `take` answers piece, whole or flow to, asked without taking the frame.
pub fn (r &Rejoiner) part(f transport.CanFrame) bool {
	if r.idle() || f.fd || f.rtr || f.data.len == 0 || f.data.len > 8 {
		return false
	}
	k := rejoin_key(f.id, f.extended)
	return k in r.carried || k in r.flows
}

// frame_words reads a classic frame as the ISO-TP frame it is, for a trace: `First Frame of 100
// bytes`, `Consecutive Frame 3`, `Single Frame of 5 bytes`, `Flow Control: continue, block size
// 0, STmin 10 ms`; a frame that is none of them is said to be none.
pub fn frame_words(data []u8) string {
	if data.len == 0 {
		return 'no ISO-TP frame'
	}
	match data[0] >> 4 {
		0 {
			sf := single_frame(data) or { return 'no ISO-TP frame' }
			return 'Single Frame of ${sf.len} byte${if sf.len == 1 { '' } else { 's' }}'
		}
		1 {
			n, _ := first_frame_length(data) or { return 'no ISO-TP frame' }
			// what a receiver takes as one (Incoming.feed): a whole frame, of a message no
			// Single Frame holds
			if n <= 7 || data.len != 8 {
				return 'no ISO-TP frame'
			}
			return 'First Frame of ${n} bytes'
		}
		2 {
			return 'Consecutive Frame ${data[0] & 0x0F}'
		}
		3 {
			fc := parse_flow_control(data) or { return 'no ISO-TP frame' }
			return match fc.status {
				.cts {
					us := fc.stmin_us
					stmin := if us % 1000 == 0 { '${us / 1000} ms' } else { '0.${us / 100} ms' }
					'Flow Control: continue, block size ${fc.block_size}, STmin ${stmin}'
				}
				.wait {
					'Flow Control: wait'
				}
				.overflow {
					'Flow Control: overflow'
				}
			}
		}
		else {
			return 'no ISO-TP frame'
		}
	}
}

// take reads frame `f`, logged at `t_ms`: what it is, and for the frame that completes a message
// the message's payload and when its transfer began. A frame out of sequence gives its transfer
// up, as a receiver does; the frames of a transfer cut short are pieces of nothing. No frame is
// too late: the log's receiver decided how long to wait (it may have answered WAIT), and the
// next transfer begins with a First Frame whatever became of this one.
pub fn (mut r Rejoiner) take(f transport.CanFrame, t_ms f64) (Rejoined, []u8, f64) {
	if r.idle() || f.fd || f.rtr || f.data.len == 0 || f.data.len > 8 {
		return Rejoined.other, []u8{}, t_ms
	}
	k := rejoin_key(f.id, f.extended)
	pci := f.data[0] >> 4
	if pci == 3 && k in r.flows {
		return Rejoined.flow, []u8{}, t_ms
	}
	i := r.carried[k] or {
		// a Flow Control identity that is no carried message's own carries nothing else
		return if k in r.flows { Rejoined.flow } else { Rejoined.other }, []u8{}, t_ms
	}
	took := r.open[i].rx.feed(f.data, 0)
	if pci == 1 && took.fc.len > 0 && r.open[i].rx.receiving() {
		r.open[i].start_ms = t_ms
		r.begun++
	}
	if took.done {
		if pci == 0 {
			return Rejoined.whole, took.payload, t_ms
		}
		r.whole++
		return Rejoined.whole, took.payload, r.open[i].start_ms
	}
	return Rejoined.piece, []u8{}, t_ms
}

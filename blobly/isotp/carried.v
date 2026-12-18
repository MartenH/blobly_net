// A message carried by ISO-TP for a caller that owns no channel: the sender's side (Outgoing) and
// the receiver's (Incoming) as state machines over the caller's clock, in ms. The caller hands
// them the frames it reads and sends the frames they give back — a simulation loop that serves
// many messages on one bus and cannot block in one of them (sim.Engine). Classic frames of 8
// bytes, padded with `carried_pad`; a SoftChannel is the blocking form, CAN-FD lengths included.
module isotp

// carried_pad is the byte a carried message's frames are padded to 8 bytes with.
pub const carried_pad = u8(0x00)

// carried_burst is how many Consecutive Frames one poll hands out where the receiver asked for no
// separation: the rest follow at the next poll, so one long message does not fill a send queue.
pub const carried_burst = 16

// CarryEnd is where a carried message stands.
pub enum CarryEnd {
	open
	done
	failed
}

enum OutState {
	idle
	awaiting // a Flow Control
	sending
	done
	failed
}

// Outgoing is the sender's side of one message: `start` gives its first frame, `flow` takes the
// receiver's Flow Control, `poll` gives the Consecutive Frames due.
pub struct Outgoing {
pub:
	tag string // the caller's name for it
mut:
	payload    []u8
	sent       int // bytes of it handed out
	seq        u8  // the next Consecutive Frame's sequence number
	state      OutState
	block_left int // Consecutive Frames the last Flow Control cleared and not yet out; -1: no limit
	gap_ms     f64 // the separation that Flow Control asked for
	next_ms    f64 // when the next Consecutive Frame may go
	until_ms   f64 // a Flow Control is awaited until then
	waits      int // WAITs in a row
	cfs        bool // a Consecutive Frame has gone out
	last_ms    f64  // when the last one did
pub mut:
	detail string // why it failed
}

// outgoing is the sender's side of `payload`, refused where no ISO-TP message carries it.
pub fn outgoing(payload []u8, tag string) !Outgoing {
	if payload.len == 0 {
		return error('ISO-TP: an empty message')
	}
	if payload.len > max_pdu {
		return error('ISO-TP: ${payload.len} bytes, past the ${max_pdu} one message carries')
	}
	return Outgoing{
		tag:     tag
		payload: payload.clone()
	}
}

// padded is `head` followed by `data`, padded to 8 bytes.
fn padded(head []u8, data []u8) []u8 {
	mut f := []u8{len: 8, init: carried_pad}
	for i, b in head {
		f[i] = b
	}
	for i, b in data {
		f[head.len + i] = b
	}
	return f
}

// carried_frames is `payload` as a log of its bus holds the sender's side of it: its Single
// Frame, or its First Frame and every Consecutive Frame.
pub fn carried_frames(payload []u8) ![][]u8 {
	mut o := outgoing(payload, '')!
	mut out := [o.start(0)]
	for o.end() == .open {
		o.flow([u8(0x30), 0, 0], 0)
		out << o.poll(0)
	}
	return out
}

// start is the message's first frame at `now_ms`: its Single Frame, the message then done, or
// its First Frame, a Flow Control awaited for fc_timeout_ms.
pub fn (mut o Outgoing) start(now_ms f64) []u8 {
	if o.payload.len <= 7 {
		o.sent = o.payload.len
		o.state = .done
		return padded([u8(o.payload.len)], o.payload)
	}
	pci := first_frame_pci(o.payload.len)
	o.sent = 8 - pci.len
	o.seq = 1
	o.state = .awaiting
	o.until_ms = now_ms + fc_timeout_ms
	return padded(pci, o.payload[..o.sent])
}

// flow takes a frame read on the Flow Control id while one is awaited: clear to send opens the
// next block, WAIT waits again (n_wft_max in a row at most), overflow ends the message. A frame
// that is no Flow Control, or one not awaited, changes nothing.
pub fn (mut o Outgoing) flow(data []u8, now_ms f64) {
	if o.state != .awaiting {
		return
	}
	if now_ms >= o.until_ms {
		o.late()
		return
	}
	fc := parse_flow_control(data) or { return }
	match fc.status {
		.cts {
			o.waits = 0
			o.block_left = if fc.block_size == 0 { -1 } else { int(fc.block_size) }
			o.gap_ms = f64(fc.stmin_us) / 1000.0
			// STmin holds across a block's end: from the last Consecutive Frame, whichever block
			o.next_ms = if o.cfs && o.last_ms + o.gap_ms > now_ms {
				o.last_ms + o.gap_ms
			} else {
				now_ms
			}
			o.state = .sending
		}
		.wait {
			o.waits++
			if o.waits > n_wft_max {
				o.fail('the receiver asked to wait ${o.waits} times in a row')
				return
			}
			o.until_ms = now_ms + fc_timeout_ms
		}
		.overflow {
			o.fail('the receiver answered overflow: the message does not fit its buffer')
		}
	}
}

fn (mut o Outgoing) fail(why string) {
	o.state = .failed
	o.detail = why
}

// late ends the message whose Flow Control did not come in time.
fn (mut o Outgoing) late() {
	o.fail('no Flow Control within ${fc_timeout_ms} ms of ${if o.sent <= 8 {
		'its First Frame'
	} else {
		'a block'
	}}')
}

// abort ends the message for `why`: a frame `poll` gave that the bus did not take, the last one
// included.
pub fn (mut o Outgoing) abort(why string) {
	if o.state != .failed {
		o.fail(why)
	}
}

// wrote is told when the frames `poll` gave were out: where writing them took time (a tenth of a
// millisecond, STmin's own scale, or more), the separation and the wait for a Flow Control count
// from then, not from when they were asked for.
pub fn (mut o Outgoing) wrote(now_ms f64) {
	if !o.cfs || now_ms - o.last_ms < 0.1 {
		return
	}
	o.last_ms = now_ms
	match o.state {
		.sending {
			if o.gap_ms > 0 {
				o.next_ms = now_ms + o.gap_ms
			}
		}
		.awaiting {
			o.until_ms = now_ms + fc_timeout_ms
		}
		else {}
	}
}

// poll is the Consecutive Frames due at `now_ms`, in order — one where the receiver asked for a
// separation, carried_burst at most where it asked for none — and ends the message where its
// Flow Control did not come in time.
pub fn (mut o Outgoing) poll(now_ms f64) [][]u8 {
	if o.state == .awaiting && now_ms >= o.until_ms {
		o.late()
		return [][]u8{}
	}
	if o.state != .sending || now_ms + 1e-6 < o.next_ms {
		return [][]u8{}
	}
	mut out := [][]u8{}
	for o.sent < o.payload.len && o.block_left != 0 && out.len < carried_burst {
		n := if o.payload.len - o.sent < 7 { o.payload.len - o.sent } else { 7 }
		out << padded([u8(0x20 | o.seq)], o.payload[o.sent..o.sent + n])
		o.sent += n
		o.seq = (o.seq + 1) & 0x0F
		o.cfs = true
		o.last_ms = now_ms
		if o.block_left > 0 {
			o.block_left--
		}
		if o.gap_ms > 0 {
			o.next_ms = now_ms + o.gap_ms
			break
		}
	}
	if o.sent >= o.payload.len {
		o.state = .done
	} else if o.block_left == 0 {
		o.state = .awaiting
		o.until_ms = now_ms + fc_timeout_ms
	}
	return out
}

// end is where the message stands.
pub fn (o &Outgoing) end() CarryEnd {
	return match o.state {
		.done { CarryEnd.done }
		.failed { CarryEnd.failed }
		else { CarryEnd.open }
	}
}

// due_ms is when the message next needs a poll: its next Consecutive Frame, or the end of its
// wait for a Flow Control; none once it has ended.
pub fn (o &Outgoing) due_ms() ?f64 {
	return match o.state {
		.sending { o.next_ms }
		.awaiting { o.until_ms }
		else { none }
	}
}

// Incoming is the receiver's side of the messages on one id, one at a time: `feed` takes each
// frame read there and gives the Flow Control to send and the message once whole.
pub struct Incoming {
pub:
	bs    u8 // the block size and STmin byte its Flow Control states
	stmin u8
mut:
	active   bool
	total    int
	data     []u8
	seq      u8
	in_block int
	until_ms f64 // the next Consecutive Frame is awaited until then
}

// Took is what a frame made of a reception.
pub struct Took {
pub:
	fc      []u8   // the Flow Control frame to send; empty for none
	done    bool   // a message is whole: `payload`
	payload []u8
	dropped string // why the transfer in progress was given up; '' where none was
}

// feed takes a frame's data at `now_ms`. A Single Frame is a whole message. A First Frame starts
// a transfer — a transfer in progress given up for it — and is answered with Flow Control: clear
// to send with the block size and STmin, or overflow past max_pdu. A Consecutive Frame in
// sequence is taken, the Flow Control after each block given, the message whole at its length;
// one out of sequence gives the transfer up. Anything else changes nothing.
pub fn (mut r Incoming) feed(data []u8, now_ms f64) Took {
	if data.len == 0 || data.len > 8 {
		return Took{} // a classic frame's bytes only: a longer frame is no part of this transfer
	}
	match data[0] & 0xF0 {
		0x00 {
			payload := single_frame(data) or { return Took{} }
			was := r.give_up('a Single Frame came in its place')
			return Took{
				done:    true
				payload: payload
				dropped: was
			}
		}
		0x10 {
			total, head := first_frame_length(data) or { return Took{} }
			if total <= 7 || data.len != 8 {
				return Took{}
			}
			was := r.give_up('another First Frame came in its place')
			if total > max_pdu {
				return Took{
					fc:      padded([u8(0x32), 0, 0], [])
					dropped: was
				}
			}
			r.active = true
			r.total = int(total)
			r.data = data[head..].clone()
			r.seq = 1
			r.in_block = 0
			r.until_ms = now_ms + cr_timeout_ms
			return Took{
				fc:      r.flow_control()
				dropped: was
			}
		}
		0x20 {
			if !r.active {
				return Took{}
			}
			if now_ms >= r.until_ms {
				return Took{
					dropped: r.stopped()
				}
			}
			if data[0] & 0x0F != r.seq {
				return Took{
					dropped: r.give_up('Consecutive Frame ${data[0] & 0x0F} came where ${r.seq} was due')
				}
			}
			left := r.total - r.data.len
			if data.len - 1 < left && data.len < 8 {
				return Took{
					dropped: r.give_up('a Consecutive Frame of ${data.len} bytes came with ${left} still to come')
				}
			}
			n := if data.len - 1 < left { data.len - 1 } else { left }
			r.data << data[1..1 + n]
			r.seq = (r.seq + 1) & 0x0F
			r.in_block++
			r.until_ms = now_ms + cr_timeout_ms
			if r.data.len >= r.total {
				payload := r.data
				r.active = false
				r.data = []u8{}
				return Took{
					done:    true
					payload: payload
				}
			}
			if r.bs > 0 && r.in_block == int(r.bs) {
				r.in_block = 0
				return Took{
					fc: r.flow_control()
				}
			}
			return Took{}
		}
		else {
			return Took{}
		}
	}
}

fn (r &Incoming) flow_control() []u8 {
	return padded([u8(0x30), r.bs, r.stmin], [])
}

// give_up ends a transfer in progress for `why`: the words, or '' where none was in progress.
fn (mut r Incoming) give_up(why string) string {
	if !r.active {
		return ''
	}
	got := r.data.len
	r.active = false
	r.data = []u8{}
	return '${why}, ${got} of ${r.total} bytes in'
}

// poll gives a transfer up whose next Consecutive Frame has not come cr_timeout_ms (N_Cr) after
// the frame before it: why, or '' where nothing was given up.
pub fn (mut r Incoming) poll(now_ms f64) string {
	if !r.active || now_ms < r.until_ms {
		return ''
	}
	return r.stopped()
}

// stopped gives the transfer up whose next Consecutive Frame did not come in time.
fn (mut r Incoming) stopped() string {
	return r.give_up('its Consecutive Frames stopped for ${cr_timeout_ms} ms')
}

// receiving is whether a transfer is in progress.
pub fn (r &Incoming) receiving() bool {
	return r.active
}

// due_ms is when a transfer in progress is given up unless its next frame comes; none otherwise.
pub fn (r &Incoming) due_ms() ?f64 {
	if !r.active {
		return none
	}
	return r.until_ms
}

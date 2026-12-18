// cantp — the messages a simulated node sends and answers by CAN TP (ISO 15765-2), as its
// database states them (candb.CanTp, a DBC's CanTpFcFrameId): a message that is `carried` goes
// out, on a wire that frames it classic, as a Single Frame or as a First Frame and the Consecutive
// Frames its receiver's Flow Control clears; and the node that sends a message's Flow Control
// frame answers that message's First Frames with it, whoever sends them — the ECU under test's
// included, whose long messages end at their First Frame otherwise.
//
// The engine never blocks in a message: each is an isotp.Outgoing or isotp.Incoming that `step`
// polls and on_frame feeds. A message between two of its own nodes goes a hop a step, since its
// own frames never come back to it off the wire.
module sim

import blobly.candb
import blobly.isotp
import blobly.transport
import time

// CtpTx is a carried message one of the engine's nodes is sending.
struct CtpTx {
mut:
	out    isotp.Outgoing
	id     u32
	ext    bool
	fc_id  u32
	fc_ext bool
	local  bool // one of its own nodes answers it, so its frames are read here too
}

// CtpRx is a message one of its nodes is answering with Flow Control.
struct CtpRx {
mut:
	rx     isotp.Incoming
	id     u32
	ext    bool
	fc_id  u32
	fc_ext bool
	name   string // the Flow Control frame's message
}

// cantp_carried is whether message `msg`'s frame `f` goes out by CAN TP on this engine's wire:
// the file says it is carried, and the wire frames it classic. On a wire that frames it CAN-FD
// it goes out as the frame it is.
fn (e &Engine) cantp_carried(f transport.CanFrame, msg candb.Message) bool {
	if !msg.tp.carried {
		return false
	}
	return !transport.framed_for_wire(e.iface, transport.CanFrame{
		...f
		row: e.row
	}).fd
}

// cantp_frame is a CAN TP frame: stated classic, so no row's framing raises it.
fn cantp_frame(id u32, ext bool, data []u8) transport.CanFrame {
	return transport.CanFrame{
		id:            id
		extended:      ext
		data:          data
		format_stated: true
	}
}

// cantp_emit starts carried message `msg` with frame `f`'s payload: its Single Frame, or its
// First Frame, the rest sent by `step` as the Flow Control read by on_frame clears it. False —
// the period's message not sent — while the one before is still going out, or where `send`
// refused the frame.
fn (mut e Engine) cantp_emit(f transport.CanFrame, msg candb.Message, send fn (f transport.CanFrame) bool) bool {
	if e.cantp_sending(f.id, f.extended) {
		return false
	}
	mut out := isotp.outgoing(f.data, msg.name) or {
		e.say_once('${msg.name}/${msg.id}/tp', '${msg.name} is never sent: ${err.msg()}')
		return false
	}
	first := cantp_frame(f.id, f.extended, out.start(e.now_ms))
	if !send(first) {
		return false
	}
	if out.end() != .open {
		return true
	}
	local := e.cantp_answerer(f.id, f.extended) != none
	e.ctp_tx << CtpTx{
		out:    out
		id:     f.id
		ext:    f.extended
		fc_id:  msg.tp.fc_id
		fc_ext: msg.tp.fc_ext
		local:  local
	}
	if local {
		e.ctp_local << first
	}
	return true
}

// cantp_answerer is the reception one of its nodes opens for a First Frame on `id`: the node
// sends the Flow Control frame of the message with that id (candb.CanTp.answers), and no `drop`
// fault keeps it from answering.
fn (e &Engine) cantp_answerer(id u32, ext bool) ?CtpRx {
	for ecu in e.ecus {
		for j in 0 .. ecu.messages.len {
			m := &ecu.messages[j]
			if !m.msg.tp.answers || m.msg.tp.data_id != id || m.msg.tp.data_ext != ext {
				continue
			}
			if m.fault.kind == .drop {
				return none
			}
			return CtpRx{
				rx:     isotp.Incoming{
					bs:    m.msg.tp.bs
					stmin: m.msg.tp.stmin
				}
				id:     id
				ext:    ext
				fc_id:  m.msg.id
				fc_ext: m.msg.ext
				name:   m.msg.name
			}
		}
	}
	return none
}

// cantp_read is what the engine's CAN TP makes of frame `f`, read off the wire or its own: a Flow
// Control for a message it is sending opens that message's next block (the Consecutive Frames
// are step's), and a First or Consecutive Frame of a message one of its nodes answers is taken,
// the Flow Control it asks for kept for the next step to send.
fn (mut e Engine) cantp_read(f transport.CanFrame) {
	if f.rtr || f.fd || f.data.len == 0 || f.data.len > 8 {
		return // CAN TP as the engine speaks it is classic frames
	}
	match f.data[0] & 0xF0 {
		0x30 {
			for mut t in e.ctp_tx {
				if t.fc_id == f.id && t.fc_ext == f.extended {
					t.out.flow(f.data, e.now_ms)
				}
			}
		}
		0x10 {
			mut k := e.cantp_receiving(f.id, f.extended)
			if k < 0 {
				e.ctp_rx << e.cantp_answerer(f.id, f.extended) or { return }
				k = e.ctp_rx.len - 1
			}
			e.cantp_took(k, e.ctp_rx[k].rx.feed(f.data, e.now_ms))
		}
		0x00, 0x20 {
			// a Consecutive Frame of the reception in progress, or a Single Frame in its place
			k := e.cantp_receiving(f.id, f.extended)
			if k >= 0 {
				e.cantp_took(k, e.ctp_rx[k].rx.feed(f.data, e.now_ms))
			}
		}
		else {}
	}
}

// cantp_dropped is whether the Flow Control frame on `id` is under a drop fault.
fn (e &Engine) cantp_dropped(id u32, ext bool) bool {
	for ecu in e.ecus {
		for j in 0 .. ecu.messages.len {
			m := &ecu.messages[j]
			if m.msg.tp.answers && m.msg.id == id && m.msg.ext == ext && m.fault.kind == .drop {
				return true
			}
		}
	}
	return false
}

// cantp_sending is whether a carried message on `id` is still going out.
fn (e &Engine) cantp_sending(id u32, ext bool) bool {
	return e.ctp_tx.any(it.id == id && it.ext == ext)
}

// cantp_receiving is the index of the reception in progress on `id`, -1 for none.
fn (e &Engine) cantp_receiving(id u32, ext bool) int {
	for k in 0 .. e.ctp_rx.len {
		if e.ctp_rx[k].id == id && e.ctp_rx[k].ext == ext {
			return k
		}
	}
	return -1
}

// cantp_took acts on what a frame made of reception `k`: its Flow Control kept for the next step,
// a reception given up said once per message, and one that ended let go.
fn (mut e Engine) cantp_took(k int, took isotp.Took) {
	r := e.ctp_rx[k]
	if took.fc.len > 0 {
		// its node answers none under a drop fault, one armed since the transfer began too
		e.cantp_answerer(r.id, r.ext) or {
			e.ctp_rx.delete(k)
			return
		}
		e.ctp_out << cantp_frame(r.fc_id, r.fc_ext, took.fc)
	}
	if took.dropped != '' {
		e.say_once('${r.name}/rx', '${r.name}: a message it answers was given up: ${took.dropped}')
	}
	if !e.ctp_rx[k].rx.receiving() {
		e.ctp_rx.delete(k)
	}
}

// cantp_send hands `frames` to `send`, and keeps a Flow Control it took that a message of its own
// awaits for that message to read at the next step.
fn (mut e Engine) cantp_send(frames []transport.CanFrame, send fn (f transport.CanFrame) bool) {
	for f in frames {
		// queued a step ago: a drop fault armed since holds it back too
		if e.cantp_dropped(f.id, f.extended) {
			continue
		}
		if send(f) && e.ctp_tx.any(it.fc_id == f.id && it.fc_ext == f.extended) {
			e.ctp_local << f
		}
	}
}

// step_cantp moves its CAN TP on at the step's clock: the Flow Controls made of frames read
// since the last step go out, its own frames sent then are read, and each message it sends gives
// the Consecutive Frames due. A message whose Flow Control did not come, and a reception whose
// frames stopped, ends there, said once per message.
fn (mut e Engine) step_cantp(send fn (f transport.CanFrame) bool) {
	if e.ctp_tx.len == 0 && e.ctp_rx.len == 0 && e.ctp_out.len == 0 && e.ctp_local.len == 0 {
		return
	}
	// the clock moves on by the time this step's writes take, all of them: a Consecutive Frame's
	// separation counts from when it was out
	t0 := time.sys_mono_now()
	began_ms := e.now_ms
	read := e.ctp_out
	e.ctp_out = []
	local := e.ctp_local
	e.ctp_local = []
	e.cantp_send(read, send)
	for f in local {
		e.cantp_read(f)
	}
	made := e.ctp_out
	e.ctp_out = []
	e.cantp_send(made, send)
	for k := 0; k < e.ctp_tx.len; k++ {
		due := e.ctp_tx[k].out.poll(e.now_ms)
		if due.len > 0 {
			for data in due {
				cf := cantp_frame(e.ctp_tx[k].id, e.ctp_tx[k].ext, data)
				if !send(cf) {
					e.ctp_tx[k].out.abort('the bus did not take one of its Consecutive Frames')
					break
				}
				if e.ctp_tx[k].local {
					e.ctp_local << cf
				}
			}
			e.now_ms = began_ms + f64(time.sys_mono_now() - t0) / 1_000_000.0
			e.ctp_tx[k].out.wrote(e.now_ms)
		}
		end := e.ctp_tx[k].out.end()
		if end == .open {
			continue
		}
		if end == .failed {
			tag := e.ctp_tx[k].out.tag
			e.say_once('${tag}/tp/failed', '${tag}: ${e.ctp_tx[k].out.detail}')
		}
		e.ctp_tx.delete(k)
		k--
	}
	for k := 0; k < e.ctp_rx.len; k++ {
		why := e.ctp_rx[k].rx.poll(e.now_ms)
		if why != '' {
			name := e.ctp_rx[k].name
			e.say_once('${name}/rx', '${name}: a message it answers was given up: ${why}')
			e.ctp_rx.delete(k)
			k--
		}
	}
}

// cantp_due is when its CAN TP next needs a step: now with a frame to send or read, else the
// next Consecutive Frame or the end of a wait; none with nothing going on.
fn (e &Engine) cantp_due() ?f64 {
	if e.ctp_out.len > 0 || e.ctp_local.len > 0 {
		return e.now_ms
	}
	mut next := 0.0
	mut any := false
	for t in e.ctp_tx {
		if due := t.out.due_ms() {
			if !any || due < next {
				next = due
				any = true
			}
		}
	}
	for r in e.ctp_rx {
		if due := r.rx.due_ms() {
			if !any || due < next {
				next = due
				any = true
			}
		}
	}
	if !any {
		return none
	}
	return next
}

// cantp_note says what a node does by CAN TP, '' for nothing: how many of its messages it sends
// carried, and how many messages' First Frames it answers with Flow Control.
pub fn cantp_note(ecu SimEcu) string {
	carried := ecu.messages.filter(it.msg.tp.carried).len
	answers := ecu.messages.filter(it.msg.tp.answers).len
	mut parts := []string{}
	if carried > 0 {
		parts << 'sends ${carried} of its messages as a First Frame and the Consecutive Frames its receiver\'s Flow Control clears'
	}
	if answers > 0 {
		parts << 'answers the First Frames of ${answers} message${if answers == 1 { '' } else { 's' }} with Flow Control'
	}
	if parts.len == 0 {
		return ''
	}
	return 'by CAN TP, where the bus is classic: ' + parts.join('; ')
}

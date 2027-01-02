// sim — the simulation engine: simulated ECUs (nodes) that send/receive frames
// on a network per its database, driving signals from generators and answering
// requests. GUI-free and deterministic: the engine produces frames for a given
// logical time, so it can run live (real clock) or be unit-tested step-by-step.
//
// An ECU "owns" the messages whose DBC transmitter is its name
// (candb.Database.messages_from). Cyclic messages (GenMsgCycleTime) are sent on a
// period; request/response is expressed as rules. Behaviour is declarative —
// per-signal value generators (const/sine/sawtooth/counter/stepmod) — with a
// scripting layer left for later.
module sim

import math
import time
import blobly.candb
import blobly.j1939
import blobly.project
import blobly.transport

// Gen is a signal value generator. Fields are reused per kind (see constructors).
pub struct Gen {
pub:
	kind   string // 'const' | 'sine' | 'sawtooth' | 'counter' | 'stepmod'
	offset f64    // const value / sine bias / saw min / counter start / step base
	amp    f64    // sine amplitude / saw max / step count
	freq   f64    // sine ω (rad/s·t) / saw+step period (s)
	phase  f64    // sine phase (rad)
	step   f64 = 1.0 // counter increment per send
	modulo f64    // counter wrap (0 = none)
}

pub fn gen_const(v f64) Gen {
	return Gen{ kind: 'const', offset: v }
}

// gen_sine: offset + amp*sin(freq*t + phase).
pub fn gen_sine(offset f64, amp f64, freq f64, phase f64) Gen {
	return Gen{ kind: 'sine', offset: offset, amp: amp, freq: freq, phase: phase }
}

// gen_sawtooth: ramps min→max over `period` seconds, repeating.
pub fn gen_sawtooth(min f64, max f64, period f64) Gen {
	return Gen{ kind: 'sawtooth', offset: min, amp: max, freq: period }
}

// gen_counter: start + step*sendCount, optionally wrapped at modulo.
pub fn gen_counter(start f64, step f64, modulo f64) Gen {
	return Gen{ kind: 'counter', offset: start, step: step, modulo: modulo }
}

// gen_stepmod: base + (floor(t/period) mod count) — a staircase (gears, flags).
pub fn gen_stepmod(period f64, count f64, base f64) Gen {
	return Gen{ kind: 'stepmod', offset: base, amp: count, freq: period }
}

// follows_time is whether the generator's value moves with time on its own (sine, sawtooth,
// stepmod): what can start a change send. A const never changes, and a counter moves only with a
// send, so neither starts one.
pub fn (g Gen) follows_time() bool {
	return g.kind in ['sine', 'sawtooth', 'stepmod']
}

// value evaluates the generator at time t (seconds) for send index n.
pub fn (g Gen) value(t f64, n int) f64 {
	return match g.kind {
		'sine' { g.offset + g.amp * math.sin(g.freq * t + g.phase) }
		'sawtooth' {
			frac := t / g.freq - math.floor(t / g.freq)
			g.offset + (g.amp - g.offset) * frac
		}
		'counter' {
			v := g.offset + g.step * f64(n)
			if g.modulo > 0 { v - math.floor(v / g.modulo) * g.modulo } else { v }
		}
		'stepmod' {
			s := math.floor(t / g.freq)
			g.offset + (s - math.floor(s / g.amp) * g.amp)
		}
		else { g.offset } // 'const'
	}
}

// SimSignal binds a DBC signal name to a generator.
pub struct SimSignal {
pub:
	name string
	gen  Gen
}

// SimMessage is one message an ECU sends: the DBC definition + a generator per
// signal + a cyclic period (0 = event/response-driven, not auto-sent).
pub struct SimMessage {
pub mut:
	msg       candb.Message
	period_ms int
	signals   []SimSignal
	e2e       []E2e // alive counter + checksum per window, stamped after the generators (see e2e.v)
	fault     Fault // deliberate misbehaviour (see fault.v)
	off       bool  // switched off in the project: never sent, whatever fault is armed (switch_off)
	set       []SetValue // signals a script holds at a value, over the generators (see setsignal.v)
	send_n    int   // times sent so far (drives signal generators)
	// The E2E alive counter's own index, separate from send_n. freeze_counter must stall the
	// PROTECTION counter without also stalling every `counter` generator in the message — a
	// message can carry both an alive counter and an unrelated application counter, and
	// freezing the second is behaviour nobody asked for.
	// `e2e_n` is the NEXT counter value to use; `last_e2e` is the one actually transmitted.
	//
	// Keeping both removes the freeze transition state entirely. A frozen frame simply re-sends
	// last_e2e and leaves e2e_n alone, so:
	//   - freezing repeats the last value IMMEDIATELY, instead of advancing once more first
	//     (a one-frame timed freeze used to change nothing at all);
	//   - recovery needs no flag, because e2e_n was never consumed during the freeze — which
	//     also means nothing to lose when the engine is rebuilt mid-fault.
	e2e_n    int
	last_e2e int
	has_tx   bool // whether last_e2e means anything yet
	// per window group, the frames a freeze naming that window held it back: the window carries
	// the shared counter less its lag, so it resumes one step past what it repeated
	lag map[string]int
	next_ms  f64  // next due time
	last_t   f64  // when due_frames last handed a frame of it out (s): what its generators read
	last_n   int = -1 // that frame's send index; -1 = none handed out (all dropped, or not due yet)
	last_set  []SetValue // the values set when that frame was built
	last_data []u8 // that frame's payload: which signals it carried (candb.Message.carried)
	last_mono u64  // when it was sent on the host's monotonic clock: which of two frames is newer
	ev       ChangeState // sending on a change (Message.on_change)
	// sent by the row's track (candb.Message.by_track, track.v): the payload of the occurrence
	// being sent
	rec []u8
	// the address the frame being built goes to where that is not the message's own (-1): a
	// recorded transfer's (track.v), or the one an answer to a J1939 Request goes to (answer)
	to int = -1
	// a J1939 Request asked for it (Engine.requested) and the next step answers: the address a
	// PDU1 group then goes to, -1 for none asked
	asked int = -1
	chg      ChangeRule  // the message's rule for that, read once (change_rule)
}

// ChangeRule is a message's rule for being sent on a change (candb.ChangeSends), kept by its
// SimMessage once read.
pub struct ChangeRule {
pub mut:
	known bool
	rule  candb.ChangeSends
}

// change_rule is the message's rule for being sent on a change, read from its database the first
// time it is asked.
fn (mut m SimMessage) change_rule() candb.ChangeSends {
	if !m.chg.known {
		m.chg = ChangeRule{
			known: true
			rule:  m.msg.change_sends()
		}
	}
	return m.chg.rule
}

// ChangeState is where a message sent on a change stands: the raw values its time-driven
// generators gave when last looked at, how many sends a change still owes, the earliest the next
// of them may go, and the earliest any send of it may go by its GenMsgDelayTime after the last (ms).
pub struct ChangeState {
pub mut:
	raws    []u64
	set     []SetValue // the values set when last looked at (setsignal.v)
	seen    bool
	left    int
	next_ms f64
	hold_ms f64
}

// e2e_value is the counter this frame should carry: the last transmitted one while every window is
// frozen, so the stall begins with the very first faulted frame rather than after one more advance.
pub fn (m SimMessage) e2e_value() int {
	if m.fault.kind == .freeze_ctr && m.fault.group == '' && m.has_tx {
		return m.last_e2e
	}
	return m.e2e_n
}

// e2e_value_for is the counter window `w` carries in this frame: e2e_value less the window's lag,
// or the value it carried last while a freeze naming it holds it.
pub fn (m SimMessage) e2e_value_for(w E2e) int {
	if m.fault.kind == .freeze_ctr && m.fault.group != '' && m.fault.holds(w) && m.has_tx {
		return m.last_e2e - m.lag[w.group]
	}
	return m.e2e_value() - m.lag[w.group]
}

// stamp_e2e stamps every window's counter and checksum onto `data`.
fn (m SimMessage) stamp_e2e(mut data []u8) {
	for w in m.e2e {
		w.apply(m.msg, mut data, m.e2e_value_for(w))
	}
}

// advance_e2e records what was just sent and moves the counter on — unless frozen, in which
// case e2e_n is left untouched so recovery resumes exactly one step later with no flag to keep.
// A freeze of one window moves the counter on and that window's lag with it, so it keeps its value.
pub fn (mut m SimMessage) advance_e2e() {
	if m.fault.kind == .freeze_ctr && m.fault.group != '' && m.has_tx {
		for w in m.e2e {
			if m.fault.holds(w) {
				m.lag[w.group] = m.lag[w.group] + 1
			}
		}
	}
	v := m.e2e_value()
	m.last_e2e = v
	m.has_tx = true
	// ALWAYS one past what was sent. The freeze lives in e2e_value (which re-sends last_e2e),
	// not here: leaving the pointer unadvanced meant the first recovered frame repeated the
	// frozen value all over again.
	m.e2e_n = v + 1
}

// on_request is whether a J1939 Request can ask for the message: an extended one its database
// declares J1939, which has a parameter group (Engine.requested).
pub fn (m SimMessage) on_request() bool {
	return m.msg.j1939 && m.msg.ext
}

// sends is whether the node sends the message on its own: on its cycle, at the occurrences its
// row's track holds (candb.Message.by_track), or on a change of a generator of it that moves
// with time, where a change of that signal sends it (step_change).
pub fn (m SimMessage) sends() bool {
	if m.msg.tp.flow_only() {
		return false // a Flow Control frame: an answer, never sent on its own
	}
	if m.period_ms > 0 || m.msg.by_track {
		return true
	}
	rule := m.msg.change_sends()
	for s in m.signals {
		if !s.gen.follows_time() {
			continue
		}
		sig := m.msg.signal_named(s.name) or { continue }
		if rule.sent_on(sig) {
			return true
		}
	}
	return false
}

// change_raws is the raw value each generator that moves with time (Gen.follows_time) gives its
// signal at time t (s), for the signals whose change sends the message (Message.sent_on), a value
// set on the signal standing in for it where the payload takes that value (payload_of): what a
// change is a change of. A multiplexed signal of a page the frame does not carry stays at the
// value it had when last carried, since nothing of it is on the wire. Beside each, whether a send
// it starts is repeated (Message.repeats_on).
fn (m SimMessage) change_raws(t f64, rule candb.ChangeSends) ([]u64, []bool) {
	mut out := []u64{cap: m.signals.len}
	mut repeats := []bool{cap: m.signals.len}
	mut taken := []bool{}
	mut data := []u8{}
	if m.set.len > 0 {
		data = m.payload(t, m.set)
		taken = set_taken(m.msg, data)
	}
	for s in m.signals {
		if !s.gen.follows_time() {
			continue
		}
		for i, sig in m.msg.signals {
			if sig.name != s.name {
				continue
			}
			if rule.sent_on(sig) {
				mut carried := true
				if sig.is_multiplexed {
					if data.len == 0 {
						data = m.payload(t, m.set)
					}
					carried = m.msg.carriage(data).carries(sig)
				}
				if carried {
					mut v := s.gen.value(t, 0)
					if taken.len > 0 && taken[i] {
						v = set_value_of(m.set, s.name) or { v }
					}
					out << sig.raw_from_phys(v)
				} else {
					out << if out.len < m.ev.raws.len { m.ev.raws[out.len] } else { u64(0) }
				}
				repeats << m.msg.repeats_on(sig)
			}
			break
		}
	}
	return out, repeats
}

// set_value_of is the value `set` holds `signal` at, its last entry's as payload_of encodes it;
// none where it holds none.
fn set_value_of(set []SetValue, signal string) ?f64 {
	for i := set.len - 1; i >= 0; i-- {
		if set[i].signal == signal {
			return set[i].value
		}
	}
	return none
}

// set_moves is whether the values set going from `before` to m.set changes, in the payload the
// next frame carries at time t (s), a signal whose change sends the message (Message.sent_on): a
// value set where the frame carries the signal, at a raw value other than the one it carried.
// And whether the send it starts is repeated (Message.repeats_on).
fn (m SimMessage) set_moves(before []SetValue, t f64, rule candb.ChangeSends) (bool, bool) {
	if before.len == 0 && m.set.len == 0 {
		return false, false
	}
	was := m.payload(t, before)
	now := m.payload(t, m.set)
	if was == now {
		return false, false
	}
	carried_was := m.msg.carriage(was)
	carried_now := m.msg.carriage(now)
	mut moved := false
	mut repeats := false
	for sig in m.msg.signals {
		if !rule.sent_on(sig) {
			continue
		}
		in_was := carried_was.carries(sig)
		in_now := carried_now.carries(sig)
		if in_was != in_now || (in_now && sig.raw_value(was) != sig.raw_value(now)) {
			moved = true
			repeats = repeats || m.msg.repeats_on(sig)
		}
	}
	return moved, repeats
}

// payload is the message's signals at time t (s) (payload_of): its generators' values, then the
// values `set` holds, so a set switch picks the page and a set value goes over its generator's; the
// bits no signal covers at the message's fill: what build protects and sends.
fn (m SimMessage) payload(t f64, set []SetValue) []u8 {
	mut vals := []SetValue{cap: m.signals.len + set.len}
	for s in m.signals {
		vals << SetValue{ signal: s.name, value: s.gen.value(t, m.send_n) }
	}
	vals << set
	mut data := payload_of(m.msg, vals)
	m.msg.fill_unused(mut data)
	return data
}

// build encodes the message's payload at time t (s) into a CAN frame, faulted and protected, so
// the checksum covers the values set and the fill. A message sent by its row's track starts
// from the payload of the occurrence being sent (recorded, track.v). A J1939 message goes to
// `to` where that is set: a transfer as it was recorded, an answer to its requester.
pub fn (mut m SimMessage) build(t f64) transport.CanFrame {
	mut data := if m.msg.by_track && m.rec.len > 0 { m.recorded(t) } else { m.payload(t, m.set) }
	// An out-of-range value goes in BEFORE protection, so the frame arrives with a valid
	// checksum and the receiver reaches its range handling instead of rejecting a CRC error.
	m.fault.apply_pre(m.msg, mut data)
	// End-to-end protection goes over the finished payload — the counter and checksum have to
	// reflect what is actually on the wire, including every generator's contribution.
	m.stamp_e2e(mut data)
	f := transport.CanFrame{
		id:       if m.to >= 0 { j1939.sent_to(m.msg.id, u8(m.to)) } else { m.msg.id }
		extended: m.msg.ext
		data:     data
	}
	// the format its database states for it (#607); none, or one the payload cannot take, leaves
	// it to the row
	return project.declared_format(m.msg).stamp(f) or { f }
}

// ResponseRule: when a frame with id `req_id` arrives, reply with `resp_id`
// carrying the request payload with `add` added to byte `byte_index` (mod 256).
pub struct ResponseRule {
pub:
	req_id     u32
	resp_id    u32
	resp_ext   bool
	byte_index int
	add        u8
}

// SimEcu is a simulated node: the messages it sends + its response rules.
pub struct SimEcu {
pub mut:
	name     string
	messages []SimMessage
	rules    []ResponseRule
	nm_tx    []NmTx // its NM announcement, when it announces (nm_tx.v)
}

// Engine drives a set of ECUs against a logical clock.
pub struct Engine {
pub mut:
	ecus []SimEcu
	// the fault and value tables' change counts at this engine's last stamp, and its node count
	// then (apply_injected): -1 before the first, and what code that replaces a node in place
	// sets it back to, since only a change of their number is noticed
	fault_gen    u64
	value_gen    u64
	stamped_ecus int = -1
	// the wire and row its frames go out on (transmit sets them), which decide whether a J1939
	// message's frame goes out classic and so as a BAM
	iface string
	row   string
	// the BAMs in progress, a transfer at a time per source address (j1939.Pacer), each tagged
	// with the frame it carries (tp_sent), which becomes its message's last sent once whole
	tp j1939.Pacer
	// the RTS/CTS connections its nodes send (one per source and destination), and the ones it
	// answers for the addresses its nodes' J1939 messages are sent from
	conns   []j1939.Originator
	answers j1939.Responder
	// the frames of those connections it sent that its own connections have yet to read (local),
	// and the ones it made of frames it read (on_frame), which the next step sends
	local  []transport.CanFrame
	answer []transport.CanFrame
	// CAN TP (cantp.v): the carried messages its nodes are sending and the ones they answer with
	// Flow Control, the Flow Controls made of frames read (on_frame), which the next step sends,
	// and its own frames a message between two of its nodes has yet to read
	ctp_tx    []CtpTx
	ctp_rx    []CtpRx
	ctp_out   []transport.CanFrame
	ctp_local []transport.CanFrame
	// the clock of the last step, which on_frame reads
	now_ms f64
	// why a message is never sent, said once per message (take_notes), and which were said
	notes []string
	said  map[string]bool
	// the row's track (track.v): the occurrences its nodes send, in time order, the span they
	// loop over (above 0 for a row with a track, whatever nodes are on), the track's clock,
	// and the next occurrence with the pass over the span it is in, placed from the clock at
	// the first step
	track        []TrackPoint
	track_span   f64
	trk          TrackClock
	track_i      int
	track_pass   int
	track_placed bool
mut:
	tp_sent map[int]LastSent
	tp_next int
}

// LastSent is a message's frame as step built it: whose, and when (s), its send index, the values
// set and its payload — what its message's `last_t`/`last_n`/`last_set`/`last_data` become once
// the frame is on the wire (SimMessage.sent).
struct LastSent {
	ecu  string
	msg  string
	t    f64
	n    int
	set  []SetValue
	data []u8
}

// carried is an engine with no nodes that carries on this one's transfers — its BAMs, the
// connections it sends and answers and their frames its own have yet to read, its CAN TP
// messages — and what it has
// said, for a simulation rebuilt mid-run, whose nodes the caller then adds: a rebuild neither cuts
// a transfer short on the wire nor says a note again.
pub fn (e &Engine) carried() Engine {
	return Engine{
		tp:      e.tp
		tp_sent: e.tp_sent
		tp_next: e.tp_next
		conns:   e.conns
		answers: e.answers
		local:   e.local
		answer:  e.answer
		ctp_tx:    e.ctp_tx
		ctp_rx:    e.ctp_rx
		ctp_out:   e.ctp_out
		ctp_local: e.ctp_local
		now_ms:  e.now_ms
		said:    e.said
	}
}

// take_notes is what the engine has to say since it was last asked: a message it never sends, a
// connection that did not complete (once per message and outcome).
pub fn (mut e Engine) take_notes() []string {
	out := e.notes
	e.notes = []
	return out
}

// Carry is what an engine rebuild carries over, kept by the caller for the whole run: each
// message's counters, and where a message sent on a change stands (a burst's remaining
// repetitions, its delay boundary).
pub struct Carry {
pub mut:
	counters map[string]int
	changes  map[string]ChangeState
	track    TrackClock // the track's clock, so a rebuilt engine goes on where the track stands
}

// save_state / restore_state carry alive counters and change-send state across an engine
// rebuild, through a Carry the caller owns and keeps for the whole run.
//
// Toggling ONE ECU's checkbox rebuilds the WHOLE engine. Without this, every other protected
// message restarts its counter at zero at that moment, and a receiver checking the sequence
// rejects the next frame from an ECU nobody touched — a fault injected by using the panel.
//
// The cache has to outlive the engine, not just the previous one: disabling an ECU removes it
// from the engine entirely, so carrying state from `prev` alone lost it, and re-enabling
// restarted the counter at zero — a BACKWARD jump, which is exactly what a sequence check is
// looking for. A node switched off and on again resumes where it stopped.
//
// Keyed by ECU and message NAME, so it survives index shifts. A message with no cached entry
// keeps its zero, which is correct: it has genuinely not been sent.
pub fn (e Engine) save_state(mut c Carry) {
	// change-send state only of the ECUs in this engine: a node switched off and on again starts
	// from its values then, not from a burst it was in when it left
	c.changes = map[string]ChangeState{}
	c.track = e.trk
	for ecu in e.ecus {
		for m in ecu.messages {
			c.counters['${ecu.name}|${m.msg.name}'] = m.send_n
			c.counters['e2e|${ecu.name}|${m.msg.name}'] = m.e2e_n
			c.counters['e2elast|${ecu.name}|${m.msg.name}'] = if m.has_tx { m.last_e2e } else { -1 }
			if m.ev.seen {
				c.changes['${ecu.name}|${m.msg.name}'] = m.ev
			}
			for g, n in m.lag {
				c.counters['e2elag|${ecu.name}|${m.msg.name}|${g}'] = n
			}
		}
	}
}

pub fn (mut e Engine) restore_state(c Carry) {
	from := c.counters
	e.trk = c.track
	for i := 0; i < e.ecus.len; i++ {
		for j := 0; j < e.ecus[i].messages.len; j++ {
			if ev := c.changes['${e.ecus[i].name}|${e.ecus[i].messages[j].msg.name}'] {
				e.ecus[i].messages[j].ev = ev
			}
			if n := from['${e.ecus[i].name}|${e.ecus[i].messages[j].msg.name}'] {
				e.ecus[i].messages[j].send_n = n
			}
			if n := from['e2e|${e.ecus[i].name}|${e.ecus[i].messages[j].msg.name}'] {
				e.ecus[i].messages[j].e2e_n = n
			}
			// the transmitted value too: a rebuild mid-freeze that kept only the NEXT counter
			// left the frozen value unknown, and the frame after recovery repeated it
			if n := from['e2elast|${e.ecus[i].name}|${e.ecus[i].messages[j].msg.name}'] {
				if n >= 0 {
					e.ecus[i].messages[j].last_e2e = n
					e.ecus[i].messages[j].has_tx = true
				}
			}
			for w in e.ecus[i].messages[j].e2e {
				if n := from['e2elag|${e.ecus[i].name}|${e.ecus[i].messages[j].msg.name}|${w.group}'] {
					e.ecus[i].messages[j].lag[w.group] = n
				}
			}
		}
	}
}

// all_due_by_ms is when every cyclic message of a freshly built engine has been due at least
// once: its latest first due time (GenMsgStartDelayTime), 0 with none.
pub fn (e Engine) all_due_by_ms() f64 {
	mut by := 0.0
	for ecu in e.ecus {
		for m in ecu.messages {
			if m.period_ms > 0 && !m.msg.by_track && m.next_ms > by {
				by = m.next_ms
			}
		}
	}
	return by
}

// due_frames advances every cyclic message whose period has elapsed by now_ms and
// returns the frames to transmit (also bumping send counters / next-due times). A frame returned
// is taken as sent; a caller whose transport can refuse uses step.
pub fn (mut e Engine) due_frames(now_ms f64) []transport.CanFrame {
	mut out := &FrameBox{}
	e.step(now_ms, fn [mut out] (f transport.CanFrame) bool {
		out.frames << f
		return true
	})
	return out.frames
}

// FrameBox collects frames from inside a closure, which captures by value.
@[heap]
struct FrameBox {
mut:
	frames []transport.CanFrame
}

// step advances every cyclic message whose period has elapsed by now_ms — and sends the
// occurrences of the row's track that are due (step_track) —, handing each frame due to
// `send`, which says whether the transport took it (a message on the id its node announces NM on
// is that announcement's, nm_tx.v, and is not sent besides it): only a frame taken — for a BAM, its
// every frame — is the message's LAST SENT (`last_t`/`last_n`/`last_set`/`last_data`, what a
// described server's live DID reads), so a frame refused — a listen-only wire, a bus that is down —
// or dropped by a fault leaves it as it was.
pub fn (mut e Engine) step(now_ms f64, send fn (f transport.CanFrame) bool) {
	e.now_ms = now_ms
	e.carry_local(send)
	e.step_cantp(send)
	e.step_track(now_ms, send)
	for i := 0; i < e.ecus.len; i++ {
		for j := 0; j < e.ecus[i].messages.len; j++ {
			mut m := &e.ecus[i].messages[j]
			if e.ecus[i].announces(m.msg.id, m.msg.ext) {
				continue
			}
			// a Flow Control frame is sent as the answer to a First Frame alone (cantp.v)
			if m.msg.tp.flow_only() {
				continue
			}
			if m.asked >= 0 && !e.waits(*m) {
				m.answer(now_ms, mut e, e.ecus[i].name, send)
			}
			if m.msg.by_track {
				continue
			}
			if m.period_ms > 0 && now_ms + 1e-6 >= m.next_ms && now_ms + 1e-6 >= m.ev.hold_ms {
				m.emit(now_ms, mut e, e.ecus[i].name, send)
				m.next_ms += f64(m.period_ms)
				if m.next_ms <= now_ms {
					m.next_ms = now_ms + f64(m.period_ms)
				}
			}
			m.step_change(now_ms, mut e, e.ecus[i].name, send)
		}
	}
	e.step_nm(now_ms, send)
	// a pacer or responder with nothing in hand is not asked: an empty answer is an allocation
	if e.tp.pending() > 0 {
		e.step_tp(now_ms, send)
	}
	// a transfer replaced while waiting, or dropped, carries no frame any more
	if e.tp_sent.len > e.tp.pending() {
		for tag in e.tp_sent.keys() {
			if !e.tp.has(tag) {
				e.tp_sent.delete(tag)
			}
		}
	}
	// a connection whose lane another sender took ends unsent; one past its wait is aborted, and so
	// are the ones it answers whose packets stopped
	for k := 0; k < e.conns.len; k++ {
		out := if e.conns[k].take_lane(time.sys_mono_now()) {
			e.conns[k].poll(now_ms)
		} else {
			e.conns[k].lost()
		}
		e.send_conn(out.frames, send)
		if out.end != .open {
			e.conn_ended(e.conns[k], out)
			e.conns.delete(k)
			k--
		}
	}
	if e.answers.pending() > 0 {
		e.send_conn(e.answers.poll(now_ms), send)
	}
}

// step_tp hands `send` the BAM frames due, and makes a whole transfer's frame its message's last
// sent.
fn (mut e Engine) step_tp(now_ms f64, send fn (f transport.CanFrame) bool) {
	t0 := time.sys_mono_now()
	for d in e.tp.take(now_ms) {
		sent := send(d.frame)
		if e.tp.settle(d, sent, j1939.returned_ms(now_ms, t0)) {
			if last := e.tp_sent[d.tag] {
				e.record_sent(last)
			}
		}
		if !e.tp.has(d.tag) {
			e.tp_sent.delete(d.tag)
		}
	}
}

// record_sent makes `last` its message's last sent, unless a later frame of it already is.
fn (mut e Engine) record_sent(last LastSent) {
	for mut ecu in e.ecus {
		if ecu.name != last.ecu {
			continue
		}
		for mut m in ecu.messages {
			if m.msg.name == last.msg && last.n > m.last_n {
				m.sent(last)
				return
			}
		}
	}
}

// sent makes `last`, now on the wire, the message's last sent.
fn (mut m SimMessage) sent(last LastSent) {
	m.last_t = last.t
	m.last_n = last.n
	m.last_set = last.set
	m.last_data = last.data
	m.last_mono = time.sys_mono_now()
}

// waits is whether the answer a Request is owed stays owed for now: one that goes out as an
// RTS/CTS connection (emit's rule) while a connection from its address to the node that asked
// is going on, since connect opens no second.
fn (e &Engine) waits(m SimMessage) bool {
	if m.asked == int(j1939.addr_global)
		|| !e.conns.any(it.sa == u8(m.msg.id & 0xFF) && it.da == u8(m.asked)) {
		return false
	}
	f := transport.CanFrame{
		id:       j1939.sent_to(m.msg.id, u8(m.asked))
		extended: m.msg.ext
		data:     []u8{len: if m.msg.by_track && m.rec.len > 0 {
			m.rec.len
		} else {
			m.msg.payload_len()
		}}
		row:      e.row
	}
	out := transport.framed_for_wire(e.iface, project.declared_format(m.msg).stamp(f) or { f })
	return j1939.needs_connection(f, m.msg.j1939, out.fd)
}

// answer sends the message once more, as a J1939 Request asked (Engine.requested): a PDU1 group
// to the address asked for it, a message sent by the row's track with the payload of the
// occurrence it sent last (its first, before any).
fn (mut m SimMessage) answer(now_ms f64, mut e Engine, ecu string, send fn (f transport.CanFrame) bool) {
	was := m.to
	m.to = m.asked
	m.asked = -1
	m.emit(now_ms, mut e, ecu, send)
	m.to = was
}

// emit builds the message's frame at now_ms and hands it to `send` through the engine `e` it
// belongs to, as ECU `ecu`'s (Engine.emit: one frame, or a J1939 message's BAM on the engine's
// pacer, which makes it the last sent once whole).
fn (mut m SimMessage) emit(now_ms f64, mut e Engine, ecu string, send fn (f transport.CanFrame) bool) {
	mut f := m.build(now_ms / 1000.0)
	if m.fault.apply_post(m.msg, m.e2e, mut f.data) {
		last := LastSent{
			ecu:  ecu
			msg:  m.msg.name
			t:    now_ms / 1000.0
			n:    m.send_n
			set:  m.set
			data: f.data
		}
		if e.emit(f, m.msg, send, last) {
			m.sent(last)
		}
	}
	m.send_n++ // generators keep running: a drop is a lost frame, not a stopped ECU
	// The PROTECTION counter is what freezes. A dropped frame still advances it, so
	// recovery shows a gap rather than a stall — the difference a receiver uses to
	// tell a lost frame from a stuck sender.
	m.advance_e2e()
	if m.change_rule().any() {
		m.ev.hold_ms = now_ms + f64(m.msg.delay_ms)
	}
}

// change_gap_ms is the least time between two change sends of a message whose file states
// neither GenMsgCycleTimeFast nor GenMsgDelayTime: the rate a changing generator is sent at,
// rather than the simulation loop's.
pub const change_gap_ms = 10

// step_change sends a message that is sent on a change (Message.on_change) when the raw value of
// one of the signals that send it (Message.sent_on) changes — by a generator that moves with time
// (a counter moving with a send is no change), or by a value a script sets or lets go of
// (setsignal.v): once, and where the signal's send is repeated (Message.repeats_on) its
// repetitions more times, a fast cycle apart, no send of it (a cyclic one included) closer
// than the delay to the one before, change_gap_ms apart where the file states neither, none before
// its start delay (a change during it sent when it ends). The values when first looked at are
// where it starts, not a change.
fn (mut m SimMessage) step_change(now_ms f64, mut e Engine, ecu string, send fn (f transport.CanFrame) bool) {
	rule := m.change_rule()
	if !rule.any() {
		return
	}
	t := now_ms / 1000.0
	raws, repeats := m.change_raws(t, rule)
	if !m.ev.seen {
		m.ev.seen = true
		m.ev.raws = raws
	} else {
		mut moved, mut repeat := m.set_moves(m.ev.set, t, rule)
		for i, raw in raws {
			if i >= m.ev.raws.len || raw != m.ev.raws[i] {
				moved = true
				repeat = repeat || repeats[i]
			}
		}
		if moved {
			m.ev.raws = raws
			// never fewer than a change before it still owes
			m.ev.left = math.max(m.ev.left, 1 + if repeat { m.msg.repetitions } else { 0 })
		}
	}
	m.ev.set = m.set
	if m.ev.left <= 0 || now_ms + 1e-6 < m.ev.next_ms || now_ms + 1e-6 < m.ev.hold_ms
		|| now_ms + 1e-6 < f64(m.msg.start_delay_ms) {
		return
	}
	// a change of a message still going out by CAN TP is sent once that transfer has ended
	if e.cantp_sending(m.msg.id, m.msg.ext) {
		return
	}
	m.emit(now_ms, mut e, ecu, send)
	m.ev.left--
	mut gap := if m.ev.left > 0 { m.msg.cycle_fast_ms } else { 0 }
	if gap <= 0 && m.msg.delay_ms <= 0 {
		gap = change_gap_ms
	}
	m.ev.next_ms = now_ms + f64(gap)
}

// loop_wait_ms is the longest a simulation loop's receive waits when nothing is due sooner: how
// late it sees a stop or an injected fault.
pub const loop_wait_ms = 5

// since_ms is the time since `t0_ns` on the monotonic clock (time.sys_mono_now), in ms — the
// clock a simulation loop runs its engine on, since time.ticks() is the 15.6 ms tick on Windows.
pub fn since_ms(t0_ns u64) f64 {
	return f64(time.sys_mono_now() - t0_ns) / 1e6
}

// next_due_ms is when the engine's next cyclic message, track occurrence, change send's next repetition, answer
// to a J1939 Request, NM announcement, BAM frame (its pacer's), connection frame (one step holds for the next) or
// CAN TP frame (cantp_due) is due
// on its clock, or none. A released announcement is not due: it sends nothing until a request.
pub fn (e &Engine) next_due_ms() ?f64 {
	mut next := 0.0
	mut any := false
	if e.local.len > 0 || e.answer.len > 0 {
		next = e.now_ms
		any = true
	}
	if t := e.tp.next_ms(e.now_ms) {
		if !any || t < next {
			next = t
			any = true
		}
	}
	if due := e.track_due() {
		if !any || due < next {
			next = due
			any = true
		}
	}
	if due := e.cantp_due() {
		if !any || due < next {
			next = due
			any = true
		}
	}
	// by reference: a message carries its whole database message, which a copy per pass would copy
	for ecu in e.ecus {
		for j in 0 .. ecu.messages.len {
			m := &ecu.messages[j]
			if m.msg.tp.flow_only() {
				continue
			}
			// a Request's answer is due now, unless it waits for a connection to end
			if m.asked >= 0 && !e.waits(*m) && (!any || e.now_ms < next) {
				next = e.now_ms
				any = true
			}
			if m.msg.by_track {
				continue
			}
			// the frame its node announces NM on is that announcement's (step), due below
			if ecu.announces(m.msg.id, m.msg.ext) {
				continue
			}
			// a send is held back to its delay after the one before (ChangeState.hold_ms)
			if m.period_ms > 0 {
				due := math.max(m.next_ms, m.ev.hold_ms)
				if !any || due < next {
					next = due
					any = true
				}
			}
			// a change waiting for its message's CAN TP transfer is sent when that ends, which
			// cantp_due wakes the loop for
			if m.ev.left > 0 && !e.cantp_sending(m.msg.id, m.msg.ext) {
				due := math.max(math.max(m.ev.next_ms, m.ev.hold_ms), f64(m.msg.start_delay_ms))
				if !any || due < next {
					next = due
					any = true
				}
			}
		}
		for t in ecu.nm_tx {
			if !t.released && (!any || t.next_ms < next) {
				next = t.next_ms
				any = true
			}
		}
	}
	if !any {
		return none
	}
	return next
}

// recv_wait_ms is how long a simulation loop's receive may wait at now_ms: until the next due
// message (rounded up, so the pass after it finds the message due), at most loop_wait_ms.
pub fn (e &Engine) recv_wait_ms(now_ms f64) int {
	next := e.next_due_ms() or { return loop_wait_ms }
	if next <= now_ms {
		return 0
	}
	wait := math.ceil(next - now_ms)
	return if wait < loop_wait_ms { int(wait) } else { loop_wait_ms }
}

// sends_on is the send a simulation loop hands serve_pass and end_connections: a frame onto `bus`,
// true once the bus took it, until the loop lets go of the bus (BusHold.let_go) before it closes
// it. A loop builds it once, since a closure is an allocation; V keeps what a closure captures for
// as long as the process runs, so the send captures the hold and not the bus.
pub fn sends_on(mut bus transport.Bus) (fn (f transport.CanFrame) bool, &BusHold) {
	mut hold := &BusHold{}
	hold.bus = bus
	return fn [hold] (f transport.CanFrame) bool {
		mut h := unsafe { hold }
		if mut b := h.bus {
			b.send(f) or { return false }
			return true
		}
		return false
	}, hold
}

// BusHold is a simulation loop's bus as its send reaches it (sends_on); the loop's own thread
// sends through it and lets it go.
@[heap]
pub struct BusHold {
mut:
	bus ?transport.Bus
}

// let_go is the loop done sending: its send takes nothing after it.
pub fn (mut h BusHold) let_go() {
	h.bus = none
}

// serve_pass is one turn of the simulation loop of project row `row`, started at `t0_ns`
// (time.sys_mono_now): the injected faults, what is due sent through `send` (sends_on(bus)), then
// a receive on `bus` bounded by the next due message, answering the request it brings — the one
// body the GUI's and the headless runner's loops run each pass.
pub fn serve_pass(mut e Engine, mut bus transport.Bus, send fn (f transport.CanFrame) bool, t0_ns u64, iface string, row int, chan_name string) {
	// the tables stamped where they changed, so a fault a script injects mid-run takes effect on
	// the next frame; a tester's controls are filed by the row
	e.row = chan_name
	apply_injected(iface, mut e)
	transmit(mut e, send, since_ms(t0_ns), iface, row, chan_name)
	if frame := bus.recv(e.recv_wait_ms(since_ms(t0_ns))) {
		for resp in e.on_frame(frame) {
			bus.send(resp) or {}
		}
	}
}

// emit hands message `msg`'s frame `f` to `send` as one frame, or — a message its database says
// is carried by CAN TP, on a wire that frames it classic — starts its transfer (cantp_emit), or — j1939.message_frames: a
// message declared J1939 of more than 8 bytes going out classic — queues its BAM on the engine's
// pacer, whose frames `step` hands on bam_gap_ms apart, `last` becoming the message's last sent
// once the whole BAM is out (record_sent), or — to one node — opens its RTS/CTS connection
// (connect). True for the one frame sent or a connection opened; false for a frame refused, a BAM
// queued, or a message neither one frame nor the transport protocol carries, which is said once
// (take_notes).
fn (mut e Engine) emit(f transport.CanFrame, msg candb.Message, send fn (f transport.CanFrame) bool, last LastSent) bool {
	if !msg.j1939 {
		if e.cantp_carried(f, msg) {
			return e.cantp_emit(f, msg, send)
		}
		return send(f) // goes alone, whatever the wire's format
	}
	out := transport.framed_for_wire(e.iface, transport.CanFrame{ ...f, row: e.row })
	if j1939.needs_connection(f, msg.j1939, out.fd) {
		return e.connect(f, msg, send)
	}
	if j1939.goes_alone(f, msg.j1939, out.fd) {
		return send(f) // no array built for the frame that goes out as itself
	}
	frames := j1939.message_frames(f, msg.j1939, out.fd) or {
		e.say_once('${msg.name}/${msg.id}', '${msg.name} is never sent: ${err.msg()}')
		return false
	}
	if frames.len == 1 {
		return send(frames[0])
	}
	e.tp_next++
	e.tp_sent[e.tp_next] = last
	e.tp.add(e.iface, frames, e.tp_next)
	return false
}

// connect opens message `msg`'s RTS/CTS connection for frame `f`: its RTS handed to `send`, the
// rest driven by the frames on_frame reads and timed by step — or, aimed at an address another of
// its own nodes answers for, by step a hop at a time (carry_local). False — the period's message not sent — while a connection between the same two
// addresses is still going on, here or by another sender in this process (its lane).
fn (mut e Engine) connect(f transport.CanFrame, msg candb.Message, send fn (f transport.CanFrame) bool) bool {
	id := j1939.decompose(f.id)
	if e.conns.any(it.sa == id.sa && it.da == id.da()) {
		return false
	}
	mut o := j1939.connection_for(f, e.iface, 0) or {
		e.say_once('${msg.name}/${msg.id}', '${msg.name} is never sent: ${err.msg()}')
		return false
	}
	o.tag = msg.name
	if !o.take_lane(time.sys_mono_now()) {
		return false
	}
	rts := o.start(e.now_ms).frames
	if !send(rts[0]) {
		o.free_lane(time.sys_mono_now())
		return false
	}
	e.conns << o
	e.local << rts[0]
	return true
}

// carry_local hands `send` the connection frames made of frames read since the last step, and its
// own connections the connection frames it sent then (its own frames never come back to it off
// the wire), and `send` what they make of them: a connection
// between two of its nodes goes a hop a step — an RTS's CTS, a CTS's window, a window's CTS or
// acknowledgement — as it would between two nodes.
fn (mut e Engine) carry_local(send fn (f transport.CanFrame) bool) {
	sent := e.local
	e.local = []
	answer := e.answer
	e.answer = []
	e.send_conn(answer, send)
	for f in sent {
		e.send_conn(e.j1939_frame(f), send)
	}
}

// send_conn hands `send` a connection's `frames` in order, up to the first it refuses, and keeps
// those it took for its own connections to read at the next step (carry_local): a frame that did
// not go out is never read as sent, so a connection it belonged to times out rather than completes.
//
// Each packet renews its connection's lane first: a connection whose lane another sender took
// ends there, nothing more of it sent, its abort included (Originator.lost).
//
// The clock moves on by the time the writes took, and a connection that wrote waits for its answer
// from then (Originator.wrote), so a slow window is not timed out.
fn (mut e Engine) send_conn(frames []transport.CanFrame, send fn (f transport.CanFrame) bool) {
	if frames.len == 0 {
		return
	}
	t0 := time.sys_mono_now()
	mut sent := []transport.CanFrame{}
	mut lost := []u16{}
	for f in frames {
		id := j1939.decompose(f.id)
		if id.pgn() == j1939.pgn_tp_dt {
			pair := (u16(id.sa) << 8) | u16(id.da())
			if pair in lost {
				continue
			}
			if !e.keep_lane(id.sa, id.da()) {
				lost << pair
				continue
			}
		}
		if !send(f) {
			break
		}
		sent << f
	}
	e.local << sent
	e.now_ms += f64(time.sys_mono_now() - t0) / 1_000_000.0
	for mut o in e.conns {
		if sent.any(j1939.decompose(it.id).sa == o.sa && j1939.decompose(it.id).da() == o.da) {
			o.wrote(e.now_ms)
		}
	}
}

// keep_lane renews the lane of its connection from `sa` to `da` before a packet of it is written:
// false, the connection ended lost, once another sender has taken it.
fn (mut e Engine) keep_lane(sa u8, da u8) bool {
	for k := 0; k < e.conns.len; k++ {
		if e.conns[k].sa == sa && e.conns[k].da == da {
			if e.conns[k].take_lane(time.sys_mono_now()) {
				return true
			}
			out := e.conns[k].lost()
			e.conn_ended(e.conns[k], out)
			e.conns.delete(k)
			return false
		}
	}
	return true
}

// conn_ended lets a finished connection's lane go and says, once per message and outcome, one
// that did not complete.
fn (mut e Engine) conn_ended(o j1939.Originator, out j1939.ConnOut) {
	o.free_lane(time.sys_mono_now())
	if out.end != .done {
		e.say_once('${o.tag}/${o.pgn}/${out.end}', '${o.tag}: ${out.detail}')
	}
}

// end_connections aborts (reason 250) every RTS/CTS connection the engine sends or answers, each
// abort handed to `send`, lets their lanes go, forgets the Requests it has yet to answer and ends
// its CAN TP messages where they stand:
// for a loop that is ending with the engine, or parking it.
pub fn (mut e Engine) end_connections(send fn (f transport.CanFrame) bool) {
	for mut o in e.conns {
		for f in o.stop().frames {
			send(f)
		}
		o.free_lane(time.sys_mono_now())
	}
	e.conns = []
	e.local = []
	e.answer = []
	e.ctp_tx = []
	e.ctp_rx = []
	e.ctp_out = []
	e.ctp_local = []
	for f in e.answers.stop() {
		send(f)
	}
	for mut ecu in e.ecus {
		for mut m in ecu.messages {
			m.asked = -1
		}
	}
}

// say_once notes `text` the first time `key` is said.
fn (mut e Engine) say_once(key string, text string) {
	if !e.said[key] {
		e.said[key] = true
		e.notes << text
	}
}

// j1939_frame is what the RTS/CTS connections make of a received frame: the packets a CTS clears
// for one this engine sends, and the answers to one aimed at an address its nodes send from.
fn (mut e Engine) j1939_frame(f transport.CanFrame) []transport.CanFrame {
	if !f.extended || f.rtr {
		return []
	}
	p := j1939.pgn(f.id)
	if p != j1939.pgn_tp_cm && p != j1939.pgn_tp_dt {
		return []
	}
	mut out := []transport.CanFrame{}
	e.answers.addresses = e.j1939_addresses()
	// an abort ends one connection, the one abort_target picks, where it could name one each way
	target := j1939.abort_target(f, e.conns, e.answers)
	for k := 0; k < e.conns.len; k++ {
		if target or { false } {
			break
		}
		step := e.conns[k].feed(f, e.now_ms)
		out << step.frames
		if step.end != .open {
			e.conn_ended(e.conns[k], step)
			e.conns.delete(k)
			k--
		}
	}
	if target or { true } {
		out << e.answers.feed(f, e.now_ms)
	}
	return out
}

// requested notes a J1939 Request (PGN 0xEA00, the group asked for in its first three bytes, low
// byte first) for the next step to answer: each message its nodes send of that group that its
// database declares J1939 (on_request) — from the address asked, or from any where every node
// was asked (0xFF) — is sent once more, a PDU1 group to the requester, or to every node where
// every node was asked or two nodes asked before a step answered. Left to others: a message a
// response rule answers this frame with (the rule's), and of several nodes sending one message
// by the row's track all but its sender there (attach_track). A node with no address (0xFE) has
// none to be answered at. A group none of them sends is left unanswered: no acknowledgement.
fn (mut e Engine) requested(f transport.CanFrame) {
	if !f.extended || f.rtr || f.data.len < 3 || j1939.pgn(f.id) != j1939.pgn_request {
		return
	}
	id := j1939.decompose(f.id)
	if id.sa >= j1939.addr_null {
		return
	}
	group := u32(f.data[0]) | u32(f.data[1]) << 8 | u32(f.data[2]) << 16
	for mut ecu in e.ecus {
		for mut m in ecu.messages {
			if !m.on_request() || j1939.pgn(m.msg.id) != group
				|| ecu.announces(m.msg.id, m.msg.ext) || (m.msg.by_track && m.rec.len == 0)
				|| ecu.rules.any(it.req_id == f.id && it.resp_id == m.msg.id
				&& it.resp_ext == m.msg.ext) {
				continue
			}
			mut to := int(j1939.addr_global)
			if id.da() != j1939.addr_global {
				if id.da() != u8(m.msg.id & 0xFF) {
					continue
				}
				to = int(id.sa)
			}
			m.asked = if m.asked >= 0 && m.asked != to { int(j1939.addr_global) } else { to }
		}
	}
}

// j1939_addresses is every source address its nodes send a J1939 message from.
fn (e &Engine) j1939_addresses() []u8 {
	mut out := []u8{}
	for ecu in e.ecus {
		for m in ecu.messages {
			if m.msg.j1939 && m.msg.ext && u8(m.msg.id & 0xFF) !in out {
				out << u8(m.msg.id & 0xFF)
			}
		}
	}
	return out
}

// transmit sends what is due through `send` from the engine of project row `row` and publishes
// what a described server's live DIDs read, each pass of serve_pass.
pub fn transmit(mut e Engine, send fn (f transport.CanFrame) bool, now_ms f64, iface string, row int, chan_name string) {
	e.iface = iface
	e.row = chan_name
	apply_nm_requests(iface, row, mut e)
	e.step(now_ms, send)
	publish_live(iface, chan_name, e)
}

// run_for drives the engine live on a bus for duration_ms: it transmits due
// cyclic frames against the wall clock and answers received requests. Used by
// the smoke tool and (later) the GUI's measurement thread. The bus should be a
// dedicated instance for this node (so it doesn't hear its own sends).
pub fn (mut e Engine) run_for(mut bus transport.Bus, duration_ms int) {
	t0 := time.sys_mono_now()
	for since_ms(t0) < f64(duration_ms) {
		for f in e.due_frames(since_ms(t0)) {
			bus.send(f) or {}
		}
		if frame := bus.recv(e.recv_wait_ms(since_ms(t0))) {
			for resp in e.on_frame(frame) {
				bus.send(resp) or {}
			}
		}
	}
}

// on_frame returns the response frames triggered by a received frame, a response rule's; what the
// transport protocol makes of it (j1939_frame) — a CTS's packets, an answer to an RTS — the next
// step sends (send_conn), as it does the message a J1939 Request asks for (requested) and the
// Flow Control a CAN TP First Frame is answered with (cantp_read).
//
// Takes `mut` because a protected response has to advance its own counter: a request-driven
// message has period 0, so due_frames never touches it and its send count would otherwise
// stay at zero forever — a receiver checking the counter would reject every single response.
pub fn (mut e Engine) on_frame(f transport.CanFrame) []transport.CanFrame {
	e.answer << e.j1939_frame(f)
	e.cantp_read(f)
	e.requested(f)
	mut out := []transport.CanFrame{}
	for i := 0; i < e.ecus.len; i++ {
		for r in e.ecus[i].rules {
			if f.id != r.req_id {
				continue
			}
			mut data := f.data.clone()
			mut drop_response := false
			if r.byte_index < data.len {
				data[r.byte_index] = data[r.byte_index] + r.add
			}
			// The response is built here rather than through build(), because its payload
			// comes from the REQUEST, not from generators. Protection still has to be
			// applied, and it lives on the SimMessage that carries this id.
			for j := 0; j < e.ecus[i].messages.len; j++ {
				mut m := &e.ecus[i].messages[j]
				// `ext` as well as the numeric id: a standard and an extended message may share
				// a number, and matching on the id alone could take the other one's DLC,
				// protection layout and counter while the frame goes out in this one's format.
				// Match the response MESSAGE regardless of whether it is protected: faults
				// apply to any response, and requiring protection here meant `drop` and
				// `out_of_range` silently did nothing on an ordinary response rule.
				if m.msg.id != r.resp_id || m.msg.ext != r.resp_ext {
					continue
				}
				if !any_active(m.e2e) && !m.fault.active() && m.set.len == 0 {
					continue // nothing to stamp, set or break
				}
				// Size the payload to the RESPONSE message's DLC first. `data` is the REQUEST
				// cloned, and the two need not be the same length: a shorter request leaves the
				// buffer too small, so set_raw silently skips every counter/CRC bit past its
				// end — the frame goes out unprotected while send_n advances, which is the
				// worst of both. A longer one makes the checksum cover bytes the receiver never
				// sees. Only the protected path resizes; an unprotected rule stays the plain
				// echo of the request that it is documented to be.
				// Resized when protection OR a fault needs the message's real layout: an
				// out_of_range target can sit beyond the echoed request's length, and set_raw
				// silently skips out-of-bounds bits — so the response went out unchanged while
				// the fault reported itself armed. An unfaulted, unprotected rule stays the
				// plain echo of the request it is documented to be.
				needs_layout := any_active(m.e2e) || m.fault.active() || m.set.len > 0
				mut buf := []u8{len: if needs_layout { m.msg.dlc } else { data.len }}
				for k in 0 .. buf.len {
					if k < data.len {
						buf[k] = data[k]
					}
				}
				apply_set(m.msg, m.set, mut buf)
				m.fault.apply_pre(m.msg, mut buf)
				m.stamp_e2e(mut buf)
				m.send_n++
				m.advance_e2e()
				if !m.fault.apply_post(m.msg, m.e2e, mut buf) {
					drop_response = true
				}
				data = buf.clone()
				break
			}
			if drop_response {
				continue // a fault on this response message: it simply does not answer
			}
			out << transport.CanFrame{
				id:       r.resp_id
				extended: r.resp_ext
				data:     data
			}
		}
	}
	return out
}

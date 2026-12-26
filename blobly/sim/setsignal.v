// Setting one signal of a simulated node's message at run time: the rest bus as the database
// describes it, with a pedal pressed or a door opened. A value set is kept until changed or
// cleared, in a process-wide table keyed like the fault table (fault_key) and stamped onto the
// engine with the faults on the pass after it changes (apply_injected), so the GUI's simulation loop and the
// headless runner both serve it. It is written after the generators and before protection, so
// the checksum covers it, and the other signals, the cycle and the alive counter stay as they are.
module sim

import blobly.candb
import math
import sync

// SetValue is one signal of a message held at a physical value; `control`: by a tester's 0x2F
// (wire_live), which goes over a value a script sets and leaves what the ECU's application says of
// the signal — a described server's live DID, once it is given back — as it is.
pub struct SetValue {
pub:
	signal  string
	value   f64
	control bool
}

// set_values is THE table of values set on simulated messages for the process.
__global set_values = &ValueTable{}

// ValueTable is the values set on simulated messages, by fault_key, each message's in the order
// they were first set, and the signals testers control. Behind a mutex: a script and a diagnostic
// server write it while a simulation loop reads it.
pub struct ValueTable {
mut:
	mu       sync.Mutex
	values   map[string][]SetValue
	controls []Control // the one taken last at the end
	gen      u64 // moved by every change: a value set or let go, a row found to send a signal
}

// Control is a signal a tester controls: which (LiveRef), the value it is held at, and the server
// it was last taken through.
struct Control {
	at    LiveRef
	value i64
	by    voidptr
}

// index_of is the control of the signal `at` means, -1 for none; the table's lock held. Two servers
// of one node — on two rows, or on CAN and DoIP — mean one signal where one row sends it.
fn (t &ValueTable) index_of(at LiveRef) int {
	row := at.row()
	for i, c in t.controls {
		if c.at.row() == row {
			return i
		}
	}
	return -1
}

fn (mut t ValueTable) held(at LiveRef) ?i64 {
	t.mu.lock()
	defer {
		t.mu.unlock()
	}
	i := t.index_of(at)
	return if i >= 0 { t.controls[i].value } else { none }
}

fn (mut t ValueTable) hold(c Control) {
	t.mu.lock()
	i := t.index_of(c.at)
	if i >= 0 {
		t.controls.delete(i)
	}
	t.controls << c
	t.gen++
	t.mu.unlock()
}

// give_back lets go of the signal `at` means; `by`: only where that server took it last, nil for
// whichever did.
fn (mut t ValueTable) give_back(at LiveRef, by voidptr) {
	t.mu.lock()
	i := t.index_of(at)
	if i >= 0 && (by == unsafe { nil } || t.controls[i].by == by) {
		t.controls.delete(i)
		t.gen++
	}
	t.mu.unlock()
}

// join keeps the control taken last of each signal, the table's lock held: two servers of one node
// may each hold a signal before the row that sends it is known.
fn (mut t ValueTable) join() {
	mut seen := []string{}
	for i := t.controls.len - 1; i >= 0; i-- {
		row := t.controls[i].at.row()
		if row in seen {
			t.controls.delete(i)
		} else {
			seen << row
		}
	}
}

// end_controls lets go of every signal a tester controls.
fn (mut t ValueTable) end_controls() {
	t.mu.lock()
	t.controls.clear()
	t.gen++
	t.mu.unlock()
}

// changed has every engine stamp the table again on its next pass.
fn (mut t ValueTable) changed() {
	t.mu.lock()
	t.gen++
	t.mu.unlock()
}

// with_controls is a message's set values followed by the controls of its signals, which so win;
// the table's lock held.
fn (t &ValueTable) with_controls(vs []SetValue, iface string, row string, node string, msg candb.Message) []SetValue {
	mut out := vs.clone()
	for c in t.controls {
		if c.at.node == node && msg.signals.any(it.name == c.at.signal)
			&& c.at.row() in [live_key(iface, row, node, c.at.signal), c.at.any()] {
			out << SetValue{
				signal:  c.at.signal
				value:   f64(c.value)
				control: true
			}
		}
	}
	return out
}

// put holds `signal` of the message under `key` at `value`, replacing a value set before. Into a
// new array: an engine's message holds the old one (apply_to) and reads it without the lock.
fn (mut t ValueTable) put(key string, signal string, value f64) {
	t.mu.lock()
	mut vs := (t.values[key] or { []SetValue{} }).clone()
	mut i := 0
	for i < vs.len && vs[i].signal != signal {
		i++
	}
	if i < vs.len {
		vs[i] = SetValue{ signal: signal, value: value }
	} else {
		vs << SetValue{ signal: signal, value: value }
	}
	t.values[key] = vs
	t.gen++
	t.mu.unlock()
}

// drop lets go of `signal` of the message under `key`; '' lets go of every one.
fn (mut t ValueTable) drop(key string, signal string) {
	t.mu.lock()
	vs := (t.values[key] or { []SetValue{} }).filter(signal != '' && it.signal != signal)
	if vs.len == 0 {
		t.values.delete(key)
	} else {
		t.values[key] = vs
	}
	t.gen++
	t.mu.unlock()
}

fn (mut t ValueTable) get(key string) []SetValue {
	t.mu.lock()
	vs := t.values[key] or { []SetValue{} }
	t.mu.unlock()
	return vs
}

fn (mut t ValueTable) clear() {
	t.mu.lock()
	t.values.clear()
	t.gen++
	t.mu.unlock()
}

// apply_to stamps the table onto an engine: each message's set and controlled values, none where
// nothing is set; only where it changed since the engine's last stamp, or everything is `fresh`.
fn (mut t ValueTable) apply_to(iface string, mut e Engine, fresh bool) {
	t.mu.lock()
	if !fresh && t.gen == e.value_gen {
		t.mu.unlock()
		return
	}
	if live_table.note_rows(iface, mut e, fresh) {
		t.join()
		t.gen++ // a control another engine stamped may be this row's
	}
	e.value_gen = t.gen
	for i := 0; i < e.ecus.len; i++ {
		for j := 0; j < e.ecus[i].messages.len; j++ {
			k := fault_key(iface, e.ecus[i].name, e.ecus[i].messages[j].msg.name)
			mut vs := t.values[k] or { []SetValue{} }
			if t.controls.len > 0 {
				vs = t.with_controls(vs, iface, e.row, e.ecus[i].name, e.ecus[i].messages[j].msg)
			}
			e.ecus[i].messages[j].set = vs
		}
	}
	t.mu.unlock()
}

// set_value / clear_value / signal_values are the table's public face, keyed as faults are.
pub fn set_value(iface string, node string, msg string, signal string, value f64) {
	set_values.put(fault_key(iface, node, msg), signal, value)
}

// clear_value lets go of `signal` of the message ('' every signal of it).
pub fn clear_value(iface string, node string, msg string, signal string) {
	set_values.drop(fault_key(iface, node, msg), signal)
}

// signal_values is what is set on the message, in the order first set.
pub fn signal_values(iface string, node string, msg string) []SetValue {
	return set_values.get(fault_key(iface, node, msg))
}

// clear_signal_values lets go of every value set, on every message; a signal a tester controls
// stays the tester's.
pub fn clear_signal_values() {
	set_values.clear()
}

// payload_of is a message's payload from signal values in order: the multiplexor switch first (its
// last value listed, else its start value), the payload the message starts from over it
// (candb.Message.initial), then each other value written only where that frame carries its signal
// (Message.carried) — a signal listed twice takes its last value. The one rule a simulated node's
// generators and a `senders:` generator encode by.
pub fn payload_of(msg candb.Message, vals []SetValue) []u8 {
	sw := msg.multiplexor_index()
	mut switch_raw := ?u64(none)
	if sw >= 0 {
		for v in vals {
			if v.signal == msg.signals[sw].name {
				switch_raw = msg.signals[sw].raw_from_phys(v.value)
			}
		}
	}
	mut data := msg.initial(switch_raw)
	carried := msg.carriage(data)
	for v in vals {
		for i, sig in msg.signals {
			if sig.name == v.signal {
				if i != sw && carried.carries(sig) {
					sig.encode(mut data, v.value)
				}
				break
			}
		}
	}
	return data
}

// apply_set writes the set values onto a payload: the multiplexor switch first, since it decides
// which multiplexed signals the frame carries, then every other set signal the frame carries.
pub fn apply_set(msg candb.Message, set []SetValue, mut data []u8) {
	if set.len == 0 {
		return
	}
	sw := msg.multiplexor_index()
	if sw >= 0 {
		for v in set {
			if v.signal == msg.signals[sw].name {
				msg.signals[sw].encode(mut data, v.value)
			}
		}
	}
	taken := set_taken(msg, data)
	for v in set {
		for i, sig in msg.signals {
			if sig.name == v.signal {
				if i != sw && taken[i] {
					sig.encode(mut data, v.value)
				}
				break
			}
		}
	}
}

// set_taken is which of the message's signals take a value set on them in a payload `data` with
// the multiplexor switch already written: the switch, and every signal the frame carries.
fn set_taken(msg candb.Message, data []u8) []bool {
	mut taken := msg.carried(data)
	sw := msg.multiplexor_index()
	if sw >= 0 {
		taken[sw] = true
	}
	return taken
}

// encodable_refusal says why `value` cannot go into `sig` as it is, if it cannot: not a finite
// number, or a raw value the signal's width does not hold (the encoder would clamp it to another
// value). A value past the DBC's declared range is not refused: a tester sends one on purpose.
pub fn encodable_refusal(sig candb.Signal, value f64) ?string {
	if math.is_nan(value) || math.is_inf(value, 0) {
		return '${value} is not a value a signal can carry'
	}
	r := math.round((value - sig.offset) / sig.factor)
	if math.is_nan(r) || math.is_inf(r, 0) {
		return '${value} has no raw value in "${sig.name}" (factor ${sig.factor})'
	}
	if sig.length <= 0 || sig.length > 64 {
		return '"${sig.name}" is ${sig.length} bits wide'
	}
	lo, hi := raw_bounds(sig)
	if r < lo || r > hi {
		kind := if sig.is_signed { 'signed' } else { 'unsigned' }
		a, b := phys_of(sig, lo), phys_of(sig, hi)
		return '${value} is past what the ${sig.length}-bit ${kind} "${sig.name}" holds (${math.min(a, b)} .. ${math.max(a, b)})'
	}
	return none
}

// raw_bounds is the raw integer range a signal's width holds, as f64.
fn raw_bounds(sig candb.Signal) (f64, f64) {
	if sig.is_signed {
		top := math.pow(2, f64(sig.length - 1))
		return -top, top - 1
	}
	return 0, math.pow(2, f64(sig.length)) - 1
}

// phys_of is a raw bound as the physical value it decodes to.
fn phys_of(sig candb.Signal, raw f64) f64 {
	return raw * sig.factor + sig.offset
}

// set_signal holds `signal` of `node`'s `msg` on this channel at `value` from the next frame on,
// until changed or cleared. Refused, with nothing stored: a channel nothing simulates on, a node
// not simulated here, a message it does not send or announces NM in the place of, a signal the
// message does not have, one its protection overwrites or its payload does not hold, and a value
// the signal cannot carry.
pub fn (t FaultTarget) set_signal(node string, msg string, signal string, value f64) ! {
	t.takes(node, msg, signal, value)!
	set_value(t.iface, node, msg, signal, value)
}

// takes refuses a `value` that would not reach the wire as it is, held on `signal` of `node`'s
// `msg`: what set_signal and a tester's 0x2F (drop_unsendable_controls) both go by.
fn (t FaultTarget) takes(node string, msg string, signal string, value f64) ! {
	for sig in t.settable(node, msg, signal)! {
		if why := encodable_refusal(sig, value) {
			return error('${signal} on "${msg}": ${why}')
		}
	}
}

// clear_signal lets go of the value set on `signal` of `node`'s `msg` on this channel ('' every
// signal of it), which then goes out from the project's source again; refused as set_signal
// refuses a node, message or signal.
pub fn (t FaultTarget) clear_signal(node string, msg string, signal string) ! {
	if signal == '' {
		t.sent_by(node, msg)!
	} else {
		t.settable(node, msg, signal)!
	}
	clear_value(t.iface, node, msg, signal)
}

// sent_by is `node`'s messages named `msg` on this channel, refused when there is none to simulate.
fn (t FaultTarget) sent_by(node string, msg string) ![]candb.Message {
	if t.not_can != '' {
		return error('"${t.channel}" is a ${t.not_can} channel — nothing simulates on it')
	}
	if !t.nodes.any(it.name == node) {
		return error('"${node}" is not simulated on ${t.channel}')
	}
	m := t.db.messages_from(node).filter(it.name == msg)
	if m.len == 0 {
		return error('"${node}" does not send "${msg}" on ${t.channel}')
	}
	return m
}

// settable is `signal` in each of `node`'s messages named `msg` that has it, where a value set on
// it reaches the wire: the node's NM announcement does not go out in the message's place,
// protection does not overwrite it and every payload holds it. Every one, since a value set goes
// into each of those messages and must fit each layout.
fn (t FaultTarget) settable(node string, msg string, signal string) ![]candb.Signal {
	ms := t.sent_by(node, msg)!
	if ms.any(t.announces_on(node, it)) {
		return error('"${msg}" is the frame "${node}" announces NM on, sent as its NM PDU — a value set on it would change nothing')
	}
	if ms.any(it.tp.flow_only()) {
		return error('"${msg}" is a CAN TP Flow Control frame, which "${node}" sends as its answer to a First Frame — a value set on it would change nothing')
	}
	prot := t.protection(node, msg)
	if signal != '' && prot.any(it.counter == signal || it.crc == signal) {
		return error('"${signal}" on "${msg}" is stamped by its E2E protection, which overwrites a value set on it')
	}
	mut found := []candb.Signal{}
	for m in ms {
		s := m.signal_named(signal) or { continue }
		if why := past_payload(m, signal) {
			return error('${why} — a value set on it would change nothing')
		}
		found << s
	}
	if found.len == 0 {
		return error('"${msg}" has no signal "${signal}"')
	}
	return found
}

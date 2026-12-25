module sysview

// events.v — the SOME/IP events of the system: each `[[frame]]` of a `kind = "someip"` bus, who sends
// it, who reads it, and where its signals' fields lie in the payload.
//
// The layout is not written in system.toml: blobly_emb derives it (tools/ecumodel `eth_layouts`), and
// this is the same rule — the signals in the frame's list order, each signal's fields by NAME, packed
// with no gaps, little-endian at their natural width, an array's elements (`[50]f32`) one after another
// in index order with no length in front, then the two bytes of the E2E trailer where the frame has
// one. `events_test.v` holds it to the layouts blobly_emb's generator writes. A message is
// decoded only where blobly_emb's receiver would take it: the bus's service and interface version, a
// notification with its fixed fields right, and a payload of exactly the event's length.
import encoding.binary
import math
import toml
import blobly.candb
import blobly.someip

// EventField is one field in an event's payload: a scalar, or an array of one.
pub struct EventField {
pub:
	signal string
	name   string
	typ    string // as system.toml writes it, an array's `[50]f32` whole
	offset int
	width  int    // of the whole field
	elem   string // what one value of it is: an array's element type, else typ
	count  int    // the array's elements, 0 for a scalar
}

// EventE2e is an event's E2E trailer: AUTOSAR Profile 1, the only one an event carries.
pub struct EventE2e {
pub:
	data_id     u16
	counter_pos int
	crc_pos     int
	timeout_ms  int
}

// SysEvent is one SOME/IP event as the system declares it.
pub struct SysEvent {
pub:
	name         string
	bus          string
	service      u16
	version      u8 // the segment's interface version
	id           u16
	signals      []string
	sender       string   // the node that produces its signals
	receivers    []string // the nodes that read them, in the model's order
	mode         string = 'cyclic'
	cycle_ms     int // 0 for an event sent on a change only
	min_delay_ms int
	fields       []EventField
	len          int // the payload's length on the wire, the E2E trailer included
	e2e          ?EventE2e
	// non-empty: why its payload cannot be read; then it has no fields
	problem string
}

// message_id is the event as a SOME/IP header names it: service, then event id.
pub fn (e &SysEvent) message_id() u32 {
	return (u32(e.service) << 16) | u32(e.id)
}

// EventValue is one field of a received event, or one line of an array's elements.
pub struct EventValue {
pub:
	signal string
	field  string
	text   string
}

// value_line is a received event's values on one line: each signal by name, then its fields; the
// signal's name left out where the event carries only one.
pub fn value_line(vals []EventValue) string {
	one := vals.all(it.signal == vals[0].signal)
	mut out := ''
	mut last := ''
	for i, v in vals {
		if one || v.signal == last {
			out += if i > 0 { ', ' } else { '' }
		} else {
			out += if i > 0 { ' · ${v.signal}: ' } else { '${v.signal}: ' }
		}
		out += '${v.field} ${v.text}'
		last = v.signal
	}
	return out
}

// array_type is `[50]f32` as its element type and count; the type itself and 0 for any other, one this
// version cannot read included. blobly_emb's rule (tools/ecumodel array_type): a count of one to four
// digits with no zero in front, then a scalar.
fn array_type(typ string) (string, int) {
	if !typ.starts_with('[') || !typ.contains(']') {
		return typ, 0
	}
	digits := typ[1..].all_before(']')
	elem := typ.all_after_first(']')
	if event_width(elem) == 0 || digits.len == 0 || digits.len > 4 || digits[0] == `0`
		|| !digits.bytes().all(it.is_digit()) {
		return typ, 0
	}
	return elem, digits.int()
}

// event_width is the bytes a scalar takes in an event's payload, or 0 for a type that is none.
fn event_width(typ string) int {
	return match typ {
		'f32' { 4 }
		'f64' { 8 }
		else { Field{
				typ: typ
			}.width() }
	}
}

// refusal is why a message with header `h` and `n` payload bytes is not this event as the system
// declares it, '' when it is: what blobly_emb's receiver drops, this does not decode.
pub fn (e &SysEvent) refusal(h someip.Header, n int) string {
	if e.problem != '' {
		return e.problem
	}
	if h.protocol_version != someip.protocol_version {
		return 'protocol version ${h.protocol_version}, not ${someip.protocol_version}'
	}
	if h.message_id() != e.message_id() {
		return 'message 0x${h.message_id():08X}, not 0x${e.message_id():08X}'
	}
	if h.interface_version != e.version {
		return 'interface version ${h.interface_version}, where system.toml says ${e.version}'
	}
	if h.msg_type != someip.mt_notification {
		return 'a ${someip.msg_type_name(h.msg_type)}, not a notification'
	}
	someip.check_fixed_fields(h) or { return err.msg() }
	if n != e.len {
		return '${n} payload bytes, where system.toml gives ${e.len}'
	}
	return ''
}

// array_line is how many of an array's elements one line shows.
const array_line = 8

// decode is the event's fields read from `payload`, in payload order; none where the payload is not
// of the event's length. An array is its first elements and how many it has: `lines` has them all.
pub fn (e &SysEvent) decode(payload []u8) []EventValue {
	if payload.len != e.len {
		return []
	}
	mut out := []EventValue{cap: e.fields.len}
	for f in e.fields {
		text := if f.count == 0 {
			f.values(payload, 0, 1)
		} else if f.count <= array_line {
			'[${f.values(payload, 0, f.count)}]'
		} else {
			'[${f.values(payload, 0, array_line)}, … ${f.count} in all]'
		}
		out << EventValue{
			signal: f.signal
			field:  f.name
			text:   text
		}
	}
	return out
}

// values is `n` of the field's values from the `first` on, read from the event's payload.
fn (f EventField) values(payload []u8, first int, n int) string {
	w := event_width(f.elem)
	mut out := []string{cap: n}
	for i in first .. first + n {
		at := f.offset + i * w
		out << event_value(f.elem, payload[at..at + w])
	}
	return out.join(', ')
}

// elements names `n` of an array's elements from the `first` on.
fn elements(first int, n int) string {
	return if n == 1 { '[${first}]' } else { '[${first}..${first + n - 1}]' }
}

// line_count is how many lines a list of all the event's values takes: one a scalar, one for each
// `array_line` elements of an array.
pub fn (e &SysEvent) line_count() int {
	mut n := 0
	for f in e.fields {
		n += f.lines()
	}
	return n
}

fn (f EventField) lines() int {
	return if f.count == 0 { 1 } else { (f.count + array_line - 1) / array_line }
}

// lines is lines `from` .. `to` of that list, read from `payload`: a long array costs what is asked of
// it, not its length. An array's line is named by the elements it holds. None where the payload is not
// of the event's length.
pub fn (e &SysEvent) lines(payload []u8, from int, to int) []EventValue {
	if payload.len != e.len {
		return []
	}
	mut out := []EventValue{}
	mut at := 0 // the field's first line
	for f in e.fields {
		n := f.lines()
		for k in math.max(from - at, 0) .. math.min(to - at, n) {
			first := k * array_line
			count := if f.count == 0 { 1 } else { math.min(f.count - first, array_line) }
			out << EventValue{
				signal: f.signal
				field:  if n == 1 { f.name } else { '${f.name}${elements(first, count)}' }
				text:   f.values(payload, first, count)
			}
		}
		at += n
	}
	return out
}

// event_value is a scalar's bytes as a text. A bool is false at 0 and true at anything else, as the
// receiver reads it, a byte that is neither 0 nor 1 said beside it.
fn event_value(typ string, b []u8) string {
	if typ == 'bool' {
		return match b[0] {
			0 { 'false' }
			1 { 'true' }
			else { 'true (0x${b[0]:02X})' }
		}
	}
	if typ == 'f32' {
		return '${math.f32_from_bits(binary.little_endian_u32(b))}'
	}
	if typ == 'f64' {
		return '${math.f64_from_bits(binary.little_endian_u64(b))}'
	}
	mut raw := u64(0)
	for i, x in b {
		raw |= u64(x) << (8 * i)
	}
	if !typ.starts_with('i') {
		return '${raw}'
	}
	unused := 64 - 8 * b.len
	return '${i64(raw << unused) >> unused}'
}

// the trailer's signals in e2e_message
const e2e_counter = 'E2E_Counter'
const e2e_crc = 'E2E_CRC'

// e2e_message is the event as the E2E check reads one (sim.Verifier): its length, the trailer's two
// signals and the declaration they carry; none where it has no trailer or no readable layout.
pub fn (e &SysEvent) e2e_message() ?candb.Message {
	t := e.e2e or { return none }
	if e.problem != '' {
		return none
	}
	return candb.Message{
		name:    e.name
		id:      e.message_id()
		dlc:     e.len
		signals: [
			candb.Signal{
				name:      e2e_counter
				start_bit: 8 * t.counter_pos
				length:    4
			},
			candb.Signal{
				name:      e2e_crc
				start_bit: 8 * t.crc_pos
				length:    8
			},
		]
		e2e:     [
			candb.E2eDecl{
				counter:     e2e_counter
				crc:         e2e_crc
				profile:     'autosar_p01'
				data_id:     t.data_id
				has_data_id: true
				timeout_ms:  u32(t.timeout_ms)
				has_timeout: t.timeout_ms > 0
			},
		]
	}
}

// EventTable is a run's events by message id: built once (`event_table`), asked per message.
pub struct EventTable {
mut:
	by_id map[u32]&SysEvent
}

// event_table is the events of the system's SOME/IP segments. An id two of them declare names neither
// (said in errs at load).
pub fn (sys &System) event_table() EventTable {
	mut t := EventTable{}
	mut twice := map[u32]bool{}
	for e in sys.events {
		k := e.message_id()
		if k in t.by_id {
			twice[k] = true
			continue
		}
		t.by_id[k] = &SysEvent{
			...e
		}
	}
	for k, _ in twice {
		t.by_id.delete(k)
	}
	return t
}

// find is the event a message id names, none for one the system declares no event for.
pub fn (t &EventTable) find(message_id u32) ?&SysEvent {
	return t.by_id[message_id] or { return none }
}

// read_events reads the document's `[[frame]]` tables into sys.events, with what cannot be read of
// each said in errs. After the signals, the nodes and the consumers.
fn (mut sys System) read_events(doc toml.Doc) {
	mut seen := map[u32]string{}
	for fv in tarr(doc, 'frame') {
		fm := fv.as_map()
		e := sys.event_of(fm) or {
			sys.errs << 'frame ${tstr(fm, 'name')}: ${err}'
			continue
		}
		if e.problem != '' {
			sys.errs << 'event ${e.name}: ${e.problem}; its payload is not decoded'
		}
		if other := seen[e.message_id()] {
			sys.errs << 'events ${other} and ${e.name} are both 0x${e.message_id():08X}; neither is decoded'
		} else {
			seen[e.message_id()] = e.name
		}
		sys.events << e
	}
}

// event_of is one `[[frame]]` table as an event; an error where it is not one at all.
fn (sys &System) event_of(fm map[string]toml.Any) !SysEvent {
	bname := tstr(fm, 'bus')
	mut bus := SysBus{}
	for b in sys.buses {
		if b.name == bname {
			bus = b
		}
	}
	if bus.name == '' {
		return error('its bus "${bname}" is not declared')
	}
	if bus.kind != 'someip' {
		return error('its bus ${bname} is not a SOME/IP segment: a CAN frame is the DBC\'s')
	}
	id := tint(fm, 'id')
	if id < 0x8000 || id > 0xFFFF {
		return error('its id is not a SOME/IP event id (0x8000..0xFFFF)')
	}
	mut names := []string{}
	if sv := fm['signals'] {
		for s in sv.array() {
			names << s.string()
		}
	}
	mut mode := 'cyclic'
	mut cycle := i64(100)
	mut delay := i64(0)
	if tv := fm['tx'] {
		tm := tv.as_map()
		if m := tm['mode'] {
			mode = m.string()
		}
		if 'cycle_ms' in tm {
			cycle = tint(tm, 'cycle_ms')
		}
		delay = tint(tm, 'min_delay_ms')
	}
	if mode == 'event' {
		cycle = 0
	}
	sender, receivers := sys.event_ends(bname, names)
	head := SysEvent{
		name:         tstr(fm, 'name')
		bus:          bname
		service:      u16(bus.service)
		version:      u8(bus.version)
		id:           u16(id)
		signals:      names
		sender:       sender
		receivers:    receivers
		mode:         mode
		cycle_ms:     int(cycle)
		min_delay_ms: int(delay)
	}
	fields, len := sys.event_layout(names) or {
		return SysEvent{
			...head
			problem: err.msg()
		}
	}
	if !bus.has_service {
		return SysEvent{
			...head
			problem: 'its bus ${bname} states no `service`'
		}
	}
	ev := fm['e2e'] or {
		return SysEvent{
			...head
			fields: fields
			len:    len
		}
	}
	e2e := event_trailer(ev.as_map(), len) or {
		return SysEvent{
			...head
			problem: err.msg()
		}
	}
	return SysEvent{
		...head
		fields: fields
		len:    len + 2
		e2e:    e2e
	}
}

// event_layout is where each field of the listed signals lies, and the bytes they take. A name or a
// type it cannot place is an error: every field after it would be read from the wrong byte.
fn (sys &System) event_layout(names []string) !([]EventField, int) {
	if names.len == 0 {
		return error('it lists no signals')
	}
	mut out := []EventField{}
	mut off := 0
	for name in names {
		sg := sys.signal_named(name) or { return error('its signal ${name} is not declared') }
		mut fields := sg.fields.clone()
		fields.sort(a.name < b.name)
		for f in fields {
			// what the receiving bridge fills beside the value, never on the wire
			if f.name == 'lost' || f.typ == 'RxStatus' {
				continue
			}
			elem, count := array_type(f.typ)
			w := event_width(elem) * math.max(count, 1)
			if w == 0 {
				return error('${name}.${f.name} is of type "${f.typ}", which this version does not read')
			}
			out << EventField{
				signal: name
				name:   f.name
				typ:    f.typ
				offset: off
				width:  w
				elem:   elem
				count:  count
			}
			off += w
		}
	}
	return out, off
}

// event_trailer is a frame's `e2e` table; `at` is where the payload's fields end, which is where
// blobly_emb puts the trailer: the counter, then the CRC.
fn event_trailer(m map[string]toml.Any, at int) !EventE2e {
	data_id := tint(m, 'data_id')
	if 'data_id' !in m || data_id < 0 || data_id > 0xFFFF {
		return error('its e2e gives no Data ID (0..0xFFFF)')
	}
	for key, want in {
		'counter_pos': at
		'crc_pos':     at + 1
	} {
		if key in m && tint(m, key) != want {
			return error('its e2e ${key} is ${tint(m, key)}, where its signals end the payload at ${at} and the trailer puts it at ${want}')
		}
	}
	return EventE2e{
		data_id:     u16(data_id)
		counter_pos: at
		crc_pos:     at + 1
		timeout_ms:  int(tint(m, 'timeout_ms'))
	}
}

fn (sys &System) signal_named(name string) ?SysSignal {
	for sg in sys.signals {
		if sg.name == name {
			return sg
		}
	}
	return none
}

// event_ends is who sends an event of these signals and who receives it, by blobly_emb's rule
// (sysmodel someip_event_receivers): its signals' producer, and the segment's other members that
// read any of them — on a segment of two, the other one whether or not it reads.
fn (sys &System) event_ends(bus string, names []string) (string, []string) {
	mut sender := ''
	for name in names {
		if sg := sys.signal_named(name) {
			sender = sg.producer
			break
		}
	}
	members := sys.nodes.filter(bus in it.buses && !it.no_someip && it.name != sender)
	mut out := members.filter(it.reads.any(it in names)).map(it.name)
	if out.len == 0 && members.len == 1 && sender != '' {
		out = members.map(it.name)
	}
	return sender, out
}

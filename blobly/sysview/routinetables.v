module sysview

import math
import toml
import blobly.candb
import blobly.uds

// routinetables.v — what an ecu.toml declares beside the values of its DIDs: its `[[routine]]`
// tables (RoutineControl, 0x31) and the `control` of a live `[[did]]` (InputOutputControl, 0x2F),
// read by the rules blobly_emb's loom2v holds them to (gen_routine.v, gen_ioctl.v). A tester gets
// the routines as controls by name (routines.v) and a simulated ECU serves both (simserver.v).
// An entry loom2v would refuse is said in `errs` and left out, as everything else read here is.

// RoutineTable is one `[[routine]]` as the node serves it.
pub struct RoutineTable {
pub:
	name        string
	id          u16
	async       bool // `mode = "async"`: it runs over passes, until it finishes or is stopped
	stop        bool // stopRoutine is served
	results     bool // requestRoutineResults is served
	start_in    int  // the start's record, in bytes
	start_out   int  // the record of a start's answer, after its routineInfo byte
	results_out int  // and of a results answer
	gate        Gate // its own sessions and level, narrowed by the `[uds] services` 0x31 row's
}

// ControlDesc is a live DID's `control`: how 0x2F may take the signal over.
pub struct ControlDesc {
pub:
	// bit p for inputOutputControlParameter p served; bit 0 (returnControlToECU) whenever a control
	// is declared; 0 = none
	params u8
	gate   Gate // its sessions and level, narrowed by the `[uds] services` 0x2F row's
	// what a value may be and what resetToDefault gives, in the DID's own numbers
	min  i64
	max  i64
	dflt i64
	// whether those came from the DBC signal (resolve_controls); before that the field's type gives
	// the range and its value nearest 0 the default
	resolved bool
}

// max_routine_record is the longest record a routine's request or answer carries (blobly_emb's
// uds.max_routine_record).
const max_routine_record = 32

// routine_info_labels are the routineInfo byte's values (blobly_emb comm/uds routine.v).
const routine_info_labels = [
	info_label(uds.routine_running, 'running'),
	info_label(uds.routine_done, 'done'),
	info_label(uds.routine_stopped, 'stopped'),
	info_label(uds.routine_failed, 'failed'),
]

fn info_label(v u8, text string) TextEntry {
	return TextEntry{
		lo:    v
		hi:    v
		text:  text
		write: v
	}
}

// read_routines reads the `[[routine]]` tables, once the `[uds] services` rows are.
fn (mut d EcuDesc) read_routines(doc toml.Doc) {
	for r in tarr(doc, 'routine') {
		t := d.routine_table(r.as_map()) or {
			d.errs << 'routine ${shown_nul(tstr(r.as_map(), 'name'))}: ${err}; not read'
			continue
		}
		d.routine_tables << t
		d.routines << t.control(uds.routine_start)
		if t.stop {
			d.routines << t.control(uds.routine_stop)
		}
		if t.results {
			d.routines << t.control(uds.routine_results)
		}
	}
}

// routine_table is one `[[routine]]`, or why loom2v refuses it.
fn (d &EcuDesc) routine_table(m map[string]toml.Any) !RoutineTable {
	name := tstr(m, 'name')
	if !pascal_case(name) {
		return error('its name is not PascalCase')
	}
	if d.routine_tables.any(it.name == name) {
		return error('declared twice')
	}
	id := whole(m, 'id', -1)!
	if !((id >= 0x0200 && id <= 0xDFFF) || (id >= 0xF000 && id <= 0xFEFF)) {
		return error('id ${hex_id(id)} is outside 0x0200..0xDFFF and 0xF000..0xFEFF')
	}
	if d.routine_tables.any(it.id == u16(id)) {
		return error("id ${hex_id(id)} is another routine's")
	}
	mode := text_key(m, 'mode', 'sync')!
	if mode !in ['sync', 'async'] {
		return error('mode "${mode}" is neither "sync" nor "async"')
	}
	start_in := record_size(m, 'start_in')!
	start_out := record_size(m, 'start_out')!
	results_out := record_size(m, 'results_out')!
	stop := flag(m, 'stop')!
	results := flag(m, 'results')!
	if results_out > 0 && !results {
		return error('results_out needs `results = true`')
	}
	if stop && mode == 'sync' {
		return error('stop needs `mode = "async"`')
	}
	gate := d.gated(0x31, 'sessions', ['default', 'extended', 'safety'], m)!
	if gate.level == 0 && 'default' in gate.sessions {
		return error('it could be started from the default session with no security level')
	}
	return RoutineTable{
		name:        name
		id:          u16(id)
		async:       mode == 'async'
		stop:        stop
		results:     results
		start_in:    start_in
		start_out:   start_out
		results_out: results_out
		gate:        gate
	}
}

// control is one of the routine's controls as a tester runs it by name: `Start_<Name>`,
// `Stop_<Name>`, `RequestResults_<Name>`. The file gives the records' sizes alone, so the option
// is bytes and the answer its routineInfo and one number a byte.
fn (t RoutineTable) control(control u8) RoutineDesc {
	name, n := match control {
		uds.routine_start { 'Start_${t.name}', t.start_out }
		uds.routine_stop { 'Stop_${t.name}', 0 }
		else { 'RequestResults_${t.name}', t.results_out }
	}
	mut fields := [Field{'info', 'u8'}]
	for i in 0 .. n {
		fields << Field{'byte${i + 1}', 'u8'}
	}
	return RoutineDesc{
		name:    name
		id:      t.id
		control: control
		gate:    t.gate
		option:  DidDesc{
			id:   t.id
			kind: .data
			name: name
			size: if control == uds.routine_start { t.start_in } else { 0 }
		}
		answer:  DidDesc{
			id:      t.id
			kind:    .fields
			name:    name
			size:    1 + n
			fields:  fields
			scaling: {
				'info': Scaling{
					labels: routine_info_labels
				}
			}
		}
	}
}

// control_desc reads a `[[did]]`'s `control`, `taken` the signals another DID's control has. The
// DID's own value is its one field, an integer of at most 32 bits or a bool.
fn (d &EcuDesc) control_desc(v toml.Any, kind DidKind, signal string, fields []Field, taken []string) !ControlDesc {
	if v !is map[string]toml.Any {
		return error('it is not a table')
	}
	m := v.as_map()
	if kind != .signal {
		return error("only a live signal's DID is controlled")
	}
	if fields.len != 1 || fields[0].width() !in [1, 2, 4] {
		return error('signal ${signal} has no single integer field of at most 32 bits here')
	}
	if signal in taken {
		return error('signal ${signal} has a control under another DID')
	}
	mut params := u8(1)
	for p in words(m, 'parameters', [])! {
		params |= match p {
			'reset_to_default' { u8(1) << uds.io_reset_to_default }
			'freeze_current_state' { u8(1) << uds.io_freeze_current_state }
			'short_term_adjustment' { u8(1) << uds.io_short_term_adjustment }
			else { return error('parameters names "${p}", which is no control parameter') }
		}
	}
	if params == 1 {
		return error('it names no parameters')
	}
	gate := d.gated(0x2F, 'session', ['extended', 'safety'], m)!
	r := field_range(fields[0])
	return ControlDesc{
		params: params
		gate:   gate
		min:    r.min
		max:    r.max
		dflt:   nearest_zero(r.min, r.max)
	}
}

// gated is what a request of a routine or a control has to meet: the sessions `m[key]` names (the
// extended one where it names none) and its `security`, with the `[uds] services` row of `sid` or
// the default table's, or why no request could.
fn (d &EcuDesc) gated(sid u8, key string, allowed []string, m map[string]toml.Any) !Gate {
	own := words(m, key, ['extended'])!
	if own.len == 0 {
		return error('${key} is empty')
	}
	for s in own {
		if s !in allowed {
			return error('${key} names "${s}", not one of ${allowed.join(', ')}')
		}
	}
	level := whole(m, 'security', 0)!
	if level < 0 || level > max_security_level {
		return error('security ${level} is not a security level (1..${max_security_level})')
	}
	mut there := []string{}
	mut row_level := 0
	if d.services_table {
		rows := d.services.filter(it.sid == sid && it.sub < 0)
		if rows.len == 0 {
			return error('[uds] services leaves out 0x${sid:02X}')
		}
		there = rows[0].gate.sessions.clone()
		row_level = rows[0].gate.level
	}
	if there.len == 0 && sid == 0x2F {
		there = ['extended', 'programming'] // the default row's: ISO 14229-1's own rule for 0x2F
	}
	sessions := if there.len > 0 { own.filter(it in there) } else { own }
	if sessions.len == 0 {
		return error('its ${key} shares none with [uds] services 0x${sid:02X}')
	}
	if level != 0 && row_level != 0 && level != row_level {
		return error("security ${level} is not [uds] services 0x${sid:02X}'s ${row_level}: one level is unlocked at a time")
	}
	need := if level != 0 { int(level) } else { row_level }
	if need != 0 && 'extended' !in sessions {
		return error('it needs security level ${need}, unlocked in the extended session, which is not among its sessions')
	}
	return Gate{
		declared: true
		sessions: sessions
		level:    need
	}
}

// resolve_controls gives the controls of the nodes on `bus` the range and the default of the
// signal they take over, from the messages its node sends it in: what the value may be is the
// DBC's [min|max] as the signal's bits carry it, and the default its start value (GenSigStartValue).
fn (mut sys System) resolve_controls(bus string, db candb.Database) {
	for mut n in sys.nodes {
		if bus !in n.buses {
			continue
		}
		for mut x in n.desc.dids {
			for m in db.messages {
				if x.control.params == 0 || x.fields.len != 1 {
					break
				}
				if n.name !in m.senders() {
					continue
				}
				sig := m.signal_named(x.name) or { continue }
				x.control = resolved_control(x.control, x.fields[0], m, sig) or {
					n.desc.errs << 'did 0x${x.id:04X}: control: ${err}; not read'
					ControlDesc{}
				}
			}
		}
	}
}

// resolved_control is control `c` of a field `f` with the range signal `sig` of message `m` gives
// it, within the one another message of the signal gave it, and the default of the first. A signal
// whose frames could not carry every value the control takes, as it is, has none, as in blobly_emb
// (loom2v io_mux_refusal, io_bounds).
fn resolved_control(c ControlDesc, f Field, m candb.Message, sig candb.Signal) !ControlDesc {
	if m.e2e.any(sig.name in [it.counter, it.crc]) {
		return error('${sig.name} is stamped by the E2E protection of ${m.name}')
	}
	if !m.holds(sig, m.payload_len()) {
		return error('${sig.name} lies past the ${m.payload_len()}-byte payload of ${m.name}')
	}
	if !sig.is_scalar() {
		return error(sig.scalar_refusal())
	}
	if sig.is_multiplexor {
		return error('${sig.name} is a multiplexor in the DBC')
	}
	if sig.is_multiplexed {
		return error('${sig.name} is multiplexed in the DBC')
	}
	none_fits := 'no ${f.typ} is in the DBC range [${sig.minimum}|${sig.maximum}] of ${sig.name}'
	sent_lo, sent_hi := sent_range(sig) or { return error(none_fits) }
	t := field_range(f)
	lo, hi := math.max(math.ceil(sent_lo), f64(c.min)), math.min(math.floor(sent_hi), f64(c.max))
	if !(lo <= hi) {
		return error(none_fits)
	}
	for end in [sent_lo, sent_hi] {
		if end > t.min && end < t.max && !is_whole(end) {
			return error('the DBC range of ${sig.name} ends at ${end}, which is not a value of its ${f.typ} field')
		}
	}
	if !is_whole(1 / sig.factor) || !is_whole(sig.offset / sig.factor) {
		return error('factor ${sig.factor} and offset ${sig.offset} of ${sig.name} do not carry every whole value')
	}
	mut dflt := if c.resolved { c.dflt } else { nearest_zero(i64(lo), i64(hi)) }
	if start := sig.start() {
		if !is_whole(start) || start < lo || start > hi {
			return error('${sig.name} starts at ${start}, which is not a value of its ${f.typ} field in ${i64(lo)}..${i64(hi)}')
		}
		if !c.resolved {
			dflt = i64(math.round(start))
		}
	}
	if dflt < lo || dflt > hi {
		return error('${sig.name} starts at ${dflt} in another message, which is not in the ${i64(lo)}..${i64(hi)} that ${m.name} leaves')
	}
	return ControlDesc{
		...c
		min:      i64(lo)
		max:      i64(hi)
		dflt:     dflt
		resolved: true
	}
}

// sent_range is the least and the greatest physical value a signal is sent with: of the raw values
// its bits hold, those in the DBC's [min|max]; none where that holds none of them.
fn sent_range(sig candb.Signal) ?(f64, f64) {
	n := math.pow(2, f64(sig.length))
	mut lo, mut hi := if sig.is_signed { -n / 2, n / 2 - 1 } else { 0.0, n - 1 }
	if sig.minimum != 0 || sig.maximum != 0 {
		a, b := (sig.minimum - sig.offset) / sig.factor, (sig.maximum - sig.offset) / sig.factor
		first, last := math.min(a, b), math.max(a, b)
		lo = math.max(lo, if is_whole(first) { math.round(first) } else { math.ceil(first) })
		hi = math.min(hi, if is_whole(last) { math.round(last) } else { math.floor(last) })
		if !(lo <= hi) {
			return none
		}
	}
	a, b := lo * sig.factor + sig.offset, hi * sig.factor + sig.offset
	return math.min(a, b), math.max(a, b)
}

// is_whole is whether `v`, worked out in f64 from a DBC's decimals, is a whole number.
fn is_whole(v f64) bool {
	return math.abs(v - math.round(v)) <= 1e-9 * math.max(1.0, math.abs(v))
}

// nearest_zero is the value of lo..hi nearest 0.
fn nearest_zero(lo i64, hi i64) i64 {
	return if lo > 0 {
		lo
	} else if hi < 0 {
		hi
	} else {
		i64(0)
	}
}

// pascal_case is the one spelling blobly_emb generates a routine's functions from.
fn pascal_case(s string) bool {
	return s != '' && s[0].is_capital() && s.bytes().all(it.is_letter() || it.is_digit())
}

fn hex_id(id i64) string {
	return if id < 0 { 'missing' } else { '0x${id:04X}' }
}

// whole is an integer key, `dflt` where it is absent.
fn whole(m map[string]toml.Any, key string, dflt i64) !i64 {
	v := m[key] or { return dflt }
	if v is i64 {
		return v
	}
	return error('${key} ${v.to_toml()} is not an integer')
}

fn record_size(m map[string]toml.Any, key string) !int {
	n := whole(m, key, 0)!
	if n < 0 || n > max_routine_record {
		return error('${key} ${n} is not 0..${max_routine_record} bytes')
	}
	return int(n)
}

// flag is a boolean key, false where it is absent.
fn flag(m map[string]toml.Any, key string) !bool {
	v := m[key] or { return false }
	if v is bool {
		return v
	}
	return error('${key} ${v.to_toml()} is not true or false')
}

// text_key is a string key, `dflt` where it is absent.
fn text_key(m map[string]toml.Any, key string, dflt string) !string {
	v := m[key] or { return dflt }
	if v is string {
		return v
	}
	return error('${key} ${v.to_toml()} is not a string')
}

// words is a list of strings, `dflt` where the key is absent.
fn words(m map[string]toml.Any, key string, dflt []string) ![]string {
	v := m[key] or { return dflt.clone() }
	if v !is []toml.Any {
		return error('${key} ${v.to_toml()} is not a list')
	}
	mut out := []string{}
	for x in v.array() {
		if x is string {
			out << x
		} else {
			return error('${key} holds ${x.to_toml()}, which is not a string')
		}
	}
	return out
}

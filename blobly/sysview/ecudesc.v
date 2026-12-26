module sysview

import toml
import blobly.uds
import crypto.ed25519 as ed

// ecudesc.v — a blobly_emb node's DIAGNOSTIC description, read from its ecu.toml: what a tester
// needs to show names instead of codes. Each `[[fault]]` names a DTC, each `[[did]]` is a data
// identifier with a size and a layout where the file determines one, each `[[param]]` is a coded
// value with its fields. blobly_emb's ecucheck validates the file; this reads what it finds and
// says (`errs`) what it could not use, so a tester never refuses a node for one odd entry.
// Its `[[routine]]` tables and a DID's `control` are routinetables.v's.

// Field is one typed field of a signal or a parameter: `u8`/`u16`/`u32`, `i8`/`i16`/`i32`, `bool`.
pub struct Field {
pub:
	name string
	typ  string
}

// width is the field's size in a DID's value, or 0 for a type a DID does not carry.
pub fn (f Field) width() int {
	return match f.typ {
		'bool', 'u8', 'i8' { 1 }
		'u16', 'i16' { 2 }
		'u32', 'i32' { 4 }
		'u64', 'i64' { 8 }
		else { 0 }
	}
}

// FaultDesc is one `[[fault]]`: a DTC and what tests it.
pub struct FaultDesc {
pub:
	name    string
	dtc     u32
	source  string // `Fb.handler` that tests it, `signal (on)` for a signal-status fault, or `crash`
	freeze  []u16  // the snapshot's DIDs (0x19 04)
	confirm int
	aging   int
}

// DidKind is where a `[[did]]`'s value comes from.
pub enum DidKind {
	ascii        // a fixed text
	bytes        // fixed bytes
	signal       // a live signal's value
	param        // a coded parameter
	param_status // one status byte per parameter
	tx_saturations // the count of sent values held to their DBC range: a u32, big-endian
	unknown      // none of the above: its size is not known here
	fields       // values the ECU holds, laid out by an imported description (ODX), a crash record or a CAN bus's error counts
	text         // a text the ECU holds, of the size an imported description (ODX) gives
	data         // bytes the ECU holds, of the size an imported description (ODX) gives, if any
}

// is_text: the value is a text — a fixed one (ascii) or the ECU's (text).
pub fn (x DidDesc) is_text() bool {
	return x.kind in [.ascii, .text]
}

// DidDesc is one `[[did]]`.
pub struct DidDesc {
pub mut:
	// its node unlocks by 0x29 Authentication (`[uds] access`): a gated write plans an authenticate
	authenticates bool
	// a live DID's `control`, by which 0x2F takes its signal over (routinetables.v); its range and
	// default come from the DBC once the system's buses are read
	control ControlDesc
pub:
	id   u16
	kind DidKind
	name string // the signal's or parameter's name, the ISO name of a standard identifier, or ''
	// the value's size in bytes; -1 when the file does not determine it
	size int = -1
	// the value's layout, big-endian, back to back (a signal's value field, a parameter's fields,
	// one byte per parameter for a status DID); empty for text and fixed bytes
	fields   []Field
	text     string // ascii: the text
	data     []u8   // bytes: the value
	read     string // the read gate (`extended, level 1`), '' = open
	write    string // the write gate; '' = not writable
	// the same gates as data: what a tester has to establish before the request
	read_gate  Gate
	write_gate Gate
	// a parameter's per-field range (`range = { deg = { min, max } }`), by field name
	ranges map[string]Range
	// a field's raw value read and written as a physical number or a label, by field name
	scaling map[string]Scaling
	// the crash the node restarted from (crash.v): its fields, shown in words
	crash bool
}

// Gate is a `read`/`write` table: the sessions the service is served in (none listed = any) and
// the security LEVEL it needs (1..max_security_level, as blobly_emb's ecu.toml numbers them —
// level L is unlocked with 0x27 requestSeed 2L-1 and sendKey 2L; 0 = none). `declared` false is
// no gate at all — for `write`, not writable. `unresolved`: why what the description asks is not
// known (an ODX state no service enters, alternatives one gate cannot state) — no write is then
// planned by it.
pub struct Gate {
pub:
	declared   bool
	sessions   []string // `default`, `programming`, `extended`, as the ecu.toml writes them
	level      int
	unresolved string
}

// words is the gate as the description reads (`extended, level 1`), `open` for one asking nothing.
pub fn (g Gate) words() string {
	mut parts := []string{}
	if g.sessions.len > 0 {
		parts << g.sessions.join('/')
	}
	if g.level != 0 {
		parts << 'level ${g.level}'
	}
	if g.unresolved != '' {
		parts << 'unresolved (${g.unresolved})'
	}
	return if parts.len == 0 { 'open' } else { parts.join(', ') }
}

// Range is an inclusive range a field's value must lie in.
pub struct Range {
pub:
	min i64
	max i64
}

// gate_session is a gate's session as a 0x10 sub-function: a name (session_id), or the `0xNN`
// uds.session_name gives one it has no name for.
pub fn gate_session(name string) ?u8 {
	if id := session_id(name) {
		return id
	}
	if name.len == 4 && name.starts_with('0x') && name.is_hex() {
		sub := u8(name[2..].parse_uint(16, 8) or { return none })
		if sub >= 0x01 && sub <= 0x7F {
			return sub
		}
	}
	return none
}

// session_id is a gate's session name as a DiagnosticSessionControl (0x10) sub-function.
pub fn session_id(name string) ?u8 {
	return match name {
		'default' { u8(0x01) }
		'programming' { u8(0x02) }
		'extended' { u8(0x03) }
		'safety' { u8(0x04) }
		else { none }
	}
}

// ServiceRow is one `[uds] services` row: the service, the sub-function it narrows (-1 = the
// whole service; the one sub-function row is the programming handoff, "0x10 02"), and its gate —
// the sessions it runs in (none listed = the service's default ones) and the 0x27 level it needs.
pub struct ServiceRow {
pub:
	sid  u8
	sub  int = -1
	gate Gate
}

// service_key reads one `[uds] services` key: "0x22", or "0x10 02". none = not a service key.
fn service_key(key string) ?(u8, int) {
	parts := key.fields()
	if parts.len == 0 || parts.len > 2 {
		return none
	}
	sid := hex_u8(parts[0])?
	if parts.len == 1 {
		return sid, -1
	}
	return sid, int(hex_u8(parts[1])?)
}

// hex_u8 is a byte in hex, with or without its `0x`.
fn hex_u8(t string) ?u8 {
	h := t.to_lower().trim_string_left('0x')
	if h.len < 1 || h.len > 2 || !h.bytes().all(it.is_hex_digit()) {
		return none
	}
	return u8(h.parse_uint(16, 8) or { return none })
}

// ParamDesc is one `[[param]]`.
pub struct ParamDesc {
pub:
	name     string
	fields   []Field
	apply    string
	defaults map[string]i64   // `default = { field = value }`: the value uncoded
	ranges   map[string]Range // `range = { field = { min, max } }`
}

// EcuDesc is a node's diagnostic description.
pub struct EcuDesc {
pub mut:
	faults []FaultDesc
	dids   []DidDesc
	params []ParamDesc
	// its routine controls by name (routines.v): an imported description's (ODX), or those of an
	// ecu.toml's `[[routine]]` tables, which routine_tables holds as the node serves them
	routines []RoutineDesc
	routine_tables []RoutineTable
	// the node's own ISO-TP ids ([isotp] rx_id / tx_id): its request and response
	isotp_req u32
	isotp_rsp u32
	isotp_ext bool // 29-bit ids ([isotp] ext, or normal fixed addressing: addressing.v)
	// non-empty: its [isotp] states ids that could not be read (addressing.v, said in errs): it
	// then addresses nothing
	isotp_err string
	isotp_bus string // [isotp] bus: the node's own name for the controller its server is on ("can0")
	// `[trace]` and `[shell]` (blobly_emb comm/trace, comm/shell): whether the node has a flight
	// recorder or a shell, on which of its controllers, at the ids it binds (manifests.v)
	trace ModuleDecl
	shell ModuleDecl
	// whether the node runs a diagnostic server at all ([uds], [isotp] or [doip] declared)
	server bool
	// `[uds] security_key`: "reference" is blobly_net's public bench key (uds.security_key), the
	// one key a tester here can compute; '' = the OEM's, which it cannot
	security_key string
	// `[uds] access`: "seed_key" (0x27, the default) or "authentication" (0x29 ACR with Ed25519,
	// blobly_emb comm/uds auth.v; 0x27 then not served)
	access string
	// `[uds] auth_keys`, read and checked: per level, the tester's Ed25519 public key (32 bytes), and
	// which levels named "reference" (the dev tester key — a bench key over DoIP, REQ-NET-012)
	auth_keys map[int][]u8
	auth_ref  map[int]bool
	// `allow_bench_key = true` in its [doip] table (or its system.toml node's `doip`, which sysgen
	// lowers there): over DoIP it answers 0x27 with the reference key; without it, it refuses that
	// key over the network (blobly_emb REQ-NET-012)
	allow_bench_key bool
	// the security levels `[uds] services` rows name (a service gated behind 0x27), in file order
	service_levels []int
	// `[uds] services`: whether the file states the table (then exactly `services` are served),
	// and its rows — a service's, or the one sub-function row, the programming handoff "0x10 02"
	services_table bool
	services       []ServiceRow
	// `[boot]`: the node sits behind a bootloader, so 0x10 02 is the programming handoff
	boot bool
	// `[uds]` timing and 0x27 limits as written; 0 = the server's defaults
	s3_ms             int
	security_attempts int
	security_delay_ms int
	errs   []string
	// problems with entries that WERE read and kept (a gate that cannot be met): warnings, not
	// omissions — `errs` is what was left out
	warns []string
}

// security_levels is every 0x27 level the description's gates name — the DIDs' read and write
// gates and their controls', the routines' and the `[uds] services` rows — each once, lowest first.
pub fn (d &EcuDesc) security_levels() []int {
	mut out := []int{}
	mut all := d.service_levels.clone()
	for x in d.dids {
		all << x.read_gate.level
		all << x.write_gate.level
		all << x.control.gate.level
	}
	for r in d.routines {
		all << r.gate.level
	}
	for l in all {
		if l > 0 && l !in out {
			out << l
		}
	}
	out.sort()
	return out
}

// fault is the `[[fault]]` declaring `dtc`.
pub fn (d &EcuDesc) fault(dtc u32) ?FaultDesc {
	for f in d.faults {
		if f.dtc == dtc {
			return f
		}
	}
	return none
}

// did is the `[[did]]` with `id`.
pub fn (d &EcuDesc) did(id u16) ?DidDesc {
	for x in d.dids {
		if x.id == id {
			return x
		}
	}
	return none
}

// iso_dids: the standard identification DIDs (uds.standard_dids) the description does not declare
// itself, each as ISO names it — what a tester lists for a node beside its own DIDs, and all it
// lists without a description.
pub fn (d &EcuDesc) iso_dids() []DidDesc {
	mut out := []DidDesc{}
	for id in uds.standard_dids() {
		if _ := d.did(id) {
			continue
		}
		out << DidDesc{
			id:   id
			kind: .unknown // the description says nothing of its layout
			name: uds.standard_did_name(id)
		}
	}
	return out
}

// param_did is the DID a parameter is coded through, if the description declares one.
pub fn (d &EcuDesc) param_did(name string) ?DidDesc {
	for x in d.dids {
		if x.kind == .param && x.name == name {
			return x
		}
	}
	return none
}

// param_status_did is the DID holding every parameter's status byte, if the description declares one.
pub fn (d &EcuDesc) param_status_did() ?DidDesc {
	for x in d.dids {
		if x.kind == .param_status {
			return x
		}
	}
	return none
}

// did_sizes: every DID whose size the description determines — what a snapshot (0x19 04) decoder
// needs, since a snapshot record carries no lengths.
pub fn (d &EcuDesc) did_sizes() map[u16]int {
	mut out := map[u16]int{}
	for x in d.dids {
		if x.size >= 0 {
			out[x.id] = x.size
		}
	}
	return out
}

// did_name is what to call `id`: the description's name, else the ISO one, else ''.
pub fn (d &EcuDesc) did_name(id u16) string {
	if x := d.did(id) {
		if x.name != '' {
			return x.name
		}
	}
	return uds.standard_did_name(id)
}

// decode_did renders a DID's value through its description, READ BY THE CODEC (DidDesc.texts —
// the one reading the editor's fields come from too): text for an ascii DID (its NUL padding off),
// each field by name for a laid-out one (`deg=100`), a parameter status by word. '' when the
// description cannot read it — no entry, no layout, or a length other than the declared one — and
// the caller shows the bytes.
pub fn (d &EcuDesc) decode_did(id u16, data []u8) string {
	x := d.did(id) or { return '' }
	if !x.is_text() && !x.laid_out() {
		return ''
	}
	ts := x.texts(data) or { return '' }
	if x.crash {
		return crash_text(data)
	}
	match x.kind {
		.ascii, .text {
			return '"${ts[0]}"'
		}
		.param_status {
			mut parts := []string{}
			for i, f in x.fields {
				word := match ts[i] {
					'0' { 'default' }
					'1' { 'coded' }
					'2' { 'reverted' }
					else { '0x${data[i]:02X}' }
				}
				parts << '${f.name} ${word}'
			}
			return parts.join(', ')
		}
		else {
			// a one-field value needs no label beyond the DID's own name
			if x.fields.len == 1 {
				return ts[0]
			}
			mut parts := []string{}
			for i, f in x.fields {
				parts << '${f.name}=${ts[i]}'
			}
			return parts.join(' ')
		}
	}
}

// field_value reads one big-endian field, sign-extending a signed one.
fn field_value(f Field, b []u8) string {
	mut v := u64(0)
	for x in b {
		v = v << 8 | u64(x)
	}
	if f.typ == 'bool' {
		return if v != 0 { 'true' } else { 'false' }
	}
	if f.typ.starts_with('i') && b.len > 0 && b.len < 8 && v & (u64(1) << (8 * b.len - 1)) != 0 {
		return '${i64(v) - i64(u64(1) << (8 * b.len))}'
	}
	if f.typ.starts_with('i') {
		return '${i64(v)}'
	}
	return '${v}'
}

// fields_of reads a `fields = { name = "type", ... }` table in the file's order.
fn fields_of(m map[string]toml.Any) []Field {
	mut out := []Field{}
	if fv := m['fields'] {
		for k, t in fv.as_map() {
			out << Field{k, t.string()}
		}
	}
	return out
}

// nul_label says which of a parameter's name or its fields' names holds a NUL, which no binding
// can carry as a label (a C string ends there, so two such fields read as one).
fn nul_label(name string, fields []Field) ?string {
	if name.contains_u8(0) {
		return 'the name holds a NUL'
	}
	for f in fields {
		if f.name.contains_u8(0) {
			return 'field "${shown_nul(f.name)}" holds a NUL'
		}
	}
	return none
}

// shown_nul is a label with its NULs written as `\0`, for a message.
fn shown_nul(s string) string {
	return s.replace('\0', '\\0')
}

// access_words renders a `{ session = [...], security = N }` gate.
fn access_words(m map[string]toml.Any, key string) string {
	v := m[key] or { return '' }
	am := v.as_map()
	mut parts := []string{}
	if s := am['session'] {
		parts << s.array().map(it.string()).join('/')
	}
	lvl := tint(am, 'security')
	if lvl != 0 {
		parts << 'level ${lvl}'
	}
	return if parts.len == 0 { 'open' } else { parts.join(', ') }
}

// max_security_level is the highest security level an ecu.toml gate may name (blobly_emb's
// uds.max_security_level, which its generator holds a description to).
pub const max_security_level = 8

// gate_level_refusal: why a gate's `security` is not a level a tester can unlock — anything but an
// integer 0..max_security_level (256, a negative, a string) would plan no unlock or the wrong one.
// '' = fine, and an absent `security` is no level.
fn gate_level_refusal(m map[string]toml.Any, key string) string {
	v := m[key] or { return '' }
	lv := v.as_map()['security'] or { return '' }
	if lv is i64 {
		if lv >= 0 && lv <= max_security_level {
			return ''
		}
	}
	return '${key} security ${lv.to_toml()} is not a security level (1..${max_security_level})'
}

// contradiction: why the gate cannot be met — a security level in a gate that names only the
// default session, where ISO 14229-1 serves no 0x27, so the level cannot be unlocked there and a
// tester that unlocks it has left the gate's sessions. none = it can be met. The DIDs tab's write
// plan (uds.write_plan, via DidDesc.plan_write) refuses the same gate; this says it at load.
pub fn (g Gate) contradiction() ?string {
	if g.level > 0 && g.sessions.len > 0 && g.sessions.all(it == 'default') {
		return 'gate needs security level ${g.level} but names only the default session, where 0x27 is not served'
	}
	return none
}

// strings_at reads a string array, empty when the key is absent. A function rather than an
// `if s := m[key]` guard in a struct literal: V's -no-parallel build on Windows loses the
// guard's variable there ('undefined ident').
fn strings_at(m map[string]toml.Any, key string) []string {
	v := m[key] or { return []string{} }
	return v.array().map(it.string())
}

// key_is_true says whether a key is there and true: one stated as false is as good as absent.
fn key_is_true(m map[string]toml.Any, key string) bool {
	v := m[key] or { return false }
	return v.bool()
}

// gate_of reads a `{ session = [...], security = N }` gate.
fn gate_of(m map[string]toml.Any, key string) Gate {
	v := m[key] or { return Gate{} }
	am := v.as_map()
	return Gate{
		declared: true
		sessions: strings_at(am, 'session')
		level:    int(tint(am, 'security'))
	}
}

// field_ints reads a `{ field = integer }` table.
fn field_ints(m map[string]toml.Any, key string) map[string]i64 {
	mut out := map[string]i64{}
	if v := m[key] {
		for k, x in v.as_map() {
			if x is i64 {
				out[k] = x
			} else if x is bool {
				out[k] = if x { 1 } else { 0 } // a bool field's default, as its byte carries it
			}
		}
	}
	return out
}

// field_ranges reads a `{ field = { min, max } }` table; a range missing either end is not one.
fn field_ranges(m map[string]toml.Any, key string) map[string]Range {
	mut out := map[string]Range{}
	if v := m[key] {
		for k, x in v.as_map() {
			rm := x.as_map()
			lo := rm['min'] or { continue }
			hi := rm['max'] or { continue }
			if lo is i64 && hi is i64 {
				out[k] = Range{lo, hi}
			}
		}
	}
	return out
}

// parse_ecu_desc reads the diagnostic part of an ecu.toml document. `signals` are the cross-node
// signals' fields (system.toml's `[[signal]]`s), which a live DID may read beside the node's own.
pub fn parse_ecu_desc(doc toml.Doc, signals map[string][]Field) EcuDesc {
	mut d := EcuDesc{}
	// the node's own signals, for a live DID that reads one
	mut sigs := signals.clone()
	for s in tarr(doc, 'signal') {
		sm := s.as_map()
		sigs[tstr(sm, 'name')] = fields_of(sm)
	}
	d.server = ['uds', 'isotp', 'doip'].any(doc.value_opt(it) or { toml.Any(toml.Null{}) } !is toml.Null)
	if uv := doc.value_opt('uds') {
		um := uv.as_map()
		d.security_key = tstr(um, 'security_key')
		d.access = tstr(um, 'access')
		if akv := um['auth_keys'] {
			d.read_auth_keys(akv)
		}
		d.s3_ms = int(tint(um, 's3_ms'))
		d.security_attempts = int(tint(um, 'security_attempts'))
		d.security_delay_ms = int(tint(um, 'security_delay_ms'))
		if sv := um['services'] {
			d.services_table = true
			rows := sv.as_map()
			for key, row in rows {
				bad := gate_level_refusal(rows, key)
				if bad != '' {
					d.errs << '[uds] services ${bad}; not read'
					continue
				}
				sid, sub := service_key(key) or {
					d.errs << '[uds] services "${key}" is not a service id; not read'
					continue
				}
				rm := row.as_map()
				lv := tint(rm, 'security')
				if lv > 0 {
					d.service_levels << int(lv)
				}
				d.services << ServiceRow{
					sid:  sid
					sub:  sub
					gate: Gate{
						declared: true
						sessions: strings_at(rm, 'sessions')
						level:    int(lv)
					}
				}
			}
		}
	}
	if dv := doc.value_opt('doip') {
		if b := dv.as_map()['allow_bench_key'] {
			d.allow_bench_key = b is bool && b
		}
	}
	d.boot = doc.value_opt('boot') or { toml.Any(toml.Null{}) } !is toml.Null
	if iv := doc.value_opt('isotp') {
		im := iv.as_map()
		a := addressing_of(im, 'rx_id', 'tx_id')
		d.isotp_req, d.isotp_rsp, d.isotp_ext = a.req, a.rsp, a.ext
		for e in a.errs {
			d.errs << '[isotp] ${e}'
		}
		if a.unreadable {
			d.isotp_err = a.errs.join('; ')
		}
		d.isotp_bus = tstr(im, 'bus')
	}
	d.trace = module_decl(doc, 'trace', ['cmd', 'rsp', 'record', 'dump_fc'], trace_id_max)
	d.shell = module_decl(doc, 'shell', ['in', 'fc', 'out'], shell_id_max)
	d.errs << d.trace.errs
	d.errs << d.shell.errs
	// the parameters refused for a label no binding carries, so a DID naming one says so
	mut nul_params := []string{}
	for p in tarr(doc, 'param') {
		pm := p.as_map()
		if d.params.any(it.name == tstr(pm, 'name')) || tstr(pm, 'name') in nul_params {
			// a parameter is its name: the status DID's parts and a tester's lookup both key on it
			d.errs << 'param ${shown_nul(tstr(pm, 'name'))}: declared twice; the second not read'
			continue
		}
		if bad := nul_label(tstr(pm, 'name'), fields_of(pm)) {
			d.errs << 'param ${shown_nul(tstr(pm, 'name'))}: ${bad}; not read'
			nul_params << tstr(pm, 'name')
			continue
		}
		d.params << ParamDesc{
			name:   tstr(pm, 'name')
			fields: fields_of(pm)
			apply:    if tstr(pm, 'apply') == '' { 'next_dispatch' } else { tstr(pm, 'apply') }
			defaults: field_ints(pm, 'default')
			ranges:   field_ranges(pm, 'range')
		}
	}
	d.read_routines(doc)
	for f in tarr(doc, 'fault') {
		fm := f.as_map()
		name := tstr(fm, 'name')
		mut source := tstr(fm, 'from')
		if sig := fm['signal'] {
			source = '${sig.string()} (${tstr(fm, 'on')})'
		} else if tstr(fm, 'on') == 'crash' {
			source = 'crash' // tested by the platform, once a start
		}
		mut freeze := []u16{}
		if fz := fm['freeze'] {
			for x in fz.array() {
				freeze << u16(x.i64())
			}
		}
		dtc := tint(fm, 'dtc')
		if dtc <= 0 || dtc > 0xFFFFFF {
			d.errs << 'fault ${name}: dtc ${dtc} is not a 3-byte DTC; not read'
			continue
		}
		d.faults << FaultDesc{
			name:    name
			dtc:     u32(dtc)
			source:  source
			freeze:  freeze
			confirm: int(if c := fm['confirm'] { c.i64() } else { 1 })
			aging:   int(tint(fm, 'aging'))
		}
	}
	for x in tarr(doc, 'did') {
		xm := x.as_map()
		id := tint(xm, 'id')
		if id < 0 || id > 0xFFFF {
			d.errs << 'did ${id}: not a 16-bit identifier; not read'
			continue
		}
		if d.dids.any(it.id == u16(id)) {
			// one identifier, one value: a server serves the first, and a tester must not name a
			// second layout for the same bytes
			d.errs << 'did 0x${id:04X}: declared twice; the second not read'
			continue
		}
		gate_err := ['read', 'write'].map(gate_level_refusal(xm, it)).filter(it != '')
		if gate_err.len > 0 {
			d.errs << 'did 0x${id:04X}: ${gate_err.join('; ')}; not read'
			continue
		}
		read := access_words(xm, 'read')
		mut write := access_words(xm, 'write')
		read_gate := gate_of(xm, 'read')
		mut write_gate := gate_of(xm, 'write')
		for key, g in {
			'read':  read_gate
			'write': write_gate
		} {
			if why := g.contradiction() {
				d.warns << 'did 0x${id:04X}: ${key} ${why}'
			}
		}
		if write == '' {
			if w := xm['writable'] {
				if w.bool() {
					write = 'open'
					write_gate = Gate{
						declared: true
					}
				}
			}
		}
		mut ranges := map[string]Range{}
		mut kind := DidKind.unknown
		mut name := ''
		mut size := -1
		mut fields := []Field{}
		mut text := ''
		mut data := []u8{}
		mut crash := false
		if a := xm['ascii'] {
			kind = .ascii
			text = a.string()
			size = text.len
		} else if b := xm['bytes'] {
			kind = .bytes
			data = parse_hex(b.string()) or {
				d.errs << 'did 0x${id:04X}: bytes "${b.string()}" are not hex; its value is not known'
				[]u8{}
			}
			size = if data.len > 0 { data.len } else { b.string().fields().len }
		} else if key_is_true(xm, 'tx_saturations') {
			kind = .tx_saturations
			name = 'sent values saturated'
			fields = [Field{'count', 'u32'}]
			size = 4
		} else if bus := xm['can_errors'] {
			// blobly_emb's comm/uds can_errors.v: what the driver of that CAN bus counted since start
			kind = .fields
			name = 'CAN errors on ${bus.string()}'
			fields = [Field{'rx_overruns', 'u32'}, Field{'busoff_recoveries', 'u32'}]
			size = 8
		} else if key_is_true(xm, 'crash') {
			kind = .fields
			name = 'crash record'
			fields = crash_fields.clone()
			size = 0
			for f in fields {
				size += f.width()
			}
			crash = true
		} else if s := xm['signal'] {
			kind = .signal
			name = s.string()
			sf := sigs[name] or { []Field{} }
			// only a one-field signal's field is carried, so only its label is asked
			if bad := nul_label(name, if sf.len == 1 { sf } else { []Field{} }) {
				d.errs << 'did 0x${id:04X}: signal ${shown_nul(name)}: ${bad}; not read'
				continue
			}
			// a live DID carries the signal's one value field (blobly_emb's loom2v refuses others)
			if sf.len == 1 && sf[0].width() > 0 {
				fields = sf.clone()
				size = sf[0].width()
			} else {
				d.errs << 'did 0x${id:04X}: signal ${name} has no single integer field here; its size is not known'
			}
		} else if p := xm['param'] {
			kind = .param
			name = p.string()
			if pd := d.params.filter(it.name == name)[0] {
				fields = pd.fields.clone()
				ranges = pd.ranges.clone()
				mut n := 0
				for f in fields {
					n += f.width()
				}
				if fields.len > 0 && fields.all(it.width() > 0) {
					size = n
				} else {
					fields = []
				}
			} else if name in nul_params {
				d.errs << 'did 0x${id:04X}: [[param]] ${shown_nul(name)} was not read'
			} else {
				d.errs << 'did 0x${id:04X}: no [[param]] ${name}'
			}
		} else if ps := xm['param_status'] {
			if ps.bool() {
				name = 'parameter status'
				if nul_params.len > 0 {
					// one byte per declared parameter: a refused one leaves the positions unknown,
					// so the DID is not read as the parameters' status
					d.errs << 'did 0x${id:04X}: parameter status: a [[param]] was not read, so its byte positions are not known'
				} else {
					kind = .param_status
					fields = d.params.map(Field{it.name, 'u8'})
					size = fields.len
				}
			}
		}
		mut control := ControlDesc{}
		if cv := xm['control'] {
			taken := d.dids.filter(it.control.params != 0).map(it.name)
			control = d.control_desc(cv, kind, name, fields, taken) or {
				d.errs << 'did 0x${id:04X}: control: ${err}; not read'
				ControlDesc{}
			}
		}
		if name == '' {
			name = uds.standard_did_name(u16(id))
		}
		d.dids << DidDesc{
			id:     u16(id)
			kind:   kind
			name:   name
			size:   size
			fields: fields
			text:   text
			data:   data
			read:       read
			write:      write
			read_gate:  read_gate
			write_gate: write_gate
			ranges:     ranges
			crash:      crash
			control:    control
		}
	}
	d.check_access()
	return d
}

// authenticates: the node unlocks its levels with 0x29 rather than 0x27 (`[uds] access =
// "authentication"`)
pub fn (d &EcuDesc) authenticates() bool {
	return d.access == 'authentication'
}

// read_auth_keys reads `[uds] auth_keys` as blobly_emb's loom2v does: level "1".."8" -> "reference"
// or 64 hex characters naming a 32-byte Ed25519 public key — the dev tester key written as its hex is
// "reference" too (the key is compared, not its spelling: the bench-key rule follows it); a key all
// zeros, not a curve point or of small order (uds.small_order_key: under one a forged proof verifies)
// is refused — each refusal said in errs and the key left out
fn (mut d EcuDesc) read_auth_keys(v toml.Any) {
	if v !is map[string]toml.Any {
		d.errs << '[uds] auth_keys is not a table; not read'
		return
	}
	for lk, kv in v.as_map() {
		level := if lk.len == 1 && lk[0] >= `1` && lk[0] <= `8` { int(lk[0] - `0`) } else { 0 }
		if level == 0 {
			d.errs << '[uds] auth_keys "${lk}" is not a security level (1..8); not read'
			continue
		}
		text := if kv is string { kv } else { '' }
		if text == 'reference' {
			d.auth_keys[level] = uds.dev_tester_public()
			d.auth_ref[level] = true
			continue
		}
		h := text.trim_space().to_lower()
		if h.len != 64 || !h.bytes().all(it.is_hex_digit()) {
			d.errs << '[uds] auth_keys "${lk}" is not 64 hex characters or "reference"; not read'
			continue
		}
		mut key := []u8{len: 32}
		for i in 0 .. 32 {
			key[i] = u8(('0x' + h[2 * i..2 * i + 2]).u8())
		}
		if key.all(it == 0) {
			d.errs << '[uds] auth_keys "${lk}" is all zeros; not read'
			continue
		}
		// a key that is not a curve point is refused by the verifier with an error (not false)
		if _ := ed.verify(key, []u8{}, []u8{len: 64}) {
		} else {
			d.errs << '[uds] auth_keys "${lk}" is not an Ed25519 public key (not a curve point); not read'
			continue
		}
		if uds.small_order_key(key) {
			d.errs << '[uds] auth_keys "${lk}" is a point of small order — a forged proof verifies under it; not read'
			continue
		}
		d.auth_keys[level] = key
		d.auth_ref[level] = key == uds.dev_tester_public()
	}
}

// check_access says what blobly_emb's loom2v refuses about how the node unlocks: an access that is
// neither method, auth keys on a seed-key node, a 0x27 key on an authenticating one, a gated level
// with no key, a key for a level nothing gates, and authentication with nothing gated
fn (mut d EcuDesc) check_access() {
	if d.access == '' {
		d.access = 'seed_key'
	}
	if d.access !in ['seed_key', 'authentication'] {
		d.errs << '[uds] access "${d.access}" is neither "seed_key" nor "authentication"; read as "seed_key"'
		d.access = 'seed_key'
	}
	for mut x in d.dids {
		x.authenticates = d.authenticates()
	}
	for mut r in d.routines {
		r.authenticates = d.authenticates()
	}
	if !d.authenticates() {
		if d.auth_keys.len > 0 {
			d.errs << '[uds] auth_keys are 0x29 keys, but access is "seed_key"; not read'
			d.auth_keys = map[int][]u8{}
			d.auth_ref = map[int]bool{}
		}
		return
	}
	if d.security_key != '' {
		d.errs << '[uds] security_key is the 0x27 key, but access = "authentication"; not read'
		d.security_key = ''
	}
	levels := d.security_levels()
	if levels.len == 0 {
		d.errs << '[uds] access = "authentication", but no gate names a security level: nothing to unlock'
	}
	for l in levels {
		if l !in d.auth_keys {
			d.errs << '[uds] access = "authentication": security level ${l} is gated but auth_keys has no key for it'
		}
	}
	for l, _ in d.auth_keys {
		if l !in levels {
			d.errs << '[uds] auth_keys "${l}": no gate names security level ${l}; the key unlocks nothing'
		}
	}
}

// load_ecu_desc reads one ecu.toml file's diagnostic description.
pub fn load_ecu_desc(path string, signals map[string][]Field) !EcuDesc {
	doc := toml.parse_file(path)!
	return parse_ecu_desc(doc, signals)
}

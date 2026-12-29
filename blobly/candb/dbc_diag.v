// dbc_diag — the DBC attributes that say a message carries diagnostics (Vector's, at BO_ scope;
// docs/dbc_attributes.md): `DiagRequest` a tester's request to one ECU, `DiagResponse` that ECU's
// answer, `DiagState` a request to every ECU (functional), and `DiagConnection`, the number a
// request and its response share. Read after the whole file, since the enums may come last.
module candb

const diag_kind_attrs = ['DiagRequest', 'DiagResponse', 'DiagState']

// DiagKind is what a message is to diagnostics.
pub enum DiagKind {
	none_
	request    // to one ECU
	response   // an ECU's answer
	functional // a request to every ECU
}

// DiagMsg is what a DBC says of a message and diagnostics.
pub struct DiagMsg {
pub mut:
	kind DiagKind
	// the message's own DiagConnection, -1 where it states none: the file's default is shared by
	// every message and so pairs nothing
	connection int = -1
}

// DiagAttrs collects the records while the file is read.
struct DiagAttrs {
mut:
	lines    []string            // BA_ records of the attributes at BO_ scope
	defaults map[string]string   // their BA_DEF_DEF_ values
	choices  map[string][]string // each ENUM's own choices
}

// take keeps `line` when it is one of these attributes' `BA_` at BO_ scope, its `BA_DEF_DEF_` or
// its `BA_DEF_`.
fn (mut c DiagAttrs) take(line string) bool {
	if !line.contains(' "Diag') || !line.starts_with('BA_') {
		return false
	}
	f := line.trim_right(';').fields()
	if f.len < 3 {
		return false
	}
	at := if f[0] == 'BA_DEF_' { 2 } else { 1 }
	name := f[at].trim('"')
	if name !in diag_kind_attrs && name != 'DiagConnection' {
		return false
	}
	match f[0] {
		'BA_DEF_' {
			if f[1] != 'BO_' {
				return false
			}
			c.choices[name] = frame_format_choices(line)
			return true
		}
		'BA_DEF_DEF_' {
			c.defaults[name] = f[2]
			return true
		}
		'BA_' {
			if f.len < 5 || f[2] != 'BO_' {
				return false
			}
			c.lines << line
			return true
		}
		else {
			return false
		}
	}
}

// diag_yes reads one of the ENUM attributes: its choice, or the choice's index in `choices`.
fn diag_yes(value string, choices []string) !bool {
	return enum_choice(value, choices)!.to_lower() == 'yes'
}

// resolve puts the records on their messages, and returns a note per value it cannot read and per
// message said to be two of request, response and functional request, which is then none.
fn (c DiagAttrs) resolve(mut msgs []Message, by_id map[u32]int) []string {
	mut notes := []string{}
	mut kinds := map[string][]bool{} // by attribute, per message
	for name in diag_kind_attrs {
		mut dflt := false
		if v := c.defaults[name] {
			dflt = diag_yes(v, c.choices[name] or { []string{} }) or {
				notes << 'BA_DEF_DEF_ ${name} ${v} ${err.msg()}; not read'
				false
			}
		}
		kinds[name] = []bool{len: msgs.len, init: dflt}
	}
	for line in c.lines {
		f := line.trim_right(';').fields()
		name := f[1].trim('"')
		i := by_id[f[3].u32()] or { continue }
		value := f[4..].join(' ')
		if name == 'DiagConnection' {
			msgs[i].diag.connection = attr_count(value) or {
				notes << '${msgs[i].name}: DiagConnection ${value} is not a whole number; not read'
				-1
			}
			continue
		}
		kinds[name][i] = diag_yes(value, c.choices[name] or { []string{} }) or {
			notes << '${msgs[i].name}: ${name} ${value} ${err.msg()}; not read'
			continue
		}
	}
	for i in 0 .. msgs.len {
		said := diag_kind_attrs.filter(kinds[it][i])
		if said.len > 1 {
			notes << '${msgs[i].name}: ${said.join(' and ')} both say yes; read as neither'
			continue
		}
		if said.len == 1 {
			msgs[i].diag.kind = match said[0] {
				'DiagRequest' { DiagKind.request }
				'DiagResponse' { DiagKind.response }
				else { DiagKind.functional }
			}
		}
	}
	return notes
}

// diag_records is the attributes as the writer declares them — the definitions, the defaults and
// the values — each attribute only where a message states it.
fn diag_records(msgs []Message) ([]string, []string, []string) {
	mut defs := []string{}
	mut defaults := []string{}
	mut vals := []string{}
	for name in diag_kind_attrs {
		kind := match name {
			'DiagRequest' { DiagKind.request }
			'DiagResponse' { DiagKind.response }
			else { DiagKind.functional }
		}
		of := msgs.filter(it.diag.kind == kind)
		if of.len == 0 {
			continue
		}
		defs << 'BA_DEF_ BO_ "${name}" ENUM "No","Yes";'
		defaults << 'BA_DEF_DEF_ "${name}" "No";'
		for m in of {
			vals << 'BA_ "${name}" BO_ ${raw_id(m.id, m.ext)} 1;'
		}
	}
	paired := msgs.filter(it.diag.connection >= 0)
	if paired.len > 0 {
		mut top := 65535
		for m in paired {
			if m.diag.connection > top {
				top = m.diag.connection
			}
		}
		defs << 'BA_DEF_ BO_ "DiagConnection" INT 0 ${top};'
		defaults << 'BA_DEF_DEF_ "DiagConnection" 0;'
		for m in paired {
			vals << 'BA_ "DiagConnection" BO_ ${raw_id(m.id, m.ext)} ${m.diag.connection};'
		}
	}
	return defs, defaults, vals
}

// dbc_nm — the DBC attributes that state an AUTOSAR NM cluster, as Vector's tools write them
// (docs/dbc_attributes.md): a message's NmAsrMessage (it carries its sender's NM PDU), a node's
// NmAsrNodeIdentifier, and the network's NmAsrCanMsgCycleTime and NmAsrTimeoutTime. Read after
// the whole file, like the send attributes: an ENUM's index means nothing until its BA_DEF_ is
// known.
module candb

// DbcNm is the NM cluster a DBC states. Which frames are its NM frames is Message.nm.
pub struct DbcNm {
pub mut:
	cycle_ms   int // NmAsrCanMsgCycleTime: the network's own, else the file's default; 0 for none
	timeout_ms int // NmAsrTimeoutTime, likewise
	// a node's NmAsrNodeIdentifier, where the file states one for it; never the file-wide
	// default, which every node would share
	nids map[string]int
	// that default as the file states it, kept for the writer alone
	nid_default int
}

// nm_net_attrs are the network attributes read as a whole number of ms.
const nm_net_attrs = ['NmAsrCanMsgCycleTime', 'NmAsrTimeoutTime']

// announce_period is the cycle a simulated sender announces NM message `m` on, by this file
// alone: the cluster's, for a message marked as one whose sender the file gives a node
// identifier; 0 otherwise. A run's rule is nm.announcements, which also takes what a project
// adds.
pub fn (db Database) announce_period(m Message) int {
	senders := m.senders()
	if !m.nm || senders.len == 0 || senders[0] !in db.nm.nids {
		return 0
	}
	return db.nm.cycle_ms
}

// NmAttrs collects the records while the file is read.
struct NmAttrs {
mut:
	lines    []string          // BA_ records of the four attributes, each at its own scope
	defaults map[string]string // BA_DEF_DEF_ of the four attributes
	choices  []string          // NmAsrMessage's ENUM as this file declares it
}

// take keeps `line` when it is one of these records, at the scope the attribute is read at.
fn (mut c NmAttrs) take(line string) bool {
	if line.starts_with('BA_DEF_ BO_ "NmAsrMessage"') {
		c.choices = frame_format_choices(line)
		return true
	}
	if !line.starts_with('BA_DEF_DEF_ "NmAsr') && !line.starts_with('BA_ "NmAsr') {
		return false
	}
	f := line.trim_right(';').fields()
	if f.len < 3 {
		return false
	}
	name := f[1].trim('"')
	if f[0] == 'BA_DEF_DEF_' {
		mine := name == 'NmAsrMessage' || name == 'NmAsrNodeIdentifier' || name in nm_net_attrs
		if mine {
			c.defaults[name] = f[2..].join(' ')
		}
		return mine
	}
	mine := match name {
		'NmAsrMessage' { f[2] == 'BO_' && f.len >= 5 }
		'NmAsrNodeIdentifier' { f[2] == 'BU_' && f.len >= 5 }
		else { name in nm_net_attrs && f[2] !in ['BO_', 'SG_', 'BU_', 'EV_'] }
	}
	if mine {
		c.lines << line
	}
	return mine
}

// nm_yes is whether an NmAsrMessage value says yes: the choice, or its index in the file's ENUM.
fn nm_yes(value string, choices []string) !bool {
	return enum_choice(value, choices)!.to_lower() == 'yes'
}

// nm_ms reads a network attribute's whole number of ms.
fn nm_ms(name string, value string) !int {
	return attr_count(value) or { return error('${name} ${value} is not a number of ms; not read') }
}

// resolve marks the NM messages on the builders, a message's own record first and the file's
// default for the rest, and returns the cluster with a note per value it could not read.
fn (c NmAttrs) resolve(mut msgs []MsgBuilder, by_id map[u32]int) (DbcNm, []string) {
	mut nm := DbcNm{}
	mut notes := []string{}
	mut stated := map[int]bool{}
	mut net := map[string]bool{}
	for line in c.lines {
		f := line.trim_right(';').fields()
		name := f[1].trim('"')
		if name == 'NmAsrMessage' {
			// f: BA_ "NmAsrMessage" BO_ <id> <value>
			idx := by_id[u32(f[3].u64())] or { continue }
			value := f[4..].join(' ')
			stated[idx] = true
			msgs[idx].nm = nm_yes(value, c.choices) or {
				notes << '${msgs[idx].name}: NmAsrMessage ${value} ${err.msg()}; not read, and a Save drops it'
				false
			}
		} else if name == 'NmAsrNodeIdentifier' {
			// f: BA_ "NmAsrNodeIdentifier" BU_ <node> <value>
			n := attr_count(f[4..].join(' ')) or { -1 }
			if n < 0 || n > 255 {
				notes << '${f[3]}: NmAsrNodeIdentifier ${f[4..].join(' ')} is not a node identifier (0..255); not read, and a Save drops it'
				continue
			}
			nm.nids[f[3]] = n
		} else {
			// f: BA_ "<name>" <value>
			net[name] = true
			ms := nm_ms(name, f[2..].join(' ')) or {
				notes << '${err.msg()}, and a Save drops it'
				continue
			}
			if name == 'NmAsrTimeoutTime' {
				nm.timeout_ms = ms
			} else {
				nm.cycle_ms = ms
			}
		}
	}
	for name, value in c.defaults {
		if name == 'NmAsrNodeIdentifier' {
			n := attr_count(value) or { 0 }
			nm.nid_default = if n >= 0 && n <= 255 { n } else { 0 }
		} else if name == 'NmAsrMessage' {
			yes := nm_yes(value, c.choices) or {
				notes << 'BA_DEF_DEF_ NmAsrMessage ${value} ${err.msg()}; not read'
				continue
			}
			for i, mut mb in msgs {
				if i !in stated {
					mb.nm = yes
				}
			}
		} else if name !in net {
			ms := nm_ms('BA_DEF_DEF_ ${name}', value) or {
				notes << err.msg()
				continue
			}
			if name == 'NmAsrTimeoutTime' {
				nm.timeout_ms = ms
			} else {
				nm.cycle_ms = ms
			}
		}
	}
	return nm, notes
}

// nm_records is the NM attributes as the writer declares them — the definitions, the defaults
// and the values — each attribute only where the database states it.
fn nm_records(msgs []Message, nm DbcNm) ([]string, []string, []string) {
	mut defs := []string{}
	mut defaults := []string{}
	mut vals := []string{}
	for name in nm_net_attrs {
		ms := if name == 'NmAsrTimeoutTime' { nm.timeout_ms } else { nm.cycle_ms }
		if ms > 0 {
			defs << 'BA_DEF_ "${name}" INT 0 ${if ms > 65535 { ms } else { 65535 }};'
			defaults << 'BA_DEF_DEF_ "${name}" 0;'
			vals << 'BA_ "${name}" ${ms};'
		}
	}
	if nm.nids.len > 0 || nm.nid_default > 0 {
		defs << 'BA_DEF_ BU_ "NmAsrNodeIdentifier" HEX 0 255;'
		defaults << 'BA_DEF_DEF_ "NmAsrNodeIdentifier" ${nm.nid_default};'
		mut nodes := nm.nids.keys()
		nodes.sort()
		for n in nodes {
			vals << 'BA_ "NmAsrNodeIdentifier" BU_ ${n} ${nm.nids[n]};'
		}
	}
	if msgs.any(it.nm) {
		defs << 'BA_DEF_ BO_ "NmAsrMessage" ENUM "No","Yes";'
		defaults << 'BA_DEF_DEF_ "NmAsrMessage" "No";'
		for m in msgs {
			if m.nm {
				vals << 'BA_ "NmAsrMessage" BO_ ${raw_id(m.id, m.ext)} 1;'
			}
		}
	}
	return defs, defaults, vals
}

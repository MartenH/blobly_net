// dbc_tp — the DBC attributes that say a message crosses the bus by CAN TP (ISO 15765-2), as a
// database converted from an AUTOSAR system description spells them (docs/dbc_attributes.md): a
// message's `CanTpFcFrameId` (the id its receiver's Flow Control comes on), and `CanTpBs` and
// `CanTpSTmin`, the block size and STmin byte a Flow Control states. Read after the whole file,
// since the message a Flow Control id names may come later than the message naming it.
module candb

const tp_attr_names = ['CanTpFcFrameId', 'CanTpBs', 'CanTpSTmin']

// CanTp is what a DBC says of a message and CAN TP. A message that is `carried` goes out as a
// Single Frame, or a First Frame and the Consecutive Frames its receiver's Flow Control clears;
// one that `answers` is that Flow Control's frame, sent by the receiver, never on its own.
pub struct CanTp {
pub mut:
	carried bool // the message states CanTpFcFrameId
	fc_id   u32  // the id its receiver's Flow Control comes on
	fc_ext  bool
	answers  bool // a message of the file names this one's id as its CanTpFcFrameId
	data_id  u32  // that message's id: the one whose First Frames this frame answers
	data_ext bool
	bs    u8 // CanTpBs: the message's own value, else the file's default
	stmin u8 // CanTpSTmin, the STmin byte, likewise
}

// TpDefaults is a file's own defaults of CanTpBs and CanTpSTmin, which every message of it that
// states none has, kept so a Save writes them back as the defaults they were.
pub struct TpDefaults {
pub mut:
	bs    u8
	stmin u8
}

// flow_only is whether the message is a Flow Control frame and nothing else: it answers another
// message and is not itself carried, so it is never sent on its own and is not built from its
// signals. One that is carried too (two messages naming each other's id, the usual ISO-TP pair)
// is sent like any carried message, and its id carries the other's Flow Control besides.
pub fn (t CanTp) flow_only() bool {
	return t.answers && !t.carried
}

// TpAttrs collects the records while the file is read.
struct TpAttrs {
mut:
	lines    []string          // BA_ records of the three attributes at BO_ scope
	defaults map[string]string // their BA_DEF_DEF_ values
}

// take keeps `line` when it is one of these attributes' `BA_` at BO_ scope or its `BA_DEF_DEF_`.
fn (mut c TpAttrs) take(line string) bool {
	if !line.starts_with('BA_DEF_DEF_ "CanTp') && !line.starts_with('BA_ "CanTp') {
		return false
	}
	f := line.trim_right(';').fields()
	if f.len < 3 {
		return false
	}
	name := f[1].trim('"')
	if name !in tp_attr_names {
		return false
	}
	if f[0] == 'BA_DEF_DEF_' {
		c.defaults[name] = f[2]
		return true
	}
	if f.len < 5 || f[2] != 'BO_' {
		return false
	}
	c.lines << line
	return true
}

// tp_frame_id reads a CanTpFcFrameId: a CAN id as a DBC writes one (bit 31 set for a 29-bit id),
// or none for a number that is no id — an 11-bit one past 0x7FF, which is how a file's default
// says a message has no Flow Control frame.
fn tp_frame_id(text string) ?(u32, bool) {
	raw := start_raw_of(32, false, text)?
	if raw & u64(can_eff_flag) != 0 {
		id := u32(raw) & ~can_eff_flag
		if id > 0x1FFF_FFFF {
			return none
		}
		return id, true
	}
	if raw > 0x7FF {
		return none
	}
	return u32(raw), false
}

// tp_byte reads a CanTpBs or CanTpSTmin: a whole number a byte holds.
fn tp_byte(text string) ?u8 {
	n := attr_count(text)?
	if n < 0 || n > 255 {
		return none
	}
	return u8(n)
}

// resolve sets what the records say on `msgs` (indexed as `by_id`, by raw DBC id), and returns a
// note per value it could not read and per Flow Control id two messages name, and the file's
// defaults. Every message takes the defaults, whatever its part in CAN TP: the message that
// makes it a Flow Control frame may be in another file of its bus (tp_link at the merge).
fn (c TpAttrs) resolve(mut msgs []Message, by_id map[u32]int) ([]string, TpDefaults) {
	mut notes := []string{}
	mut defaults := TpDefaults{}
	mut own := map[string]bool{} // '<index> <attribute>': the message states it
	default_fc := c.defaults['CanTpFcFrameId'] or { '' }
	for line in c.lines {
		// f: BA_ "<name>" BO_ <id> <value>
		f := line.trim_right(';').fields()
		name := f[1].trim('"')
		idx := by_id[u32(f[3].u64())] or { continue }
		value := f[4]
		if name == 'CanTpFcFrameId' {
			id, ext := tp_frame_id(value) or {
				if value != default_fc {
					notes << '${msgs[idx].name}: CanTpFcFrameId ${value} is not a CAN id; not read, and a Save drops it'
				}
				continue
			}
			msgs[idx].tp.carried = true
			msgs[idx].tp.fc_id = id
			msgs[idx].tp.fc_ext = ext
			continue
		}
		b := tp_byte(value) or {
			notes << '${msgs[idx].name}: ${name} ${value} is not a number 0..255; not read, and a Save drops it'
			continue
		}
		own['${idx} ${name}'] = true
		if name == 'CanTpBs' {
			msgs[idx].tp.bs = b
		} else {
			msgs[idx].tp.stmin = b
		}
	}
	if default_fc != '' {
		if _, _ := tp_frame_id(default_fc) {
			notes << 'BA_DEF_DEF_ CanTpFcFrameId ${default_fc} is a CAN id: one Flow Control frame for every message that states none is not read'
		}
	}
	notes << tp_link(mut msgs)
	// a message takes the file's default for what it does not state
	for name in ['CanTpBs', 'CanTpSTmin'] {
		text := c.defaults[name] or { continue }
		b := tp_byte(text) or {
			notes << 'BA_DEF_DEF_ ${name} ${text} is not a number 0..255; not read'
			continue
		}
		if name == 'CanTpBs' {
			defaults.bs = b
		} else {
			defaults.stmin = b
		}
		for i, mut m in msgs {
			if own['${i} ${name}'] {
				continue
			}
			if name == 'CanTpBs' {
				m.tp.bs = b
			} else {
				m.tp.stmin = b
			}
		}
	}
	return notes, defaults
}

// tp_link marks, in `msgs`, the frame each carried message names as answering it — the first
// to name it — and returns a note per message that names itself or a frame that answers another
// already. Run where a file is read and where files are merged (merge_dbs), since a message and
// its Flow Control frame may be in two files of one bus.
fn tp_link(mut msgs []Message) []string {
	mut notes := []string{}
	mut at := map[u32]int{}
	for i, m in msgs {
		if raw_id(m.id, m.ext) !in at {
			at[raw_id(m.id, m.ext)] = i
		}
	}
	for i in 0 .. msgs.len {
		if !msgs[i].tp.carried {
			continue
		}
		j := at[raw_id(msgs[i].tp.fc_id, msgs[i].tp.fc_ext)] or { continue }
		if j == i {
			notes << '${msgs[i].name}: CanTpFcFrameId names the message itself; no frame answers it'
			continue
		}
		if msgs[j].tp.answers {
			if msgs[j].tp.data_id != msgs[i].id || msgs[j].tp.data_ext != msgs[i].ext {
				notes << '${msgs[i].name}: its CanTpFcFrameId names ${msgs[j].name}, which answers 0x${msgs[j].tp.data_id:X} already; a simulated node answers that message alone'
			}
			continue
		}
		msgs[j].tp.answers = true
		msgs[j].tp.data_id = msgs[i].id
		msgs[j].tp.data_ext = msgs[i].ext
	}
	return notes
}

// tp_records is the CAN TP attributes as the writer declares them — the definitions, the
// defaults and the values. No Flow Control frame is the default, so each id is a message's own;
// the block size and STmin keep the file's defaults `d`, a record for each message that differs.
fn tp_records(msgs []Message, d TpDefaults) ([]string, []string, []string) {
	mut defs := []string{}
	mut defaults := []string{}
	mut vals := []string{}
	if msgs.any(it.tp.carried) {
		defs << 'BA_DEF_ BO_ "CanTpFcFrameId" HEX 0 4294967295;'
		defaults << 'BA_DEF_DEF_ "CanTpFcFrameId" 2147483647;'
		for m in msgs {
			if m.tp.carried {
				vals << 'BA_ "CanTpFcFrameId" BO_ ${raw_id(m.id, m.ext)} ${raw_id(m.tp.fc_id,
					m.tp.fc_ext)};'
			}
		}
	}
	if d.bs != 0 || msgs.any(it.tp.bs != 0) {
		defs << 'BA_DEF_ BO_ "CanTpBs" INT 0 255;'
		defaults << 'BA_DEF_DEF_ "CanTpBs" ${d.bs};'
		for m in msgs {
			if m.tp.bs != d.bs {
				vals << 'BA_ "CanTpBs" BO_ ${raw_id(m.id, m.ext)} ${m.tp.bs};'
			}
		}
	}
	if d.stmin != 0 || msgs.any(it.tp.stmin != 0) {
		defs << 'BA_DEF_ BO_ "CanTpSTmin" INT 0 255;'
		defaults << 'BA_DEF_DEF_ "CanTpSTmin" ${d.stmin};'
		for m in msgs {
			if m.tp.stmin != d.stmin {
				vals << 'BA_ "CanTpSTmin" BO_ ${raw_id(m.id, m.ext)} ${m.tp.stmin};'
			}
		}
	}
	return defs, defaults, vals
}

// candb — an E2E declaration that names no signals (docs/dbc_attributes.md).
//
// A DBC converted from an AUTOSAR system description states a signal group's protection on its
// CRC signal with E2EProfile, E2EDataId and E2EDataLength, and says WHERE a profile's fields sit
// once for the file: the network attributes E2EP01CrcOffset, E2EP01CounterOffset and E2EP05Offset,
// in bits from the window's first byte. This file finds the signals at those places, so such a
// declaration names its counter and CRC like one that states them.
module candb

const e2e_place_names = ['E2EP01CrcOffset', 'E2EP01CounterOffset', 'E2EP01DataIdMode', 'E2EP05Offset']

// the attributes a declaration is read from, at BO_ or SG_ scope
const e2e_decl_names = ['E2ECounterSignal', 'E2ECrcSignal', 'E2EProfile', 'E2EDataId', 'E2ETimeout',
	'E2EDataLength']

// e2e_attr_read is whether a `BA_ "E2E…"` record is of an attribute a declaration is read from.
fn e2e_attr_read(line string) bool {
	f := line.fields()
	return f.len > 1 && f[1].trim('"') in e2e_decl_names
}

// E2ePlaces is the file's network E2E attributes: their defaults, and the network's own values,
// which win. `modes` is the file's own ENUM of E2EP01DataIdMode, which an index is read against,
// `length` the file-wide E2EDataLength, for a declaration that states none, `held` the profiles
// whose places a declaration was held to, and `placed` how many declarations were found there.
struct E2ePlaces {
mut:
	defaults map[string]string
	stated   map[string]string
	modes    []string
	length   string
	held     map[string]bool
	placed   int
}

// take_default reads a `BA_DEF_DEF_ "<name>" <value>;` record of a place attribute or of
// E2EDataLength.
fn (mut p E2ePlaces) take_default(line string) {
	f := line.trim_right(';').fields()
	if f.len < 3 {
		return
	}
	name := f[1].trim('"')
	if name in e2e_place_names {
		p.defaults[name] = f[2..].join(' ')
	} else if name == 'E2EDataLength' {
		p.length = f[2..].join(' ')
	}
}

// take_stated reads the network's own `BA_ "<name>" <value>;` of a place attribute, and answers
// whether the record was one.
fn (mut p E2ePlaces) take_stated(line string) bool {
	f := line.trim_right(';').fields()
	if f.len < 3 || f[1].trim('"') !in e2e_place_names || f[2] in ['BO_', 'SG_', 'BU_', 'EV_'] {
		return false
	}
	p.stated[f[1].trim('"')] = f[2..].join(' ')
	return true
}

// unused is a load note for each of the network's own place values that no declaration of the
// file was held to.
fn (p E2ePlaces) unused() []string {
	mut out := []string{}
	for name, _ in p.stated {
		profile := if name == 'E2EP05Offset' { 'autosar_p05' } else { 'autosar_p01' }
		if !p.held[profile] {
			out << '"${name}" at network scope places no E2E declaration of this file — not applied, and a Save drops it'
		}
	}
	return out
}

fn (p E2ePlaces) text(name string) ?string {
	if v := p.stated[name] {
		return v
	}
	if v := p.defaults[name] {
		return v
	}
	return none
}

// states is whether the file says where `profile` (Profile 1 or 5) puts its fields: every place
// attribute of the profile, as a default or the network's own value.
fn (p E2ePlaces) states(profile string) bool {
	names := if profile == 'autosar_p05' { e2e_place_names[3..] } else { e2e_place_names[..3] }
	for n in names {
		if n !in p.stated && n !in p.defaults {
			return false
		}
	}
	return true
}

// bits is a place attribute's value.
fn (p E2ePlaces) bits(name string) !int {
	v := p.text(name) or { return error('the file states no ${name}') }
	n := e2e_u32(v) or { return error('${name} ${v} is not a number of bits') }
	return int(n)
}

// E2eFields is where a profile's CRC and counter sit in a window, in bits from its first byte,
// and how wide each is.
struct E2eFields {
	crc          int
	crc_bits     int
	counter      int
	counter_bits int
}

// fields is where `profile` (Profile 1 or 5) puts its CRC and counter: Profile 1's at the file's
// two offsets, in the one Data ID mode this app computes (a choice, or an index into the file's
// own ENUM); Profile 5's CRC at the file's offset and its counter in the byte after the CRC's two.
fn (p E2ePlaces) fields(profile string) !E2eFields {
	if profile == 'autosar_p05' {
		at := p.bits('E2EP05Offset')!
		return E2eFields{at, 16, at + 16, 8}
	}
	raw := p.text('E2EP01DataIdMode') or { '' }
	mode := frame_enum_choice(raw, p.modes)
	if mode != 'all16Bit' {
		said := if mode == '' { raw } else { '"${mode}"' }
		return error('E2EP01DataIdMode ${said} is not read (all16Bit is)')
	}
	return E2eFields{p.bits('E2EP01CrcOffset')!, 8, p.bits('E2EP01CounterOffset')!, 4}
}

// place_e2e names the counter and CRC of each declaration that names neither — one at SG_ scope
// under Profile 1 or 5, in a file that states the profile's places: the CRC is the signal the
// declaration sits on, the counter the signal of its group at the file's place. `lengths` is the
// E2EDataLength stated on each signal, as written, which must be the window's. A declaration
// whose signals are not found so is marked `unplaced` with the reason, and one that is found is
// counted in `p.placed`.
fn (mut m Message) place_e2e(mut p E2ePlaces, lengths map[string]string) {
	for i, d in m.e2e {
		if d.signal == '' || d.counter != '' || d.crc != ''
			|| d.profile !in ['autosar_p01', 'autosar_p05'] || !p.states(d.profile) {
			continue
		}
		// a signal no group holds is said by e2e_notes
		g := m.group_holding(d.signal) or { continue }
		w := m.group_window(g) or { continue }
		p.held[d.profile] = true
		counter := m.e2e_counter(d, g, w, p, lengths[d.signal] or { p.length }) or {
			m.e2e[i].unplaced = err.msg()
			continue
		}
		m.e2e[i].crc = d.signal
		m.e2e[i].counter = counter
		p.placed++
	}
}

// e2e_counter is the counter of declaration `d`, whose signal is its CRC, in group `g` spanning
// window `w` — or why it cannot be said: a data length that is not the window's, a CRC signal
// that is not at the file's place, or no signal of the group at the counter's.
fn (m Message) e2e_counter(d E2eDecl, g SignalGroup, w E2eWindow, p E2ePlaces, length string) !string {
	if length != '' {
		n := e2e_u32(length) or { return error('E2EDataLength ${length} is not a number of bits') }
		if n != 0 && n != u32(w.length * 8) {
			return error('E2EDataLength is ${n} bits, and its signal group ${w.name} spans ${w.length * 8}')
		}
	}
	f := p.fields(d.profile)!
	base := w.offset * 8
	if crc := m.signal_named(d.signal) {
		if crc.length != f.crc_bits || crc.lowest_bit() != base + f.crc {
			return error('it is not the ${f.crc_bits}-bit signal at bit ${base + f.crc}, where the file puts its profile\'s CRC')
		}
	}
	for s in m.signals {
		if s.name in g.signals && s.length == f.counter_bits && s.lowest_bit() == base + f.counter {
			return s.name
		}
	}
	return error('signal group ${w.name} has no ${f.counter_bits}-bit signal at bit ${base + f.counter}, where the file puts its profile\'s counter')
}

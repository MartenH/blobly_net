// candb — an E2E declaration that names no signals (docs/dbc_attributes.md).
//
// A DBC converted from an AUTOSAR system description states a signal group's protection on its
// CRC signal with E2EProfile, E2EDataId and E2EDataLength, and says WHERE a profile's fields sit
// once for the file: the network attributes E2EP01CrcOffset, E2EP01CounterOffset and E2EP05Offset,
// in bits from the window's first byte. This file finds the signals at those places, so such a
// declaration names its counter and CRC like one that states them.
module candb

const e2e_place_names = ['E2EP01CrcOffset', 'E2EP01CounterOffset', 'E2EP01DataIdMode', 'E2EP05Offset']

// E2ePlaces is the file's network E2E attributes: their defaults, and the network's own values,
// which win.
struct E2ePlaces {
mut:
	defaults map[string]string
	stated   map[string]string
}

// take_default reads a `BA_DEF_DEF_ "<name>" <value>;` record of a place attribute.
fn (mut p E2ePlaces) take_default(line string) {
	f := line.trim_right(';').fields()
	if f.len >= 3 && f[1].trim('"') in e2e_place_names {
		p.defaults[f[1].trim('"')] = f[2..].join(' ')
	}
}

// take_stated reads the network's own `BA_ "<name>" <value>;` of a place attribute, and answers
// whether the record was one.
fn (mut p E2ePlaces) take_stated(line string) bool {
	f := line.trim_right(';').fields()
	if f.len != 3 || f[1].trim('"') !in e2e_place_names {
		return false
	}
	p.stated[f[1].trim('"')] = f[2]
	return true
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

// bits is a place attribute's value, `usual` where the file states none.
fn (p E2ePlaces) bits(name string, usual int) !int {
	v := p.text(name) or { return usual }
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
// two offsets, AUTOSAR's usual 0 and 8 where it states none, in the one Data ID mode this app
// computes; Profile 5's CRC at the file's offset and its counter in the byte after the CRC's two.
fn (p E2ePlaces) fields(profile string) !E2eFields {
	if profile == 'autosar_p05' {
		at := p.bits('E2EP05Offset', 0)!
		return E2eFields{at, 16, at + 16, 8}
	}
	mode := (p.text('E2EP01DataIdMode') or { 'all16Bit' }).trim('"')
	if mode != 'all16Bit' {
		return error('E2EP01DataIdMode "${mode}" is not read (all16Bit is)')
	}
	return E2eFields{p.bits('E2EP01CrcOffset', 0)!, 8, p.bits('E2EP01CounterOffset', 8)!, 4}
}

// field_at is the signal `bits` wide whose lowest bit is payload bit `at`.
fn (m Message) field_at(at int, bits int) ?string {
	for s in m.signals {
		if s.length == bits && s.lowest_bit() == at {
			return s.name
		}
	}
	return none
}

// place_e2e names the counter and CRC of each declaration that names neither — one at SG_ scope
// under Profile 1 or 5 — as the signals at the file's places in its signal group's window.
// `lengths` is the E2EDataLength stated on each signal, as written, which must be the window's.
// A declaration whose signals are not found so is marked `unplaced` with the reason. Answers how
// many it named.
fn (mut m Message) place_e2e(p E2ePlaces, lengths map[string]string) int {
	mut placed := 0
	for i, d in m.e2e {
		if d.signal == '' || d.counter != '' || d.crc != ''
			|| d.profile !in ['autosar_p01', 'autosar_p05'] {
			continue
		}
		// a signal no group holds is said by e2e_notes
		w := m.e2e_window(d) or { continue }
		crc, counter := m.e2e_fields(d.profile, w, p, lengths[d.signal] or { '' }) or {
			m.e2e[i].unplaced = err.msg()
			continue
		}
		m.e2e[i].crc = crc
		m.e2e[i].counter = counter
		placed++
	}
	return placed
}

// e2e_fields is the CRC and counter signals of `profile` in window `w`, or why they cannot be
// said: a stated data length that is not the window's, a place the file does not give, or no
// signal of the field's width there.
fn (m Message) e2e_fields(profile string, w E2eWindow, p E2ePlaces, length string) !(string, string) {
	if length != '' {
		n := e2e_u32(length) or { return error('E2EDataLength ${length} is not a number of bits') }
		if n != 0 && n != u32(w.length * 8) {
			return error('E2EDataLength is ${n} bits, and its signal group ${w.name} spans ${w.length * 8}')
		}
	}
	f := p.fields(profile)!
	first := w.offset * 8
	crc := m.field_at(first + f.crc, f.crc_bits) or {
		return error('no ${f.crc_bits}-bit signal at bit ${first + f.crc}, where the file puts its profile\'s CRC')
	}
	counter := m.field_at(first + f.counter, f.counter_bits) or {
		return error('no ${f.counter_bits}-bit signal at bit ${first + f.counter}, where the file puts its profile\'s counter')
	}
	return crc, counter
}

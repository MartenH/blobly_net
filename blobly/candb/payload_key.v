module candb

import crypto.sha256
import math

// payload_key names how the message's payload is read: its id and length, whether CAN TP carries
// it, and each signal's name, place, byte order, sign, scaling and multiplexing, whatever order
// the file lists them in. A message declared J1939 is its group and address, whatever priority
// its id gives, and a signal within one byte its place there, whichever byte order spells it. Equal for two databases that read the same bytes as the same values.
// Not part of it: what changes no reading of a payload (a unit, a comment, a value table, a
// range), when the message is sent, and its E2E declaration, which a sender stamps afresh.
// (layout_key, compared within one process, also asks how a value is SHOWN.)
// It is written to files (project.LearnedMsg.layout): a change here makes every one of them
// read as a changed database.
pub fn (m Message) payload_key() string {
	mut sigs := []string{cap: m.signals.len}
	for s in m.signals {
		mut start := s.start_bit
		mut order := if s.byte_order == .big_endian { 'be' } else { 'le' }
		if s.byte_order == .big_endian && s.length > 0 && s.start_bit % 8 >= s.length - 1 {
			start = s.start_bit - (s.length - 1)
			order = 'le'
		}
		sign := if s.is_signed { 's' } else { 'u' }
		sw := if s.is_multiplexor { 'M' } else { '' }
		page := if s.is_multiplexed { 'm${s.multiplexor_value}' } else { '' }
		// the numbers' bits, not their text, which is the compiler's to spell
		factor := math.f64_bits(s.factor).hex()
		// -0 is no other offset than 0
		offset := math.f64_bits(if s.offset == 0 { 0.0 } else { s.offset }).hex()
		sigs << '${s.name} ${start}|${s.length}@${order}${sign} ${factor},${offset} ${sw}${page}'
	}
	sigs.sort()
	ext := if m.ext { 'x' } else { '' }
	tp := if m.tp.carried { ' tp' } else { '' }
	id := if m.j1939 && m.ext { m.id & 0x03FF_FFFF } else { m.id } // bits 28..26: the priority
	return sha256.hexhash('${id}${ext} ${m.payload_len()}${tp}\n${sigs.join('\n')}')[..16]
}

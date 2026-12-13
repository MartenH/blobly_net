// What a replay withholds BY ID: traffic the database cannot attribute, typically diagnostics
// (a tester's requests, an ECU's answers, their ISO-TP flow control), which played back blind
// puts a second answer and a stale flow control beside the live ECU's (#734).
module player

import blobly.transport

// IdRange is one entry of a replay's `withhold:` list: an id, or the ids lo..hi inclusive. It
// matches a frame by its number whatever its kind, since an 11-bit frame is never past 0x7FF.
pub struct IdRange {
pub:
	lo u32
	hi u32
}

// parse_id_range reads one entry: a number (`0x7E0`, `2016`) or a range of two (`0x18DA0000-0x18DAFFFF`),
// each at most 29 bits, the first not past the second.
pub fn parse_id_range(text string) !IdRange {
	t := text.trim_space()
	if t == '' {
		return error('an empty id')
	}
	parts := t.split('-')
	if parts.len > 2 {
		return error('`${t}` is neither an id nor a range lo-hi')
	}
	lo := id_number(parts[0]) or { return error('`${t}`: ${err.msg()}') }
	hi := if parts.len == 2 {
		id_number(parts[1]) or { return error('`${t}`: ${err.msg()}') }
	} else {
		lo
	}
	if lo > hi {
		return error('`${t}`: the range ends below where it starts')
	}
	return IdRange{lo, hi}
}

// parse_id_ranges reads a whole list, refusing it on the first entry that is not one.
pub fn parse_id_ranges(texts []string) ![]IdRange {
	mut out := []IdRange{cap: texts.len}
	for t in texts {
		out << parse_id_range(t)!
	}
	return out
}

// id_number reads one id: hex after 0x, else decimal, at most 29 bits.
fn id_number(text string) !u32 {
	t := text.trim_space()
	hex := t.starts_with('0x') || t.starts_with('0X')
	digits := if hex { t[2..] } else { t }
	if digits == '' || digits.len > 10 {
		return error('`${t}` is not an id')
	}
	mut v := u64(0)
	for c in digits {
		d := if c >= `0` && c <= `9` {
			u64(c - `0`)
		} else if hex && c >= `a` && c <= `f` {
			u64(c - `a`) + 10
		} else if hex && c >= `A` && c <= `F` {
			u64(c - `A`) + 10
		} else {
			return error('`${t}` is not an id')
		}
		v = v * (if hex { u64(16) } else { u64(10) }) + d
	}
	if v > 0x1FFFFFFF {
		return error('`${t}` is past 29 bits')
	}
	return u32(v)
}

// str is the entry as a `withhold:` list spells it: an id in hex, a range as lo-hi.
pub fn (r IdRange) str() string {
	return if r.lo == r.hi { '0x${r.lo:X}' } else { '0x${r.lo:X}-0x${r.hi:X}' }
}

// withholds says whether one of `ranges` names frame `f`'s id.
pub fn withholds(ranges []IdRange, f transport.CanFrame) bool {
	return covers(ranges, f.id)
}

// covers says whether one of `ranges` names `id`.
pub fn covers(ranges []IdRange, id u32) bool {
	return ranges.any(id >= it.lo && id <= it.hi)
}

// withheld_in is how many of a bus's frames `ranges` would withhold, from a census's count per id
// (NodeCensus.ids), so a preview follows an edited list without reading the recording again.
pub fn withheld_in(ids map[u64]int, ranges []IdRange) int {
	mut n := 0
	for k, c in ids {
		if covers(ranges, u32(k >> 1)) {
			n += c
		}
	}
	return n
}

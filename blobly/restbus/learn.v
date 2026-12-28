// What a recording teaches about a bus (docs/rest_bus_design.md, phase 2): the profile a row's
// `learned:` names (blobly/project/learned.v). Per message another node sent on a cycle: that
// cycle, where the simulation would send the message on none or on another; and per signal the
// value it held, where that is not the value the database starts it at.
module restbus

import blobly.candb
import blobly.j1939
import blobly.project
import blobly.sim
import math

// held_cap is how many distinct values a signal is followed by before it is one that moves.
const held_cap = 16

// held_parts is the equal parts a moving signal's range is read in.
const held_parts = 64

// Held is the values one signal held over a recording: each distinct raw value and how often —
// or, once it has held more than held_cap, how often its value lay in each of held_parts parts
// of what its bits hold, and the sum of the values there.
struct Held {
mut:
	raws   []u64
	counts []u64
	moving bool
	n      [held_parts]u64
	sum    [held_parts]f64
}

// part_of is the part of signal `s`'s range raw value `raw` lies in, the parts in the order of
// the numbers the bits spell.
fn part_of(s candb.Signal, raw u64) int {
	// two's complement to offset binary: a signed signal's negative half comes first
	v := if s.is_signed { raw ^ (u64(1) << (s.length - 1)) } else { raw }
	return int(if s.length > 6 { v >> (s.length - 6) } else { v })
}

fn (mut h Held) file(s candb.Signal, raw u64, times u64) {
	p := part_of(s, raw)
	h.n[p] += times
	h.sum[p] += s.phys_from_raw(raw) * f64(times)
}

// saw takes the signal's raw value in one more frame.
fn (mut h Held) saw(s candb.Signal, raw u64) {
	if !h.moving {
		for i, r in h.raws {
			if r == raw {
				h.counts[i]++
				return
			}
		}
		if h.raws.len < held_cap {
			h.raws << raw
			h.counts << 1
			return
		}
		h.moving = true
		for i, r in h.raws {
			h.file(s, r, h.counts[i])
		}
	}
	h.file(s, raw, 1)
}

// typical is the raw value the signal held: the one it held most often, the first seen of
// several — or, for one that moves, the mean of the part of its range its median lies in. None
// where no frame carried it, and for a moving signal whose values are names or pages (a value
// table, a multiplexor): a mean of those may be none of them.
fn (h &Held) typical(s candb.Signal) ?u64 {
	if !h.moving {
		if h.raws.len == 0 {
			return none
		}
		mut best := 0
		for i, c in h.counts {
			if c > h.counts[best] {
				best = i
			}
		}
		return h.raws[best]
	}
	if s.is_multiplexor || s.values.len > 0 {
		return none
	}
	mut total := u64(0)
	for c in h.n {
		total += c
	}
	mut seen := u64(0)
	for p in 0 .. held_parts {
		seen += h.n[p]
		if seen * 2 >= total {
			return s.raw_from_phys(h.sum[p] / f64(h.n[p]))
		}
	}
	return none
}

// Tracked is a message the bus's track sends (project.Track): the identity its frames were
// recorded under, and the database's, which the track holds them under.
pub struct Tracked {
pub:
	id     u32
	ext    bool
	as_id  u32
	as_ext bool
	tp     bool // recorded as CAN TP transfers: the track holds each whole, as one frame
}

// Carried is a message the bus's track sends that the recording holds as transfers (J1939's
// transport protocol): the group and the source address they came from, the database's id,
// which the track holds them under, and whether it came as transfers only.
pub struct Carried {
pub:
	pgn   u32
	sa    u8
	as_id u32
	only  bool
}

// Learnt counts what a bus's profile holds, and names what of the recording its track holds.
pub struct Learnt {
pub:
	messages []project.LearnedMsg
	cycles   int // cycles of messages the simulation would send on none
	changed  int // cycles of messages the simulation would send on another
	values   int // signal values
	windows  int // protected windows their senders do not populate
	tracked  []Tracked // messages of other nodes that came on no cycle: sent by the track
	carried  []Carried // those of them the track holds transfers of
	// messages sent on the database's cycle that came as transfers the database's message does
	// not go out as (Meter.occurred): of another length, or to another address
	misfits int
}

// follows is which of a message's signals a learning meter follows: each that carries a number
// inside the message's payload (what a profile's value is applied to, project.LearnedMsg.onto).
fn follows(msg candb.Message) []bool {
	return msg.signals.map(it.is_scalar() && it.fits(msg.payload_len()))
}

// held_in takes the signals frame payload `data` carries into the track's values.
fn (mut t Track) held_in(data []u8) {
	if t.held.len == 0 {
		return
	}
	c := t.msg.carriage(data)
	for i in 0 .. t.held.len {
		if t.follow[i] && c.carries(t.msg.signals[i]) {
			t.held[i].saw(t.msg.signals[i], t.msg.signals[i].raw_value(data))
		}
	}
}

// transfers_under is how many whole transfers came under track `t`'s identity whatever its
// priority, and how many of them were misfits: they are filed in one track (Meter.groups), which
// single frames of another priority are not. What learnt asks of a message's transfers it asks
// here.
fn (m &Meter) transfers_under(t Track) (int, int) {
	if !t.s.ext {
		return 0, 0
	}
	i := m.groups[group_key(t.s.id)] or { return 0, 0 }
	return m.tracks[i].transfers, m.tracks[i].misfits
}

// cycle_of is a recorded period as the cycle to send on: the nearest millisecond — or, within a
// hundredth of it, the number of two digits and zeros (500, 1000, 5000), a sender's cycle being
// a round number that a recording's clock reads as 502 or 4999.
fn cycle_of(ms f64) int {
	whole := math.max(math.round(ms), 1)
	mut unit := 1.0
	for whole / unit >= 100 {
		unit *= 10
	}
	round := math.round(ms / unit) * unit
	return int(if math.abs(round - ms) <= 0.01 * ms { round } else { whole })
}

// learnt is the bus's profile from what a learning meter followed, in the database's order of
// messages. Per message another node sent: its cycle (cycle_of), where it came on one
// (Timing.periodic) and the simulation sends it on none, or on another (Fit.differs); each
// followed signal's typical value where the database starts it elsewhere; and each protected
// window its sender does not populate (Reading.unpopulated). A message that came on no cycle and
// has none is the track's (`track: true`, named in `tracked`): its payloads are the recorded ones,
// so it learns no values. A whole transfer (J1939's transport protocol) is an occurrence of its
// message like a frame (Meter.occurred), so a message that came as transfers learns the same way;
// one the track sends has its transfers in the track too, named in `carried`. The simulation
// sends a message from the database, so one the database gives no cycle whose transfers it would
// not go out as (misfits: another length, another address) is the track's though it came on a
// cycle; with a cycle in the database it is sent as the database says, and counted in `misfits`.
// Left out: the frame a node announces network management on, sent as its NM PDU, and the message
// a node answers the ECU under test's diagnostic requests on, sent when asked (diag.v). A message
// recorded under several identities — a J1939 group from several source addresses, or to several
// — is read from the one with the most frames and transfers, and its track holds that one's
// frames and every transfer of the group from that address. A profile is by name: of several messages of one name
// the first is learned, of several signals of one name in a message the first, and of an id
// defined twice the definition its frames were read through.
pub fn (m &Meter) learnt() Learnt {
	mut of := map[u64]int{} // a message's identity in the database -> its track
	for i, t in m.tracks {
		if !t.learns {
			continue
		}
		key := wire_key(t.msg.id, t.msg.ext)
		j := of[key] or { -1 }
		if j < 0 || t.s.frames > m.tracks[j].s.frames {
			of[key] = i
		}
	}
	span_s := m.last_s - m.first_s
	mut out := []project.LearnedMsg{}
	mut cycles := 0
	mut changed := 0
	mut values := 0
	mut windows := 0
	mut tracked := []Tracked{}
	mut carried := []Carried{}
	mut misfits := 0
	mut named := map[string]bool{}
	answers := m.diag.answers()
	for msg in m.db.messages {
		i := of[wire_key(msg.id, msg.ext)] or { continue }
		t := m.tracks[i]
		if t.msg.name != msg.name || named[msg.name] || m.db.announce_period(msg) > 0
			|| msg.diag.kind == .response || wire_key(msg.id, msg.ext) in answers {
			continue
		}
		named[msg.name] = true
		timing := t.gaps.timing()
		mut cycle := 0
		whole, misfit := m.transfers_under(t)
		if timing.periodic(span_s) && (t.s.cycle_ms > 0 || misfit == 0) {
			came := cycle_of(timing.period_ms)
			if t.s.cycle_ms == 0 {
				cycle = came
				cycles++
			} else if fit_of(t.s.cycle_ms, timing, span_s) == .differs {
				cycle = came
				changed++
			}
		}
		by_track := t.s.cycle_ms == 0 && cycle == 0
		if by_track {
			tracked << Tracked{t.s.id, t.s.ext, msg.id, msg.ext, t.ctp}
			if whole > 0 {
				carried << Carried{j1939.pgn(t.s.id), u8(t.s.id & 0xFF), msg.id, u64(t.transfers) == t.s.frames}
			}
		} else if misfit > 0 {
			misfits++
		}
		// a window whose counter and checksum never changed is one its sender does not populate:
		// named, and its fields learned as the signals they then are; any other window's are
		// stamped by the simulation and learn nothing
		declared, _ := sim.declared_set(t.msg)
		mut stamped := map[string]bool{}
		mut still := []string{}
		for j, w in declared {
			if t.s.windows[j].reading() == .unpopulated {
				still << w.label(t.msg)
			} else {
				stamped[w.counter] = true
				stamped[w.crc] = true
			}
		}
		mut vals := []project.LearnedValue{}
		for k, s in t.msg.signals {
			if by_track || !t.follow[k] || s.name in stamped || vals.any(it.signal == s.name) {
				continue
			}
			raw := t.held[k].typical(s) or { continue }
			if raw == (if s.has_start { s.start_raw } else { u64(0) }) {
				continue
			}
			// a value the file's number cannot hold exactly (a 64-bit field past 2^53) stays
			// the database's
			if s.raw_from_phys(s.phys_from_raw(raw)) != raw {
				continue
			}
			vals << project.LearnedValue{
				signal: s.name
				value:  s.phys_from_raw(raw)
			}
		}
		values += vals.len
		windows += still.len
		if by_track || cycle > 0 || vals.len > 0 || still.len > 0 {
			out << project.LearnedMsg{
				message:     msg.name
				cycle_ms:    cycle
				values:      vals
				unpopulated: still
				track:       by_track
			}
		}
	}
	return Learnt{
		messages: out
		cycles:   cycles
		changed:  changed
		values:   values
		windows:  windows
		tracked:  tracked
		carried:  carried
		misfits:  misfits
	}
}

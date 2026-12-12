// The coverage of a rest bus: of what the nodes around the ECU under test sent in a recording,
// how much the simulation sends from the database alone — at the recorded cycle, at another, or
// never — and whether the protection the database declares is what the recorded frames carry.
// It measures; it changes nothing about what is simulated.
module restbus

import blobly.candb
import blobly.j1939
import blobly.player
import blobly.sim
import blobly.transport

// Owner is whose a recorded message is, by the database.
pub enum Owner {
	others       // a node that is not under test sends it: the rest bus's to send
	ours         // the ECU under test sends it
	unattributed // the database defines it and names no transmitter
	unknown      // the database does not define it
}

fn owner_of(v player.Verdict) Owner {
	return match v {
		.keep { .others }
		.drop_excluded { .ours }
		.keep_unattributed, .drop_unattributed { .unattributed }
		else { .unknown }
	}
}

// WindowCheck is one E2E window of a message, the recorded frames read as its declaration
// says (sim.Verifier).
pub struct WindowCheck {
pub mut:
	label    string // its signal group, else the message
	profile  string
	judged   u64 // frames long enough to hold the window's fields
	short    u64 // frames too short to judge
	bad_crc  u64 // judged frames whose checksum is not the declaration's
	repeated u64 // judged frames whose counter repeated the frame before
	skipped  u64 // judged frames whose counter jumped
}

// crc_holds is whether the recorded frames carry the checksum the declaration computes: all
// but one in a hundred, a recording being allowed the odd frame its sender got wrong.
pub fn (w WindowCheck) crc_holds() bool {
	return w.judged > 0 && w.bad_crc * 100 <= w.judged
}

// counter_holds is whether the recorded counter steps as the declaration says, by the same
// allowance. Only frames whose checksum held are compared.
pub fn (w WindowCheck) counter_holds() bool {
	return w.judged > 0 && (w.repeated + w.skipped) * 100 <= w.judged
}

// as_declared is whether the recording reads as the declaration says.
pub fn (w WindowCheck) as_declared() bool {
	return w.crc_holds() && w.counter_holds()
}

// Refused is an E2E declaration that cannot be applied (sim.declared_set): its message is sent
// unprotected.
pub struct Refused {
pub:
	at  string // the declaration: Message, or Message.Signal
	why string
}

// Stream is one message as it came on one recorded bus, by its identity on the wire.
pub struct Stream {
pub mut:
	id      u32
	ext     bool
	owner   Owner
	name    string // the database's message; '' where it defines none
	senders []string
	// attributed by its J1939 parameter group, the database spelling it at another source
	// address: a simulated node sends it under the database's id, not this one
	by_pgn bool
	// what the simulation sends it on (candb.Message.cyclic_period): 0 for no cycle
	cycle_ms  int
	send_type string // the file's GenMsgSendType as spelled, '' for none
	frames    u64
	first_s   f64
	last_s    f64
	timing    Timing
	fit       Fit
	windows   []WindowCheck
	refused   []Refused
}

// Missing is a message the database gives a transmitter and the recording never shows.
pub struct Missing {
pub:
	id       u32
	ext      bool
	name     string
	senders  []string
	ours     bool
	cycle_ms int // above 0, the simulation sends it all the same
}

// BusReport is the coverage of one recorded bus, read through one database.
pub struct BusReport {
pub:
	bus       string // the recorded bus, as the recording labels it
	name      string // the recording's own name for it, '' for none
	database  string
	frames    u64
	span_s    f64
	remote    u64      // remote frames: a request, nobody's message
	transfers u64      // frames of J1939 transport-protocol transfers, which are not judged
	streams   []Stream // by kind, then id
	missing   []Missing
	silent    []string // nodes not under test with messages defined and none recorded
}

struct Track {
mut:
	s     Stream
	gaps  Intervals
	check bool
	v     sim.Verifier
}

fn (mut t Track) saw(f transport.CanFrame, t_s f64) {
	t.s.frames++
	if t.s.frames == 1 {
		t.s.first_s = t_s
	} else {
		t.gaps.add(t_s - t.s.last_s)
	}
	t.s.last_s = t_s
	if !t.check {
		return
	}
	t.v.check(f.data)
	for i, got in t.v.last {
		if got == .truncated {
			t.s.windows[i].short++
			continue
		}
		t.s.windows[i].judged++
		match got {
			.bad_crc { t.s.windows[i].bad_crc++ }
			.stalled_ctr { t.s.windows[i].repeated++ }
			.skipped_ctr { t.s.windows[i].skipped++ }
			else {}
		}
	}
}

// Meter measures one recorded bus against one database, a frame at a time in the recording's
// order, keeping nothing of the recording but counts.
pub struct Meter {
	db         candb.Database
	under_test []string
mut:
	walker    player.Walker
	index     map[u64]int // a wire identity's place in `tracks`
	tracks    []Track
	recorded  map[u64]bool // the database's messages the recording shows
	frames    u64
	remote    u64
	transfers u64
	first_s   f64
	last_s    f64
}

// new_meter is a meter of a bus read through `db`, the nodes `under_test` being the ECU's.
pub fn new_meter(db candb.Database, under_test []string) Meter {
	return Meter{
		db:         db
		under_test: under_test
		walker:     player.new_walker(db, under_test, true)
	}
}

fn wire_key(id u32, ext bool) u64 {
	return (u64(id) << 1) | u64(if ext { 1 } else { 0 })
}

// add takes the next frame of the bus, recorded at `t_s`.
pub fn (mut m Meter) add(f transport.CanFrame, t_s f64) {
	if m.frames == 0 {
		m.first_s = t_s
	}
	m.frames++
	m.last_s = t_s
	// whose it is, by the rule a replay subtracts the ECU under test by
	dec := m.walker.decide(f, t_s)
	if dec.verdict == .drop_remote {
		m.remote++
		return
	}
	if dec.tp {
		m.transfers++
		// the message a transfer carries was recorded, though its frames are not judged
		if j1939.announces_session(f) {
			if cm := j1939.parse_cm_of(f) {
				if msg := m.message_at(cm.pgn, u8(f.id & 0xFF)) {
					m.recorded[wire_key(msg.id, msg.ext)] = true
				}
			}
		}
		return
	}
	k := wire_key(f.id, f.extended)
	mut i := m.index[k] or { -1 }
	if i < 0 {
		i = m.tracks.len
		opened := m.track_of(f, dec)
		m.tracks << opened
		m.index[k] = i
	}
	m.tracks[i].saw(f, t_s)
}

// message_of is the database's message a frame was attributed through: the one at its id, else
// for an attribution by parameter group the one the group names.
fn (m &Meter) message_of(f transport.CanFrame, dec player.Decision) ?candb.Message {
	if i := m.db.message_index(f.id, f.extended) {
		return m.db.messages[i]
	}
	if !dec.by_pgn {
		return none
	}
	return m.message_at(j1939.pgn(f.id), u8(f.id & 0xFF))
}

// message_at is the database's message of a parameter group from a source address: the one it
// spells at that address, else one of the group.
fn (m &Meter) message_at(pgn u32, sa u8) ?candb.Message {
	return m.db.lookup_pgn_sa(pgn, sa) or { m.db.lookup_pgn(pgn)? }
}

// track_of opens the track of a wire identity at its first frame.
fn (mut m Meter) track_of(f transport.CanFrame, dec player.Decision) Track {
	mut t := Track{
		s: Stream{
			id:      f.id
			ext:     f.extended
			owner:   owner_of(dec.verdict)
			senders: dec.senders
			by_pgn:  dec.by_pgn
		}
	}
	msg := m.message_of(f, dec) or { return t }
	m.recorded[wire_key(msg.id, msg.ext)] = true
	t.s.name = msg.name
	t.s.cycle_ms = msg.cyclic_period()
	t.s.send_type = msg.send_type_name
	windows, refused := sim.declared_set(msg)
	for r in refused {
		t.s.refused << Refused{r.decl.where_in(msg), r.why}
	}
	if windows.len > 0 {
		t.check = true
		t.v = sim.new_verifier(msg, windows)
		for w in windows {
			t.s.windows << WindowCheck{
				label:   w.label(msg)
				profile: w.profile
			}
		}
	}
	return t
}

// done is the bus's coverage so far: `bus` and `name` the recording's words for it, `database`
// the one it was read through.
pub fn (m &Meter) done(bus string, name string, database string) BusReport {
	mut streams := []Stream{cap: m.tracks.len}
	for t in m.tracks {
		timing := t.gaps.timing()
		streams << Stream{
			...t.s
			timing: timing
			fit:    fit_of(t.s.cycle_ms, timing)
		}
	}
	streams.sort_with_compare(fn (a &Stream, b &Stream) int {
		if a.ext != b.ext {
			return if a.ext { 1 } else { -1 }
		}
		return if a.id < b.id {
			-1
		} else if a.id > b.id {
			1
		} else {
			0
		}
	})
	// every message with a transmitter the recording never shows, and the nodes none of whose
	// messages it shows
	mut missing := []Missing{}
	mut defined := map[string]bool{}
	mut heard := map[string]bool{}
	for msg in m.db.messages {
		senders := msg.senders()
		if senders.len == 0 {
			continue
		}
		seen := wire_key(msg.id, msg.ext) in m.recorded
		for n in senders {
			defined[n] = true
			if seen {
				heard[n] = true
			}
		}
		if !seen {
			missing << Missing{
				id:       msg.id
				ext:      msg.ext
				name:     msg.name
				senders:  senders
				ours:     senders.any(it in m.under_test)
				cycle_ms: msg.cyclic_period()
			}
		}
	}
	mut silent := []string{}
	for n, _ in defined {
		if n !in heard && n !in m.under_test {
			silent << n
		}
	}
	silent.sort()
	return BusReport{
		bus:       bus
		name:      name
		database:  database
		frames:    m.frames
		span_s:    m.last_s - m.first_s
		remote:    m.remote
		transfers: m.transfers
		streams:   streams
		missing:   missing
		silent:    silent
	}
}

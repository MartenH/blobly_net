// The coverage of a rest bus: of what the nodes around the ECU under test sent in a recording,
// how much the simulation sends from the database alone — at the recorded cycle, at another, or
// never — and whether the protection the database declares is what the recorded frames carry.
// It measures; it changes nothing about what is simulated.
module restbus

import blobly.candb
import blobly.isotp
import blobly.j1939
import blobly.player
import blobly.project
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
	short    u64 // frames too short to hold them
	bad_crc  u64 // judged frames whose checksum is not the declaration's
	repeated u64 // judged frames whose counter repeated the frame before
	skipped  u64 // judged frames whose counter jumped
	moved    u64 // judged frames whose counter or checksum is not the first judged frame's
}

// Reading is how a window's recorded frames read against its declaration.
pub enum Reading {
	as_declared
	unpopulated // the counter and the checksum never change, the checksum not the declaration's
	crc_off     // the checksum is not the declaration's
	counter_off // the checksum is, and the counter does not step as declared
	short       // the frames are too short to hold the window
}

// reading is as declared where at most one frame in a hundred disagrees with the declaration,
// whichever way — a recording being allowed the odd frame its sender got wrong; unpopulated
// where, over two frames or more, neither the counter nor the checksum ever changes and the
// checksum is not the declaration's (a sender that computes it and holds its counter still
// reads counter_off), unless most frames are too short to say; and else the way most of the
// disagreeing frames do. Only frames whose checksum held have their counter
// compared.
pub fn (w WindowCheck) reading() Reading {
	counter := w.repeated + w.skipped
	if w.judged > 0 && (w.short + w.bad_crc + counter) * 100 <= w.judged + w.short {
		return .as_declared
	}
	if w.judged == 0 || (w.short > w.bad_crc && w.short > counter) {
		return .short
	}
	if w.judged >= 2 && w.moved == 0 && w.bad_crc > 0 {
		return .unpopulated
	}
	return if w.bad_crc >= counter { .crc_off } else { .counter_off }
}

// as_declared is whether the recording reads as the declaration says.
pub fn (w WindowCheck) as_declared() bool {
	return w.reading() == .as_declared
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
	// what the simulation sends it on (its cycle, or the NM cluster's for an NM message its
	// sender announces): 0 for no cycle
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
	pinned    bool // read through that database because the caller said so (Pin)
	frames    u64
	span_s    f64
	remote    u64      // remote frames: a request, nobody's message
	transfers u64      // frames of J1939 transport-protocol transfers, which are not judged
	// frames of CAN TP as the database states it (cantp.v): those of carried messages, each
	// message read once whole, and the Flow Control frames, which are nobody's message
	tp_frames u64
	tp_flow   u64
	streams   []Stream // by kind, then id
	missing   []Missing
	silent    []string // nodes not under test with messages defined and none recorded
	learnt    Learnt   // what a learning meter took for the bus's profile (learn.v)
	answers   Answers  // what follows the ECU under test's signals (answers.v)
	// the frames of the messages `learnt` leaves to the track, from the recording's first frame
	// on any bus read through a database, over the span all those buses share
	track project.Track
	diag DiagRead // a learning meter's: the bus's diagnostics (diag.v)
}

// Fields is a window's counter and checksum, and what the first judged frame held in them.
struct Fields {
	counter ?candb.Signal
	crc     ?candb.Signal
mut:
	first_counter u64
	first_crc     u64
}

// in_frame is the counter and the checksum payload `data` holds, 0 for one the window has not.
fn (f Fields) in_frame(data []u8) (u64, u64) {
	c := if s := f.counter { s.raw_value(data) } else { u64(0) }
	k := if s := f.crc { s.raw_value(data) } else { u64(0) }
	return c, k
}

struct Track {
mut:
	s      Stream
	gaps   Intervals
	check  bool
	v      sim.Verifier
	fields []Fields // by window
	// a learning meter's, for a message another node sends: the message, which of its signals
	// are followed (follows) and the values each held; how many of its occurrences were whole
	// transfers (Meter.occurred), and how many of those the database's message would not go out
	// as (misfits)
	learns    bool
	msg       candb.Message
	follow    []bool
	held      []Held
	transfers int
	misfits   int
	ctp       bool // its occurrences are whole CAN TP transfers (Meter.ctp)
	// where the meter looks for answers, for a message with a sender: which of its signals the
	// search follows, when each changed, and when a message of no cycle came (answers.v)
	watched bool
	asked   []bool
	moves   []Moves
	came    Moves
}

fn (mut t Track) saw(f transport.CanFrame, t_s f64) {
	t.s.frames++
	if t.s.frames == 1 {
		t.s.first_s = t_s
	} else {
		t.gaps.add(t_s - t.s.last_s)
	}
	t.s.last_s = t_s
	if t.learns {
		t.held_in(f.data)
	}
	if t.watched {
		t.moved_in(f.data, t_s)
	}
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
		counter, crc := t.fields[i].in_frame(f.data)
		if t.s.windows[i].judged == 1 {
			t.fields[i].first_counter = counter
			t.fields[i].first_crc = crc
		} else if counter != t.fields[i].first_counter || crc != t.fields[i].first_crc {
			t.s.windows[i].moved++
		}
	}
}

// Meter measures one recorded bus against one database, a frame at a time in the recording's
// order, keeping nothing of the recording but counts.
pub struct Meter {
	db         candb.Database
	under_test []string
	j1939      bool // the database declares J1939: the transport protocol's ids are its own
	learn      bool // follows the values the other nodes' signals hold (learn.v)
	watch      bool // looks for answers to the ECU under test's signals (answers.v)
mut:
	walker    player.Walker
	index     map[u64]int // a wire identity's place in `tracks`
	tracks    []Track
	recorded  map[u64]bool // the database's messages the recording shows
	joiner    j1939.Reassembler // a learning meter's: the transfers it holds whole
	// a learning meter's: a 29-bit identity whatever its priority (group_key) -> the track its
	// transfers are filed in
	groups    map[u32]int
	ctp       isotp.Rejoiner // the messages the database carries by CAN TP, rejoined
	diag      DiagRead // a learning meter's: who answers the ECU under test's diagnostic requests
	frames    u64
	remote    u64
	transfers u64
	tp_frames u64
	tp_flow   u64
	first_s   f64
	last_s    f64
}

// new_meter is a meter of a bus read through `db`, the nodes `under_test` being the ECU's.
pub fn new_meter(db candb.Database, under_test []string) Meter {
	return meter_of(db, under_test, false, false)
}

// new_learning_meter is new_meter for a meter that also follows the values each signal of the
// other nodes' messages holds, for the bus's profile (Meter.learnt).
pub fn new_learning_meter(db candb.Database, under_test []string) Meter {
	return meter_of(db, under_test, true, false)
}

fn meter_of(db candb.Database, under_test []string, learn bool, watch bool) Meter {
	return Meter{
		db:         db
		under_test: under_test
		j1939:      db.j1939_declared()
		learn:      learn
		watch:      watch
		walker:     player.new_walker(db, under_test, true)
		ctp:        project.tp_rejoiner(db)
		diag:       if learn { diag_read(db, under_test) } else { DiagRead{} }
	}
}

fn wire_key(id u32, ext bool) u64 {
	return (u64(id) << 1) | u64(if ext { 1 } else { 0 })
}

// group_key is a 29-bit identity whatever its priority: a transfer's frames carry the transport
// protocol's priority, not its message's.
fn group_key(id u32) u32 {
	return id & 0x03FF_FFFF
}

// is_transport is whether a 29-bit id is the J1939 transport protocol's own (TP.CM, TP.DT), from
// either end of a transfer: no message's.
fn is_transport(id u32) bool {
	return j1939.pgn(id) in [j1939.pgn_tp_cm, j1939.pgn_tp_dt]
}

// period_of is the period the simulation puts `msg` on the wire: the NM cluster's for a message
// its sender announces (candb.Database.announce_period), else its own cycle.
fn (m Meter) period_of(msg candb.Message) int {
	nm := m.db.announce_period(msg)
	return if nm > 0 { nm } else { msg.cyclic_period() }
}

// add takes the next frame of the bus, recorded at `t_s`.
pub fn (mut m Meter) add(read transport.CanFrame, read_s f64) {
	if m.frames == 0 {
		m.first_s = read_s
	}
	m.frames++
	m.last_s = read_s
	// whose it is, by the rule a replay subtracts the ECU under test by
	dec := m.walker.decide(read, read_s)
	if dec.verdict == .drop_remote {
		m.remote++
		return
	}
	if m.learn {
		m.diag.add(&m.db, read, read_s, dec)
	}
	// a message the database carries by CAN TP is read once whole, at its transfer's beginning;
	// its other frames, and the Flow Control that answers them, are the transport's
	mut f := read
	mut t_s := read_s
	got, payload, began_ms := m.ctp.take(read, read_s * 1000.0)
	match got {
		.flow {
			// the Flow Control frame was recorded; on an identity that carries a message of its
			// own (two messages answering each other's), that message was not
			m.tp_flow++
			if !m.ctp.carries(read.id, read.extended) {
				m.recorded[wire_key(read.id, read.extended)] = true
			}
			return
		}
		.piece {
			// its message was recorded, though this transfer of it may not end whole
			m.tp_frames++
			m.recorded[wire_key(read.id, read.extended)] = true
			return
		}
		.whole {
			m.tp_frames++
			f = transport.CanFrame{
				...read
				data: payload
			}
			if began_ms != read_s * 1000.0 {
				t_s = began_ms / 1000.0
			}
		}
		.other {}
	}
	if dec.tp || (m.j1939 && f.extended && is_transport(f.id)) {
		m.transfers++
		// the message a transfer carries was recorded, though its frames are not judged
		if dec.tp && j1939.announces_session(f) {
			if cm := j1939.parse_cm_of(f) {
				if msg := m.message_at(cm.pgn, u8(f.id & 0xFF)) {
					m.recorded[wire_key(msg.id, msg.ext)] = true
				}
			}
		}
		// a learning meter rejoins the transfers — the receiver's frames too, which keep a
		// connection open — and another node's is an occurrence of its message once it is
		// whole: at its last packet, which took its announcement's decision
		if m.learn {
			for a in m.joiner.feed(f, t_s * 1000.0).done {
				if dec.tp && owner_of(dec.verdict) == .others {
					if msg := m.message_at(a.pgn, a.sa) {
						m.occurred(msg, a, dec, t_s)
					}
				}
			}
		}
		return
	}
	k := wire_key(f.id, f.extended)
	mut i := m.index[k] or { -1 }
	if i < 0 {
		i = m.beside_transfers(f, dec)
		if i < 0 {
			i = m.tracks.len
			opened := m.track_of(f, dec)
			m.tracks << opened
			if m.learn && f.extended && group_key(f.id) !in m.groups {
				m.groups[group_key(f.id)] = i
			}
		}
		m.index[k] = i
	}
	if got == .whole {
		m.tracks[i].ctp = true
	}
	m.tracks[i].saw(f, t_s)
}

// beside_transfers is the track a wire identity's first frame joins where only whole transfers
// of its message came before it (occurred): that track, now under the frame's identity. -1 for
// none.
fn (mut m Meter) beside_transfers(f transport.CanFrame, dec player.Decision) int {
	if !m.learn || !f.extended {
		return -1
	}
	i := m.groups[group_key(f.id)] or { return -1 }
	if u64(m.tracks[i].transfers) != m.tracks[i].s.frames {
		return -1
	}
	m.tracks[i].s.id = f.id
	m.tracks[i].s.by_pgn = dec.by_pgn
	return i
}

// occurred takes the whole transfer `a` of another node's message `msg`, ended at `t_s`, as an
// occurrence of the message: a frame under the id one frame of the group from that address to
// that one would carry, in the track of that identity's single frames whatever their priority
// (a new one at the message's priority where none came before). A transfer the database's
// message would not go out as — of another length, or for a PDU1 group to another address than
// its id's — is a misfit.
fn (mut m Meter) occurred(msg candb.Message, a j1939.Assembled, dec player.Decision, t_s f64) {
	f := transport.CanFrame{
		id:       j1939.compose(j1939.decompose(msg.id).priority, a.pgn, a.da, a.sa)
		extended: true
		data:     a.data
	}
	g := group_key(f.id)
	mut i := m.groups[g] or { -1 }
	if i < 0 {
		i = m.tracks.len
		m.tracks << m.track_as(Track{
			s: Stream{
				id:      f.id
				ext:     true
				owner:   .others
				senders: dec.senders
				by_pgn:  dec.by_pgn
			}
		}, msg)
		m.groups[g] = i
	}
	m.tracks[i].transfers++
	if a.data.len != msg.payload_len() || j1939.sent_to(msg.id, a.da) != msg.id {
		m.tracks[i].misfits++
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

// message_at is the database's message of a parameter group from a source address
// (candb.pgn_message_in: none where its definitions disagree about the layout), a declared
// J1939 one, as the attribution by parameter group is.
fn (m &Meter) message_at(pgn u32, sa u8) ?candb.Message {
	pm := candb.pgn_message_in([m.db], pgn, sa)
	if !pm.found || !pm.msg.j1939 {
		return none
	}
	return pm.msg
}

// track_of opens the track of a wire identity at its first frame.
fn (mut m Meter) track_of(f transport.CanFrame, dec player.Decision) Track {
	t := Track{
		s: Stream{
			id:      f.id
			ext:     f.extended
			owner:   owner_of(dec.verdict)
			senders: dec.senders
			by_pgn:  dec.by_pgn
		}
	}
	msg := m.message_of(f, dec) or { return t }
	return m.track_as(t, msg)
}

// track_as is the opened track `opened` as one of the database's message `msg`.
fn (mut m Meter) track_as(opened Track, msg candb.Message) Track {
	mut t := opened
	m.recorded[wire_key(msg.id, msg.ext)] = true
	if m.learn && t.s.owner == .others {
		t.learns = true
		t.msg = msg
		t.follow = follows(msg)
		t.held = []Held{len: msg.signals.len}
	}
	if m.watch && t.s.owner in [.others, .ours] {
		t.watched = true
		t.msg = msg
		t.asked = answerable(msg)
		t.moves = []Moves{len: msg.signals.len}
	}
	t.s.name = msg.name
	t.s.cycle_ms = m.period_of(msg)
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
			t.fields << Fields{
				counter: msg.signal_named(w.counter)
				crc:     msg.signal_named(w.crc)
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
			fit:    fit_of(t.s.cycle_ms, timing, m.last_s - m.first_s)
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
				cycle_ms: m.period_of(msg)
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
		tp_frames: m.tp_frames
		tp_flow:   m.tp_flow
		streams:   streams
		missing:   missing
		silent:    silent
		learnt:    if m.learn { m.learnt() } else { Learnt{} }
		answers:   m.answers()
		diag:      m.diag
	}
}

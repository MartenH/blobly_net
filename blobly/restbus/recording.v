// The coverage of a whole recording: each recorded bus read through its database.
module restbus

import arrays
import blobly.candb
import blobly.isotp
import blobly.canlog
import blobly.j1939
import blobly.mf4
import blobly.player
import blobly.project
import blobly.replay
import blobly.transport
import math
import os

// Source is a database and what the report calls it.
pub struct Source {
pub:
	name string
	db   candb.Database
}

// Pin reads a recorded bus through one source whatever its ids say.
pub struct Pin {
pub:
	bus    string // the recorded bus: its label or the recording's own name (replay.resolve_bus)
	source int    // the source's place in Options.sources
}

pub struct Options {
pub:
	under_test []string // the nodes that are the ECU under test
	sources    []Source
	pins       []Pin
	// also take, per bus, what its profile holds (BusReport.learnt) and its track
	learn bool
	// also look for what answers the ECU under test (BusReport.answers)
	answers bool
	// the most frames one bus's track takes: where a bus reaches it the tracks of every bus end
	// (Report.tracks_s), a long recording's track being its beginning
	track_cap int = track_cap
	// asked as the recording's rows are read, where given: true gives the reading up, which then
	// fails with Stopped
	stop fn () bool = unsafe { nil }
}

// Stopped is the error of a reading or a create given up: its `stop` answered true.
pub struct Stopped {
	Error
}

pub fn (s Stopped) msg() string {
	return 'stopped'
}

// Gate is a reading's give-up: its `stop` asked at the first row and every 4096 after.
struct Gate {
	stop fn () bool = unsafe { nil }
mut:
	rows int
	shut bool
}

// open is whether the reading goes on: false once `stop` has answered true.
fn (mut g Gate) open() bool {
	if g.rows & 0xFFF == 0 && g.stop != unsafe { nil } && g.stop() {
		g.shut = true
	}
	g.rows++
	return !g.shut
}

// ended is what a reading that failed with `err` ends with: Stopped where the gate shut.
fn (g Gate) ended(err IError) IError {
	return if g.shut { IError(Stopped{}) } else { err }
}

// track_cap is the most frames a bus's track takes of a recording: some ten megabytes of file,
// which a run holds in memory.
pub const track_cap = 100000

// Report is the coverage of a recording.
pub struct Report {
pub:
	source     string
	under_test []string
	buses      []BusReport
	unread     []Match // the recorded buses read through no database, and why
	notes      []string
	// how much of the recording the buses' tracks hold, in seconds from its beginning, where a
	// bus's track reached Options.track_cap; 0 where they hold all of it
	tracks_s f64
}

// IdSink collects the identities each recorded bus carries.
struct IdSink {
mut:
	gate   Gate
	labels []string
	by     []BusIds // by the row's bus index
}

fn (mut s IdSink) row(labels &canlog.Log, r canlog.Row) bool {
	if !s.gate.open() {
		return false
	}
	b := int(r.bus)
	for s.by.len <= b {
		s.by << BusIds{}
	}
	s.labels = labels.labels
	// a remote frame is a request for a message, not one
	if r.flags & 2 == 0 {
		s.by[b].ids[wire_key(r.id, r.flags & 1 != 0)] = true
	}
	return true
}

// MeterSink meters each recorded bus that has a database.
struct MeterSink {
mut:
	gate   Gate
	raw    canlog.Log // the row being metered, under the recording's labels
	meters []Meter
	of     map[string]int // a bus label's meter
	slot   []int          // by the row's bus index: its meter, -1 for none, -2 not looked up yet
}

fn (mut s MeterSink) row(labels &canlog.Log, r canlog.Row) bool {
	if !s.gate.open() {
		return false
	}
	b := int(r.bus)
	for s.slot.len <= b {
		s.slot << -2
	}
	if s.slot[b] == -2 {
		s.slot[b] = s.of[labels.labels[b]] or { -1 }
	}
	i := s.slot[b]
	if i < 0 {
		return true
	}
	s.raw.rows.clear()
	s.raw.rows << r
	s.meters[i].add(s.raw.frame(0), r.t_s)
	return true
}

// TrackSink collects, per recorded bus, the frames of the messages its track sends, each at its
// time from `t0_s` and under the database's identity, until one bus holds `cap` of them. A
// whole transfer of such a message goes in as the frames of a transfer of the database's
// message to the address it went to (j1939.transfer_frames), at the time it was announced.
struct TrackSink {
	t0_s f64
	cap  int
mut:
	gate  Gate
	full  bool // a bus holds `cap` frames: the tracks end at `end_s`
	end_s f64
	raw   canlog.Log
	of    map[string]int // a bus label's place in `picks`
	slot  []int          // by the row's bus index: its place, -1 for none, -2 not looked up yet
	picks []TrackPick
}

struct TrackPick {
	to map[u64]Tracked // by the recorded identity
	tp map[u64]Carried // by the group and source address a transfer announces (tp_key)
mut:
	joiner  j1939.Reassembler
	ctp     isotp.Rejoiner // the tracked messages recorded as CAN TP transfers (Tracked.tp)
	frames  []project.TrackFrame
	ordered bool = true // false once a transfer went in at its beginning, behind later frames
}

// tp_key is a transfer's group and source address as one key.
fn tp_key(pgn u32, sa u8) u64 {
	return (u64(pgn) << 8) | u64(sa)
}

// in_order is the pick's frames by time, those of one time as they went in.
fn (p TrackPick) in_order() []project.TrackFrame {
	if p.ordered {
		return p.frames
	}
	return project.in_time_order(p.frames)
}

fn (mut s TrackSink) row(labels &canlog.Log, r canlog.Row) bool {
	if !s.gate.open() {
		return false
	}
	b := int(r.bus)
	for s.slot.len <= b {
		s.slot << -2
	}
	if s.slot[b] == -2 {
		s.slot[b] = s.of[labels.labels[b]] or { -1 }
	}
	i := s.slot[b]
	if i < 0 || r.flags & 2 != 0 {
		return true
	}
	ext := r.flags & 1 != 0
	at_ms := (r.t_s - s.t0_s) * 1000.0
	if ext && s.picks[i].tp.len > 0 && is_transport(r.id) {
		// a transfer that ends whole here goes in as the frames of a transfer of the database's
		// message to the same address (a PDU2 group has none: a BAM), at its announcement (the
		// joiner's clock is the track's)
		s.raw.rows.clear()
		s.raw.rows << r
		ev := s.picks[i].joiner.feed(s.raw.frame(0), at_ms)
		for a in ev.done {
			c := s.picks[i].tp[tp_key(a.pgn, a.sa)] or { continue }
			frames := j1939.transfer_frames(transport.CanFrame{
				id:       j1939.sent_to(c.as_id, a.da)
				extended: true
				data:     a.data
			}) or { continue }
			for f in frames {
				s.picks[i].frames << project.TrackFrame{
					at_ms: a.t_start_ms
					id:    f.id
					ext:   true
					data:  f.data
				}
			}
			s.picks[i].ordered = false
		}
	} else {
		to := s.picks[i].to[wire_key(r.id, ext)] or { return true }
		s.raw.rows.clear()
		s.raw.rows << r
		// a whole CAN TP transfer of a message goes in as the sender's frames of it (its First
		// and Consecutive Frames, as a log holds a message longer than a frame), where it began
		got, payload, began_ms := s.picks[i].ctp.take(s.raw.frame(0), at_ms)
		match got {
			.piece, .flow {
				return true
			}
			.whole {
				for data in isotp.carried_frames(payload) or { return true } {
					s.picks[i].frames << project.TrackFrame{
						at_ms: began_ms
						id:    to.as_id
						ext:   to.as_ext
						data:  data
					}
				}
				s.picks[i].ordered = false
			}
			.other {
				s.picks[i].frames << project.TrackFrame{
					at_ms: at_ms
					id:    to.as_id
					ext:   to.as_ext
					data:  s.raw.frame(0).data.clone()
					fd:    s.raw.frame(0).fd
				}
			}
		}
	}
	if s.picks[i].frames.len >= s.cap {
		s.full = true
		s.end_s = r.t_s
		return false
	}
	return true
}

// cover_file is the coverage of the recording at `path` — an `.mf4` or a candump `.log` — a
// large MF4 read as a stream, twice: once for the identities each bus carries, once to meter;
// and, learning, a third time where a bus leaves messages to its track, for their frames.
pub fn cover_file(path string, o Options) !Report {
	return cover_file_at(path, o, replay.stream_mb())
}

// cover_file_at is cover_file under a streaming threshold of `mb` MiB.
pub fn cover_file_at(path string, o Options, mb i64) !Report {
	gate := Gate{
		stop: o.stop
	}
	mut ids := IdSink{
		gate: gate
	}
	mut buses := []mf4.BusInfo{}
	mut log := canlog.Log{}
	// a large candump .log is read from memory here: coverage streams an MF4 only
	mut streamed := replay.is_mdf(path) && replay.streams(os.file_size(path), mb)
	mut notes := []string{}
	if streamed {
		sv := mf4.survey_file_into(path, mut ids) or { return ids.gate.ended(err) }
		if sv.frames == 0 {
			return error('${os.base(path)} holds no frames')
		}
		// a meter reads gaps, so rows out of time order are read from memory, sorted
		differs := replay.stream_differs(sv)
		if differs == '' {
			buses = sv.buses.clone()
		} else {
			streamed = false
			ids = IdSink{
				gate: gate
			}
			notes << '${differs}: read from memory'
		}
	}
	if !streamed {
		log, buses = replay.load(path)!
		for i in 0 .. log.len() {
			if !ids.row(&log, log.rows[i]) {
				return Stopped{}
			}
		}
	}
	mut carried := []BusIds{cap: buses.len}
	for b in buses {
		i := ids.labels.index(b.iface)
		carried << BusIds{
			bus: b.iface
			ids: if i >= 0 && i < ids.by.len { ids.by[i].ids } else { map[u64]bool{} }
		}
	}
	plan := plan_of(carried, buses, o)!
	mut sink := MeterSink{
		gate: gate
	}
	for m in plan {
		if m.database >= 0 {
			sink.of[m.bus] = sink.meters.len
			sink.meters << meter_of(o.sources[m.database].db, o.under_test, o.learn, o.answers)
		}
	}
	if streamed {
		mf4.survey_file_into(path, mut sink) or { return sink.gate.ended(err) }
	} else {
		for i in 0 .. log.len() {
			if !sink.row(&log, log.rows[i]) {
				return Stopped{}
			}
		}
	}
	mut out := []BusReport{}
	mut unread := []Match{}
	for i, m in plan {
		if m.database < 0 {
			unread << m
			continue
		}
		out << BusReport{
			...sink.meters[sink.of[m.bus]].done(m.bus, buses[i].name, o.sources[m.database].name)
			pinned: m.pinned
		}
	}
	// the tracks: one beginning and one span for every bus, so their tracks loop in step
	mut tracks_s := 0.0
	if out.any(it.learnt.tracked.len > 0) {
		mut t0 := math.inf(1)
		mut end := math.inf(-1)
		for m in sink.meters {
			if m.frames > 0 {
				t0 = math.min(t0, m.first_s)
				end = math.max(end, m.last_s)
			}
		}
		mut picks := TrackSink{
			t0_s: t0
			cap:  o.track_cap
			gate: gate
		}
		for b in out {
			mut to := map[u64]Tracked{}
			for t in b.learnt.tracked {
				to[wire_key(t.id, t.ext)] = t
			}
			mut tp := map[u64]Carried{}
			for c in b.learnt.carried {
				tp[tp_key(c.pgn, c.sa)] = c
			}
			mut ctp := isotp.Rejoiner{}
			for t in b.learnt.tracked {
				if t.tp {
					ctp.carry(t.id, t.ext)
				}
			}
			picks.of[b.bus] = picks.picks.len
			picks.picks << TrackPick{
				to:  to
				tp:  tp
				ctp: ctp
			}
		}
		if streamed {
			// a sink that is full stops the reading, which is then no failure
			mf4.survey_file_into(path, mut picks) or {
				if !picks.full && !picks.gate.shut {
					return err
				}
			}
		} else {
			for i in 0 .. log.len() {
				if !picks.row(&log, log.rows[i]) {
					break
				}
			}
		}
		if picks.gate.shut {
			return Stopped{}
		}
		if picks.full {
			end = picks.end_s
			tracks_s = end - t0
		}
		// a span every frame's time lies inside (project.track_of leaves out one at its end)
		span_ms := math.ceil((end - t0) * 1000.0) + 1
		for i, b in out {
			out[i] = BusReport{
				...b
				track: project.Track{
					span_ms: span_ms
					frames:  picks.picks[i].in_order()
				}
			}
		}
	}
	return Report{
		source:     os.base(path)
		under_test: o.under_test
		buses:      out
		unread:     unread
		notes:      arrays.append(notes, notes_of(plan, o))
		tracks_s:   tracks_s
	}
}

// plan_of is the database each recorded bus is read through: its pin, else the match of its
// identities. A pin naming no recorded bus or no database, or a bus pinned twice, is refused.
fn plan_of(carried []BusIds, buses []mf4.BusInfo, o Options) ![]Match {
	mut plan := match_buses(carried, o.sources)
	mut pinned := map[string]bool{}
	for p in o.pins {
		if p.source < 0 || p.source >= o.sources.len {
			return error('bus ${p.bus} is pinned to database ${p.source} of ${o.sources.len}')
		}
		label := replay.resolve_bus(buses, p.bus)!
		if label in pinned {
			return error('recorded bus ${label} is given two databases')
		}
		pinned[label] = true
		for i, m in plan {
			if m.bus != label {
				continue
			}
			defined, _ := definer_of(o.sources[p.source].db).count(carried[i].ids)
			plan[i] = Match{
				bus:      label
				ids:      m.ids
				database: p.source
				defined:  defined
				pinned:   true
			}
		}
	}
	return plan
}

// notes_of says what a reader of the report should know before its numbers: a node under test
// no database names, and a database no recorded bus is read through.
fn notes_of(plan []Match, o Options) []string {
	mut notes := []string{}
	used := plan.filter(it.database >= 0).map(it.database)
	for n in player.unknown_everywhere(used.map(o.sources[it].db), o.under_test) {
		notes << 'no database read here names a node ${n}: nothing is counted as the ECU under test\'s on its account'
	}
	for i, s in o.sources {
		if i !in used {
			notes << '${s.name}: no recorded bus is read through it'
		}
	}
	return notes
}

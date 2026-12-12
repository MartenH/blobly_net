// The coverage of a whole recording: each recorded bus read through its database.
module restbus

import arrays
import blobly.candb
import blobly.canlog
import blobly.mf4
import blobly.player
import blobly.replay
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
	// also take, per bus, what its profile holds (BusReport.learnt)
	learn bool
}

// Report is the coverage of a recording.
pub struct Report {
pub:
	source     string
	under_test []string
	buses      []BusReport
	unread     []Match // the recorded buses read through no database, and why
	notes      []string
}

// IdSink collects the identities each recorded bus carries.
struct IdSink {
mut:
	labels []string
	by     []BusIds // by the row's bus index
}

fn (mut s IdSink) row(labels &canlog.Log, r canlog.Row) bool {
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
	raw    canlog.Log // the row being metered, under the recording's labels
	meters []Meter
	of     map[string]int // a bus label's meter
	slot   []int          // by the row's bus index: its meter, -1 for none, -2 not looked up yet
}

fn (mut s MeterSink) row(labels &canlog.Log, r canlog.Row) bool {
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

// cover_file is the coverage of the recording at `path` — an `.mf4` or a candump `.log` — a
// large MF4 read as a stream, twice: once for the identities each bus carries, once to meter.
pub fn cover_file(path string, o Options) !Report {
	return cover_file_at(path, o, replay.stream_mb())
}

// cover_file_at is cover_file under a streaming threshold of `mb` MiB.
pub fn cover_file_at(path string, o Options, mb i64) !Report {
	mut ids := IdSink{}
	mut buses := []mf4.BusInfo{}
	mut log := canlog.Log{}
	mut streamed := replay.streams(replay.is_mdf(path), os.file_size(path), mb)
	mut notes := []string{}
	if streamed {
		sv := mf4.survey_file_into(path, mut ids)!
		if sv.frames == 0 {
			return error('${os.base(path)} holds no frames')
		}
		// a meter reads gaps, so rows out of time order are read from memory, sorted
		differs := replay.stream_differs(sv)
		if differs == '' {
			buses = sv.buses.clone()
		} else {
			streamed = false
			ids = IdSink{}
			notes << '${differs}: read from memory'
		}
	}
	if !streamed {
		log, buses = replay.load(path)!
		for i in 0 .. log.len() {
			ids.row(&log, log.rows[i])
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
	mut sink := MeterSink{}
	for m in plan {
		if m.database >= 0 {
			sink.of[m.bus] = sink.meters.len
			sink.meters << meter_of(o.sources[m.database].db, o.under_test, o.learn)
		}
	}
	if streamed {
		mf4.survey_file_into(path, mut sink)!
	} else {
		for i in 0 .. log.len() {
			sink.row(&log, log.rows[i])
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
	return Report{
		source:     os.base(path)
		under_test: o.under_test
		buses:      out
		unread:     unread
		notes:      arrays.append(notes, notes_of(plan, o))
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

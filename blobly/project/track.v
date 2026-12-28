module project

import blobly.candb
import blobly.canlog
import blobly.isotp
import blobly.j1939
import blobly.transport
import os
import strings

// track.v — the occurrences of a bus's messages that came on no cycle (docs/rest_bus_design.md):
// a candump log beside the row's learned file, named by its `track:`, each line a frame at its
// time from the start of the span the file gives. A simulated node sends its tracked messages
// (LearnedMsg.track) at those times, the span over and over (sim.Engine.attach_track).

// TrackFrame is one recorded occurrence: when in the span, and the frame. One a transfer was
// rejoined into (Track.rejoined) carries the address the transfer went to.
pub struct TrackFrame {
pub:
	at_ms f64
	id    u32
	ext   bool
	data  []u8
	to    int = -1 // a rejoined J1939 transfer: the address it went to (0xFF: every node); else -1
	tp    bool     // a rejoined CAN TP transfer: its message's payload whole
	fd    bool     // recorded as a CAN-FD frame (one past 8 bytes is one whatever this says)
}

// Track is a row's recorded occurrences in time order, and the time they span.
pub struct Track {
pub:
	span_ms f64
	frames  []TrackFrame
}

// track_of is the occurrences candump text `text` holds within `span_s`, in time order — frames
// of one time in the file's —, and how many of its frames lie at or past the span's end and are
// left out. Remote frames carry no payload to send and are left out too.
pub fn track_of(text string, span_s f64) (Track, int) {
	mut frames := []TrackFrame{}
	mut past := 0
	for e in canlog.parse(text) {
		if e.frame.rtr {
			continue
		}
		if !(e.t_s >= 0 && e.t_s < span_s) {
			past++
			continue
		}
		frames << TrackFrame{
			at_ms: e.t_s * 1000.0
			id:    e.frame.id
			ext:   e.frame.extended
			data:  e.frame.data
			fd:    e.frame.fd
		}
	}
	// a log is in time order as a rule; one that is not is ordered by time, then by line
	return Track{
		span_ms: span_s * 1000.0
		frames:  in_time_order(frames)
	}, past
}

// in_time_order is `frames` by time, those of one time in the order they are given.
pub fn in_time_order(frames []TrackFrame) []TrackFrame {
	mut keys := []FrameKey{cap: frames.len}
	for i, f in frames {
		keys << FrameKey{
			at_ms: f.at_ms
			i:     i
		}
	}
	keys.sort_with_compare(by_time_then_place)
	return keys.map(frames[it.i])
}

// FrameKey is a frame's place in time order: its time and its place among the frames given.
struct FrameKey {
	at_ms f64
	i     int
}

// by_time_then_place orders keys by time, then by their place among the frames given.
fn by_time_then_place(a &FrameKey, b &FrameKey) int {
	if a.at_ms != b.at_ms {
		return if a.at_ms < b.at_ms { -1 } else { 1 }
	}
	return a.i - b.i
}

// to_log is the track as candump text, a line per frame at its time in the span, under the
// interface name `bus` (a remark: track_of does not read it). A payload past 8 bytes is written
// as a CAN-FD frame's, the form that holds it; the format it is sent in is its message's.
pub fn (t Track) to_log(bus string) string {
	mut b := strings.new_builder(t.frames.len * 44)
	for f in t.frames {
		b.writeln(canlog.format_line(canlog.LogEntry{
			t_s:   f.at_ms / 1000.0
			iface: bus
			frame: transport.CanFrame{
				id:       f.id
				extended: f.ext
				fd:       f.fd || f.data.len > 8
				data:     f.data
			}
		}))
	}
	return b.str()
}

// rejoined is the track as a row with the databases `db` sends it, and how many transfers it
// holds that are not whole: each CAN TP transfer (rejoined_tp) and each J1939 transfer
// (rejoined_j1939) in it one frame of its message, as a log of the bus holds a message longer
// than a frame. A transfer that is not whole is left out and counted.
pub fn (t Track) rejoined(db candb.Database) (Track, int) {
	carried, cut := t.rejoined_tp(db)
	joined, open := carried.rejoined_j1939(db)
	return joined, cut + open
}

// tp_rejoiner is the rejoiner of the messages `dbs` carry by CAN TP (candb.CanTp), told the
// identities their Flow Control comes on. Of several definitions of one identity the first
// decides, as it does where a frame is looked up.
pub fn tp_rejoiner(dbs ...candb.Database) isotp.Rejoiner {
	mut r := isotp.Rejoiner{}
	mut seen := map[u64]bool{}
	for db in dbs {
		for m in db.messages {
			k := (u64(m.id) << 1) | u64(if m.ext { 1 } else { 0 })
			if k in seen {
				continue
			}
			seen[k] = true
			if m.tp.carried {
				r.carry(m.id, m.ext)
				r.answers_on(m.tp.fc_id, m.tp.fc_ext)
			}
		}
	}
	return r
}

// rejoined_tp is the track with each CAN TP transfer in it — the First and Consecutive Frames
// on the id of a message `db` carries by CAN TP, or its Single Frame — as one frame of that
// message, its payload whole, at the time the transfer began; and how many transfers are not
// whole, which are left out. A Flow Control frame is nobody's message and is left out.
fn (t Track) rejoined_tp(db candb.Database) (Track, int) {
	mut r := tp_rejoiner(db)
	if r.idle() {
		return t, 0
	}
	mut out := []TrackFrame{cap: t.frames.len}
	for f in t.frames {
		got, payload, began_ms := r.take(transport.CanFrame{
			id:       f.id
			extended: f.ext
			fd:       f.fd || f.data.len > 8
			data:     f.data
		}, f.at_ms)
		match got {
			.other {
				out << f
			}
			.piece, .flow {}
			.whole {
				// in time order: where it began, after what that time already holds
				mut at := out.len
				for at > 0 && out[at - 1].at_ms > began_ms {
					at--
				}
				out.insert(at, TrackFrame{
					at_ms: began_ms
					id:    f.id
					ext:   f.ext
					data:  payload
					tp:    true
				})
			}
		}
	}
	return Track{
		span_ms: t.span_ms
		frames:  out
	}, r.begun - r.whole
}

// rejoined_j1939 is the track with each J1939 transfer in it rejoined, and how many are not
// whole. Where the databases declare J1939 messages, each transfer in the track — the transport
// protocol's frames: an announcement and its packets — is one frame of the message its group
// and source address name (candb.pgn_message_in; under the id a single frame of the group would
// carry where they name none), at the time it was announced, its payload whole and the address
// it went to kept (TrackFrame.to). A packet of no transfer stays the frame it is. With no J1939
// message declared the track is as it is.
fn (t Track) rejoined_j1939(db candb.Database) (Track, int) {
	if !db.j1939_declared() || !t.frames.any(it.ext && transport_id(it.id)) {
		return t, 0
	}
	mut tp := j1939.Reassembler{}
	mut out := []TrackFrame{cap: t.frames.len}
	mut announced := 0
	mut whole := 0
	for f in t.frames {
		if !f.ext || !transport_id(f.id) {
			out << f
			continue
		}
		frame := transport.CanFrame{
			id:       f.id
			extended: true
			fd:       f.data.len > 8
			data:     f.data
		}
		if j1939.announces_session(frame) {
			announced++
		}
		ev := tp.feed(frame, f.at_ms)
		if ev.faults.any(it.kind == .orphan) {
			out << f
		}
		whole += ev.done.len
		for a in ev.done {
			pm := candb.pgn_message_in([db], a.pgn, a.sa)
			named := pm.found && pm.msg.j1939
			// in time order: at its announcement, after what that time already holds
			mut at := out.len
			for at > 0 && out[at - 1].at_ms > a.t_start_ms {
				at--
			}
			out.insert(at, TrackFrame{
				at_ms: a.t_start_ms
				id:    if named { pm.msg.id } else { a.id() }
				ext:   true
				data:  a.data
				to:    int(a.da)
			})
		}
	}
	return Track{
		span_ms: t.span_ms
		frames:  out
	}, announced - whole
}

// transport_id is whether a 29-bit id is the J1939 transport protocol's own (TP.CM, TP.DT).
fn transport_id(id u32) bool {
	return j1939.pgn(id) in [j1939.pgn_tp_cm, j1939.pgn_tp_dt]
}

// of is the occurrences of the frame `id` of that kind, in time order.
pub fn (t Track) of(id u32, ext bool) []TrackFrame {
	return t.frames.filter(it.id == id && it.ext == ext)
}

// frames_counted is `n` frames in words.
fn frames_counted(n int) string {
	return if n == 1 { '1 frame' } else { '${n} frames' }
}

// track_path is where a profile's track file is: beside the learned file `learned_path`, unless
// the profile names it by an absolute path.
pub fn track_path(learned_path string, file string) string {
	return if os.is_abs_path(file) { file } else { os.join_path(os.dir(learned_path), file) }
}

// message_in is the message of `db` called `name` the track, its transfers rejoined, holds frames
// of: of several with the name (a row's databases may each define one), the first it holds one
// of, else the first.
fn (t Track) message_in(db candb.Database, name string) ?candb.Message {
	for m in db.messages {
		if m.name == name && t.frames.any(it.id == m.id && it.ext == m.ext) {
			return m
		}
	}
	return db.message_named(name)
}

// track_notes is what of the row's track gives nothing to send, against `db`, the row's databases
// merged: a tracked message the track holds no occurrence of, the frames in it that are no
// tracked message's, and the transfers in it that are not whole (Track.rejoined) — and what it
// does send that is no longer right: a message the database defines otherwise than when its
// frames were recorded (LearnedMsg.layout), since they go out as the bytes they were.
fn (ch Channel) track_notes(db candb.Database) []string {
	track, broken := ch.track.rejoined(db)
	mut notes := []string{}
	mut ids := map[string]bool{}
	mut empty := []string{}
	mut moved := []string{} // defined otherwise since, its frames still sent
	mut lost := []string{}  // defined otherwise since, under an identity the track has no frame of
	for lm in ch.profile.messages {
		if !lm.track {
			continue
		}
		m := track.message_in(db, lm.message) or { continue }
		if m.tp.flow_only() {
			continue // not sent by the track: Learned.unapplied says so
		}
		ids['${m.id}|${m.ext}'] = true
		held := track.of(m.id, m.ext).len > 0
		if lm.layout != '' && lm.layout != m.payload_key() {
			if held {
				moved << lm.message
			} else {
				lost << lm.message
			}
		} else if !held {
			empty << lm.message
		}
	}
	if empty.len > 0 {
		notes << 'the track holds no occurrence of ${names_listed(empty)}'
	}
	if moved.len > 0 {
		notes << 'the databases have changed since the recording was read: ${names_listed(moved)} ${if moved.len == 1 { 'is' } else { 'are' }} defined otherwise, and the track still sends the recorded bytes; create the rest bus from the recording again'
	}
	if lost.len > 0 {
		notes << 'the databases have changed since the recording was read: ${names_listed(lost)} ${if lost.len == 1 { 'is' } else { 'are' }} defined otherwise, and the track holds no occurrence of ${if lost.len == 1 { 'it' } else { 'them' }} as defined now; create the rest bus from the recording again'
	}
	stray := track.frames.filter('${it.id}|${it.ext}' !in ids).len
	if stray > 0 {
		notes << 'the track holds ${frames_counted(stray)} of no tracked message, not sent'
	}
	if broken > 0 {
		notes << 'the track holds ${broken} ${if broken == 1 { 'transfer that is' } else { 'transfers that are' }} not whole, not sent'
	}
	return notes
}

module project

import blobly.candb
import blobly.canlog
import blobly.transport
import os
import strings

// track.v — the occurrences of a bus's messages that came on no cycle (docs/rest_bus_design.md):
// a candump log beside the row's learned file, named by its `track:`, each line a frame at its
// time from the start of the span the file gives. A simulated node sends its tracked messages
// (LearnedMsg.track) at those times, the span over and over (sim.Engine.attach_track).

// TrackFrame is one recorded occurrence: when in the span, and the frame.
pub struct TrackFrame {
pub:
	at_ms f64
	id    u32
	ext   bool
	data  []u8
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
		}
	}
	// a log is in time order as a rule; one that is not is ordered by time, then by line
	mut order := []int{len: frames.len, init: index}
	order.sort_with_compare(fn [frames] (a &int, b &int) int {
		if frames[*a].at_ms != frames[*b].at_ms {
			return if frames[*a].at_ms < frames[*b].at_ms { -1 } else { 1 }
		}
		return *a - *b
	})
	return Track{
		span_ms: span_s * 1000.0
		frames:  order.map(frames[it])
	}, past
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
				fd:       f.data.len > 8
				data:     f.data
			}
		}))
	}
	return b.str()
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

// track_notes is what of the row's track gives nothing to send, against `db`, the row's databases
// merged: a tracked message the track holds no occurrence of, and the frames in it that are no
// tracked message's.
fn (ch Channel) track_notes(db candb.Database) []string {
	mut notes := []string{}
	mut ids := map[string]bool{}
	mut empty := []string{}
	for lm in ch.profile.messages {
		if !lm.track {
			continue
		}
		m := db.message_named(lm.message) or { continue }
		ids['${m.id}|${m.ext}'] = true
		if ch.track.of(m.id, m.ext).len == 0 {
			empty << lm.message
		}
	}
	if empty.len > 0 {
		notes << 'the track holds no occurrence of ${names_listed(empty)}'
	}
	stray := ch.track.frames.filter('${it.id}|${it.ext}' !in ids).len
	if stray > 0 {
		notes << 'the track holds ${frames_counted(stray)} of no tracked message, not sent'
	}
	return notes
}

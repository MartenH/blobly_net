module sim

import math
import blobly.project
import blobly.transport

// track.v — a row's messages that came on no cycle (candb.Message.by_track): the engine sends
// each when the row's track holds it (project.Track), in the track's order, the span over and
// over on the engine's clock, through its node's own send path — the recorded payload with the
// node's generators and the values a script holds written over it, faulted and protected like
// any frame the node builds.

// TrackPoint is one occurrence: when in the track's span, the message it goes out as (its ECU's
// index in the engine and its own in the ECU), and its payload at the length the message's
// database gives it.
struct TrackPoint {
	at_ms f64
	ecu   int
	msg   int
	data  []u8
}

// TrackClock is when on the engine's clock the track's first pass began — the first step —,
// moved on by what a stalled loop missed. Carried across an engine's rebuild (Carry.track), so
// the rebuilt engine goes on where the track stands.
pub struct TrackClock {
pub mut:
	started bool
	base_ms f64
}

// track_late_ms is how late the next occurrence may be found and the track keep its time: past
// it the loop stalled, and the track's clock stood still meanwhile, so what was missed follows
// at its recorded spacing rather than at once.
pub const track_late_ms = 200.0

// track_burst is the most occurrences a step sends, so frames recorded back to back cannot hold
// the loop.
const track_burst = 16

// attach_track gives the engine the occurrences `t` holds of the messages its ECUs send by the
// track (candb.Message.by_track; not the frame a node announces NM on, which is that
// announcement's), in the track's order. A payload recorded at another length than the
// database's is sent at the database's — cut, or the rest as the message starts — which the
// engine notes once per message.
pub fn (mut e Engine) attach_track(t project.Track) {
	e.track = []TrackPoint{}
	e.track_span = t.span_ms
	e.track_placed = false
	if t.span_ms <= 0 {
		return
	}
	mut sender := map[string][]int{}
	for i, ecu in e.ecus {
		for j, m in ecu.messages {
			if m.msg.by_track && !ecu.announces(m.msg.id, m.msg.ext) {
				sender['${m.msg.id}|${m.msg.ext}'] = [i, j]
			}
		}
	}
	mut frames := map[string]int{}
	mut resized := map[string]int{}
	for f in t.frames {
		key := '${f.id}|${f.ext}'
		at := sender[key] or { continue }
		msg := e.ecus[at[0]].messages[at[1]].msg
		n := msg.payload_len()
		frames[key]++
		if f.data.len == n {
			e.track << TrackPoint{f.at_ms, at[0], at[1], f.data}
			continue
		}
		resized[key]++
		mut data := msg.initial(none)
		for k := 0; k < n && k < f.data.len; k++ {
			data[k] = f.data[k]
		}
		e.track << TrackPoint{f.at_ms, at[0], at[1], data}
	}
	for key, n in resized {
		msg := e.ecus[sender[key][0]].messages[sender[key][1]].msg
		e.say_once('track|${msg.name}', '${msg.name}: ${n} of its ${frames[key]} recorded frames are not the ${msg.payload_len()} bytes its database gives it, and are sent at that length')
	}
}

// recorded is the payload of the occurrence being sent, the node's generators and then the
// values a script holds written over it.
fn (m SimMessage) recorded(t f64) []u8 {
	mut data := m.rec.clone()
	if m.signals.len > 0 {
		mut vals := []SetValue{cap: m.signals.len}
		for s in m.signals {
			vals << SetValue{s.name, s.gen.value(t, m.send_n)}
		}
		apply_set(m.msg, vals, mut data)
	}
	apply_set(m.msg, m.set, mut data)
	return data
}

// track_due is when the track's next occurrence is due on the engine's clock: none with no
// occurrences, or before the first step has placed the engine in its track.
fn (e &Engine) track_due() ?f64 {
	if e.track.len == 0 || !e.track_placed {
		return none
	}
	return e.trk.base_ms + f64(e.track_pass) * e.track_span + e.track[e.track_i].at_ms
}

// place_track puts the engine where the track's clock stands at now_ms: the pass over the span
// it is in, and the first occurrence not yet due in it.
fn (mut e Engine) place_track(now_ms f64) {
	pos := math.max(now_ms - e.trk.base_ms, 0)
	e.track_pass = int(pos / e.track_span)
	within := pos - f64(e.track_pass) * e.track_span
	e.track_i = 0
	for e.track_i < e.track.len && e.track[e.track_i].at_ms + 1e-6 < within {
		e.track_i++
	}
	if e.track_i >= e.track.len {
		e.track_i = 0
		e.track_pass++
	}
	e.track_placed = true
}

// step_track sends the track's occurrences that are due at now_ms, in the track's order, each as
// its node's frame (emit), at most track_burst of them. The first step starts the track's clock;
// a step that finds the next occurrence more than track_late_ms late moves the clock on by that
// much, for every message alike.
fn (mut e Engine) step_track(now_ms f64, send fn (f transport.CanFrame) bool) {
	if e.track.len == 0 {
		return
	}
	if !e.trk.started {
		e.trk = TrackClock{
			started: true
			base_ms: now_ms
		}
	}
	if !e.track_placed {
		e.place_track(now_ms)
	}
	for n in 0 .. track_burst {
		due := e.track_due() or { return }
		if now_ms + 1e-6 < due {
			return
		}
		if n == 0 && now_ms - due > track_late_ms {
			e.trk.base_ms += now_ms - due
		}
		p := e.track[e.track_i]
		mut m := &e.ecus[p.ecu].messages[p.msg]
		m.rec = p.data
		m.emit(now_ms, mut e, e.ecus[p.ecu].name, send)
		e.track_i++
		if e.track_i >= e.track.len {
			e.track_i = 0
			e.track_pass++
		}
	}
}

module sim

import blobly.project
import blobly.transport

// track.v — a simulated node's messages that came on no cycle (candb.Message.by_track): each is
// sent at the occurrences the row's track holds of it (project.Track), the track's span over and
// over on the engine's clock, through the node's own send path — the recorded payload with the
// values a script holds written over it, faulted and protected like any frame the node builds.

// TrackPoint is one occurrence: when in the track's span, and its payload at the length the
// message's database gives it.
pub struct TrackPoint {
pub:
	at_ms f64
	data  []u8
}

// TrackState is where a message stands in its track: the next occurrence, and when the pass over
// the span it is in began on the engine's clock — the first step that reaches the message, so a
// node switched on in a running simulation starts its track from the top then.
pub struct TrackState {
pub mut:
	i       int
	base_ms f64
	started bool
}

// track_late_ms is how late an occurrence may be found and still keep its place: past it the loop
// stalled, and the track goes on from there rather than send at once what it missed.
pub const track_late_ms = 200.0

// track_burst is the most occurrences of one message a pass sends, so frames recorded back to
// back cannot hold the loop.
const track_burst = 16

// attach_track gives each message of the engine's ECUs that its database marks as sent by the
// track (candb.Message.by_track) the occurrences `t` holds of its id. A payload recorded at
// another length than the database's is sent at the database's — cut, or the rest as the message
// starts — which the engine notes once per message.
pub fn (mut e Engine) attach_track(t project.Track) {
	if t.span_ms <= 0 {
		return
	}
	for i := 0; i < e.ecus.len; i++ {
		for j := 0; j < e.ecus[i].messages.len; j++ {
			msg := e.ecus[i].messages[j].msg
			if !msg.by_track {
				continue
			}
			n := msg.payload_len()
			mut resized := 0
			mut points := []TrackPoint{}
			for f in t.of(msg.id, msg.ext) {
				mut data := f.data.clone()
				if data.len != n {
					resized++
					data = msg.initial(none)
					for k := 0; k < n && k < f.data.len; k++ {
						data[k] = f.data[k]
					}
				}
				points << TrackPoint{f.at_ms, data}
			}
			e.ecus[i].messages[j].track = points
			e.ecus[i].messages[j].track_loop_ms = t.span_ms
			if resized > 0 {
				e.say_once('track|${msg.name}', '${msg.name}: ${resized} of its ${points.len} recorded frames are not the ${n} bytes its database gives it, and are sent at that length')
			}
		}
	}
}

// recorded is the payload of the occurrence being sent, the values a script holds written over it.
fn (m SimMessage) recorded() []u8 {
	mut data := m.rec.clone()
	apply_set(m.msg, m.set, mut data)
	return data
}

// track_due is when the message's next occurrence is due on the engine's clock, none with no
// occurrences.
fn (m SimMessage) track_due() ?f64 {
	if m.track.len == 0 {
		return none
	}
	return m.tr.base_ms + m.track[m.tr.i].at_ms
}

// step_track sends the message's occurrences that are due at now_ms, each as the node's frame
// (emit), at most track_burst of them. One found more than track_late_ms late moves the rest of
// the track on by that much.
fn (mut m SimMessage) step_track(now_ms f64, mut e Engine, ecu string, send fn (f transport.CanFrame) bool) {
	if !m.tr.started {
		m.tr.started = true
		m.tr.base_ms = now_ms
	}
	for _ in 0 .. track_burst {
		due := m.track_due() or { return }
		if now_ms + 1e-6 < due {
			return
		}
		if now_ms - due > track_late_ms {
			m.tr.base_ms += now_ms - due
		}
		m.rec = m.track[m.tr.i].data
		m.emit(now_ms, mut e, ecu, send)
		m.tr.i++
		if m.tr.i >= m.track.len {
			m.tr.i = 0
			m.tr.base_ms += m.track_loop_ms
		}
	}
}

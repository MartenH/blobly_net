module sim

import blobly.candb
import blobly.project
import blobly.transport

// track.v — a row's messages that came on no cycle (candb.Message.by_track): the engine sends
// each when the row's track holds it (project.Track), in the track's order, the span over and
// over on the engine's clock, through its node's own send path — the recorded payload with the
// node's generators and the values a script holds written over it, faulted and protected like
// any frame the node builds.

// TrackPoint is one occurrence: when in the track's span, the message it goes out as (its ECU's
// index in the engine and its own in the ECU), its payload — at the length the message's
// database gives it, or a transfer's whole — and for a transfer the address it goes to (-1:
// the message's own).
struct TrackPoint {
	at_ms f64
	ecu   int
	msg   int
	data  []u8
	to    int = -1
}

// TrackClock is the row's place in its track: when on the engine's clock the track's first pass
// began — the first step, whichever nodes are on —, moved on by what a stalled loop missed, and
// how far the track is sent: the pass over the span it is in, and the time in that pass up to
// which every occurrence is out (below 0: none of it yet). Carried across an engine's rebuild
// (Carry.track): the rebuilt engine goes on after it, so an occurrence still to come is not
// lost, and a node switched on joins where the track stands.
pub struct TrackClock {
pub mut:
	started bool
	base_ms f64
	pass    int
	upto_ms f64 = -1
}

// track_late_ms is how late the next occurrence may be found and the track keep its time: past
// it the loop stalled, and the track's clock stood still meanwhile, so what was missed follows
// at its recorded spacing rather than at once.
pub const track_late_ms = 200.0

// track_burst is the most occurrences a step sends, so frames recorded back to back cannot hold
// the loop — but for the occurrences of one time, which a step sends whole: the clock holds a
// time, so none of them may be left for a later step.
const track_burst = 16

// attach_track gives the engine the occurrences `t` — a row's track as its databases send it
// (project.Track.rejoined: a CAN TP or J1939 transfer in it one frame of its message) — holds of the
// messages its ECUs send by the track (candb.Message.by_track; not the frame a node announces NM on, which is that
// announcement's), in the track's order. An occurrence is one frame on the wire: of several
// ECUs that send its message, the first sends it. A payload recorded at another length than
// the database's is sent at the database's — cut, or the rest as the message starts on the
// page the recorded bytes select (recorded_switch) — which the engine notes once per message.
// A transfer of a message its database declares J1939 goes out as it was recorded: its payload
// whole, whatever length the database gives the message, to the address it went to. So does a
// CAN TP transfer of a message its database carries by CAN TP, at its recorded length.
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
			key := '${m.msg.id}|${m.msg.ext}'
			if m.msg.by_track && key !in sender && !ecu.announces(m.msg.id, m.msg.ext) {
				sender[key] = [i, j]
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
		// a rejoined transfer goes out as it was recorded, whatever length the database gives
		if (f.to >= 0 && msg.j1939) || (f.tp && msg.tp.carried) {
			e.track << TrackPoint{f.at_ms, at[0], at[1], f.data, f.to}
			continue
		}
		if f.data.len == n {
			e.track << TrackPoint{f.at_ms, at[0], at[1], f.data, -1}
			continue
		}
		resized[key]++
		mut data := msg.initial(recorded_switch(msg, f.data))
		for k := 0; k < n && k < f.data.len; k++ {
			data[k] = f.data[k]
		}
		e.track << TrackPoint{f.at_ms, at[0], at[1], data, -1}
	}
	// asked for before its first occurrence is sent (SimMessage.answer), a message is that one
	for p in e.track {
		if e.ecus[p.ecu].messages[p.msg].rec.len == 0 {
			e.ecus[p.ecu].messages[p.msg].rec = p.data
		}
	}
	for key, n in resized {
		msg := e.ecus[sender[key][0]].messages[sender[key][1]].msg
		e.say_once('track|${msg.name}', '${msg.name}: ${n} of its ${frames[key]} recorded frames are not the ${msg.payload_len()} bytes its database gives it, and are sent at that length')
	}
}

// recorded_switch is the multiplexor value recorded payload `data` selects: none for a message
// with no multiplexor, or one the payload does not hold whole.
fn recorded_switch(msg candb.Message, data []u8) ?u64 {
	i := msg.multiplexor_index()
	if i < 0 || !msg.signals[i].fits(data.len) {
		return none
	}
	return msg.signals[i].raw_value(data)
}

// recorded is the payload of the occurrence being sent, the node's generators and then the
// values a script holds written over it — in one pass, the multiplexor first, so a signal is
// written where the page they leave selected carries it.
fn (m SimMessage) recorded(t f64) []u8 {
	mut data := m.rec.clone()
	mut vals := []SetValue{cap: m.signals.len + m.set.len}
	for s in m.signals {
		vals << SetValue{ signal: s.name, value: s.gen.value(t, m.send_n) }
	}
	vals << m.set
	apply_set(m.msg, vals, mut data)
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

// place_track puts the engine after what the track's clock says is sent: in its pass, at the
// first occurrence past its time.
fn (mut e Engine) place_track() {
	e.track_pass = e.trk.pass
	e.track_i = 0
	// what each message sent last, which a Request for it is answered with: in a later pass its
	// final occurrence, then what this pass has sent of it
	if e.trk.pass > 0 {
		for p in e.track {
			e.ecus[p.ecu].messages[p.msg].rec = p.data
		}
	}
	for e.track_i < e.track.len && e.track[e.track_i].at_ms <= e.trk.upto_ms {
		p := e.track[e.track_i]
		e.ecus[p.ecu].messages[p.msg].rec = p.data
		e.track_i++
	}
	if e.track_i >= e.track.len {
		e.track_i = 0
		e.track_pass++
	}
	e.track_placed = true
}

// step_track sends the track's occurrences that are due at now_ms, in the track's order, each as
// its node's frame (emit), at most track_burst of them and the rest of the last one's time. The first step of a row with a track
// starts its clock, whether or not a node that sends by it is on; a step that finds the next
// occurrence more than track_late_ms late moves the clock on by that much, for every message
// alike.
fn (mut e Engine) step_track(now_ms f64, send fn (f transport.CanFrame) bool) {
	if e.track_span <= 0 {
		return
	}
	if !e.trk.started {
		e.trk = TrackClock{
			started: true
			base_ms: now_ms
		}
	}
	if !e.track_placed {
		e.place_track()
	}
	for n := 0; true; n++ {
		due := e.track_due() or { break }
		if now_ms + 1e-6 < due {
			break
		}
		if n >= track_burst && e.track[e.track_i].at_ms != e.trk.upto_ms {
			break
		}
		if n == 0 && now_ms - due > track_late_ms {
			e.trk.base_ms += now_ms - due
		}
		p := e.track[e.track_i]
		mut m := &e.ecus[p.ecu].messages[p.msg]
		m.rec = p.data
		m.to = p.to
		m.emit(now_ms, mut e, e.ecus[p.ecu].name, send)
		e.trk.pass = e.track_pass
		e.trk.upto_ms = p.at_ms
		e.track_i++
		if e.track_i >= e.track.len {
			e.track_i = 0
			e.track_pass++
		}
	}
	// with nothing more due the track is sent up to now, where that is past the last one sent
	due := e.track_due() or { now_ms + 1 }
	if now_ms + 1e-6 < due {
		pos := now_ms - e.trk.base_ms
		pass := int(pos / e.track_span)
		within := pos - f64(pass) * e.track_span
		if pass > e.trk.pass || (pass == e.trk.pass && within > e.trk.upto_ms) {
			e.trk.pass = pass
			e.trk.upto_ms = within
		}
	}
}

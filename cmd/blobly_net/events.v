module main

import blobly.sim
import blobly.someip
import blobly.sysview
import cyclerule
import vgui

// events.v — the SOME/IP events the system model declares, as this run hears them: the trace names
// and decodes them, and the System panel lists each with its sender, receivers, last value and rate.
// What an event is and how its payload reads is sysview's (events.v there); this keeps what was heard.

// EventSeen is what a run heard of one event on one row.
struct EventSeen {
	event   &sysview.SysEvent = unsafe { nil } // the run's declaration it was read by
	t_ms    f64
	count   u64
	cyc     cyclerule.Window
	payload []u8 // the last one's, empty where it was refused
	from    string // the node it came from, else the address
	refused string // why the last one was not decoded, '' where it was
	e2e     string // the last one's E2E verdict, '' where it has none
}

// HeardEvent is one message read against the run's events: the event its id names, why it is not
// decoded as one ('' where it is) and its E2E verdict (none where it carries no E2E, or is refused).
struct HeardEvent {
	event   &sysview.SysEvent
	refused string
	e2e     ?sim.Violation
}

// event_read reads message `m` against the run's events, none where the system declares none of its
// id. `checks` is the calling reader's own. Caller holds app.mu.
fn (app &App) event_read(m someip.Observed, mut checks sim.EventChecks) ?HeardEvent {
	e := app.events.find(m.header.message_id())?
	refused := e.refusal(m.header, m.payload.len)
	return HeardEvent{
		event:   e
		refused: refused
		e2e:     if refused == '' { checks.check(e, m.from, m.payload) } else { none }
	}
}

// event_seen_locked notes an event heard on row `row` from `from`. Caller holds app.mu.
fn (mut app App) event_seen_locked(h HeardEvent, row string, from string, payload []u8, t_ms f64) {
	key := '${h.event.message_id():08X} ${row}'
	prev := app.event_seen[key] or { EventSeen{} }
	app.event_seen[key] = EventSeen{
		event:   h.event
		t_ms:    t_ms
		count:   prev.count + 1
		cyc:     cyclerule.step(prev.cyc, t_ms, false)
		payload: if h.refused == '' { payload } else { []u8{} }
		from:    from
		refused: h.refused
		e2e:     if v := h.e2e { v.name() } else { '' }
	}
}

// event_heard is what the run last heard of event `e`, on whichever row heard it last.
fn event_heard(seen map[string]EventSeen, e &sysview.SysEvent) ?EventSeen {
	id := '${e.message_id():08X} '
	mut out := EventSeen{}
	for k, s in seen {
		if k.starts_with(id) && (out.count == 0 || s.t_ms > out.t_ms) {
			out = s
		}
	}
	return if out.count > 0 { out } else { none }
}

// EventLine is one line under an open SOME/IP group in the trace.
struct EventLine {
	name string
	text string
}

// event_undecoded is why a SOME/IP trace row naming an event has no values, '' where it has them.
fn event_undecoded(r TraceRow) string {
	if r.event_refused != '' {
		return r.event_refused
	}
	if r.truncated() {
		return 'the trace keeps ${r.data.len} of its ${r.full_len()} bytes'
	}
	return ''
}

// event_line_count is how many lines a SOME/IP trace row's values take (event_lines).
fn event_line_count(r TraceRow) int {
	if isnil(r.event) {
		return 0
	}
	return if event_undecoded(r) != '' { 1 } else { r.event.line_count() }
}

// event_lines is lines `from` .. `to` of a SOME/IP trace row's values by the event its id names, or the
// one line saying why it is not decoded; none for an id the system declares no event for. Only the
// lines asked for are read: an event may hold hundreds of values, and this is asked every frame.
fn event_lines(r TraceRow, from int, to int) []EventLine {
	if isnil(r.event) {
		return []
	}
	why := event_undecoded(r)
	if why != '' {
		return if from <= 0 && to > 0 {
			[EventLine{
				name: 'not decoded: ${why}'
			}]
		} else {
			[]
		}
	}
	return r.event.lines(r.data, from, to).map(EventLine{
		name: '${it.signal}.${it.field}'
		text: it.text
	})
}

// draw_events is the System panel's list of the events its SOME/IP segments carry: who sends each and
// who reads it, and what this run last heard of it. Lines rather than a table: a panel docked at the
// side is narrower than an event's values.
fn (mut app App) draw_events(now_ms f64) {
	if app.sys.events.len == 0 {
		return
	}
	if !vgui.tree_node_open('SOME/IP events###sysevents') {
		return
	}
	for e in app.sys.events {
		app.draw_event(&e, now_ms)
	}
	vgui.tree_pop()
}

// draw_event is one event of the panel's model; once heard, as the run's model declares it, which is
// the file as Start read it and so may be newer than the panel's.
fn (app &App) draw_event(declared &sysview.SysEvent, now_ms f64) {
	heard := event_heard(app.event_snap, declared)
	e := if s := heard { s.event } else { declared }
	pad := 18 * app.prefs.ui_scale // the event's own lines, under its name
	vgui.text(e.name)
	vgui.same_line()
	vgui.text_dim_wrapped('0x${e.service:04X}:${e.id:04X}  ${event_ends_text(e)}')
	vgui.indent_x(pad)
	s := heard or {
		if e.problem != '' {
			vgui.text_colored_wrapped(230, 180, 60, 'cannot be decoded: ${e.problem}')
			vgui.indent_x(pad)
		}
		since := if app.running { 'not since Start; ' } else { '' }
		vgui.text_dim_wrapped('${since}declared ${event_tx_text(e)}')
		return
	}
	if s.refused != '' {
		vgui.text_colored_wrapped(230, 180, 60, 'not decoded: ${s.refused}')
	} else {
		vgui.text_wrapped(sysview.value_line(e.decode(s.payload)))
	}
	if s.from != e.sender {
		vgui.indent_x(pad)
		vgui.text_colored_wrapped(230, 180, 60, 'this came from ${s.from}')
	}
	if s.e2e != '' && s.e2e != 'ok' {
		vgui.indent_x(pad)
		vgui.text_colored(205, 60, 60, 'E2E ${s.e2e}')
	}
	cycle := if c := cyclerule.cycle_ms(s.cyc) { ', every ${c:.0f} ms' } else { '' }
	e2e := if s.e2e == 'ok' { ', E2E ok' } else { '' }
	vgui.indent_x(pad)
	vgui.text_dim_wrapped('${age_text(now_ms - s.t_ms)} ago${cycle} (declared ${event_tx_text(e)})${e2e}')
}

// event_ends_text is who sends an event and who reads it.
fn event_ends_text(e &sysview.SysEvent) string {
	from := if e.sender != '' { e.sender } else { 'no sender' }
	to := if e.receivers.len > 0 { e.receivers.join(', ') } else { 'nobody reads it' }
	return '${from} → ${to}'
}

// event_tx_text is when an event is declared to be sent.
fn event_tx_text(e &sysview.SysEvent) string {
	return match e.mode {
		'event' { 'on change' }
		'mixed' { 'on change and every ${e.cycle_ms} ms' }
		else { 'every ${e.cycle_ms} ms' }
	}
}

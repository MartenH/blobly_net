module main

import cyclerule
import blobly.transport

// GHeld is what a group keeps of its rows once they leave the trace ring: its last two accepted
// frames and the cycle measured over all of them. The grouped view is built from the ring's
// rows, which on a busy bus are the last fraction of a second, so without it a message sent
// less often than that had a row only while one of its frames happened to be in the ring —
// rows came and went and the rows below them moved.
struct GHeld {
mut:
	count int // accepted frames kept in last and prev: 1 or 2
	cyc   cyclerule.Window
	last  TraceRow
	prev  TraceRow
}

// retire_locked keeps what the grouped view needs of a row leaving the ring. A refused frame
// was never on the wire, and leaves its group as it was (GAgg.take's rule). Caller holds app.mu.
fn (mut app App) retire_locked(r TraceRow) {
	if r.refused {
		return
	}
	k := r.gkey()
	mut h := app.gheld[k] or { GHeld{} }
	new_run := h.count > 0 && (h.last.run != r.run || h.last.imported != r.imported)
	h.cyc = cyclerule.step(h.cyc, r.t_ms, new_run)
	if h.count > 0 {
		h.prev = h.last
	}
	h.last = r
	h.count = if h.count > 0 { 2 } else { 1 }
	app.gheld[k] = h
}

// held_wanted is whether a grouped view is drawn this frame, the one reader of the held rows.
fn (app &App) held_wanted() bool {
	return (app.show_trace && app.trace_grouped)
		|| (app.show_ftrace && app.trace_grouped2 && app.fwatch.len > 0)
}

// snap_held_locked copies the held rows into the frame's snapshot, each group's oldest first
// and every one marked with its group's cycle measurement (TraceRow.held), into buffers the GUI
// thread keeps. Caller holds app.mu.
fn (mut app App) snap_held_locked() {
	app.snap_held.clear()
	app.snap_hcyc.clear()
	if !app.held_wanted() {
		return
	}
	for _, h in app.gheld {
		app.snap_hcyc << h.cyc
		mark := app.snap_hcyc.len
		if h.count > 1 {
			app.snap_held << TraceRow{
				...h.prev
				held: mark
			}
		}
		app.snap_held << TraceRow{
			...h.last
			held: mark
		}
	}
}

// own_held_locked makes the held rows of a recording's trimmed part (import_log) their own:
// their payloads, views of the recording until now, copied, and each group's newest frame named
// as a pushed row is. `gates` and `keys` are the import's reading and wire key per recorded bus.
// Caller holds app.mu.
fn (mut app App) own_held_locked(gates map[string]string, keys map[string]string) {
	for _, mut h in app.gheld {
		h.prev = TraceRow{
			...h.prev
			data: h.prev.data.clone()
		}
		data := h.last.data.clone()
		mut name, mut reading := h.last.name, h.last.reading
		if !h.last.tp {
			f := transport.CanFrame{
				id:       h.last.id
				extended: h.last.ext
				fd:       h.last.fd
				brs:      h.last.brs
				rtr:      h.last.rtr
				data:     data
			}
			name, reading = app.j1939_frame_locked(gates[h.last.ch] or { '' }, keys[h.last.ch] or {
				''
			}, f, app.lookup_name_on(h.last.wire, f.id, f.extended))
		}
		h.last = TraceRow{
			...h.last
			data:    data
			name:    name
			reading: reading
		}
	}
}

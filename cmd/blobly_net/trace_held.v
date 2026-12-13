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
	mut at := app.gheld_at[k] or { -1 }
	if at < 0 {
		at = app.gheld.len
		app.gheld_at[k] = at
		app.gheld << GHeld{}
	}
	mut h := &app.gheld[at]
	new_run := h.count > 0 && (h.last.run != r.run || h.last.imported != r.imported)
	h.cyc = cyclerule.step(h.cyc, r.t_ms, new_run)
	if h.count > 0 {
		h.prev = h.last
	}
	h.last = r
	h.count = if h.count > 0 { 2 } else { 1 }
}

// held_wanted is whether the held rows are read this frame: by a grouped view, or by the Signals
// panel for a selection whose frames may all have left the ring.
fn (app &App) held_wanted() bool {
	return (app.show_trace && app.trace_grouped)
		|| (app.show_ftrace && app.trace_grouped2 && app.fwatch.len > 0)
		|| (app.show_signals && app.sel_id >= 0)
}

// snap_held_locked takes the held groups into the frame's snapshot: one copy into a buffer the GUI
// thread keeps, shallow like the ring's. Caller holds app.mu.
fn (mut app App) snap_held_locked() {
	app.snap_gheld.clear()
	if app.held_wanted() {
		app.snap_gheld << app.gheld
	}
}

// held_rows builds the frame's held rows from its snapshot of the groups, each group's oldest
// first and every one marked with its group's cycle measurement (TraceRow.held). GUI thread.
fn (mut app App) held_rows() {
	app.snap_held.clear()
	app.snap_hcyc.clear()
	for h in app.snap_gheld {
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
// their payloads, views of the recording until now, copied, and their frames named as a pushed
// row is. `gates` and `keys` are the import's reading and wire key per recorded bus.
// Caller holds app.mu.
fn (mut app App) own_held_locked(gates map[string]string, keys map[string]string) {
	for mut h in app.gheld {
		h.last = app.owned_row_locked(h.last, gates, keys)
		if h.count > 1 {
			h.prev = app.owned_row_locked(h.prev, gates, keys)
		}
	}
}

// owned_row_locked is held import row `r` with its payload copied and, for a frame, named as a
// pushed row is (a rejoined message was named when it was retired).
fn (mut app App) owned_row_locked(r TraceRow, gates map[string]string, keys map[string]string) TraceRow {
	data := r.data.clone()
	if r.tp {
		return TraceRow{
			...r
			data: data
		}
	}
	f := transport.CanFrame{
		id:       r.id
		extended: r.ext
		fd:       r.fd
		brs:      r.brs
		rtr:      r.rtr
		data:     data
	}
	name, reading := app.j1939_frame_locked(gates[r.ch] or { '' }, keys[r.ch] or { '' }, f,
		app.lookup_name_on(r.wire, f.id, f.extended))
	return TraceRow{
		...r
		data:    data
		name:    name
		reading: reading
	}
}

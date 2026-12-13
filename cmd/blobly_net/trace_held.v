module main

import cyclerule

// GHeld is what a group keeps of its rows once they leave the trace ring: its last two accepted
// frames, the cycle measured over all of them, and whether a frame refused since the last of them
// left. The grouped view is built from the ring's rows, which on a busy bus are the last fraction
// of a second, so without it a message sent less often than that had a row only while one of its
// frames happened to be in the ring — rows came and went and the rows below them moved.
struct GHeld {
mut:
	count   int // accepted frames kept in last and prev: 0 (refused ones only, last the newest), 1 or 2
	cyc     cyclerule.Window
	cyc_was cyclerule.Window // cyc before `last` was measured, for a refusal of it that comes late
	refused bool
	last    TraceRow
	prev    TraceRow
}

// HeldMeta is what a held group brings to its rows in the grouped view (TraceRow.held).
struct HeldMeta {
	cyc     cyclerule.Window
	refused bool
}

// retire_locked keeps what the grouped view needs of a row leaving the ring. A refused frame
// was never on the wire: it marks the group and leaves its frames and cycle as they were
// (GAgg.take's rule). Caller holds app.mu.
fn (mut app App) retire_locked(r TraceRow) {
	k := r.gkey()
	mut at := app.gheld_at[k] or { -1 }
	if at < 0 {
		at = app.gheld.len
		app.gheld_at[k] = at
		app.gheld << GHeld{}
	}
	mut h := &app.gheld[at]
	if r.refused {
		h.refused = true
		if h.count == 0 {
			h.last = r
		}
		return
	}
	new_run := h.count > 0 && (h.last.run != r.run || h.last.imported != r.imported)
	h.cyc_was = h.cyc
	h.cyc = cyclerule.step(h.cyc, r.t_ms, new_run)
	if h.count > 1 {
		app.gheld_seq.delete(h.prev.seq)
	}
	if h.count > 0 {
		h.prev = h.last
	}
	h.last = r
	h.count = if h.count > 0 { 2 } else { 1 }
	h.refused = false
	app.gheld_seq[r.seq] = at
}

// held_mark_locked gives a verdict that came after its row left the ring to the held row: no
// echo, or the driver's refusal, which marks the group and takes the frame out of what it holds —
// out of its cycle too where it is the newest (an older one stays measured). Caller holds app.mu.
fn (mut app App) held_mark_locked(seq u64, refused bool) {
	at := app.gheld_seq[seq] or { return }
	mut h := &app.gheld[at]
	if refused {
		h.refused = true
		app.gheld_seq.delete(seq)
		if h.last.seq == seq {
			h.cyc = h.cyc_was
			h.cyc_was = cyclerule.Window{}
			if h.count > 1 {
				h.last = h.prev
				h.prev = TraceRow{}
				h.count = 1
			} else {
				// the group's only frame: shown as the refused frame it was
				h.last.refused = true
				h.count = 0
			}
		} else if h.count > 1 && h.prev.seq == seq {
			h.prev = TraceRow{}
			h.count = 1
		}
	} else if h.last.seq == seq {
		h.last.missed = true
	} else if h.count > 1 && h.prev.seq == seq {
		h.prev.missed = true
	}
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
// first and every one marked with its group's HeldMeta (TraceRow.held). GUI thread.
fn (mut app App) held_rows() {
	app.snap_held.clear()
	app.snap_hmeta.clear()
	for h in app.snap_gheld {
		app.snap_hmeta << HeldMeta{
			cyc:     h.cyc
			refused: h.refused
		}
		mark := app.snap_hmeta.len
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
// row is, by their database name and the J1939 reading they were retired with. Caller holds
// app.mu.
fn (mut app App) own_held_locked() {
	for mut h in app.gheld {
		h.last = app.owned_row_locked(h.last)
		if h.count > 1 {
			h.prev = app.owned_row_locked(h.prev)
		}
	}
}

fn (app &App) owned_row_locked(r TraceRow) TraceRow {
	if r.tp {
		// a rejoined message was named when it was retired
		return TraceRow{
			...r
			data: r.data.clone()
		}
	}
	return TraceRow{
		...r
		data: r.data.clone()
		name: j1939_join(app.lookup_name_on(r.wire, r.id, r.ext), r.reading)
	}
}

module main

import cyclerule
import tracecolor

// What each group of the grouped trace keeps of its rows once they leave the ring
// (cyclerule.Held): the grouped view is built from the ring's rows, which on a busy bus are the
// last fraction of a second, so without it a message sent less often than that had a row only
// while one of its frames happened to be in the ring — rows came and went and the rows below
// them moved.

// HeldMeta is what a held group brings to its rows in the grouped view (TraceRow.held), beside
// its byte changes (App.snap_gchg, at the same place).
struct HeldMeta {
	cyc cyclerule.Window
}

// retire_locked hands a row leaving the ring to its group's held frames. Caller holds app.mu.
fn (mut app App) retire_locked(r TraceRow) {
	k := r.gkey()
	mut at := app.gheld_at[k] or { -1 }
	if at < 0 {
		at = app.gheld.len
		app.gheld_at[k] = at
		app.gheld << cyclerule.Held[TraceRow]{}
		app.gheld_chg << tracecolor.Changes{}
		app.gheld_chg_was << tracecolor.Changes{}
	}
	if !r.refused {
		h := app.gheld[at]
		fresh := h.n == 0 || h.last.run != r.run || h.last.imported != r.imported
		app.gheld_chg_was[at] = app.gheld_chg[at]
		app.gheld_chg[at].note(h.last.data, r.data, r.t_ms, fresh)
	}
	if gone := app.gheld[at].retire(r) {
		app.gheld_seq.delete(gone)
	}
	if !r.refused {
		app.gheld_seq[r.seq] = at
	}
}

// held_mark_locked gives a verdict that came after its row left the ring to the held row: no
// echo, or the driver's refusal. Caller holds app.mu.
fn (mut app App) held_mark_locked(seq u64, refused bool) {
	at := app.gheld_seq[seq] or { return }
	// the newest refused: its byte changes go with it (an older one's stay, which only a highlight shows)
	if refused && app.gheld[at].n > 0 && app.gheld[at].last.seq == seq {
		app.gheld_chg[at] = app.gheld_chg_was[at]
	}
	if gone := app.gheld[at].mark(seq, refused) {
		app.gheld_seq.delete(gone)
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
	app.snap_gchg.clear()
	app.held_taken = app.held_wanted()
	if app.held_taken {
		app.snap_gheld << app.gheld
		app.snap_gchg << app.gheld_chg
	}
}

// held_rows builds the frame's held rows from its snapshot of the groups, each group's oldest
// first and every one marked with its group's HeldMeta (TraceRow.held). GUI thread.
fn (mut app App) held_rows() {
	app.snap_held.clear()
	app.snap_hmeta.clear()
	for h in app.snap_gheld {
		app.snap_hmeta << HeldMeta{
			cyc: h.cyc
		}
		mark := app.snap_hmeta.len
		if h.n > 1 {
			app.snap_held << TraceRow{
				...h.prev
				held: mark
			}
		}
		if h.n > 0 {
			app.snap_held << TraceRow{
				...h.last
				held: mark
			}
		}
		if h.refused {
			app.snap_held << TraceRow{
				...h.refused_row
				held: mark
			}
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
		h.prev = app.owned_row_locked(h.prev)
		h.before = app.owned_row_locked(h.before)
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

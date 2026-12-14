module main

import tracecolor
import vgui

// bus_index is a bus's place in app.bus_order: by its row's name, else — a recording's row names
// its interface — by the row on that interface.
fn (app &App) bus_index(ch string) ?int {
	if i := bus_place(app.bus_order, ch) {
		return i
	}
	if ch != '' {
		for c in app.snap_chans {
			if c.kind.traced() && (c.iface == ch || c.address == ch) {
				return bus_place(app.bus_order, c.name)
			}
		}
	}
	return none
}

fn bus_place(order []string, name string) ?int {
	for i, n in order {
		if n == name {
			return i
		}
	}
	return none
}

// bus_hue is a bus's colour (app.bus_cols), none for a bus not known.
fn (app &App) bus_hue(ch string) ?u32 {
	i := app.bus_index(ch)?
	return if i < app.bus_cols.len { app.bus_cols[i] } else { none }
}

// own_color is project row `idx`'s own colour, 0 where it states none.
fn (app &App) own_color(idx int) u32 {
	if idx >= 0 && idx < app.proj.channels.len {
		if rgb := app.proj.channels[idx].color {
			return tracecolor.from_rgb(rgb)
		}
	}
	return 0
}

// bus_swatch draws a bus's colour at the cursor, an empty square where it has none; `framed`
// sizes it to a button beside it.
fn (app &App) bus_swatch(ch string, framed bool) {
	if col := app.bus_hue(ch) {
		vgui.swatch(col, true, framed)
	} else {
		vgui.swatch(vgui.style_color(.text_dim), false, framed)
	}
}

// bus_cell is a table cell holding a bus's swatch and its name.
fn (app &App) bus_cell(ch string) {
	vgui.table_next_col()
	app.bus_swatch(ch, false)
	vgui.text(one_line(ch))
}

// origin_wash tints the current row when we sent it.
fn origin_wash(origin string) {
	who := if origin == org_tx {
		tracecolor.Sender.tester
	} else if origin == org_tx_sim {
		tracecolor.Sender.sim
	} else {
		tracecolor.Sender.bus
	}
	if col := tracecolor.wash(who) {
		vgui.table_row_bg(col)
	}
}

// TraceClock is what the grouped view's change highlight fades against (tracecolor.now): whether
// the capture is live, its clock, and the newest row on each clock.
struct TraceClock {
	live            bool
	clock_ms        f64
	newest_live     f64
	newest_imported f64
}

// trace_clock is the fade clock over the capture `rows`: their newest row on each clock.
fn (app &App) trace_clock(rows []TraceRow, held []TraceRow) TraceClock {
	mut newest_live := f64(0)
	mut newest_imported := f64(0)
	for part in [rows, held] {
		for r in part {
			if r.imported {
				if r.t_ms > newest_imported {
					newest_imported = r.t_ms
				}
			} else if r.t_ms > newest_live {
				newest_live = r.t_ms
			}
		}
	}
	return TraceClock{
		live:            app.running && !app.paused
		clock_ms:        app.since_ms()
		newest_live:     newest_live
		newest_imported: newest_imported
	}
}

fn (t TraceClock) now(imported bool) f64 {
	return tracecolor.now(t.live, imported, t.clock_ms, t.newest_live, t.newest_imported)
}

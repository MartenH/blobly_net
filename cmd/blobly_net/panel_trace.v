module main

import cyclerule
import tracecolor
import blobly.transport
import blobly.candb
import blobly.j1939
import vgui
import blobly.lin
import watchrule

// trace_capture_chips renders the latched capture states — recording destination, and the
// viewing-a-recording banner with its NON-destructive exit. Shared by both trace panels: the
// filter panel shows the same rows, so it must say the same things about them.
fn trace_capture_chips(mut app App) {
	if app.recording {
		// the destination, while it still matters — a capture that only names its file in a
		// toast after the fact is a capture nobody could point a colleague at
		vgui.text_colored(230, 120, 120, '● REC ${app.rec_path}')
	}
	if app.viewing_rec != '' {
		// The rows are a file, and the capture is PAUSED (load_recording did both). The exit
		// resumes the live view without clearing: Clear sits right above for the full reset,
		// and wiring this exit to clear_trace made a view toggle silently zero the session's
		// counters and telemetry history mid-run.
		vgui.text_colored(230, 170, 70, 'viewing recording: ${app.viewing_rec} (capture paused)')
		vgui.same_line()
		if vgui.small_button('resume live##unrec') {
			app.toggle_pause() // unpausing IS leaving the file view — see toggle_pause
		}
	}
}

// toggle_pause flips the capture intake under the lock the readers hold: rx workers evaluate
// `!app.paused` inside app.mu, and an unlocked write from the GUI thread was a data race that
// could defer a Pause press arbitrarily on a hot bus.
//
// EVERY unpause leaves the file view. There is no state where the capture runs and the trace
// legitimately shows a recording — a file does not play — so a generic Resume that cleared only
// `paused` let live frames pour back into the imported ring while the chip still named the
// file. One transition, used by the Trace button, the toolbar chip and 'resume live' alike;
// which button the user found must not decide what state they land in (codex #128 r1).
fn (mut app App) toggle_pause() {
	app.mu.lock()
	app.paused = !app.paused
	if !app.paused {
		app.viewing_rec = ''
	}
	app.mu.unlock()
}

fn draw_trace(mut app App, held []TraceRow, rows []TraceRow, gcount map[string]u64, rx u64) {
	vis, op := vgui.begin_closable('Trace', app.show_trace)
	app.show_trace = op
	if !vis {
		vgui.end()
		return
	}
	if vgui.small_button(if app.trace_grouped { 'View: grouped' } else { 'View: all' }) {
		app.trace_grouped = !app.trace_grouped
	}
	vgui.same_line()
	// J1939 is a READING the operator chooses, not a fact the app infers: a 29-bit id alone
	// does not say what protocol it belongs to (UDS on 29-bit ids is PDU1-shaped). Three
	// states, because a bool has no value spare for "follow the databases": auto reads each
	// wire as its own databases declare, on and off override every wire. Written under the
	// lock the RX loops read it under, like `paused`; the cached name cells carry the old
	// reading and go with it.
	gate_label := match app.j1939_override {
		.follow { 'J1939: auto' }
		.on { 'J1939: on' }
		.off { 'J1939: off' }
	}

	if vgui.small_button(gate_label) {
		next := match app.j1939_override {
			.follow { J1939Gate.on }
			.on { J1939Gate.off }
			.off { J1939Gate.follow }
		}

		app.mu.lock()
		app.j1939_override = next
		// EVERYTHING the reading built goes with it, now and not at the next frame: the listener
		// (a session that spanned an off interval would complete out of nothing), the directory
		// (a claim missed while off would leave a stale name), the cached cells (codex on #329).
		app.j1939_labels = map[string]&LabelCache{}
		app.j1939_undecoded = map[string]bool{}
		app.j1939_obs = map[string]&J1939Obs{}
		app.j1939_nodes = map[string]j1939.Directory{}
		reload := app.viewing_rec_path
		viewing := app.viewing_rec != ''
		app.mu.unlock()
		// A LOADED RECORDING IS RE-IMPORTED under the new reading: its rows were stamped and its
		// transport-protocol messages rejoined at import, so on a static file the override would
		// otherwise apply only if chosen BEFORE loading (codex on #329). Live rows keep what they
		// were stamped with; the next frames wear the new reading.
		if viewing && reload != '' {
			app.load_recording(reload)
		}
	}
	vgui.same_line()
	vgui.help_marker("Read 29-bit ids as PGN and source address (in the name column), rejoin transport-protocol messages (BAM, RTS/CTS) into rows of their own (flags: TP) and follow address claims, so a source address gets its node's name. auto: per wire, on where one of its databases declares J1939 (VFrameFormat); on / off override every wire until the next project load. Read-only — nothing is answered or claimed.")
	vgui.same_line()
	vgui.text('RX ${rx} · ${vgui.fps():.0}fps')
	vgui.same_line()
	vgui.set_next_item_width(200)
	vgui.input_text('filter', mut app.trace_filter_buf)
	vgui.same_line()
	// The capture controls live with the capture (the toolbar carries a chip while one of
	// these states is LATCHED, since this window is closable — see draw_toolbar).
	if vgui.small_button(if app.paused { 'Resume' } else { 'Pause' }) {
		app.toggle_pause()
	}
	vgui.same_line()
	if vgui.small_button('Clear') {
		app.clear_trace()
	}
	vgui.same_line()
	if vgui.small_button(if app.recording { 'Stop Rec' } else { 'Record' }) {
		app.toggle_record()
	}
	// The row-position of this button must not depend on capture state: the chips below get
	// their own rows, so a click aimed here can never land on a button that appeared under it.
	if app.sel_id >= 0 {
		vgui.same_line()
		sid := u32(app.sel_id)
		sext := app.sel_ext
		if vgui.small_button('+ Add ${idstr(sid, sext)} to filter') {
			app.add_fwatch(sid, sext)
		}
	}
	trace_capture_chips(mut app)
	if app.chans.len > 1 {
		app.trace_bus = app.bus_chips(app.chans, app.trace_bus, 't')
	}
	brows := app.filter_bus(rows, app.trace_bus)
	filt := vgui.buf_str(app.trace_filter_buf).to_lower()
	if app.trace_grouped {
		vgui.separator_text('by id (click to expand · click row to select · x = NOT SENT, driver refused · ! = no echo)')
		draw_trace_grouped(mut app, app.filter_bus(held, app.trace_bus), brows, gcount, filt, mut app.gview)
	} else {
		vgui.separator_text('frames (newest first)')
		app.draw_trace_all('trace9', brows, filt)
	}
	vgui.end()
}

// draw_ftrace is the "Trace (filter)" watch list: it shows ONLY the frames you've added
// (via "+ Add to filter" in the Trace panel, or "+" in Symbols), over the same buffer.
fn draw_ftrace(mut app App, held []TraceRow, rows []TraceRow, gcount map[string]u64) {
	vis, op := vgui.begin_closable('Trace (filter)', app.show_ftrace)
	app.show_ftrace = op
	if !vis {
		vgui.end()
		return
	}
	if vgui.small_button(if app.trace_grouped2 { 'View: grouped' } else { 'View: all' }) {
		app.trace_grouped2 = !app.trace_grouped2
	}
	vgui.same_line()
	vgui.set_next_item_width(180)
	vgui.input_text('find', mut app.trace_filter2_buf)
	vgui.same_line()
	if vgui.small_button('Clear watch') {
		app.fwatch = []
	}
	// watched-frame chips (click one to remove it from the list)
	if app.fwatch.len == 0 {
		vgui.text_dim('empty — select a frame in Trace and click "+ Add to filter", or "+" in Symbols')
	} else {
		vgui.text('watching:')
		for f in app.fwatch {
			nm := app.lookup_name(f.id, f.ext)
			vgui.same_line()
			if vgui.small_button('${idstr(f.id, f.ext)} ${nm} x##fw${f.id}_${f.ext}') {
				app.remove_fwatch(f.id, f.ext)
			}
		}
	}
	if app.chans.len > 1 {
		app.ftrace_bus = app.bus_chips(app.chans, app.ftrace_bus, 'f')
	}
	vgui.separator()
	if app.fwatch.len == 0 {
		vgui.end()
		return
	}
	trace_capture_chips(mut app)
	// restrict to watched frames + optional bus, then apply the optional text find
	// a CAN frame (`it.can()`) as well as the watch: the filter's identity is (id, ext) with no kind, so a
	// SOME/IP message id that happens to equal a watched CAN id would otherwise be pulled into
	// this view — and from here into Signals and Graphics, which decode whatever they find.
	// Gating the grouped row's menu (where this started) covered making a watch, not matching
	// one; a row can be watched by an id that was added from a real CAN frame.
	frows := app.filter_bus(rows.filter(it.can() && app.is_fwatched(it.id, it.ext)),
		app.ftrace_bus)
	filt := vgui.buf_str(app.trace_filter2_buf).to_lower()
	if app.trace_grouped2 {
		fheld := app.filter_bus(held.filter(it.can() && app.is_fwatched(it.id, it.ext)),
			app.ftrace_bus)
		draw_trace_grouped(mut app, fheld, frows, gcount, filt, mut app.fgview)
	} else {
		app.draw_trace_all('ftrace9', frows, filt)
	}
	vgui.end()
}

// bus_chips renders "show: [All] [bus…]" toggle-chips from the configured buses (labelled
// network/name when a network label is set, each after its colour) and returns the selected bus
// name ('' = all). `key` disambiguates the two Trace panels' widget ids.
fn (app &App) bus_chips(chans []Chan, cur string, key string) string {
	mut sel := cur
	vgui.text('show:')
	vgui.same_line()
	if vgui.toggle_button('All##bc${key}', cur == '', 0) {
		sel = ''
	}
	for c in chans {
		label := if c.network != '' { '${c.network}/${c.name}' } else { c.name }
		vgui.same_line()
		app.bus_swatch(c.name, true)
		if vgui.toggle_button('${label}##bc${key}_${c.name}', cur == c.name, 0) {
			sel = if cur == c.name { '' } else { c.name }
		}
	}
	return sel
}

// filter_bus keeps only rows on the selected bus (by configured name); '' = all. Live rows
// carry the bus name in `ch`, but rows from a loaded recording carry the log interface string
// (e.g. `vcan0`) instead of the bus name (e.g. `CAN0`), so also match the selected bus's
// iface/address — otherwise a chip would filter every imported row out.
fn (app &App) filter_bus(rows []TraceRow, bus string) []TraceRow {
	if bus == '' {
		return rows
	}
	mut aliases := [bus]
	for c in app.chans {
		if c.name == bus {
			if c.iface != '' && c.iface !in aliases {
				aliases << c.iface
			}
			if c.address != '' && c.address !in aliases {
				aliases << c.address
			}
		}
	}
	return rows.filter(it.ch in aliases)
}

// Allocation-free spellings for the cells every group row draws on every repaint: a payload
// byte and a payload length. Built once. A '${b:02X}' per byte was eight strings per row per
// frame, at hundreds of group rows thirty times a second (#299's follow-up).
const hex2 = build_hex2()
const small_dec = build_small_dec()

fn build_hex2() []string {
	mut a := []string{cap: 256}
	for i in 0 .. 256 {
		a << '${i:02X}'
	}
	return a
}

fn build_small_dec() []string {
	mut a := []string{cap: 65}
	for i in 0 .. 65 {
		a << '${i}'
	}
	return a
}

fn len_str(n int) string {
	if n >= 0 && n < small_dec.len {
		return small_dec[n]
	}
	return '${n}'
}

// GLabel is what a group row's tree label and context-menu id were formatted from, kept with
// the result: both are pure functions of the group's identity and its name-with-verdict, and
// formatting them per group per repaint was most of what the grouped view still allocated.
struct GLabel {
	name  string
	label string
	ctx   string
}

fn idstr(id u32, ext bool) string {
	return if ext { '0x${id:08X}' } else { '0x${id:03X}' }
}

// How many payload bytes a trace cell shows before it says how many more there are. A frame is
// at most 64 bytes and is always shown whole; a rejoined J1939 transport-protocol message is up
// to 1785, and a row that wide is a table nobody can read (and, in the grouped view, 1785 text
// widgets per repaint for one row). The filter searches the same bytes the cell shows, and the
// grouped view highlights a change in any of them (tracecolor.Changes).
const trace_data_shown = tracecolor.width

// hex_shown is hex() over the first trace_data_shown bytes, saying what it left out.
fn hex_shown(b []u8) string {
	if b.len <= trace_data_shown {
		return hex(b)
	}
	return '${hex(b[..trace_data_shown])} … +${b.len - trace_data_shown} bytes'
}

// idstr_row renders the row's id AS ITS KIND reads it: a SOME/IP message id is a service and a
// method, which is how a dissector, the standard and blobly_emb's config all spell it, and
// rendering it as one 32-bit number invites reading it as a CAN id.
fn idstr_row(id u32, ext bool, someip bool, is_lin bool) string {
	if is_lin {
		return if id <= 0x3F { 'LIN 0x${id:02X}' } else { 'LIN —' }
	}
	if someip {
		return '0x${u16(id >> 16):04X}:${u16(id):04X}'
	}
	return idstr(id, ext)
}

// kind_mark labels a frame whose KIND is not classic CAN. A 64-byte payload is obvious from the
// data column, but an FD frame carrying eight bytes or fewer looks exactly like a classic one,
// and BRS never shows at all — so the trace would claim a frame that was never on the bus.
// Empty for classic, which is the overwhelming majority and needs no decoration.
// flags_str is the FLAGS column: the frame kinds that are invisible from the payload alone.
// EXT is deliberately absent — the 8-digit id already shows it, and a column repeating a
// neighbouring column teaches the reader to skip both. (This absorbed kind_mark, whose leading
// space existed only for the data-cell suffix the flags column replaced.)
fn flags_str(r TraceRow) string {
	if r.lin {
		return r.lin_flags
	}
	if r.rtr {
		return 'RTR'
	}
	if r.tp || r.ctp == .whole {
		return 'TP' // a message rejoined from its transport frames (J1939 or CAN TP), not a frame
	}
	if !r.fd {
		return ''
	}
	mut m := 'FD'
	if r.brs {
		m += '-BRS'
	}
	if r.esi {
		m += '-ESI' // the transmitter was error-passive: the reason this bit is kept at all
	}
	return m
}

// The idx and t (s) cells appear in both trace views; one implementation, so the two views
// cannot drift into showing the same frame with different numbers. idx is the row's FROZEN
// per-measurement number (see TraceRow.idx — frozen at push, so no draw-time base is needed
// and a mid-frame reset cannot wrap it); t is seconds at fixed six decimals — the decimals
// are real since the clock behind t_ms went monotonic-ns, and %f keeps trailing zeros so the
// column does not go ragged.
fn trace_idx_t_cells(r TraceRow) {
	vgui.table_cell('${r.idx}')
	vgui.table_cell('${r.t_ms / 1000.0:.6f}')
}

// trace_pass: case-insensitive substring match over id / name / ch / dir / data.
// origin_filter_of is the origin a trace filter selects on its own, '' where it searches the row.
fn origin_filter_of(filt string) string {
	return match filt {
		's', 'sim' {
			org_tx_sim
		}
		else {
			if filt in [org_tx, org_tx_sim, org_rep, org_rx].map(it.to_lower()) { filt } else { '' }
		}
	}
}

fn trace_pass(r &TraceRow, filt string) bool {
	if filt == '' {
		return true
	}
	// the violation is searchable, so "!crc" in the filter box shows only bad frames — the
	// gesture someone reaches for the moment they suspect one
	// An origin on its own means the ORIGIN FIELD, not a substring of everything: a message
	// called BusStatus or a channel named SimBus would otherwise satisfy "bus" and "sim" for
	// every row, while the docs promise those two show only the real ECU and only the
	// simulation. Anything else searches the row as before.
	// `tx-s` is awkward to type, so `s` and `sim` reach the simulation too; `tx`, `rx` and `rep`
	// are already short. An alias only ever selects an origin — it never widens the search.
	origin_filter := origin_filter_of(filt)

	if origin_filter != '' {
		return r.origin.to_lower() == origin_filter.to_lower()
	}
	// The payload as the table SHOWS it (hex_shown): a rejoined J1939 message is up to 1785
	// bytes, and formatting all of them for every row on every repaint while a filter is typed
	// is the per-repaint allocation #299 removed, 28 times over.
	hay :=
		'${idstr_row(r.id, r.ext, r.someip, r.lin)} ${r.name} ${r.ch} ${r.origin}${origin_mark(r)} ${flags_str(r)} ${hex_shown(r.data)} ${r.e2e}'.to_lower()
	return hay.contains(filt)
}

// loaded_dbs_for returns the CURRENT in-memory database for each of these paths — the edited
// copy where the editor has unsaved changes, skipping any path no longer loaded.
fn (app &App) loaded_dbs_for(paths []string) []candb.Database {
	mut out := []candb.Database{}
	for p in paths {
		i := app.dbs_paths.index(p)
		if i >= 0 && i < app.dbs.len {
			out << app.dbs[i]
		}
	}
	return out
}

// trace_name_cell is the name column, with any end-to-end verdict appended.
//
// Shared by the flat and GROUPED views because grouped is the default: a violation rendered
// only in the flat table is invisible unless the user happens to switch modes, which is the
// same as not reporting it.
fn trace_name_cell(r TraceRow) string {
	return trace_name_refused(r, r.refused)
}

// trace_name_refused takes the refusal as ITS OWN input because the grouped view aggregates
// it: the mark cell already ORs refusal across the group, and text driven by the newest row
// alone went wrong both ways — a group whose old rows were refused showed the bare mark (the
// exact thing the comment below forbids), and a group whose newest row was refused claimed
// NOT SENT for 200 frames that went out fine (self-review). Mark and text now share one
// source per view.
fn trace_name_refused(r TraceRow, refused bool) string {
	// On a J1939 wire `name` already carries the reading after the database's name —
	// `EEC1  PGN 0xF004 SA 0x00 Engine` — stamped at push (TraceRow.tp's comment), so this
	// stays allocation-free for the common row and the grouped view's label cache holds.
	base := if r.e2e == '' { r.name } else { '${r.name}  ${r.e2e}' }
	// NOT SENT rides the name cell like a violation does: it is rare, the origin column is
	// too narrow to spell it, and a mark alone ('x') must never be the only statement that
	// nothing reached the wire
	return if refused { '${base}  NOT SENT — driver refused' } else { base }
}

// verdict_mark is the ONE mark ladder — flat rows and grouped aggregates render through it,
// or a wording change updates one view and not the other.
fn verdict_mark(refused bool, missed bool) string {
	if refused {
		return ' x'
	}
	return if missed { '!' } else { '' }
}

fn (app &App) draw_trace_all(id string, rows []TraceRow, filt string) {
	// see gtrace12 below: a changed default width needs a changed table id, or imgui.ini wins
	if vgui.table_begin(id + '3', 9) {
		// Column order follows the layout every CAN tool's summary view has taught people to
		// read: index and time lead, then where (ch) and what (id/name), then the frame's shape.
		vgui.table_setup_col('idx', 60)
		// SECONDS, six decimals. The old `t (ms)` at one decimal quantised a 1 kHz bus to rows
		// that all read alike; the clock behind t_ms is ns-resolution now, so the decimals are
		// real, and seconds is the unit candump readers already think in.
		vgui.table_setup_col('t (s)', 100)
		vgui.table_setup_col('ch', 66) // its colour and its name
		vgui.table_setup_col('id', 82)
		// 235, not 150: the widest real reading is an ADDRESSED group's, `PGN 0xEA00 DA 0x03
		// SA 0x00`, and the old width cut it
		// mid-address — losing the SENDER, which is the thing the reading exists to show, and
		// which the trace cannot otherwise tell you. Found by a headless screenshot of the
		// demo capture, not by a test. A longer DBC message name fits better too; the column
		// is draggable from here either way.
		vgui.table_setup_col('name', 235)
		vgui.table_setup_col('origin', 64)
		vgui.table_setup_col('len', 34)
		vgui.table_setup_col('flags', 58)
		vgui.table_setup_col('data', 0) // stretch
		vgui.table_freeze_top()
		vgui.table_headers()
		// the rows shown, newest first: the newest trace_flat_rows that pass the filter
		mut at := [trace_flat_rows]int{}
		mut n := 0
		for i := rows.len - 1; i >= 0 && n < trace_flat_rows; i-- {
			if trace_pass(&rows[i], filt) {
				at[n] = i
				n++
			}
		}
		// only those in view are drawn
		mut clip := vgui.Clipper.new(n)
		for clip.step() {
			for k in clip.start() .. clip.end() {
				app.draw_flat_row(&rows[at[k]])
			}
		}
		clip.free()
		vgui.table_end()
	}
}

// trace_flat_rows is how many rows the flat trace shows.
const trace_flat_rows = 300

// draw_flat_row draws one row of the flat trace.
fn (app &App) draw_flat_row(r &TraceRow) {
	vgui.table_row()
	origin_wash(r.origin)
	trace_idx_t_cells(r)
	app.bus_cell(r.ch)
	vgui.table_cell(idstr_row(r.id, r.ext, r.someip, r.lin))
	// A violation is appended to the NAME rather than given a column: it is rare, and
	// a permanently-empty column costs width on every row for the frames that are fine.
	vgui.table_cell(one_line(trace_name_cell(r)))
	origin_cell(r.origin, origin_mark(r))
	vgui.table_cell(len_str(r.full_len()))
	vgui.table_cell(flags_str(r))
	// the FD/BRS suffix moved out of this cell into the flags column — payload only here
	// Two different "more than is shown" cases meet here: a row whose PAYLOAD was
	// cut at push (`truncated`, a large SOME/IP message) and a row whose payload is
	// whole but too wide to draw (`hex_shown`, a rejoined J1939 message up to 1785
	// bytes). The first states the bytes the row does not HAVE, the second the bytes
	// the cell does not SHOW.
	vgui.table_cell(if r.rtr {
		''
	} else if r.truncated() {
		'${hex_shown(r.data)} … +${r.full_len() - r.data.len}'
	} else {
		hex_shown(r.data)
	})
}

// can is whether the group is of CAN frames (TraceRow.can).
fn (g GAgg) can() bool {
	return !g.someip && !g.lin
}

// GSlot is a group's place in app.ggroups as the view's repaint `pass` found it.
struct GSlot {
	pass u64
	gi   int
}

struct GAgg {
mut:
	origin string
	ch     string
	bus    int // ch's place in the project's buses (App.bus_index), max_int for none
	id     u32
	ext    bool
	someip bool // the row's kind, carried so the CAN consumers below can refuse it
	lin    bool // a LIN group (TraceRow.lin), for the same reason
	// The group's key, so the comparator can be TOTAL: everything above it in that function
	// gives the reader an order, and this decides what is merely distinct.
	key string
	someip_type  u8 // its message type: part of the group identity, so part of the order
	someip_iface u8 // its interface version, for the same reason
	someip_proto u8 // and its protocol version: an invalid one must not merge into valid traffic
	someip_from  string // its producer: two instances of one service are two rows
	someip_bad_fixed bool // its header broke a fixed-field rule; must not merge with valid ones
	fd     bool
	brs    bool
	rtr    bool
	tp     bool   // a rejoined J1939 transport-protocol message, not a frame — in the key, so here
	wire   string // a TP group's wire — in its key, so here
	count  int
	// The `cycle (ms)` measurement: the accepted frames it averages over, at most
	// cyclerule.max_count of them, carried on from the group's held rows (cyclerule.Held) — and not
	// across a silence: cyclerule restarts it at the run boundary (a row's seq against
	// trace_run_base) and at a gap out of proportion to the cadence, because the ring survives
	// a Stop and a window spanning the stopped gap read a 10 Hz message at hundreds of ms for a
	// long while after.
	cyc cyclerule.Window
	// Any frame in this group that never reached the wire. Taken across the whole group, not
	// from `last`: the newest row is the one whose echo window has had least time to close, so
	// reading the flag off it would hide every miss but the stalest.
	missed  bool
	refused bool
	last    TraceRow // newest frame of this group, in the ring or held
	prev_data []u8   // the payload of the frame before `last` (empty if only one seen) — for byte-delta dim
	chg     int      // its change times' place in App.gchg — the data column's highlight
}

// take adds row `r` to the group, and the bytes it changed to `chg`; where every row of the group
// is shown (`whole`: no filter, or an origin), a held row brings the group's cycle measurement
// (`meta`) and byte changes (`hchg`) with it — under a text filter the held rows are measured as
// the ring's are, one by one.
fn (mut g GAgg) take(r &TraceRow, mut chg tracecolor.Changes, meta []HeldMeta, hchg []tracecolor.Changes, whole bool) {
	if r.missed {
		g.missed = true
	}
	if r.refused {
		g.refused = true
		// a group nothing of was accepted shows its newest refusal
		if g.count == 0 {
			g.last = *r
		}
		// the verdict folds in, the METRICS do not: a refused frame was never on the
		// wire, and counting it into count/cycle showed a bus-off group still cycling
		// while the header said TX 0 (codex #143 r2). last/prev stay too — the
		// newest-data cells must show what the wire carried, not what it refused.
		return
	}
	if g.count > 0 {
		g.prev_data = g.last.data // slide the previous-frame window forward
	}
	// only ACCEPTED frames feed the cycle (the refused ones returned above): a group
	// whose oldest retained row was refused otherwise carried the whole bus-off interval
	// in its span, overstating the cycle long after recovery (codex #143 r3)
	new_run := g.count > 0 && (g.last.run != r.run || g.last.imported != r.imported)
	g.cyc = if r.held > 0 && whole {
		meta[r.held - 1].cyc
	} else {
		cyclerule.step(g.cyc, r.t_ms, new_run)
	}
	if r.held > 0 && whole {
		chg = hchg[r.held - 1]
	} else {
		chg.note(g.last.data, r.data, r.t_ms, g.count == 0 || new_run)
	}
	g.count++
	g.last = *r
}

// gkey is the stable per-group identity used for both the grouped-view rows and the
// persistent all-time frame count (App.gcount). Keep in sync with draw_trace_grouped.
// gkey is the grouped view's identity. Length-prefixed: a
// channel name may contain '|', and a key two different channels can produce merges their rows
// — with a count that silently adds them together, the very thing this column exists to stop.
// fd/brs belong here for the same reason ext does (#90: a CAN-FD frame and a classic frame with
// one id are two messages), and rtr for the same reason again — a remote REQUEST and its data
// response ride one CAN id BY DESIGN, and merging them fed the `cycle (ms)` column intervals from
// two interleaved streams. ESI is deliberately absent, here AND in the echo identity — see
// TraceRow.esi. This list must move in step with wiretap.frame_key (blobly/wiretap), which
// keys the SAME frame-kind distinction for echo claiming: the two agreeing is what keeps the
// origin column and the grouped rows describing one world. gkey lagged it on rtr for a release.
//
// ONE formatter, addressed through the values that already carry the fields — seven positional
// arguments (four adjacent bools) at seven call sites is the transposition trap the compiler
// cannot catch, and a mismatch between a gcount writer and the lookup is silently absorbed by
// its window-count fallback.
fn gkey_fmt(origin string, ch string, id u32, ext bool, fd bool, brs bool, rtr bool, tp bool, wire string, da int) string {
	// `tp` is in the key because a rejoined transport-protocol message and a single frame can
	// share an id — a node may send a short form of the same PGN — and one group holding both
	// would show a 1785-byte payload's delta against an 8-byte one. And a TP group is keyed by
	// its WIRE too, since two channels of one name on two wires may define the PGN two ways
	// and the group decodes through its newest row's wire (codex on #329). A frame's group too
	// since #330: it decodes through its wire's databases, and a click on it selects that
	// wire for the Signals panel, so one group must not hold two wires' rows. ESCAPED, because
	// the key is also an ImGui id and an unplaced recorded bus's wire starts with a NUL.
	w := watchrule.id_safe(wire)
	if tp {
		// AND THE DESTINATION: a connection-mode transfer of a PDU2 group goes to one node and
		// its composed identifier has no field for that, so two of them from one sender to
		// different receivers were one group (codex).
		return '${origin}|${ch.len}:${ch}|${id}|${ext}|${fd}|${brs}|${rtr}|${tp}|${w}|${da}'
	}
	return '${origin}|${ch.len}:${ch}|${id}|${ext}|${fd}|${brs}|${rtr}|${tp}|${w}'
}

// gkey_someip: a SOME/IP message's group identity. Prefixed so it can never collide with a CAN
// group of the same number on the same channel — the kind is part of the identity, not a
// decoration on it.
// gkey_someip: a SOME/IP message's group identity. Prefixed so it can never collide with a CAN
// group of the same number, and keyed on the MESSAGE TYPE as well as the id — a REQUEST and its
// RESPONSE share a service and method, so a key without the type collapsed an RPC exchange into
// one row whose count, cycle time and byte-change highlighting treated a question and its answer
// as repetitions of one message.
// `from` is in the key because two instances of one service are two producers; `bad_fixed` is,
// because an invalid header must not be merged into valid traffic and then relabelled by it —
// the grouped view takes its name from the newest row of a group, so an anomaly that shares a
// key with valid messages is announced and then silently unannounced.
fn gkey_someip(ch string, id u32, msg_type u8, iface_version u8, proto_version u8, from string, bad_fixed bool) string {
	return 'S|${org_rx}|${ch.len}:${ch}|${id}|${msg_type}|${iface_version}|${proto_version}|${from}|${bad_fixed}'
}

// gkey: the row's own group identity.
fn (r &TraceRow) gkey() string {
	if r.someip && r.key.len == 0 {
		return gkey_someip(r.ch, r.id, r.someip_type, r.someip_iface, r.someip_proto, r.someip_from,
			r.someip_bad_fixed)
	}
	if r.key.len > 0 {
		return r.key
	}
	k := gkey_fmt(r.origin, r.ch, r.id, r.ext, r.fd, r.brs, r.rtr, r.tp, r.wire, r.tp_da)
	return if r.ctp == .whole { ctp_whole_key(k) } else { k }
}

// gkey_lin: a LIN frame's group identity — prefixed like SOME/IP's so it never meets a CAN group
// of the same number, and keyed on lin.key_suffix (an errored frame, a wakeup, a sleep), so a
// checksum error is a row of its own beside the good frames.
fn gkey_lin(origin string, ch string, id u32, suffix string) string {
	return 'lin|${origin}|${ch.len}:${ch}|${id}|${suffix}'
}

// gkey_frame: the producer-side identity, for the paths that count a frame without holding
// its TraceRow (the push sites' gcount writes, and an import's trimmed fast path).
fn gkey_frame(origin string, ch string, wire string, f transport.CanFrame) string {
	return gkey_fmt(origin, ch, f.id, f.extended, f.fd, f.brs, f.rtr, false, wire, -1)
}

// origin_mark renders the wire verdict for a frame we emitted. Two distinct failures, two
// distinct marks, because they call for different fixes: ' x NOT SENT' — the DRIVER refused
// it, nothing went on the line (dead adapter, bus-off, FD on a classic port); '!' — the
// driver took it but the echo window closed with nothing coming back (no ACK from any other
// node, wrong bitrate, swapped CANH/CANL, or a down link). The legend above the table
// carries both.
fn origin_mark(r TraceRow) string {
	return verdict_mark(r.refused, r.missed)
}

// origin_cell paints the verdict: a failed emission renders red — the mark carries the
// meaning (color alone is not the message), the color makes it impossible to skim past.
fn origin_cell(origin string, mark string) {
	if mark == '' {
		vgui.table_cell(origin)
		return
	}
	vgui.table_next_col()
	vgui.text_colored(230, 80, 80, '${origin}${mark}')
}

// grouped: one collapsible row per (dir, ch, id), expand to decode its latest signals.
// Rows are sorted by a STABLE key (id, dir, then the bus in the project's order) so they never
// jump as the ring trims —
// the order is fixed by identity, not by which frame arrived most recently.
// gtrace10's column indices, for the sub-rows that address columns absolutely. Keep in step
// with the table_setup_col list directly below — these two lines and that list are the ONE
// place the grouped view's geometry lives.
const gcol_name = 3
const gcol_data = 7

fn draw_trace_grouped(mut app App, held []TraceRow, rows []TraceRow, gcount map[string]u64, filt string, mut view GView) {
	// The groups are app.ggroups, cleared and refilled, each found by its key in view.idx and
	// added to in place. idx keeps its keys from repaint to repaint, each entry stamped with
	// the repaint that set it: a set on a key the map holds copies no string, where refilling a
	// cleared map copied every group's key (~76 KB a repaint at 1638 groups). Emptied once it
	// holds far more keys than the view had groups.
	view.pass++
	if view.idx.len > 4 * view.ngroups + 1024 {
		view.idx.clear()
	}
	app.ggroups.clear()
	app.gchg.clear()
	// The run boundary is row IDENTITY, not a stamp: every row carries the measurement it
	// was pushed into (TraceRow.run — the base Start, Clear and Load each move, frozen at
	// push, because the live base remembers only the newest boundary and a group silent
	// across two Starts has rows from three measurements in the ring), and a group's first
	// row of a new measurement starts the cycle window over. And a CLOCK boundary: a Resume
	// without a Start appends live rows, on the app's clock, behind a recording's rows on the
	// file's, in the same measurement — so a row also says which clock it is on
	// (TraceRow.imported). Stamps alone can say neither (codex on #266, four rounds).
	// whether the filter passes a group's rows all or none — an origin is part of the group key
	whole := filt == '' || origin_filter_of(filt) != ''
	// the held rows first: each group's are older than any of its rows in the ring
	for pass in 0 .. 2 {
		part := if pass == 0 { held } else { rows }
		for ri in 0 .. part.len {
			r := &part[ri]
			if !trace_pass(r, filt) {
				continue
			}
			// Grouping by ORIGIN as well as id means our simulated 0x120 and a real ECU's 0x120 are
			// two rows, not one row with a count that quietly adds them together.
			k := r.gkey()
			slot := view.idx[k] or { GSlot{} }
			mut gi := if slot.pass == view.pass { slot.gi } else { -1 }
			if gi < 0 {
				gi = app.ggroups.len
				view.idx[k] = GSlot{
					pass: view.pass
					gi:   gi
				}
				app.ggroups << GAgg{
					key:    k // the map key, not a second gkey() call: the comparator leans on them being one string
					origin: r.origin
					ch:     r.ch
					bus:    app.bus_index(r.ch) or { max_int }
					id:     r.id
					ext:         r.ext
					someip:       r.someip
					lin:          r.lin
					someip_type:  r.someip_type
					someip_iface:     r.someip_iface
					someip_proto:     r.someip_proto
					someip_from:      r.someip_from
					someip_bad_fixed: r.someip_bad_fixed
					fd:     r.fd
					brs:    r.brs
					rtr:    r.rtr
					tp:     r.tp
					wire:   r.wire
					last:   *r
					chg:    gi
				}
				app.gchg << tracecolor.Changes{}
			}
			app.ggroups[gi].take(r, mut app.gchg[gi], app.snap_hmeta, app.snap_gchg, whole)
		}
	}
	view.ngroups = app.ggroups.len
	// of the whole capture, not of the rows shown: a filter must not change how old a change is
	clock := app.trace_clock(app.snap_rows, app.snap_held)
	// the groups' places, sorted, not the groups: V's sort is a merge sort through a scratch copy
	// of the array, and a group carries its newest row — a copy of every group per repaint
	app.gorder.clear()
	for i in 0 .. app.ggroups.len {
		app.gorder << &app.ggroups[i]
	}
	app.gorder.sort_with_compare(fn (pa &&GAgg, pb &&GAgg) int {
		a := *pa
		b := *pb
		if a.id != b.id {
			return if a.id < b.id { -1 } else { 1 }
		}
		if a.origin != b.origin {
			return if a.origin < b.origin { -1 } else { 1 }
		}
		// the buses in the order the project lists them, not their names as text
		if a.bus != b.bus {
			return if a.bus < b.bus { -1 } else { 1 }
		}
		if a.ch != b.ch {
			return if a.ch < b.ch { -1 } else { 1 }
		}
		// The comparator has to separate everything the GROUP KEY separates — and it had
		// silently violated its own rule for a while: ext was in the key from the start and
		// absent here, so a standard-id and an extended-id group sharing one raw id value
		// reshuffled as the ring trimmed. Classic sorts before FD, and FD before FD-BRS.
		if a.ext != b.ext {
			return if !a.ext { -1 } else { 1 }
		}
		if a.fd != b.fd {
			return if !a.fd { -1 } else { 1 }
		}
		if a.brs != b.brs {
			return if !a.brs { -1 } else { 1 }
		}
		// data before request — any DETERMINISTIC order mirroring the key works; this one keeps
		// the payload-carrying row (the one most readers scan for) first
		if a.rtr != b.rtr {
			return if !a.rtr { -1 } else { 1 }
		}
		// The KIND, last and for the same reason as the rest: it is part of the group key, so two
		// groups that differ only by it are distinct rows, and a comparator that called them
		// equal would let them swap places between redraws (the groups come from a map).
		if a.someip != b.someip {
			return if !a.someip { -1 } else { 1 }
		}
		if a.lin != b.lin {
			return if !a.lin { -1 } else { 1 }
		}
		// the frame before the message rejoined from frames like it (a node may send one PGN
		// both short and over TP) — in the key since #171, so here
		if a.tp != b.tp {
			return if !a.tp { -1 } else { 1 }
		}
		if a.wire != b.wire {
			return if a.wire < b.wire { -1 } else { 1 }
		}
		// and the message type, for the same reason: it is part of the key, so two groups that
		// differ only by it are distinct rows and must not compare equal.
		if a.someip_type != b.someip_type {
			return if a.someip_type < b.someip_type { -1 } else { 1 }
		}
		if a.someip_iface != b.someip_iface {
			return if a.someip_iface < b.someip_iface { -1 } else { 1 }
		}
		if a.someip_proto != b.someip_proto {
			return if a.someip_proto < b.someip_proto { -1 } else { 1 }
		}
		if a.someip_from != b.someip_from {
			return if a.someip_from < b.someip_from { -1 } else { 1 }
		}
		if a.someip_bad_fixed != b.someip_bad_fixed {
			return if !a.someip_bad_fixed { -1 } else { 1 }
		}
		// AND THE KEY ITSELF, AFTER EVERYTHING ELSE. Every test above orders the groups the way
		// a reader wants to see them, numerically and by field; this one only makes the
		// comparator TOTAL, because distinct groups have distinct keys by construction. Written
		// as a list of fields alone it fell behind the key twice — `ext` once, and now a
		// rejoined transfer's receiver (`tp_da`) — and each time two groups compared equal and
		// their rows swapped between redraws, since the aggregates come from a map. LAST, or it
		// would return before the ordering above it could run and sort those groups by the
		// decimal text inside the key. A field still belongs above for ORDER; it no longer has
		// to be there for correctness.
		if a.key != b.key {
			return if a.key < b.key { -1 } else { 1 }
		}
		return 0
	})
	// gtrace12, not gtrace11: ImGui persists column widths per TABLE ID, so a build that has
	// run before restores the widths saved under the old one and ignores the new default — a
	// widened column stays narrow for exactly the users who already have the narrow one
	// (codex). A new id starts clean; the old entry is orphaned, not misapplied.
	mut fading := false
	text := vgui.style_color(.text)
	dim := vgui.style_color(.text_dim)
	if vgui.table_begin('gtrace12', 10) {
		// idx and t lead, as in the chronological view and in every summary view readers come
		// from; the tree (expand) widget rides on the id/name column, wherever that column is.
		// (Table id carries the column count: imgui persists per-column widths BY INDEX under
		// the id, so reusing 'gtrace' would drape the 5-column layout's saved widths over
		// these 10 columns. A new id starts clean; the old entry is orphaned, not misapplied.)
		vgui.table_setup_col('idx', 60)
		vgui.table_setup_col('t (s)', 100)
		vgui.table_setup_col('ch', 66) // its colour and its name
		vgui.table_setup_col('id / name', 345) // see the flat view's `name`: a J1939 reading is longer
		vgui.table_setup_col('origin', 64)
		vgui.table_setup_col('len', 34)
		vgui.table_setup_col('flags', 58)
		vgui.table_setup_col('data', 0)
		vgui.table_setup_col('count', 60)
		// `cycle (ms)`, parenthesised like the `t (s)` column two tables up — one unit
		// convention across the trace.
		vgui.table_setup_col('cycle (ms)', 78)
		vgui.table_freeze_top()
		vgui.table_headers()
		// the view's lines: each group's row, then its signals' while it is open
		app.gfirst.clear()
		mut lines := 0
		for g in app.gorder {
			app.gfirst << lines
			lines++
			if view.open[g.key] or { false } {
				lines += app.group_sub_count(g)
			}
		}
		// only the lines in view are drawn, and the line whose menu is open: a menu whose line
		// is not drawn closes
		mut clip := vgui.Clipper.new(lines)
		if l := app.menu_line(view) {
			clip.include(l)
		}
		view.menu = ''
		for clip.step() {
			mut l := clip.start()
			mut at := line_group(app.gfirst, l)
			for l < clip.end() && at < app.gorder.len {
				g := app.gorder[at]
				first := app.gfirst[at]
				next := if at + 1 < app.gorder.len { app.gfirst[at + 1] } else { lines }
				if l == first {
					if app.draw_group_row(g, gcount, clock, text, dim, mut view) {
						fading = true
					}
					l++
				}
				to := if next < clip.end() { next } else { clip.end() }
				if l < to {
					app.draw_group_subs(g, l - first - 1, to - first - 1, mut view)
					l = to
				}
				at++
			}
		}
		clip.free()
		vgui.table_end()
	}
	// a highlight fading on the live clock is redrawn as it fades, not at the idle rate
	if fading {
		vgui.keep_busy()
	}
}

// draw_group_row draws a group's own line; true while a byte of it is fading on the live clock.
fn (mut app App) draw_group_row(g &GAgg, gcount map[string]u64, clock TraceClock, text u32, dim u32, mut view GView) bool {
	mut fading := false
	r := g.last
	// ONE key per rendered group. g.last carries the group's identity by construction
	// (it is a member), and three separately spelled 7-argument calls per row is how a
	// transposed pair forks the tree id from the count lookup with no error anywhere.
	k := r.gkey()
	vgui.table_row()
	origin_wash(g.origin)
	// idx and t are the NEWEST frame's — the same one the data column shows — so the
	// row reads as one frame plus its history, not as fields from different frames.
	trace_idx_t_cells(r)
	app.bus_cell(g.ch)
	vgui.table_next_col()
	// ### keys the tree id on identity only, so the live label / sort don't reset it.
	name_now := trace_name_refused(r, g.refused)
	mut lb := app.glabels[k] or { GLabel{} }
	if lb.label.len == 0 || lb.name != name_now {
		lb = GLabel{
			name:  name_now
			label: '${idstr_row(g.id, g.ext, g.someip, g.lin)}  ${one_line(name_now)}###${k}'
			ctx:   'rowctx##${k}'
		}
		app.glabels[k] = lb
	}
	if vgui.tree_node_table(lb.label, view.open[k] or { false }) {
		view.open[k] = true
	} else if k in view.open {
		view.open.delete(k)
	}
	// clicking a row selects that frame (drives Signals/Graphics + "Add to filter").
	// NOT a SOME/IP row: `sel_id`/`sel_ext` are a CAN arbitration id and feed the Send
	// panel, so selecting a service:method there would offer to transmit it as a 29-bit
	// CAN frame on whatever bus Send is pointed at.
	if vgui.is_item_clicked() && g.can() {
		app.sel_id = int(g.id)
		app.sel_ext = g.ext
		app.sel_tp = r.tp
		app.sel_wire = r.wire
		app.sel_da = r.tp_da
		app.sel_db = -1
	}
	// right-click a row → context menu (plot its signals / add to filter). Both entries
	// are CAN-only for the same reason: the lookup goes to the loaded DBCs, so a SOME/IP
	// id that happens to equal an extended CAN id would offer to decode a service
	// payload with that frame's signal layout; and the filter is keyed on the CAN
	// identity, so watching one would also match the CAN frame.
	if g.can() && vgui.begin_popup_context_item(lb.ctx) {
		view.menu = g.key
		view.menu_sig = ''
		// group_message, not find_message: a rejoined J1939 message is looked up by its
		// PGN against the databases on ITS OWN wire.
		if m := app.group_message(r) {
			if vgui.menu_item('Add all signals to Graphics') {
				for s in if r.has_payload() { m.active_signals(r.data) } else { m.signals } {
					app.add_watch(g.id, g.ext, r.tp, r.wire, r.tp_da, s.name)
				}
				app.show_graphics = true
			}
		}
		if vgui.menu_item('Add to Trace (filter)') {
			app.add_fwatch(g.id, g.ext)
		}
		vgui.end_popup()
	}
	origin_cell(g.origin, verdict_mark(g.refused, g.missed))
	vgui.table_cell(len_str(r.full_len()))
	vgui.table_cell(flags_str(r))
	// data column: dim bytes that match the PREVIOUS frame of this group, normal for
	// ones that changed (conventional change highlight). Compared against the actual prior
	// frame in the trace buffer — not the last-rendered payload — so the delta is correct
	// regardless of repaint timing (a byte that flips and flips back between repaints still
	// shows against the real previous frame). Over that, a byte that changed in the last
	// second is in the change colour, fading out (tracecolor).
	vgui.table_next_col()
	// payload only: the flags column carries RTR and the FD/BRS kind now, and an RTR
	// frame has no payload to show
	if !r.rtr {
		prev := g.prev_data
		now := clock.now(r.imported)
		chg := &app.gchg[g.chg]
		// a recording's rows fade against a clock that stands still
		animated := clock.live && !r.imported
		for i, b in r.data {
			if i > 0 {
				vgui.same_line()
			}
			if i >= trace_data_shown {
				// a rejoined transport-protocol message: the rest is in the flat view's
				// cell (truncated the same way) and in the signals below
				vgui.text_dim('… +${r.data.len - trace_data_shown} bytes')
				break
			}
			tok := hex2[b]
			base := if i >= prev.len || prev[i] != b { text } else { dim }
			wt := chg.weight(i, now)
			if wt > 0 && animated {
				fading = true
			}
			vgui.text_in(tracecolor.mix(base, tracecolor.change, wt), tok)
		}
		// THE SAME MARKER THE CHRONOLOGICAL VIEW SHOWS, and this is the DEFAULT view:
		// without it the bytes read as the whole message, and the missing tail is only
		// inferable by comparing them against the len column by hand.
		if r.truncated() {
			vgui.same_line()
			vgui.text_dim('… +${r.full_len() - r.data.len}')
		}
	}
	// all-time total (survives the ring trim); fall back to the window count.
	total := gcount[k] or { u64(g.count) }
	vgui.table_cell('${total}')
	// Cycle time over the frames the window holds (cyclerule): the span they cover
	// divided by the n-1 intervals in it. Two frames minimum — a single frame has no
	// interval, and inventing one from "now" would show a cycle for a message that may
	// never come again.
	//
	// In MILLISECONDS, the unit CAN is specified in: a DBC states GenMsgCycleTime in
	// ms, so this column is read against that number. It was fps until #150 — the
	// same measurement inverted, but one decimal of fps is ~1 ms of cycle at 10 Hz and
	// ~100 ms at 1 Hz, so the resolution collapsed exactly where most body and
	// diagnostic traffic sits. Two PCAN channels on ONE bus reading `10` and `9.9`
	// (#149) looked like the channels disagreeing when it was only that rounding.
	//
	// AVERAGED over the window, not the last interval alone. A single-interval delta
	// is the obvious reading of "time since the previous frame" and is the wrong one
	// here: it is noisy, and while the timestamps are host arrival stamps (#149) it
	// would largely display our own poll jitter rather than the bus's cadence.
	if cm := cyclerule.cycle_ms(g.cyc) {
		vgui.table_cell('${cm:.1}')
	} else {
		vgui.table_cell('-')
	}
	return fading
}

// group_sub_count is how many lines an open group's signals take (draw_group_subs).
fn (app &App) group_sub_count(g &GAgg) int {
	r := g.last
	mut n := 0
	if m := app.group_message_kind(r, !g.can()) {
		n += m.active_signals(if r.has_payload() { r.data } else { []u8{} }).len
	}
	if g.lin {
		n += if r.lin_flags.contains('!') { 1 } else { lin_signals(r).len }
	}
	if g.someip {
		n += event_lines(r).len
	}
	return n
}

// draw_group_subs draws the lines from .. to of an open group's signals, as group_sub_count counts
// them; a line past what they hold is drawn empty, a line high, so the view's lines keep their places.
fn (mut app App) draw_group_subs(g &GAgg, from int, to int, mut view GView) {
	r := g.last
	mut j := 0
	// an expanded RTR group decodes nothing: its newest frame has no payload, only a DLC
	// placeholder (see TraceRow.has_payload); a SOME/IP group's layout is the system model's, below
	if m := app.group_message_kind(r, !g.can()) {
		for s in m.active_signals(if r.has_payload() { r.data } else { []u8{} }) {
			if j >= to {
				return
			}
			j++
			if j - 1 < from {
				continue
			}
			lbl := s.label(r.data)
			extra := if lbl != '' { ' (${lbl})' } else { '' }
			unit := if s.unit != '' { ' ${s.unit}' } else { '' }
			vgui.table_row()
			// absolute columns: the name in the id/name column, the value in the data column
			vgui.table_set_col(gcol_name)
			// a selectable spans the cell, so the whole row is a right-click target; scoped by
			// the group and the signal, since two open groups may share a signal name
			vgui.push_id_text(g.key)
			vgui.push_id_text(s.name)
			vgui.selectable('    ${one_line(s.name)}##sigrow', false)
			if vgui.begin_popup_context_item('sigctx') {
				view.menu = g.key
				view.menu_sig = s.name
				if vgui.menu_item('Add ${s.name} to Graphics') {
					app.add_watch(g.id, g.ext, r.tp, r.wire, r.tp_da, s.name)
					app.show_graphics = true
				}
				vgui.end_popup()
			}
			vgui.pop_id()
			vgui.pop_id()
			vgui.table_set_col(gcol_data)
			vgui.text(one_line('${s.physical(r.data):.3}${unit}${extra}'))
		}
	}
	// a LIN frame decodes through its bus's LDF
	if g.lin {
		if r.lin_flags.contains('!') {
			if j >= from && j < to {
				vgui.table_row()
				vgui.table_set_col(gcol_name)
				vgui.text_dim(one_line('not decoded: the frame has errors (${r.lin_flags})'))
			}
			j++
		} else {
			for sv in lin_signals(r) {
				if j >= to {
					return
				}
				j++
				if j - 1 < from {
					continue
				}
				vgui.table_row()
				vgui.table_set_col(gcol_name)
				vgui.text(one_line(sv.name))
				vgui.table_set_col(gcol_data)
				vgui.text(one_line(lin.value_text(sv)))
			}
		}
	}
	// a SOME/IP event through the layout its system model gives it
	if g.someip {
		for l in event_lines(r) {
			if j >= to {
				return
			}
			j++
			if j - 1 < from {
				continue
			}
			vgui.table_row()
			vgui.table_set_col(gcol_name)
			if l.text == '' {
				vgui.text_dim(one_line(l.name))
				continue
			}
			vgui.text(one_line(l.name))
			vgui.table_set_col(gcol_data)
			vgui.text(one_line(l.text))
		}
	}
	for j < to {
		if j >= from {
			vgui.table_row()
			vgui.table_set_col(gcol_name)
			vgui.text('')
		}
		j++
	}
}

// line_group is the place of the group whose lines hold line l, from each group's first line.
// GView is what one grouped view keeps across frames: the groups shown open, by key — their
// signals are lines of the view; one per view, as ImGui keeps a tree node's state per window —
// and the line whose context menu is open, as its group's key and its signal's name ('' the
// group's own line).
struct GView {
mut:
	open     map[string]bool
	menu     string
	menu_sig string
	idx      map[string]GSlot // each group's place in app.ggroups, by key
	pass     u64              // moves each repaint; an idx entry of an earlier one is no group yet
	ngroups  int              // how many groups the last repaint found
}

// menu_line is the line of the view's open menu, while that line is still its own.
fn (app &App) menu_line(view GView) ?int {
	if view.menu == '' {
		return none
	}
	for at, g in app.gorder {
		if g.key != view.menu {
			continue
		}
		if view.menu_sig == '' {
			return app.gfirst[at]
		}
		if !(view.open[g.key] or { false }) {
			return none
		}
		// by name: a multiplexed message's signals move as its page changes
		r := g.last
		m := app.group_message_kind(r, !g.can()) or { return none }
		for j, s in m.active_signals(if r.has_payload() { r.data } else { []u8{} }) {
			if s.name == view.menu_sig {
				return app.gfirst[at] + 1 + j
			}
		}
		return none
	}
	return none
}

// one_line keeps a text on one line, as a clipped view's lines are of one height.
fn one_line(s string) string {
	return if s.contains_any('\r\n') { s.replace_each(['\r\n', ' ', '\n', ' ', '\r', ' ']) } else { s }
}

fn line_group(first []int, l int) int {
	mut lo := 0
	mut hi := first.len - 1
	for lo < hi {
		mid := (lo + hi + 1) / 2
		if first[mid] <= l {
			lo = mid
		} else {
			hi = mid - 1
		}
	}
	return lo
}

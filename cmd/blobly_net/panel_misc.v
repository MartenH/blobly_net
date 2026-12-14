module main

import os
import time
import blobly.project
import logfile
import blobly.transport
import watchrule
import vgui
import panerule
import blobly.uds

// examples lists the shipped projects for the File > Open Example menu.
const examples = [
	['Simulation demo (driver-free)', 'projects/sim-demo.blobnet'],
	['Restbus — 2x vcan (real ECU)', 'projects/restbus-2vcan.blobnet'],
	['Virtual bench (vcan0)', 'projects/demo.blobnet'],
	['Telemetry / Trace Chart (vcan0)', 'projects/trace-demo.blobnet'],
	['CPU-load sim (driver-free)', 'projects/cpuload-sim.blobnet'],
	['DoIP diagnostics', 'projects/doip-demo.blobnet'],
	['Replay demo', 'projects/replay-demo.blobnet'],
]

// draw_activity_bar is the VS Code-style vertical strip of panel toggles on the far left.
// Each button toggles a panel's visibility and is tinted when the panel is shown.
fn draw_activity_bar(mut app App) {
	// fixed dark strip (same in light + dark themes, like VS Code) with a tight inner
	// padding so the 3-char labels aren't clipped
	vgui.activity_style_push()
	vgui.push_window_padding(4 * app.prefs.ui_scale, 6 * app.prefs.ui_scale)
	vgui.child_wh('##activity', 60 * app.prefs.ui_scale, 0)
	vgui.push_frame_padding(4 * app.prefs.ui_scale, 6 * app.prefs.ui_scale)
	// Grouped into logical sections separated by a rule, alphabetical within each group:
	// setup · trace · filtered-trace (its own) · signal views · send · diagnostics · tools ·
	// blobly_emb target (LAST — those panels only work against a blobly_emb SUT, which is not
	// the common case; keeping them together stops them cluttering the generic CAN workflow).
	// --- setup ---
	if vgui.toggle_button('Bus', app.show_buses, -1) {
		app.show_buses = !app.show_buses
	}
	// One way in. This used to open a READ-ONLY summary sitting one click from
	// Buses ▸ "Configure…", which is the actual editor — two near-identical names, only one of
	// which could change anything.
	if vgui.toggle_button('Cfg', app.show_config, -1) {
		app.set_config_open(!app.show_config)
	}
	if vgui.toggle_button('Sim', app.show_sim, -1) {
		app.show_sim = !app.show_sim
	}
	if vgui.toggle_button('Sym', app.show_symbols, -1) {
		app.show_symbols = !app.show_symbols
	}
	vgui.separator()
	// --- trace ---
	if vgui.toggle_button('Trc', app.show_trace, -1) {
		app.show_trace = !app.show_trace
	}
	vgui.separator()
	// --- filtered trace (on its own) ---
	if vgui.toggle_button('FTr', app.show_ftrace, -1) {
		app.show_ftrace = !app.show_ftrace
	}
	vgui.separator()
	// --- signal views ---
	if vgui.toggle_button('Gfx', app.show_graphics, -1) {
		app.show_graphics = !app.show_graphics
	}
	if vgui.toggle_button('Sig', app.show_signals, -1) {
		app.show_signals = !app.show_signals
	}
	vgui.separator()
	// --- send ---
	if vgui.toggle_button('Gen', app.show_gen, -1) {
		app.show_gen = !app.show_gen
	}
	if vgui.toggle_button('Rep', app.show_replay, -1) {
		app.show_replay = !app.show_replay
	}
	vgui.set_item_tooltip('Replay — transport controls for running replay channels')
	vgui.separator()
	// --- diagnostics ---
	if vgui.toggle_button('Dia', app.show_diag, -1) {
		app.show_diag = !app.show_diag
	}
	if vgui.toggle_button('Dbc', app.show_dbc, -1) {
		app.show_dbc = !app.show_dbc
	}
	vgui.set_item_tooltip('DBC Editor')
	if vgui.toggle_button('Net', app.show_network, -1) {
		app.show_network = !app.show_network
	}
	vgui.separator()
	// --- tools --- (Help is in the menu bar, not here — it's an action, not a panel)
	if vgui.toggle_button('Log', app.show_log, -1) {
		app.show_log = !app.show_log
	}
	if vgui.toggle_button('Lua', app.show_script, -1) {
		app.show_script = !app.show_script
	}
	if vgui.toggle_button('Sta', app.show_stats, -1) {
		app.show_stats = !app.show_stats
	}
	// --- blobly_emb target --- these speak blobly_emb's own protocols (trace records +
	// manifest, the shell wire, the bootloader), so they are useless against an arbitrary
	// CAN bus: grouped last, and shown only when View ▸ "blobly_emb panels" asks for them.
	if app.prefs.emb_panels {
		draw_activity_emb(mut app)
	}
	vgui.pop_style_var(1) // frame padding
	vgui.child_end()
	vgui.pop_style_var(1) // window padding
	vgui.activity_style_pop()
}

// draw_activity_emb is the activity bar's blobly_emb group.
fn draw_activity_emb(mut app App) {
	vgui.separator()
	if vgui.toggle_button('Cht', app.show_tchart, -1) {
		app.show_tchart = !app.show_tchart
	}
	vgui.set_item_tooltip('Trace Chart — blobly_emb handler/thread swimlanes')
	if vgui.toggle_button('Fsh', app.show_flash, -1) {
		app.show_flash = !app.show_flash
	}
	vgui.set_item_tooltip('Flash — UDS download to a blobly_emb bootloader')
	if vgui.toggle_button('Shl', app.show_shell, -1) {
		app.show_shell = !app.show_shell
	}
	vgui.set_item_tooltip('Shell — console to a blobly_emb target over CAN')
	if vgui.toggle_button('Sys', app.show_sys, -1) {
		app.show_sys = !app.show_sys
	}
	vgui.set_item_tooltip('System viewer — blobly_emb system.toml / ecu.toml')
}

// set_emb_panels offers or withdraws the blobly_emb panels' buttons, remembered across runs. A
// panel open when they are withdrawn stays open until its X — a flash or a shell session in it
// may still be running.
fn (mut app App) set_emb_panels(on bool) {
	app.prefs.emb_panels = on
	app.prefs_dirty = true
	app.save_prefs(false)
}

fn draw_menubar(mut app App) {
	if vgui.menu_bar_begin() {
		draw_logo(app)
		if vgui.menu_begin('File') {
			if vgui.menu_item('New') {
				app.new_project()
			}
			if vgui.menu_item('Open...') {
				app.open_browser('open')
			}
			if vgui.menu_item_shortcut('Save', 'Ctrl+S') {
				// Asked for here, performed after the panels — see poll_shortcuts.
				app.save_requested = true
			}
			if vgui.menu_item('Save As...') {
				app.open_browser('saveas')
			}
			vgui.separator()
			if app.running {
				vgui.text_dim('Configure... (stop to edit)')
			} else if vgui.menu_item('Configure...') {
				app.show_config = true
				app.sync_cfg_bufs()
			}
			// A recording opens into the TRACE (REP rows) — viewing a capture, not replaying
			// it onto a bus (that is a replay channel, configured per project). It is a file
			// operation, so it lives with the file operations; it sat inside the Trace panel
			// as a bare path field + "Open", which read as some third kind of replay.
			if vgui.menu_item('Open Recording (.log/.mf4)...') {
				app.open_browser('recording')
			}
			if vgui.menu_begin('Open Example') {
				for ex in examples {
					if vgui.menu_item(ex[0]) {
						app.load_project(ex[1])
					}
				}
				vgui.menu_end()
			}
			if vgui.menu_item('Reload project') {
				if app.proj_path != '' {
					app.load_project(app.proj_path)
				}
			}
			vgui.separator()
			if vgui.menu_item('Exit') {
				vgui.quit()
			}
			vgui.menu_end()
		}
		if vgui.menu_begin('View') {
			// WHERE SOMEBODY LOOKS FOR IT. Docking is one of the more useful things about this
			// GUI and it is discoverable only by accident: nothing on screen says a panel's tab
			// is a handle (net#155). The tab hover is now loud enough to suggest it and the drop
			// preview explains the rest once a drag starts, but neither helps the user who has
			// not tried. A tooltip on the tab itself is not reachable -- ImGui draws a dock
			// node's tab bar internally, and we submit no item to hang one on -- so the sentence
			// goes in the menu that is already about arranging panels, one line above the way
			// back from a layout gone wrong.
			vgui.text_dim('drag a panel tab to move, dock or tear it out')
			vgui.separator()
			if vgui.menu_item('Reset Layout') {
				app.reset_layout()
			}
			vgui.separator()
			app.show_buses = vgui.menu_item_check('Buses', app.show_buses)
			app.show_sim = vgui.menu_item_check('Simulation', app.show_sim)
			app.show_symbols = vgui.menu_item_check('Symbols', app.show_symbols)
			// through the same helper: hiding it from HERE also skips draw_config's close-time
			// apply, and this path was missed when the activity-bar one was fixed
			cfg_on := vgui.menu_item_check('Configuration', app.show_config)
			if cfg_on != app.show_config {
				app.set_config_open(cfg_on)
			}
			app.show_trace = vgui.menu_item_check('Trace', app.show_trace)
			app.show_ftrace = vgui.menu_item_check('Trace (filter)', app.show_ftrace)
			app.show_signals = vgui.menu_item_check('Signals', app.show_signals)
			app.show_graphics = vgui.menu_item_check('Graphics', app.show_graphics)
			app.show_diag = vgui.menu_item_check('Diagnostics', app.show_diag)
			app.show_dbc = vgui.menu_item_check('DBC Editor', app.show_dbc)
			app.show_network = vgui.menu_item_check('Network', app.show_network)
			app.show_nm = vgui.menu_item_check('Network Management', app.show_nm)
			app.show_lin = vgui.menu_item_check('LIN', app.show_lin)
			app.show_gen = vgui.menu_item_check('Generators', app.show_gen)
			app.show_replay = vgui.menu_item_check('Replay', app.show_replay)
			app.show_script = vgui.menu_item_check('Script', app.show_script)
			app.show_stats = vgui.menu_item_check('Statistics', app.show_stats)
			app.show_perf = vgui.menu_item_check('Performance', app.show_perf)
			app.show_log = vgui.menu_item_check('Log', app.show_log)
			// panels that only work against a blobly_emb SUT — grouped so the generic
			// CAN workflow above stays uncluttered
			vgui.separator_text('blobly_emb target')
			emb := vgui.menu_item_check('blobly_emb panels', app.prefs.emb_panels)
			if emb != app.prefs.emb_panels {
				app.set_emb_panels(emb)
			}
			vgui.set_item_tooltip('Trace Chart, Flash, Shell and System: they speak a blobly_emb target\'s own protocols. Remembered across runs.')
			if app.prefs.emb_panels {
				app.show_tchart = vgui.menu_item_check('Trace Chart', app.show_tchart)
				app.show_flash = vgui.menu_item_check('Flash', app.show_flash)
				app.show_shell = vgui.menu_item_check('Shell', app.show_shell)
				app.show_sys = vgui.menu_item_check('System', app.show_sys)
			}
			vgui.menu_end()
		}
		if vgui.menu_begin('Settings') {
			vgui.separator_text('repaint cap')
			for f in [5, 10, 30, 60] {
				if vgui.menu_item('${f} fps') {
					app.wake_ms = i64(1000 / f)
				}
			}
			vgui.separator_text('UI scale')
			// 75 for small screens: the panels fight for room, and shrinking the UI is
			// cheaper than closing one.
			for s in [75, 100, 125, 150, 175] {
				if vgui.menu_item('${s}%') {
					app.apply_ui_scale(f32(s) / 100.0)
					app.prefs_dirty = true
					app.save_prefs(false) // remembered across runs (#306)
				}
			}
			vgui.separator()
			if vgui.menu_item('Preferences…') {
				app.open_prefs()
			}
			vgui.menu_end()
		}
		if vgui.menu_begin('Help') {
			if vgui.menu_item('Documentation (opens in browser)') {
				app.open_help_in_browser()
			}
			vgui.separator()
			// The session log (#258): where it is, and the short form for an issue.
			if vgui.menu_item('Open log folder') {
				os.open_uri(logfile.dir()) or { app.notify('cannot open ${logfile.dir()}: ${err}') }
			}
			if vgui.menu_item('Copy diagnostics') {
				text, n := app.diagnostics_text() // the count comes from under the same lock
				vgui.clipboard_set(text)
				app.notify('diagnostics copied — version, OS, project and the last ${n} Log lines')
			}
			vgui.menu_end()
		}
		vgui.menu_bar_end()
	}
}

// draw_toolbar is the button/status strip BELOW the menu bar (Start/Stop, live status, the
// latched capture states, and the theme switch at the right edge).
// `chans` is the frame's SNAPSHOT, cloned under app.mu with rx/txs — not app.chans. The RX
// workers write health, running, link_down and the cadence fields under that lock, so reading
// the live array here raced them for a verdict this strip then displays.
fn draw_toolbar(mut app App, rx u64, txs string, chans []Chan) {
	// breathing room below the menu bar + inset from the left edge (host has zero padding)
	vgui.indent_y(7 * app.prefs.ui_scale)
	vgui.indent_x(8 * app.prefs.ui_scale)
	// primary action — big and colour-coded (started/stopped a lot): green Start / red Stop
	bw := 110 * app.prefs.ui_scale
	bh := 40 * app.prefs.ui_scale
	if app.running {
		if vgui.button_big('Stop', 190, 70, 70, bw, bh) {
			app.stop()
			app.notify('stopped')
		}
	} else {
		if vgui.button_big('Start', 45, 150, 90, bw, bh) {
			app.start()
			if app.running { // start() refuses for several reasons, each said; not 'started' then (r27)
				app.notify('started')
			}
		}
	}
	vgui.same_line()
	if app.running {
		vgui.text_colored(90, 200, 120, 'running')
		// The busiest wire's load, so saturation is on the toolbar and not only in a panel
		// that may be closed — the same argument as the fault ladder's (#156).
		app.mu.lock()
		worst, measured := app.worst_bus_load_locked()
		app.mu.unlock()
		if measured {
			vgui.same_line()
			vgui.text_dim('load ${worst:.0f}%')
		}
	} else {
		vgui.text_colored(210, 120, 120, 'stopped')
	}
	// The controller's fault ladder, beside the thing it contradicts. It used to appear ONLY as
	// a four-character label in the Buses panel, which an operator watching the Trace never
	// sees: the bench pulled a connector, the adapter reported BUSHEAVY within half a second,
	// and the screen said "running" and nothing else (#156). A wire whose transmissions are not
	// reaching it is not a footnote in another window.
	if app.running {
		h, wire := worst_wire_health(chans)
		if transport.health_rank(h) > transport.health_rank(transport.BusHealth.ok) {
			r, g, b := health_chip_color(h)
			vgui.same_line()
			vgui.text_colored(r, g, b, '· ${wire} ${transport.health_name(h)}')
		}
		// A wire that has gone SILENT, which the ladder above cannot report: a listening
		// channel whose cable is pulled sees an idle bus, because CAN has no link detection.
		// This is the only statement of it an operator gets without reading the trace.
		qname, qms := app.quietest_wire(chans)
		if qms > 0 {
			// Dim, and phrased as the observation it is. The coloured chip above is the
			// driver reporting a real fault; this one is only "nothing has arrived lately",
			// which on an event-driven wire is perfectly normal (#159 review).
			vgui.same_line()
			vgui.text_dim('· ${qname} last RX ${qms / 1000:.0f}s')
		}
	}
	vgui.same_line()
	// Unsaved FILE-tab text counts as modified too. It lives in its own buffer, so without this
	// the toolbar read clean while an edit sat waiting in a closed window.
	dirtymark := if app.dirty || app.cfg_file.dirty { ' ●' } else { '' }
	vgui.text('· RX ${rx}  ${txs}  ·  ${app.proj_name}${dirtymark}   ')
	// The answer to Ctrl+S, where the eye is: the dot goes out and "saved" stands in for a few
	// seconds. The Log has the path; this is only the acknowledgement (#247).
	if app.saved_at > 0 && time.ticks() - app.saved_at < 3000 && !app.dirty && !app.cfg_file.dirty {
		vgui.same_line()
		// ASCII: the UI atlas carries no U+2713, and a missing-glyph box is not an
		// acknowledgement (codex round 5 on #250).
		vgui.text_colored(120, 200, 120, 'saved')
	}
	// The capture CONTROLS live in the Trace window; the toolbar shows the two capture states
	// that LATCH, and only while they are latched. The Trace window is closable, so without
	// this a recording or a pause could be running with zero visible evidence and no reachable
	// way out anywhere on screen.
	if app.recording {
		vgui.same_line()
		vgui.text_colored(230, 120, 120, '● REC')
		vgui.same_line()
		if vgui.small_button('Stop Rec##tb') {
			app.toggle_record()
		}
	}
	if app.paused {
		vgui.same_line()
		vgui.text_colored(230, 170, 70, 'paused')
		vgui.same_line()
		if vgui.small_button('Resume##tb') {
			app.toggle_pause()
		}
	}
	// the theme switch, at the window's right edge whatever the strip holds — where it flows
	// on after the status when the window is too narrow for both
	side := bh
	vgui.same_line()
	room := vgui.content_avail_w() - side - 8 * app.prefs.ui_scale
	if room > 0 {
		vgui.indent_x(room)
	}
	if vgui.theme_icon(app.dark, side) {
		app.dark = !app.dark
		vgui.set_theme(app.dark)
	}
	vgui.set_item_tooltip(if app.dark { 'Light theme' } else { 'Dark theme' })
	vgui.separator()
}

// draw_symbols is the Symbol Browser: a searchable tree of every DBC message and its
// signals (bit layout, scaling, unit, range).
fn draw_symbols(mut app App) {
	vis, op := vgui.begin_closable('Symbols', app.show_symbols)
	app.show_symbols = op
	if !vis {
		vgui.end()
		return
	}
	vgui.set_next_item_width(220)
	vgui.input_text('search', mut app.symbol_filter_buf)
	filt := vgui.buf_str(app.symbol_filter_buf).to_lower()
	vgui.separator_text('messages / signals')
	mut seen := map[u64]bool{}
	for db in app.dbs {
		for m in db.messages {
			key := (u64(m.id) << 1) | if m.ext { u64(1) } else { u64(0) }
			if key in seen {
				continue
			}
			seen[key] = true
			mut hit := filt == '' || m.name.to_lower().contains(filt)
				|| idstr(m.id, m.ext).to_lower().contains(filt)
			if !hit {
				for s in m.signals {
					if s.name.to_lower().contains(filt) {
						hit = true
						break
					}
				}
			}
			if !hit {
				continue
			}
			// "+flt" adds this message to the Trace (filter) watch list (idempotent)
			if vgui.small_button('+flt##fadd${m.id}_${m.ext}') {
				app.add_fwatch(m.id, m.ext)
			}
			vgui.same_line()
			hdr := '${idstr(m.id, m.ext)}  ${m.name}  (${m.signals.len} sig)###sym${m.id}_${m.ext}'
			if vgui.tree_node(hdr) {
				for s in m.signals {
					off := if s.offset != 0 { '+${s.offset}' } else { '' }
					unit := if s.unit != '' { ' ${s.unit}' } else { '' }
					vgui.text('    ${s.name}  [bit ${s.start_bit}:${s.length}]  ×${s.factor}${off}${unit}  [${s.minimum}..${s.maximum}]')
				}
				vgui.tree_pop()
			}
		}
	}
	vgui.end()
}

// selftest_config drives the Configuration editor's real methods headlessly (the widgets
// can't be clicked under WSLg) and asserts the written .blobnet round-trips. Gated by
// BLOBLY_SELFTEST_CONFIG; prints PASS/FAIL + the file, then main() returns.
fn selftest_config(mut app App) {
	tmp := os.join_path(os.temp_dir(), 'blobly_selftest.blobnet')
	os.rm(tmp) or {}
	// New → blank
	app.new_project()
	mut ok := selftest_check('new project has 0 buses', app.proj.channels.len == 0)
	// bus 0: a vcan monitor bus with a DBC
	app.add_bus()
	app.cfg_bufs[0].name_buf = mkbuf('CAN0', 48)
	app.cfg_bufs[0].network_buf = mkbuf('Powertrain', 48)
	app.cfg_bufs[0].address_buf = mkbuf('vcan0', 64)
	app.set_adapter(0, 'vcan')
	app.add_dbc(0, 'dbc/blobly_net.dbc')
	// bus 1: a DoIP endpoint
	app.add_bus()
	app.cfg_bufs[1].name_buf = mkbuf('Diag', 48)
	app.cfg_bufs[1].address_buf = mkbuf('127.0.0.1:13400', 64)
	app.set_adapter(1, 'doip')
	// Save As → write, then reload and verify the round-trip
	app.save_as(tmp)
	rp := project.load(tmp) or {
		println('SELFTEST_CONFIG: FAIL (reload: ${err})')
		return
	}
	ok = selftest_check('2 buses', rp.channels.len == 2) && ok
	if rp.channels.len == 2 {
		c0 := rp.channels[0]
		ok = selftest_check('c0 name CAN0', c0.name == 'CAN0') && ok
		ok = selftest_check('c0 network Powertrain', c0.network == 'Powertrain') && ok
		ok = selftest_check('c0 adapter vcan', c0.adapter == 'vcan') && ok
		ok = selftest_check('c0 address vcan0', c0.address == 'vcan0') && ok
		ok = selftest_check('c0 iface vcan0', c0.iface == 'vcan0') && ok
		// the reference is the file's from the SAVED project's directory (#440): what it is
		// spelled depends on where the temp directory sits, so ask what it resolves to
		ok = selftest_check('c0 dbc attached', c0.databases.len == 1
			&& os.real_path(project.resolve_asset(os.dir(tmp), c0.databases[0])) == os.real_path('dbc/blobly_net.dbc')) && ok
		c1 := rp.channels[1]
		ok = selftest_check('c1 name Diag', c1.name == 'Diag') && ok
		ok = selftest_check('c1 is doip', c1.kind() == .doip) && ok
		ok = selftest_check('c1 adapter doip', c1.adapter == 'doip') && ok
		ok = selftest_check('c1 address host:port', c1.address == '127.0.0.1:13400') && ok
	}
	println(if ok { 'SELFTEST_CONFIG: PASS' } else { 'SELFTEST_CONFIG: FAIL' })
	println('--- discover_all() ---')
	for d in app.discover_all() {
		mark := if d.added { ' [added]' } else { '' }
		println('  ${d.address}   ${d.adapter} · ${d.desc}${mark}')
	}
	println('--- written ${tmp} ---')
	println(os.read_file(tmp) or { '' })
}

fn selftest_check(name string, cond bool) bool {
	if !cond {
		// stderr on purpose: this is the console selftest (BLOBLY_SELFTEST_CONFIG), whose
		// verdict goes to stdout beside it and which never opens a window — the one line that
		// is not the session log's to carry.
		eprintln('  FAIL: ${name}')
	}
	return cond
}

// draw_stats: totals + per-channel RX counters.
fn draw_stats(mut app App, chans []Chan, rx u64, txs string) {
	vis, op := vgui.begin_closable('Statistics', app.show_stats)
	app.show_stats = op
	if !vis {
		vgui.end()
		return
	}
	vgui.text('RX ${rx}    ${txs}    ${vgui.fps():.0} fps    trace ${app.trace.len}')
	vgui.separator_text('per channel')
	if vgui.table_begin('stats', 4) {
		vgui.table_setup_col('channel', 90)
		vgui.table_setup_col('iface', 120)
		vgui.table_setup_col('state', 56)
		vgui.table_setup_col('RX', 0)
		vgui.table_freeze_top()
		vgui.table_headers()
		for c in chans {
			state := if c.running {
				'run'
			} else if c.enabled {
				'idle'
			} else {
				'off'
			}
			vgui.table_row()
			vgui.table_cell(c.name)
			vgui.table_cell(c.iface)
			vgui.table_cell(state)
			vgui.table_cell('${c.rx}')
		}
		vgui.table_end()
	}
	vgui.end()
}

// draw_copyable_log renders newest-last output as SELECTABLE console text, beneath a Copy all
// button. ONE helper for the Log, Flash, Diagnostics and Script panels, which were four copies
// of `for line in log { vgui.text(line) }` -- ImGui::TextUnformatted, which draws glyphs rather
// than a widget. Nothing in any of them could be marked with the mouse or reached with Ctrl+C,
// so the only way to quote a failure into a bug report was to retype it or screenshot it
// (net#153). Every piece was already in the wrapper: console_text had been carrying the Shell
// since it was written, and clipboard_set had no callers at all.
//
// A BUTTON rather than the right-click menu this started as. begin_popup_context_window() keys
// off IsWindowHovered() for the CURRENT window, and console_text is an InputTextMultiline --
// its own child. Right-clicking the text would leave the outer child unhovered and open
// nothing; only the padding below it would work, and that padding is exactly what disappears
// once the log is long enough to want copying. A control that stops working as the panel fills
// is worse than no control, and a button is discoverable besides.
fn draw_copyable_log(mut app App, id string, c LogCache) {
	if vgui.small_button('Copy all##${id}') {
		vgui.clipboard_set(c.text)
	}
	vgui.same_line()
	vgui.text_dim('${c.lines} line(s) · drag to select, Ctrl+A / Ctrl+C')
	vgui.child_begin('${id}box', 0)
	// FOLLOWS NEW OUTPUT, unless the reader has scrolled up: whether the view sat at the end is
	// read before the new lines are laid out, and only then is the end pinned. A console that
	// does not follow shows the first hundred lines of a run for the whole run (2026-08-29).
	grew := c.lines != app.console_shown[id]
	follow := grew && vgui.scroll_at_bottom()
	vgui.console_text('${id}text', c.text, c.lines)
	if follow {
		vgui.scroll_bottom()
	}
	app.console_shown[id] = c.lines
	vgui.child_end()
}

// draw_log: the scrolling status/event log.
fn draw_log(mut app App) {
	vis, op := vgui.begin_closable('Log', app.show_log)
	app.show_log = op
	if !vis {
		vgui.end()
		return
	}
	app.mu.lock()
	gen := app.log_gen
	// Cloned only when it has actually moved. The old loop copied all 500 lines under the lock
	// every frame merely to print them; now an idle Log costs one u64 comparison.
	src := if gen != app.log_cache.gen { app.logs.clone() } else { []string{} }
	app.mu.unlock()
	if gen != app.log_cache.gen {
		app.log_cache.refresh(gen, src)
	}
	if vgui.small_button('Clear##log') {
		app.log_clear()
	}
	vgui.same_line()
	draw_copyable_log(mut app, '##log', app.log_cache)
	vgui.end()
}

// build_layout docks the five panels once: Buses (left) | Trace (centre) | a right
// column stacked Trace Chart / Signals / Graphics.
// reset_layout is the way back from a scrambled workspace: it discards the persisted dock
// tree (build_layout rebuilds the default later this same frame — dock_reset is safe from
// inside the menu, the dockspace id survives from the previous frame) AND restores the
// default panel visibility. The dock tree alone was not enough: a user digging out of a
// broken layout has usually closed panels on the way, and a "reset" that rebuilds empty
// nodes for still-hidden windows hands back a different broken screen. Keep the defaults
// here in step with the `show_*` declarations in app.v.
fn (mut app App) reset_layout() {
	vgui.dock_reset()
	app.show_buses = true
	app.show_trace = true
	app.show_log = true
	app.show_sim = false
	app.show_symbols = false
	app.show_ftrace = false
	app.show_tchart = false
	app.show_signals = false
	app.show_graphics = false
	app.show_diag = false
	app.show_gen = false
	app.show_script = false
	app.show_prefs = false // a dialog like the others; left open it hovered over the reset workspace (codex #307 r1)
	app.show_network = false
	app.show_stats = false
	app.show_perf = false
	app.show_nm = false
	app.show_lin = false
	app.show_shell = false
	app.show_dbc = false
	app.show_sys = false
	app.show_flash = false
	app.show_replay = false
	// The floating windows that live OUTSIDE the show_* set go back to closed too — left open,
	// they hover over the freshly restored workspace as leftovers of the state being escaped.
	// Configuration closes through its own setter, which folds unsaved edits into the model on
	// the way out; setting the flag directly would silently drop them (codex #129 r1).
	app.set_config_open(false)
	app.disc_open = false
	app.fb_open = false
	app.arxml_pick.open = false
	app.arxml_import.open = false
	app.close_restbus_new() // and lets a recording being read go
}

fn build_layout() {
	root := vgui.dock_root()
	if root == 0 {
		return
	}
	mut rest := u32(0)
	buses := vgui.dock_split(root, vgui.dock_left, 0.16, &rest)
	mut center := u32(0)
	right := vgui.dock_split(rest, vgui.dock_right, 0.34, &center)
	// centre column: Trace(s) on top, a Log strip at the bottom
	mut cbot := u32(0)
	ctop := vgui.dock_split(center, vgui.dock_up, 0.76, &cbot)
	// right column: Trace Chart (top) / mid tab group / bottom tab group
	mut rmid := u32(0)
	chart := vgui.dock_split(right, vgui.dock_up, 0.26, &rmid)
	mut bottom := u32(0)
	midnode := vgui.dock_split(rmid, vgui.dock_up, 0.5, &bottom)
	// left column tabs
	vgui.dock_window('Buses', buses)
	vgui.dock_window('Network', buses)
	vgui.dock_window('Simulation', buses)
	vgui.dock_window('Symbols', buses)
	vgui.dock_window('Statistics', buses)
	// centre: Trace + Trace (filter) tabs; Log below
	vgui.dock_window('Trace', ctop)
	vgui.dock_window('Trace (filter)', ctop)
	vgui.dock_window('Log', cbot)
	// right column
	vgui.dock_window('Trace Chart', chart)
	vgui.dock_window('Signals', midnode)
	vgui.dock_window('Diagnostics', midnode)
	vgui.dock_window('Shell', midnode)
	// DBC Editor deliberately NOT docked: it is an editor, not a monitor panel — it opens as a
	// floating window (drag it into the dock, or right out of the app into its own OS window,
	// if you prefer). It was tabbed beside the live views by default, which made a large edit
	// surface fight small monitoring panels for one dock node's space.
	vgui.dock_window('System', midnode)
	vgui.dock_window('Flash', midnode)
	vgui.dock_window('Graphics', bottom)
	vgui.dock_window('Generators', bottom)
	vgui.dock_window('Replay', bottom)
	vgui.dock_window('Script', bottom)
	// Help is not a panel — it's the Help menu's "Documentation" action, which opens the docs in
	// the system browser.
	vgui.dock_finish(root)
}

// watch_row is what a trace row offers `watchrule`: the one spelling, for every site that asks
// whether a row is one of a watch's samples.
fn watch_row(r TraceRow) watchrule.Row {
	return watchrule.Row{
		id:     r.id
		ext:    r.ext
		tp:     r.tp
		wire:   r.wire
		not_can: !r.can()
		da:     r.tp_da
	}
}

// latest_data returns the payload of the newest trace row the identity covers, or [].
//
// Through `watchrule.Ident.covers`, the rule the series uses: not a SOME/IP row (its payload
// would be read with a DBC layout), the kind (`tp`: a rejoined message and a single frame at one
// identifier are two producers), and the WIRE (#330: two wires may carry one identifier with
// different data, and the panel showed whichever spoke last). has_payload: an RTR row matching
// this id would return its zero-filled DLC placeholder as the "latest value" of every signal.
fn latest_data(rows []TraceRow, w Watch) []u8 {
	mut i := rows.len - 1
	for i >= 0 {
		if w.covers(watch_row(rows[i])) && rows[i].has_payload() {
			return rows[i].data
		}
		i--
	}
	return []u8{}
}

// latest_held is the payload of the newest of the held rows (App.snap_held) of watch `w`.
fn latest_held(held []TraceRow, w Watch) []u8 {
	mut best := -1
	for i, r in held {
		if w.covers(watch_row(r)) && r.has_payload() && (best < 0 || r.seq > held[best].seq) {
			best = i
		}
	}
	return if best < 0 { []u8{} } else { held[best].data }
}

// sel_watch is the Signals panel's selection as a watch identity, signal aside.
fn (app &App) sel_watch(sig string) Watch {
	return watch_ident(u32(app.sel_id), app.sel_ext, app.sel_tp, app.sel_wire, app.sel_da, sig)
}

// bind_selection gives a selection made from the database list — which names a message and no
// wire — the wire it is shown and plotted from: the oldest row's among wires whose databases
// define THAT message at its id (`watchrule.Ident.bind`). Until such a row arrives it stays unbound and shows
// nothing, rather than every wire's rows at once.
fn (mut app App) bind_selection(rows []TraceRow) {
	// and not before the held rows are in the frame's snapshot (the panel just opened)
	if app.sel_id < 0 || app.sel_wire != '' || !app.held_taken {
		return
	}
	w := app.sel_watch('')
	a := &app
	di := app.sel_db
	// the held rows of its id first, older than any row of the ring, in the order they were pushed
	mut held := []TraceRow{}
	for r in app.snap_held {
		if r.id == w.id && r.ext == w.ext {
			held << r
		}
	}
	held.sort(a.seq < b.seq)
	app.sel_wire = w.bind(held.len + rows.len, fn [held, rows] (k int) watchrule.Row {
		return watch_row(if k < held.len { held[k] } else { rows[k - held.len] })
	}, fn [a] (wire string) bool {
		return a.wire_configured(wire)
	}, fn [a, w, di] (wire string) bool {
		// the message PICKED, where the list said which: the list shows one entry per (id,
		// ext) across every database, and another wire may define another message there.
		// By DATABASE, not by name, so a rename in the DBC editor cannot strand it (codex).
		if di >= 0 {
			return a.frame_backed_by(wire, di, w.id, w.ext)
		}
		_ := a.message_on(wire, w.id, w.ext, w.tp) or { return false }
		return true
	})
}

// draw_signals: pick a DBC message; decode its signals from the latest matching frame.
// A checkbox per signal adds/removes it from the Graphics watch list.
fn draw_signals(mut app App, rows []TraceRow) {
	vis, op := vgui.begin_closable('Signals', app.show_signals)
	app.show_signals = op
	if !vis {
		vgui.end()
		return
	}
	vgui.separator_text('messages')
	vgui.child_begin('##msglist', 108)
	mut seen := map[u64]bool{}
	for di, db in app.dbs {
		for m in db.messages {
			key := (u64(m.id) << 1) | if m.ext { u64(1) } else { u64(0) }
			if key in seen {
				continue // both DBCs may define the same message
			}
			seen[key] = true
			lbl := '0x${m.id:X}  ${m.name}'
			is_sel := app.sel_id == int(m.id) && app.sel_ext == m.ext
			if vgui.selectable(lbl, is_sel) {
				app.sel_id = int(m.id)
				app.sel_ext = m.ext
				app.sel_tp = false
				app.sel_wire = '' // unbound: bind_selection picks the wire below
				app.sel_da = -1 // an ordinary frame has no connection receiver
				app.sel_db = di
			}
		}
	}
	vgui.child_end()
	app.bind_selection(rows)
	vgui.separator_text('signals')
	if app.sel_id < 0 {
		vgui.text_dim('select a message above')
		vgui.end()
		return
	}
	sel := app.sel_watch('')
	if sel.wire == '' {
		vgui.text_dim('no frame of 0x${sel.id:X} received yet on a wire that defines it')
		vgui.end()
		return
	}
	// The selection's wire's databases — the scoping the trace's `group_message` uses, so the
	// panel and the row cannot decode one message two ways (codex; #330).
	m := app.watch_message(sel) or {
		vgui.text_dim('message not in a DBC on ${app.wire_label(sel.wire)}')
		vgui.end()
		return
	}
	mut data := latest_data(rows, sel)
	if data.len == 0 {
		data = latest_held(app.snap_held, sel)
	}
	if data.len == 0 {
		vgui.text('${m.name} on ${app.wire_label(sel.wire)}: no frame received yet')
		vgui.end()
		return
	}
	vgui.text('${m.name}  on ${app.wire_label(sel.wire)}')
	if vgui.table_begin('sigs', 4) {
		vgui.table_col('') // plot checkbox
		vgui.table_col('signal')
		vgui.table_col('value')
		vgui.table_col('unit')
		vgui.table_headers()
		for s in m.active_signals(data) {
			vgui.table_row()
			vgui.table_next_col()
			watched := app.is_watched(sel.id, sel.ext, sel.tp, sel.wire, sel.da, s.name)
			nw := vgui.checkbox('##w_${m.id}_${s.name}', watched)
			if nw != watched {
				app.toggle_watch(sel.id, sel.ext, sel.tp, sel.wire, sel.da, s.name)
			}
			vgui.table_cell(s.name)
			lbl := s.label(data)
			valstr := if lbl != '' {
				'${s.physical(data):.3} (${lbl})'
			} else {
				'${s.physical(data):.3}'
			}
			vgui.table_cell(valstr)
			vgui.table_cell(s.unit)
		}
		vgui.table_end()
	}
	vgui.end()
}

// build_series decodes the watched signal across the trace history -> (time ms, value).
fn (app &App) build_series(rows []TraceRow, w Watch) ([]f32, []f32) {
	// The WATCH'S OWN WIRE decides which databases name it, exactly as the sample filter below
	// decides which rows are its. Resolving globally while filtering by wire is the worst of
	// both: the second wire's series, decoded with the first wire's layout (codex; #330).
	m := app.watch_message(w) or { return []f32{}, []f32{} }
	c := m.carrier(w.sig) or { return []f32{}, []f32{} }
	mut xs := []f32{}
	mut ys := []f32{}
	for r in rows {
		// has_payload, not data.len: an imported `200#R8` between real 0x200 frames would
		// inject a zero sample into the middle of the series
		// not a CAN frame (`not_can`), for latest_data's reason: a plotted series must not take its points from a
		// payload that no DBC signal describes; `tp` for the other kind, a rejoined message.
		if w.covers(watch_row(r)) && r.has_payload() && c.carried_by(r.data) {
			xs << f32(r.t_ms / 1000.0) // seconds — the plot x-axis is t (s)
			ys << f32(c.sig.physical(r.data))
		}
	}
	return xs, ys
}

// draw_graphics plots the watched signals over the trace history as ImPlot lines
// (native pan/zoom/legend/tooltip).
fn draw_graphics(mut app App, rows []TraceRow) {
	vis, op := vgui.begin_closable('Graphics', app.show_graphics)
	app.show_graphics = op
	if !vis {
		vgui.end()
		return
	}
	app.bind_watches(rows)
	if app.watch.len == 0 {
		vgui.text_dim('tick a signal in the Signals panel to plot it (or right-click a Trace row)')
		vgui.end()
		return
	}
	// plotted signals: each a chip that REMOVES it from the plot on click (a real remove from the
	// watch set — distinct from clicking the plot legend, which only hides/shows the line).
	if vgui.small_button('Clear') {
		app.watch = []
		vgui.end()
		return
	}
	vgui.same_line()
	vgui.text_dim('remove:')
	mut rm := -1
	for i, w in app.watch {
		vgui.same_line()
		if vgui.small_button('${idstr(w.id, w.ext)}.${w.sig} @${app.wire_label(w.wire)} x##rmw${i}') {
			rm = i
		}
	}
	if rm >= 0 {
		app.watch.delete(rm)
	}
	// time window: a fixed span you watch (a scrolling strip chart), not the whole history.
	vgui.text_dim('window:')
	for wsec in [f32(1), 5, 10, 30, 0] {
		vgui.same_line()
		lbl := if wsec == 0 { 'full' } else { '${int(wsec)}s' }
		if vgui.toggle_button('${lbl}##pw${int(wsec)}', app.plot_win == wsec, 0) {
			app.plot_win = wsec
		}
	}
	// Y-axis: "Multi" gives each signal its own real-value axis (up to 3, so a small-amplitude
	// signal keeps real values instead of being squashed by a large one); "Shared" = one axis.
	vgui.same_line()
	vgui.text_dim(' · Y:')
	vgui.same_line()
	if vgui.toggle_button('Multi##ymulti', app.plot_multi, 0) {
		app.plot_multi = true
	}
	vgui.same_line()
	if vgui.toggle_button('Shared##yshared', !app.plot_multi, 0) {
		app.plot_multi = false
	}
	// The y-axes are ImPlot-native — the right-click menu owns them and its state persists
	// (SetupAxis only overrides flags when the program CHANGES them, which we never do).
	// The one non-obvious step is that Auto-Fit must go off before Min/Max stick.
	vgui.same_line()
	vgui.help_marker('Each y-axis is live-fitted by default. To take one over: right-click the axis, untick Auto-Fit, then set Min/Max (e.g. 0/100 for a load %). The small checkboxes lock that end against pan/zoom. Drag axis = pan, scroll = zoom, double-click = fit once.')
	// x-window right edge: wall-clock NOW while live, so the strip chart slides on real time
	// (not only when a sample arrives); the latest sample time when stopped/paused/loaded, so
	// it holds still. Samples and `now` share one clock BY CONSTRUCTION: both come from
	// app.since_ms(), so the chart's right edge cannot drift from the rows' stamps.
	mut xmax := f64(0)
	if app.running && !app.paused {
		xmax = app.since_s()
	} else {
		for r in rows {
			// The kind and the wire are the rule's business, not a condition written here: a
			// SOME/IP row sharing a watched CAN id, a direct frame under a rejoined watch, or
			// another wire's rejoined row would each drag a fixed 1/5/10/30 s window past the
			// series it is meant to frame and leave the plot looking empty.
			if app.is_watched_row(watch_row(r)) && f64(r.t_ms) / 1000.0 > xmax {
				xmax = f64(r.t_ms) / 1000.0
			}
		}
	}
	xmin := if app.plot_win > 0 { xmax - f64(app.plot_win) } else { f64(0) }
	xhi := if app.plot_win > 0 { xmax } else { f64(0) } // 0/0 → full autofit
	n_yaxes := if app.plot_multi { imin(3, app.watch.len) } else { 1 }
	if vgui.plot_begin_multi('##sigplot', -1, xmin, xhi, n_yaxes) { // -1 = fill panel height
		// crosshair readout: value shown in the legend is at the cursor x when hovering the
		// plot, else the latest sample — a live per-signal value beside each name.
		hovered := vgui.plot_is_hovered()
		mx := if hovered { f32(vgui.plot_mouse_x()) } else { f32(0) }
		for i, w in app.watch {
			xs, ys := app.build_series(rows, w)
			if xs.len == 0 {
				continue
			}
			xr := if hovered { mx } else { xs[xs.len - 1] } // cursor x, or latest
			val := value_at(xs, ys, xr)
			// display "name = value"; the ###id keeps the ImPlot series identity/colour stable
			// even though the shown value changes each frame.
			// `tp` in the identity too: the direct and the rejoined form of one signal are two
			// series, and ImPlot keeps legend, colour and visibility per identity (codex on #329)
			// THE WATCH'S OWN IDENTITY as the ImPlot id: two wires' rejoined series are two
			// watches and must be two plots, or they share legend entry, colour and visibility
			// while their samples are scoped apart (codex). `key()` is that identity, in one
			// place, so this cannot fall behind it again.
			// and the WIRE in the shown name, since two series differing only by it would
			// otherwise read the same in the legend (#330)
			label := '0x${w.id:X}.${w.sig} @${app.wire_label(w.wire)} = ${val:.2f}###g${w.key()}'
			axis := if app.plot_multi { imin(i, 2) } else { 0 } // signal 0/1/2 → Y1/Y2/Y3
			vgui.plot_line_axis(label, xs, ys, axis)
		}
		vgui.plot_end()
	}
	vgui.end()
}

// imin is a small int min helper.
fn imin(a int, b int) int {
	return if a < b { a } else { b }
}

// value_at linearly interpolates the series (xs,ys) at x (clamped to the ends). Used for the
// Graphics crosshair readout.
fn value_at(xs []f32, ys []f32, x f32) f32 {
	n := xs.len
	if n == 0 {
		return 0
	}
	if x <= xs[0] {
		return ys[0]
	}
	if x >= xs[n - 1] {
		return ys[n - 1]
	}
	for i in 1 .. n {
		if xs[i] >= x {
			d := xs[i] - xs[i - 1]
			t := if d != 0 { (x - xs[i - 1]) / d } else { f32(0) }
			return ys[i - 1] + t * (ys[i] - ys[i - 1])
		}
	}
	return ys[n - 1]
}

// is_watched_row reports whether any plotted signal takes its samples from this row.
//
// THROUGH THE SAME RULE the series uses (`watchrule.Ident.covers`), because this picks the
// plot window's right-hand edge: matching on (id, ext) alone, a later direct row — or a row
// from another wire — advanced the x-axis past a series whose samples that row is not one of,
// and left the plot looking empty (codex). One question, one answer.
fn (app &App) is_watched_row(r watchrule.Row) bool {
	for w in app.watch {
		if w.covers(r) {
			return true
		}
	}
	return false
}

fn printable(b []u8) string {
	mut s := ''
	for c in b {
		s += if c >= 0x20 && c < 0x7f { c.ascii_str() } else { '.' }
	}
	return s
}

// draw_shell is the target's CAN shell: a scrollback plus one input line pinned at the bottom.
// Enter sends the line as ONE raw frame on the manifest's shell `in` id; the response streams
// back as an ISO-TP block on `out` (host flow-controls on `fc`) — the trace-dump wire, reused.
// Line editing is entirely client-side: backspace/delete/cursor are native ImGui, Up/Down are
// console_input's history. The target only ever sees complete lines (<= 8 chars, one frame).
fn draw_shell(mut app App) {
	vis, op := vgui.begin_closable('Shell', app.show_shell)
	app.show_shell = op
	if !vis {
		vgui.end()
		return
	}
	// which node's shell: the selector every tool panel has. One over SOME/IP needs no channel,
	// and is reached Start or not; one on CAN is reached on a channel of the run.
	targets := app.shell_targets()
	tgt, key := draw_tool_target('##shell_target', targets, app.shell_sel_key, none_described('a shell'),
	ToolTarget{})
	app.shell_sel_key = key
	if tgt.iface != '' && !app.running {
		vgui.text_dim('stopped: Start the project to reach it on its channel')
	}
	app.mu.lock()
	lines := app.shell_lines.clone()
	busy := app.shell_busy
	follow := app.shell_follow
	app.shell_follow = false
	app.mu.unlock()
	// the scrollback fills the panel minus one input row at the bottom (negative child height);
	// the text inside is a read-only InputTextMultiline — real mouse selection + Ctrl+A/Ctrl+C
	// (the input line below has the same native clipboard handling out of the box).
	vgui.child_begin('##shellout', -30 * app.prefs.ui_scale)
	vgui.console_text('##shelltext', lines.join('\n'), lines.len)
	if follow {
		vgui.scroll_bottom()
	}
	vgui.child_end()
	if tgt.eth && tgt.host == '' {
		// a manifest on a row says the method and port; the address is the board's, typed here
		vgui.set_next_item_width(130 * app.prefs.ui_scale)
		vgui.input_text('##ethtarget', mut app.eth_target_buf)
		vgui.same_line()
		vgui.text_dim('board ip — SOME/IP method 0x${tgt.method.hex()} :${tgt.ident.port}')
	}
	vgui.set_next_item_width(-40 * app.prefs.ui_scale)
	if vgui.console_input('##shellin', mut app.shell_buf) {
		line := vgui.buf_str(app.shell_buf).trim_space()
		app.shell_buf[0] = 0
		if line == 'clear' {
			// a terminal's clear is a CLIENT operation — the scrollback is ours, not the target's
			app.mu.lock()
			app.shell_lines.clear()
			app.mu.unlock()
		} else if line != '' {
			if busy {
				app.shell_append('(busy — previous command still running)')
			} else if tgt.eth {
				// the address resolved HERE: the worker must not read the UI's mutable buffer
				host := if tgt.host != '' {
					tgt.host
				} else {
					vgui.buf_str(app.eth_target_buf).trim_space()
				}
				spawn shell_worker_eth(app, line, host, tgt.ident, tgt.method)
			} else if tgt.iface == '' {
				app.shell_append('(no target)')
			} else if !app.running {
				app.shell_append('> ${line}')
				app.shell_append('(Start the project first: the shell is reached on its channel)')
			} else {
				app.reserve_tool_reader()
				spawn shell_worker(app, line, tgt)
			}
		}
	}
	if busy {
		vgui.same_line()
		vgui.text_dim('…')
	}
	vgui.end()
}

// shell_append adds one echo/response chunk to the Shell scrollback (thread-safe, capped).
fn (mut app App) shell_append(s string) {
	app.mu.lock()
	for l in s.split_into_lines() {
		app.shell_lines << l
	}
	if app.shell_lines.len > 500 {
		app.shell_lines = app.shell_lines[app.shell_lines.len - 500..].clone()
	}
	app.shell_follow = true
	app.mu.unlock()
	vgui.wake()
}

// ---- Flash (UDS firmware download through the blobly bootloader) ----

fn (mut app App) flash_append(line string) {
	app.mu.lock()
	app.flash_log << line
	app.flash_gen++
	app.mu.unlock()
	vgui.wake()
}

// GuiFlashSink adapts blobly/flash progress to the panel's log + block counter.
struct GuiFlashSink {
mut:
	app &App = unsafe { nil }
}

fn (mut s GuiFlashSink) note(msg string) {
	mut a := unsafe { s.app }
	a.flash_append(msg)
}

fn (mut s GuiFlashSink) block(done int, total int) ! {
	mut a := unsafe { s.app }
	a.mu.lock()
	a.flash_done = done
	a.flash_total = total
	a.mu.unlock()
	vgui.wake()
}

fn draw_flash(mut app App) {
	vis, op := vgui.begin_closable('Flash', app.show_flash)
	app.show_flash = op
	if !vis {
		vgui.end()
		return
	}
	// which node (the selector every tool panel has): one whose CAN shell takes `boot`, or a channel
	// a bootloader answers on; the bootloader is reached on that channel, at the ids below
	targets := app.flash_targets()
	tgt, key := draw_tool_target('##flash_target', targets, app.flash_sel_key, 'none: no CAN channel is enabled',
	ToolTarget{})
	app.flash_sel_key = key
	if !app.running {
		vgui.text_dim('press Start (needs the blobly bootloader on the bus)')
		vgui.end()
		return
	}
	app.mu.lock()
	busy := app.flash_busy
	fgen := app.flash_gen
	fsrc := if fgen != app.flash_cache.gen { app.flash_log.clone() } else { []string{} }
	done := app.flash_done
	total := app.flash_total
	app.mu.unlock()
	if fgen != app.flash_cache.gen {
		app.flash_cache.refresh(fgen, fsrc)
	}
	vgui.set_next_item_width(340)
	vgui.input_text('image', mut app.flash_img_buf)
	vgui.same_line()
	if vgui.button('Browse…') && !busy {
		app.open_browser('flash')
	}
	vgui.set_next_item_width(90)
	vgui.input_text('base', mut app.flash_base_buf)
	vgui.same_line()
	vgui.set_next_item_width(50)
	vgui.input_text('req', mut app.flash_req_buf)
	vgui.same_line()
	vgui.set_next_item_width(50)
	vgui.input_text('rsp', mut app.flash_rsp_buf)
	vgui.same_line()
	vgui.set_next_item_width(40)
	vgui.input_text('ver', mut app.flash_ver_buf)
	// enter boot: the running APP's shell `boot` command (bootcell + reset).
	// Silence is the ack — the boot manager answers the UDS ids afterwards.
	if vgui.button('Enter boot mode') && !busy {
		sh := tgt.shell
		iface := tgt.iface
		if iface == '' {
			app.flash_append('(no target)')
		} else if app.tx_on(iface, transport.CanFrame{
			id:       sh.input
			extended: trace_ext(sh.input)
			data:     'boot'.bytes()
		})
		{
			app.flash_append('> boot (no reply expected — the reset IS the ack)')
		} else {
			app.flash_append('(send failed on ${iface})')
		}
	}
	vgui.same_line()
	if vgui.button_big('Flash', 190, 120, 45, 120, 0) && !busy {
		path := vgui.buf_str(app.flash_img_buf)
		base := u32(('0x' + vgui.buf_str(app.flash_base_buf)).u64())
		req := u32(('0x' + vgui.buf_str(app.flash_req_buf)).u64())
		rsp := u32(('0x' + vgui.buf_str(app.flash_rsp_buf)).u64())
		ver := u32(vgui.buf_str(app.flash_ver_buf).u64())
		if path == '' {
			app.flash_append('(pick an image first)')
		} else if tgt.iface == '' {
			app.flash_append('(no target)')
		} else {
			app.reserve_tool_reader()
			spawn flash_worker(app, tgt.iface, path, base, req, rsp, ver)
		}
	}
	if busy {
		vgui.same_line()
		if total > 0 {
			vgui.text_dim('transferring ${done}/${total} blocks (${done * 100 / total}%)')
		} else {
			vgui.text_dim('working…')
		}
	}
	vgui.separator_text('log (newest last)')
	draw_copyable_log(mut app, '##flash', app.flash_cache)
	vgui.end()
}

fn draw_diag(mut app App) {
	vis, op := vgui.begin_closable('Diagnostics', app.show_diag)
	app.show_diag = op
	if !vis {
		vgui.end()
		return
	}
	// Stopped, the panel still shows everything — the target, the tabs and what they last read,
	// the log — as the Trace panel keeps its rows; only what sends is dimmed, and a press of it is
	// refused with a line in the log (diaghold.press_refusal).
	app.mu.lock()
	busy := app.diag_busy
	st := app.diag_status
	app.mu.unlock()
	app.diag_sys_refresh()
	// Which ECU are we talking to? With per-ECU servers there is no longer one answer, and the
	// panel used to assume 0x7E0/0x7E8 — unreachable for every other configured target.
	app.diag_note_default()
	targets := app.diag_targets()
	// Follow the SELECTION, not the position: if the list changed under us, find where the
	// chosen target went rather than keeping an index that now names something else.
	if app.diag_sel_key != '' {
		app.diag_sel = targets.index(targets.filter(it.key == app.diag_sel_key)[0] or {
			DiagTarget{}
		})
	}
	if app.diag_sel < 0 || app.diag_sel >= targets.len {
		app.diag_sel = 0
	}
	// the selector first — what the buttons below act on — headed by carrier and channel, so CAN
	// and DoIP read apart; the held connection is its status line
	vgui.align_text_to_frame_padding()
	vgui.text('target')
	vgui.same_line()
	if targets.len > 1 {
		vgui.set_next_item_width(-1)
		app.diag_sel = vgui.combo_grouped('##target', targets[app.diag_sel].label, targets.map(it.item),
			targets.map(it.group), app.diag_sel)
	} else if targets.len == 1 {
		vgui.text_dim(targets[0].label)
	}
	if app.diag_sel >= 0 && app.diag_sel < targets.len {
		app.diag_sel_key = targets[app.diag_sel].key
	}
	draw_diag_strip(mut app, st, app.diag_sel_key)
	app.diag_autopress_step(targets)
	sel_t := if app.diag_sel >= 0 && app.diag_sel < targets.len {
		targets[app.diag_sel]
	} else {
		DiagTarget{}
	}
	if sel_t.note != '' {
		vgui.text_dim_wrapped(sel_t.note)
	}
	if !vgui.tab_bar_begin('##diagtabs') {
		vgui.end()
		return
	}
	if vgui.tab_item_begin('General', false) {
		draw_diag_general(mut app, busy, sel_t, st)
		vgui.tab_item_end()
	}
	if vgui.tab_item_begin('DTCs', app.dtc_ui.select_tab) {
		app.dtc_ui.select_tab = false
		draw_dtc_tab(mut app, sel_t, busy, st)
		vgui.tab_item_end()
	}
	if vgui.tab_item_begin('DIDs', app.did_ui.select_tab) {
		app.did_ui.select_tab = false
		draw_did_tab(mut app, sel_t, busy, st)
		vgui.tab_item_end()
	}
	vgui.tab_bar_end()
	vgui.end()
}

// draw_diag_general is the General tab: single requests, security access and the log.
fn draw_diag_general(mut app App, busy bool, sel_t DiagTarget, st DiagHoldStatus) {
	if app.diag_button('Session') && !busy {
		app.diag_press('session', u16(0))
	}
	vgui.same_line()
	if app.diag_button('Read VIN') && !busy {
		app.diag_press('vin', u16(0))
	}
	vgui.same_line()
	if app.diag_button('Tester Present') && !busy {
		app.diag_press('tp', u16(0))
	}
	vgui.set_next_item_width(70)
	vgui.input_text('DID', mut app.diag_did_buf)
	vgui.same_line()
	if app.diag_button('Read DID') && !busy {
		app.diag_press('did', u16(('0x' + vgui.buf_str(app.diag_did_buf)).u64()))
	}
	if busy {
		vgui.same_line()
		vgui.text_dim('busy…')
	}
	draw_unlock(mut app, sel_t, busy, st)
	draw_diag_log(mut app, sel_t)
}

// draw_diag_strip is the held connection at a glance: its state, its target where that is not the
// one selected (`sel_key`), the session the last 0x10 answer established and the timing that
// answer gave, and a Disconnect — or, with nothing held, a Connect (to the selected target).
// Stopped, it says so: nothing is held and nothing is sent until Start.
fn draw_diag_strip(mut app App, st DiagHoldStatus, sel_key string) {
	if !app.running {
		vgui.text_colored(140, 140, 140, 'stopped')
	} else {
		r, g, b := match st.conn {
			.held { u8(80), u8(200), u8(120) }
			.opening { u8(230), u8(180), u8(60) }
			.failed { u8(235), u8(90), u8(80) }
			.closed { u8(140), u8(140), u8(140) }
		}
		vgui.text_colored(r, g, b, st.conn.str())
		if st.conn == .held && st.doip {
			vgui.set_item_tooltip('A DoIP entity serves one tester: while this is held, another tester outside this app is refused until Disconnect. A script or flash started here takes it over.')
		}
	}
	// the selected target is named by the selector above; another one is named here
	if st.key != '' && st.key != sel_key {
		vgui.same_line()
		vgui.text_dim('to ${st.label}')
	}
	if app.running && (st.conn == .held || st.conn == .opening) {
		vgui.same_line()
		if vgui.small_button('Disconnect') {
			app.diag_disconnect()
		}
	} else {
		vgui.same_line()
		if app.diag_small_button('Connect') {
			app.diag_press('connect', u16(0))
		}
		vgui.set_item_tooltip('Open the held connection to the selected target without sending a request: on DoIP the TCP connection and its routing activation, on CAN the ISO-TP channel.')
	}
	if !app.running {
		vgui.text_dim_wrapped('the measurement is stopped — what is shown is from the last run; Start to send requests')
	} else if st.conn == .held {
		mut line := 'session ${uds.session_name(st.session)}'
		// locked only once a 0x10 answered on this connection says so (a session change relocks);
		// a fresh connection, or one after a 0x27 the ECU did not grant, does not know
		line += ' · ${st.security.words()}'
		if st.keepalives > 0 {
			line += ' · 3E 80 ×${st.keepalives}'
		}
		line += if st.p2_ms >= 0 {
			' · P2 ${st.p2_ms} / P2* ${st.p2_star_ms} ms'
		} else {
			' · P2 —'
		}
		vgui.text_dim(line)
		if st.unlock_why != '' {
			vgui.text_colored_wrapped(235, 140, 120, st.unlock_why)
		}
	} else if st.why != '' {
		if st.conn == .failed {
			vgui.text_colored_wrapped(235, 140, 120, st.why)
		} else {
			vgui.text_dim_wrapped(st.why)
		}
	}
	vgui.separator()
}

// diag_col sets up a column of a Diagnostics table. With `fits` it is FIXED at the width its
// widest content needs (the header included): a value read later never moves it, and the
// operator may drag it (the tables are resizable). Without, it stretches over what is left —
// the value, the answer — and a fixed column takes at most half the panel. Every table in the
// panel sizes its columns this one way.
fn diag_col(label string, fits []string) {
	if fits.len == 0 {
		vgui.table_setup_col(label, 0)
		return
	}
	mut w := vgui.text_w(label)
	for f in fits {
		t := vgui.text_w(f)
		if t > w {
			w = t
		}
	}
	// never more than half the panel, so the stretch column keeps room in a narrow dock
	half := vgui.content_avail_w() / 2
	w += vgui.cell_pad_w()
	vgui.table_setup_col(label, if w > half && half > 0 { half } else { w })
}

// diag_button_col is a fixed column holding the buttons `labels` (one per line), as wide as the
// widest of them.
fn diag_button_col(labels []string) {
	mut w := f32(0)
	for l in labels {
		t := vgui.button_w(l)
		if t > w {
			w = t
		}
	}
	vgui.table_setup_col('', w + vgui.cell_pad_w())
}

// diag_button is a button that sends a request: dimmed while the measurement is stopped, its
// click still answered — the press refuses with a line in the log saying why (vgui has no
// disabled scope, and a button that silently does nothing explains nothing).
fn (app &App) diag_button(label string) bool {
	if app.running {
		return vgui.button(label)
	}
	vgui.push_alpha(0.45)
	hit := vgui.button(label)
	vgui.pop_style_var(1)
	return hit
}

// diag_small_button is diag_button as a small button.
fn (app &App) diag_small_button(label string) bool {
	if app.running {
		return vgui.small_button(label)
	}
	vgui.push_alpha(0.45)
	hit := vgui.small_button(label)
	vgui.pop_style_var(1)
	return hit
}

// DiagPane is one frame's extent of the DTC or DIDs tab's content, and the clamp it was drawn in.
struct DiagPane {
	h  f32
	lo f32
	hi f32
}

// diag_tab_area opens the DTC and DIDs tabs' content: a bordered child at the persisted height
// (panerule — clamped BEFORE it is drawn to what the panel has now, so the log below always keeps
// diag_log_min_h). Paired with diag_tab_divider, which closes it and draws the divider.
fn (mut app App) diag_tab_area(id string) DiagPane {
	sc := app.prefs.ui_scale
	lo := 80 * sc
	// the divider's grip and the spacing around it come out of the log's share too
	hi := vgui.content_avail_h() - app.diag_log_min_h() - vgui.frame_height()
	h, kept := panerule.drawn(app.diag_tab_h, 260, sc, lo, hi)
	app.diag_tab_h = kept
	vgui.child_wh(id, 0, h)
	return DiagPane{h, lo, hi}
}

// diag_tab_divider closes the area diag_tab_area opened, under it the divider that drags it:
// a drag persists (one height for both tabs), a clamp does not.
fn (mut app App) diag_tab_divider(id string, p DiagPane) {
	vgui.child_end()
	sc := app.prefs.ui_scale
	moved := vgui.splitter_h(id, p.h, p.lo, p.hi)
	app.diag_tab_h = app.pane_moved('diagnostics_tab', app.diag_tab_h, p.h, moved, sc)
}

// diag_log_min_h is what the response log keeps under a tab's content however the divider is
// dragged: its heading, its two control rows and a few rows of the table.
fn (app &App) diag_log_min_h() f32 {
	return 3 * vgui.frame_height() + 5 * vgui.line_height()
}

// ---- Script (Lua, on a worker thread) ----
fn (mut app App) script_push(line string) {
	app.mu.lock()
	app.script_log << line
	app.script_gen++
	// Capped, like diag_push: every line the script emits lands here since #270, and the panel
	// re-joins the whole log on each change — a suite logging per received frame would be
	// unbounded, and O(N²) over its run. Larger than the diagnostics cap because a suite's
	// worth of lines is what this box is for.
	if app.script_log.len > 2000 {
		app.script_log = app.script_log[app.script_log.len - 2000..].clone()
	}
	app.mu.unlock()
}

fn (mut app App) script_done() {
	app.mu.lock()
	app.script_busy = false
	app.mu.unlock()
	vgui.wake()
}

fn draw_script(mut app App) {
	vis, op := vgui.begin_closable('Script', app.show_script)
	app.show_script = op
	if !vis {
		vgui.end()
		return
	}
	app.mu.lock()
	busy := app.script_busy
	sgen := app.script_gen
	ssrc := if sgen != app.script_cache.gen { app.script_log.clone() } else { []string{} }
	app.mu.unlock()
	if sgen != app.script_cache.gen {
		app.script_cache.refresh(sgen, ssrc)
	}
	sc := app.prefs.ui_scale
	vgui.set_next_item_width(240 * sc)
	vgui.input_text('##scriptpath', mut app.script_path_buf)
	vgui.same_line()
	if vgui.small_button('Browse…##script') {
		app.open_browser('script')
	}
	vgui.same_line()
	// Run executes the FILE; an editor holding unsaved edits would run the version on disk
	// while showing another, and report on a test the operator is not looking at (codex #305
	// r1). Withheld while ANY edit is unsaved — comparing the field's spelling with the loaded
	// path let `./tests/a.lua` run the disk copy of the `tests/a.lua` being edited (r2), and
	// two spellings of one file are not a question this panel can settle — and said, naming
	// the file, since vgui has no disabled scope. The note goes on its own line: on this one it
	// pushed the Edit button off the right edge (#306).
	if app.script_file.dirty {
		vgui.text_dim('[ Run ]')
	} else if vgui.button('Run') && !busy {
		// reserve the slot HERE, before the spawn: a worker that hasn't been scheduled yet
		// hasn't registered, and an edit could slip into that gap (the worker releases it in its
		// defer). This site had the rule right first and the run workers were brought to it.
		// Its OWN counter, not run_workers: a script is not part of a run, may outlive Stop and
		// may run for minutes, and stop() waiting for one would hang on the operator's own
		// script (see App.run_workers).
		app.nm_follow(true) // the NM configuration the script reads by, as the project is now
		app.reserve_tool_reader()
		spawn script_worker(app, vgui.buf_str(app.script_path_buf), app.script_system())
	}
	vgui.same_line()
	// Closing keeps a dirty buffer (TextFile: load returns .cached while dirty), Run stays
	// withheld and the note below says so — so closing is not refused: a refusal protected
	// nothing and cost a click (self-review on #307).
	if vgui.small_button(if app.script_edit { 'Close editor' } else { 'Edit' }) {
		app.script_edit = !app.script_edit
	}
	if busy {
		vgui.same_line()
		vgui.text_dim('running…')
	}
	if app.script_file.dirty {
		how := if app.script_edit { '' } else { ' (Edit to save or discard)' }
		vgui.text_colored(230, 170, 70,
			'save ${app.script_file.loaded} first — Run executes the file${how}')
	}
	if !app.running {
		// A suite run from here talks to the simulated ECUs the RUN hosts. Stopped, nothing
		// answers, and every diagnostic test reports a timeout with nothing on screen to say why.
		vgui.text_dim('measurement stopped — simulated ECUs are not hosted until Start, so a diagnostic suite times out')
	}
	if app.script_edit {
		draw_script_editor(mut app)
	}
	vgui.separator_text('output')
	draw_copyable_log(mut app, '##script', app.script_cache)
	vgui.end()
}

// draw_script_editor is the Configuration File tab's edit box, over the script (#270): the same
// TextFile — loaded once per path, never over unsaved edits, Save writes back to the file that
// was loaded, Reload discards. No syntax check here — Lua reports its own errors, with a line
// number, at Run.
fn draw_script_editor(mut app App) {
	path := vgui.buf_str(app.script_path_buf).trim_space()
	// An empty field with nothing at stake: the hint. With unsaved edits the strip stays, or
	// Save and Discard would both vanish with the path (self-review on #307).
	if path == '' && !app.script_file.dirty {
		vgui.text_dim('type a script path, or Browse… for one')
		return
	}
	if path != '' {
		app.script_file.load(path)
	}
	// The path field moved on while the buffer holds unsaved edits to the old file: the
	// buffer stays, and says whose it is, rather than being replaced under the typist. The
	// buttons it names are the strip's: Discard edits re-reads the field's file, i.e. switches.
	shown := if app.script_file.dirty && app.script_file.loaded != path {
		if path == '' {
			'editing ${app.script_file.loaded} — the path field is empty: Save, or Discard edits'
		} else {
			'editing ${app.script_file.loaded} — Save it, or Discard edits to switch to ${path}'
		}
	} else {
		app.script_file.loaded
	}
	match draw_textfile_strip(mut app.script_file, 'script', 'Save script', app.script_file.dirty,
		shown, app.script_file.loaded != '') {
		.external {
			app.open_in_editor(app.script_file.loaded)
		}
		.save {
			app.script_file.write() or {
				app.script_file.err = 'save failed: ${err}'
				app.notify('script not saved: ${err}')
				return
			}
			app.notify('saved -> ${app.script_file.loaded}')
		}
		.reload {
			app.script_file.invalidate()
			if path != '' {
				app.script_file.load(path)
			}
		}
		.none {}
	}

	// The divider between the editor and the output (#306): panerule — clamped before the box is
	// drawn, a drag persists, the clamp does not, stored unscaled.
	sc := app.prefs.ui_scale
	ed_min := 80 * sc
	ed_max := vgui.content_avail_h() - 120 * sc // the output keeps a few lines
	ed_h, kept := panerule.drawn(app.script_ed_h, 260, sc, ed_min, ed_max)
	app.script_ed_h = kept
	if vgui.text_edit_code('##scripttext', mut app.script_file.buf, ed_h) {
		app.script_file.dirty = true
	}
	moved := vgui.splitter_h('##script_split', ed_h, ed_min, ed_max)
	app.script_ed_h = app.pane_moved('script_editor', app.script_ed_h, ed_h, moved, sc)
}

module main

import os
import blobly.candb
import blobly.project
import blobly.restbus
import vgui

// RestbusNewUi is the New rest bus dialog: the databases, one bus each, where each bus is
// attached, and the ECU under test. What it makes is restbus.create's project; the dialog
// collects the plan and shows what create says about it as it stands. Create replaces the
// project with the new, unsaved one, as opening an .e3proj does, so a Cancel or a refused plan
// keeps the open project. Not modal: Add database... opens the file picker beside it.
//
// With a recording, each bus also learns what its database does not state, into files beside
// the project — so Create asks where the project goes, reads the recording off the GUI thread
// (RestbusJob), writes the files and opens the project it wrote.
struct RestbusNewUi {
mut:
	open     bool
	rows     []RestbusRow
	sut      map[string]bool // ticked ECUs under test, by name
	name_buf []u8            // the project's name
	adapters []string
	picked   string // why the last picked file added no bus; '' when it added one
	rec      string // a recording the buses learn from; '' for none
	no_diag  bool   // 'Include diagnostics' unticked: no node answers the ECU under test's requests
	replace  bool   // with a recording: files that exist where Create writes are replaced
	// the Create with a recording being read; nil for none. A job the dialog lets go of is
	// nobody's: its result is dropped and nothing is written
	job &RestbusJob = unsafe { nil }
	// why the last Create with a recording wrote nothing; '' once another is asked for
	failed string
	// what restbus.create says about the plan `seen` spells: its notes, or why it is refused
	seen  string
	notes []string
	err   string
}

// RestbusRow is one bus: a database as picked, what it says about its bus, and where it goes.
struct RestbusRow {
mut:
	ref      string
	facts    restbus.BusFacts
	name_buf []u8
	adapter  int // index into RestbusNewUi.adapters
	addr_buf []u8
	// with a recording: the recorded bus it learns from; empty is the one whose ids its
	// database defines
	rec_buf []u8
}

// RestbusJob is one Create with a recording: what restbus.create_at made of the plan for the
// project file `path`, read by restbus_job on a thread of its own. Its result is written and
// read under app.mu.
@[heap]
struct RestbusJob {
	path    string // the project file to write
	replace bool
mut:
	done    bool
	err     string
	created restbus.Created
}

const restbus_rows = 10 // buses shown before the table scrolls
const restbus_name_cap = 48 // a bus's name, as long as the Configuration panel keeps a row's
const restbus_recorded_cap = 128 // a recorded bus, as its recording names it

// open_restbus_new opens the dialog, as it was left.
fn (mut app App) open_restbus_new() {
	if app.restbus_new.adapters.len == 0 {
		app.restbus_new.adapters = import_adapters()[1..]
		app.restbus_new.name_buf = mkbuf('Rest bus', 64)
	}
	app.restbus_new.open = true
}

// close_restbus_new closes the dialog, and the file picker where it was opened from it. A
// recording being read is let go of: nothing is written.
fn (mut app App) close_restbus_new() {
	app.restbus_new.open = false
	app.restbus_new.job = unsafe { nil }
	if app.fb_target in ['restbus_db', 'restbus_rec', 'restbus_save'] {
		app.fb_open = false
	}
}

// restbus_add_db adds a bus per database the picked file gives (restbus.database_refs), each on
// the first offered adapter — an in-process bus, so the result runs with no hardware. A file
// that adds none says why in the dialog.
fn (mut app App) restbus_add_db(path string) {
	app.restbus_new.picked = ''
	refs := restbus.database_refs(path) or {
		app.restbus_new.picked = '${os.file_name(path)}: ${err}'
		return
	}
	for ref in refs {
		if app.restbus_new.rows.any(it.ref == ref) {
			app.restbus_new.picked = '${os.file_name(ref)} is already a bus here'
			continue
		}
		facts := restbus.bus_facts([ref]) or {
			app.restbus_new.picked = err.msg()
			continue
		}
		taken := app.restbus_new.rows.map(vgui.buf_str(it.name_buf).trim_space())
		stem := facts.name.limit(restbus_name_cap - 4) // room for the number a taken name gets
		mut name := stem
		for n := 2; name in taken; n++ {
			name = '${stem}_${n}'
		}
		app.restbus_new.rows << RestbusRow{
			ref:      ref
			facts:    facts
			name_buf: mkbuf(name, restbus_name_cap)
			addr_buf: mkbuf(default_address(app.restbus_new.adapters[0], name, app.restbus_taken(-1)),
				cfg_address_cap)
			rec_buf:  mkbuf('', restbus_recorded_cap)
		}
	}
}

// restbus_taken is the addresses the dialog's rows hold, but row `skip`'s.
fn (app &App) restbus_taken(skip int) []string {
	mut out := []string{}
	for k, r in app.restbus_new.rows {
		if k != skip {
			out << vgui.buf_str(r.addr_buf).trim_space()
		}
	}
	return out
}

// ecus is the nodes that may be ticked under test: every row's, those that send first.
fn (ui RestbusNewUi) ecus() []string {
	mut out := []string{}
	for r in ui.rows {
		for e in r.facts.ecus {
			if e !in out {
				out << e
			}
		}
	}
	return out
}

// plan is the dialog's rows as restbus.create takes them, each carrying its database as the
// dialog loaded it, so asking about the plan as it is edited reads no file.
fn (ui RestbusNewUi) plan() restbus.Plan {
	mut buses := []restbus.BusPlan{}
	for r in ui.rows {
		buses << restbus.BusPlan{
			name:      vgui.buf_str(r.name_buf).trim_space()
			iface:     project.compose_iface(ui.adapters[r.adapter], vgui.buf_str(r.addr_buf).trim_space())
			databases: [r.ref]
			loaded:    r.facts.loaded
		}
	}
	return restbus.Plan{
		name:        vgui.buf_str(ui.name_buf).trim_space()
		under_test:  ui.ecus().filter(ui.sut[it])
		buses:       buses
		diagnostics: !ui.no_diag
	}
}

// learning_plan is the plan with the recording, and each row's recorded bus where one is typed.
// Its databases are the ones the dialog loaded and showed, so the job reads no file but the
// recording.
fn (ui RestbusNewUi) learning_plan() restbus.Plan {
	base := ui.plan()
	mut buses := []restbus.BusPlan{}
	for k, b in base.buses {
		buses << restbus.BusPlan{
			...b
			recorded: vgui.buf_str(ui.rows[k].rec_buf).trim_space()
		}
	}
	return restbus.Plan{
		...base
		buses:     buses
		recording: ui.rec
	}
}

// dir is where the dialog's file pickers start once it has a database: beside the first one.
fn (ui RestbusNewUi) dir() string {
	if ui.rows.len == 0 {
		return ''
	}
	file, _ := candb.split_database_ref(ui.rows[0].ref)
	return os.dir(file)
}

// file_name is the project file the save picker proposes: named after the rest bus.
fn (ui RestbusNewUi) file_name() string {
	stem := restbus.file_stem(vgui.buf_str(ui.name_buf).trim_space()).to_lower()
	return if stem == '' { 'restbus.blobnet' } else { stem + '.blobnet' }
}

// created is restbus.create's answer to the plan as it stands. A row with no address is refused
// here: composed, an adapter with none reads as no interface, which create attaches in-process.
fn (ui RestbusNewUi) created() !restbus.Created {
	for r in ui.rows {
		if vgui.buf_str(r.addr_buf).trim_space() == '' {
			return error('${vgui.buf_str(r.name_buf).trim_space()}: give the ${ui.adapters[r.adapter]} address')
		}
	}
	return restbus.create(ui.plan(), '')
}

// restbus_preview asks about the plan again when it changed since the last ask.
fn (mut app App) restbus_preview() {
	plan := app.restbus_new.plan()
	sig := plan.name + '\n' + plan.under_test.join('\t') + '\n${plan.diagnostics}\n' +
		plan.buses.map('${it.name}\t${it.iface}\t${it.databases[0]}').join('\n') + '\n' +
		app.restbus_new.rows.map('${it.adapter}').join('\t')
	if sig == app.restbus_new.seen {
		return
	}
	app.restbus_new.seen = sig
	app.restbus_new.notes = []
	app.restbus_new.err = ''
	if plan.buses.len == 0 {
		return
	}
	c := app.restbus_new.created() or {
		app.restbus_new.err = err.msg()
		return
	}
	app.restbus_new.notes = c.notes
}

// restbus_as_shown is the rest bus made from the files as they are now, each read once more —
// or none, the dialog saying why: a refusal, or facts or notes other than it showed, which it
// then shows, so that nothing is made until Create is pressed on them.
fn (mut app App) restbus_as_shown() ?restbus.Created {
	mut changed := false
	for k, r in app.restbus_new.rows {
		now := restbus.bus_facts([r.ref]) or {
			app.restbus_new.err = err.msg()
			return none
		}
		changed = changed || now.rates != r.facts.rates || now.messages != r.facts.messages
			|| now.ecus != r.facts.ecus
		app.restbus_new.rows[k].facts = now
	}
	c := app.restbus_new.created() or {
		app.restbus_new.err = err.msg()
		return none
	}
	if changed || c.notes != app.restbus_new.notes {
		app.restbus_new.seen = ''
		app.restbus_new.picked = 'a database changed since it was added: this is what Create makes of it now'
		return none
	}
	return c
}

// restbus_new_confirm replaces the project with the rest bus, unsaved (restbus_as_shown). On a
// refusal the dialog stays open with the reason and the open project is kept.
fn (mut app App) restbus_new_confirm() bool {
	c := app.restbus_as_shown() or { return false }
	p := c.project
	app.new_project_named(p.name, 'new rest bus: ${p.channels.len} bus${if p.channels.len == 1 {
		''
	} else {
		'es'
	}}, ${p.under_test.join(', ')} under test')
	app.proj.under_test = p.under_test
	app.add_channels(p.channels)
	for n in c.notes {
		app.notify(n)
	}
	return true
}

// restbus_job reads the plan's recording and makes the rest bus for the job's project file,
// writing nothing: the dialog writes what a job it still holds made (restbus_job_poll).
fn restbus_job(app &App, plan restbus.Plan, job &RestbusJob) {
	mut a := unsafe { app }
	mut j := unsafe { job }
	c := restbus.create_at(job.path, plan) or {
		a.mu.lock()
		j.err = err.msg()
		j.done = true
		a.mu.unlock()
		vgui.wake() // the GUI's event-driven wait knows nothing of this thread
		return
	}
	a.mu.lock()
	j.created = c
	j.done = true
	a.mu.unlock()
	vgui.wake()
}

// restbus_create_at starts the Create with a recording for the project file `path` (`.blobnet`
// where it names no project extension). A project there, or a file where a bus's learned values
// may go, is refused before the recording is read, unless the dialog says to replace what exists.
fn (mut app App) restbus_create_at(path string) {
	p := project_file_named(path)
	plan := app.restbus_new.learning_plan()
	if !app.restbus_new.replace {
		mut outs := [p]
		outs << plan.learned_files(p).map(os.join_path(os.dir(p), it))
		for f in outs {
			if os.exists(f) {
				app.restbus_new.failed = '${f} exists: name another file, or tick "replace existing files"'
				return
			}
		}
	}
	job := &RestbusJob{
		path:    p
		replace: app.restbus_new.replace
	}
	app.restbus_new.failed = ''
	app.restbus_new.job = job
	spawn restbus_job(app, plan, job)
}

// restbus_job_poll takes the result of the job the dialog waits for, once it is done: a refusal
// stays in the dialog; else the profiles and the project are written and the project opened, as
// File ▸ Open opens one. True once the project is open.
fn (mut app App) restbus_job_poll() bool {
	if isnil(app.restbus_new.job) {
		return false
	}
	app.mu.lock()
	done := app.restbus_new.job.done
	err := app.restbus_new.job.err
	c := app.restbus_new.job.created
	app.mu.unlock()
	if !done {
		return false
	}
	path := app.restbus_new.job.path
	replace := app.restbus_new.job.replace
	app.restbus_new.job = unsafe { nil }
	if err != '' {
		app.restbus_new.failed = err
		return false
	}
	c.write(path, replace) or {
		app.restbus_new.failed = err.msg()
		return false
	}
	app.load_project(path)
	for n in c.notes {
		app.notify(n)
	}
	return true
}

fn draw_restbus_new(mut app App) {
	sc := app.prefs.ui_scale
	if app.restbus_job_poll() {
		app.close_restbus_new()
		app.restbus_new = RestbusNewUi{}
		return
	}
	app.restbus_preview()
	ecus := app.restbus_new.ecus()
	vgui.set_next_window(140, 90, 1080, 600)
	vis, op := vgui.begin_dialog('New rest bus', app.restbus_new.open)
	if !op {
		app.close_restbus_new()
	}
	if !vis {
		vgui.end()
		return
	}
	vgui.text('A rest bus simulates every node of each bus but the ECU under test.')
	vgui.text_dim('Add the databases, one bus each. A bus runs at what its database states; the project reads the files where they are.')
	// the plan is as Create... took it while the project's file is asked for and the recording read
	reading := !isnil(app.restbus_new.job)
	vgui.begin_disabled(reading || (app.fb_open && app.fb_target == 'restbus_save'))
	vgui.text('project')
	vgui.same_line()
	vgui.set_next_item_width(260 * sc)
	vgui.input_text('##rbname', mut app.restbus_new.name_buf)
	vgui.same_line()
	if vgui.button('Add database...') {
		app.open_browser('restbus_db')
	}
	vgui.same_line()
	if vgui.button('Recording...') {
		app.open_browser('restbus_rec')
	}
	vgui.set_item_tooltip('Optional: a recording of the real network (.mf4, candump .log). Each bus learns from it what its database does not state — cycles and usual values — into files beside the project.')
	if app.restbus_new.rec != '' {
		vgui.text('recording')
		vgui.same_line()
		vgui.text(os.file_name(app.restbus_new.rec))
		vgui.set_item_tooltip(app.restbus_new.rec)
		vgui.same_line()
		if vgui.small_button('x##rbrec') {
			app.restbus_new.rec = ''
		}
		vgui.set_item_tooltip('create from the databases alone')
	}
	ui := app.restbus_new
	learns := ui.rec != ''
	mut remove := -1
	boxed := ui.rows.len > restbus_rows
	if boxed {
		vgui.child_wh('##restbus_box', vgui.content_avail_w(), f32(restbus_rows + 1) * (vgui.frame_height() +
			4 * sc))
	}
	// a column more with a recording: a table of its own, since a table keeps its columns
	if ui.rows.len > 0
		&& vgui.table_begin_flat(if learns { '##restbus_learns' } else { '##restbus_new' }, if learns {
		9
	} else {
		8
	}) {
		// narrower with the recorded bus beside them, so the address keeps its room
		trim := if learns { f32(18) } else { f32(0) }
		vgui.table_setup_col('bus', (150 - trim) * sc)
		vgui.table_setup_col('database', (160 - trim) * sc)
		vgui.table_setup_col('bitrate', (130 - trim) * sc)
		vgui.table_setup_col('data rate', (130 - trim) * sc)
		vgui.table_setup_col('messages', 65 * sc)
		vgui.table_setup_col('adapter', (130 - trim) * sc)
		vgui.table_setup_col('address', 0)
		if learns {
			vgui.table_setup_col('recorded bus', 100 * sc)
		}
		vgui.table_setup_col('##rm', 28 * sc)
		vgui.table_headers()
		for k, r in ui.rows {
			vgui.table_row()
			vgui.table_next_col()
			vgui.set_next_item_width(-1)
			vgui.input_text('##rbbus${k}', mut app.restbus_new.rows[k].name_buf)
			vgui.table_cell(os.file_name(r.ref))
			vgui.set_item_tooltip(r.ref)
			vgui.table_cell(rate_text(r.facts.rates.bitrate) + if r.facts.rates.no_baudrate {
				' (unstated)'
			} else {
				''
			})
			vgui.table_cell(if !r.facts.rates.fd {
				'classic'
			} else if r.facts.rates.no_fd_rate {
				'${rate_text(r.facts.rates.bitrate)} (unstated)'
			} else {
				rate_text(r.facts.rates.data_bitrate)
			})
			vgui.table_cell('${r.facts.messages}')
			vgui.table_next_col()
			vgui.set_next_item_width(-1)
			pick := vgui.combo('##rbad${k}', ui.adapters, r.adapter)
			if pick != r.adapter {
				app.restbus_new.rows[k].adapter = pick
				addr := default_address(ui.adapters[pick], vgui.buf_str(r.name_buf).trim_space(),
					app.restbus_taken(k))
				app.restbus_new.rows[k].addr_buf = mkbuf(addr, cfg_address_cap)
			}
			vgui.table_next_col()
			vgui.set_next_item_width(-1)
			vgui.input_text('##rbaddr${k}', mut app.restbus_new.rows[k].addr_buf)
			if learns {
				vgui.table_next_col()
				vgui.set_next_item_width(-1)
				vgui.input_text('##rbrecbus${k}', mut app.restbus_new.rows[k].rec_buf)
				vgui.set_item_tooltip('The recorded bus this one learns from, as the recording names it. Empty: the one whose ids its database defines.')
			}
			vgui.table_next_col()
			if vgui.small_button('x##rbrm${k}') {
				remove = k
			}
			vgui.set_item_tooltip('leave this bus out')
		}
		vgui.table_end()
	}
	if boxed {
		vgui.child_end()
	}
	if remove >= 0 {
		app.restbus_new.rows.delete(remove)
	}
	if ui.picked != '' {
		vgui.text_colored_wrapped(230, 110, 90, ui.picked)
	}
	if ui.rows.len == 0 {
		vgui.text_dim('no database yet: Add database... takes a .dbc, or an .arxml (a bus per CAN cluster)')
	}
	vgui.separator_text('ECU under test')
	vgui.text_dim('Not simulated: what is real on the bench. Every other node that sends is simulated on its bus.')
	if ecus.len > 0 && vgui.table_begin_flat('##restbus_sut', ecu_cols) {
		for k, e in ecus {
			if k % ecu_cols == 0 {
				vgui.table_row()
			}
			vgui.table_next_col()
			app.restbus_new.sut[e] = vgui.checkbox('${e}##rbsut${k}', ui.sut[e])
		}
		vgui.table_end()
	}
	app.restbus_new.no_diag = !vgui.checkbox('Include diagnostics', !ui.no_diag)
	vgui.set_item_tooltip('Each node the ECU under test sends UDS requests to answers them. Unticked: traffic only, no node gets a diagnostic server. Ticked, each can still be switched off in the Simulation panel, while running too.')
	vgui.separator_text('What Create makes')
	if ui.err != '' {
		vgui.text_colored_wrapped(230, 110, 90, ui.err)
	}
	for n in ui.notes {
		vgui.text_wrapped(n)
	}
	if learns && ui.err == '' && ui.notes.len > 0 {
		vgui.text_dim('and what each bus learns from ${os.file_name(ui.rec)}: read at Create, written beside the project, said in the Log')
	}
	if ui.failed != '' {
		vgui.text_colored_wrapped(230, 110, 90, ui.failed)
	}
	vgui.end_disabled()
	vgui.separator()
	if reading {
		vgui.text('reading ${os.file_name(ui.rec)} ...')
	} else if learns {
		if vgui.button('Create...') && ui.rows.len > 0 {
			app.restbus_new.failed = ''
			if _ := app.restbus_as_shown() {
				app.open_browser('restbus_save')
			}
		}
		vgui.set_item_tooltip('Asks where the project goes, writes it and what each bus learned beside it, and opens it in place of the open project')
		vgui.same_line()
		app.restbus_new.replace = vgui.checkbox('replace existing files', ui.replace)
	} else {
		if vgui.button('Create') {
			if app.restbus_new_confirm() {
				app.close_restbus_new()
				app.restbus_new = RestbusNewUi{}
			}
		}
		vgui.set_item_tooltip('Replaces the open project with the rest bus, unsaved: File ▸ Save As keeps it')
	}
	vgui.same_line()
	if vgui.button('Cancel') {
		app.close_restbus_new()
	}
	vgui.end()
}

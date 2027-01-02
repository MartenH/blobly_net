// A rest bus created from its databases and the ECU under test: the project `restbus --create`,
// the C ABI's `bb_restbus_create` and Python's `blobly.restbus.create` all get from `create`. One bus
// per plan entry, its rates and CAN-FD setting as its databases state them, the ECU under test
// named once (`under_test:`) so every bus simulates each other node its database gives a
// message to send. It writes references, never a copy of a database. With a recording, each bus
// also gets the profile the recording teaches (learn.v), a file beside the project its row names
// with `learned:`. A node the ECU under test sends diagnostic requests to gets the server that
// answers them (diag.v).
module restbus

import arrays
import os
import blobly.candb
import blobly.player
import blobly.project

// BusPlan is one bus of the rest bus: the databases describing it and where it is attached.
pub struct BusPlan {
pub mut:
	// the row's name; '' takes the first database's file name without its extension
	name string
	// the files as the caller reaches them; one cluster of an ARXML is `file.arxml#Cluster`
	databases []string
	// where it is attached, as a project's `interface:` reads (`can0`, `pcan:PCAN_USBBUS1`,
	// `vector:1`, `inproc:NAME`); '' is an in-process bus named after the row
	iface string
	// the databases as already loaded, one per entry of `databases` (bus_facts gives them): a
	// caller asking about a plan again as it is edited does not read the files again. Empty:
	// read here
	loaded []candb.Loaded
	// with a recording: the recorded bus this one's profile is learned from, by its label or the
	// recording's own name for it; '' is the one whose ids its databases define (match_buses)
	recorded string
}

// called is the bus's name: the one given, else its first database's file name without its
// extension ('' for a bus with no database).
pub fn (bp BusPlan) called() string {
	if bp.name.trim_space() != '' {
		return bp.name.trim_space()
	}
	refs := bp.databases.map(it.trim_space()).filter(it != '')
	return if refs.len > 0 { stem(refs[0]) } else { '' }
}

// bus_named is where the bus of that name is among `buses`.
pub fn bus_named(buses []BusPlan, name string) !int {
	names := buses.map(it.called())
	i := names.index(name)
	if i < 0 {
		return error('no bus ${name} (buses: ${names.join(', ')})')
	}
	return i
}

// Plan is what a rest bus is created from.
pub struct Plan {
pub mut:
	name       string // the project's name; '' is 'Rest bus'
	under_test []string
	buses      []BusPlan
	// a recording of the buses (an `.mf4` or a candump `.log`) each bus's profile is learned
	// from; '' for none
	recording string
	// the folder beside the project the profiles go in; '' is `restbus` (create_file: the
	// project file's name without its extension)
	profiles_dir string
	// whether each node the ECU under test sends diagnostic requests to gets the server that
	// answers them (diag.v); false leaves every one out, and a note names them
	diagnostics bool = true
	// asked as the recording is read, and once more before a file is written, where given: true
	// gives the create up (Stopped) with nothing written
	stop fn () bool = unsafe { nil }
}

// Profile is one bus's profile as a recording taught it, and the track it names.
pub struct Profile {
pub:
	row     int    // the bus, by its place in the project
	file    string // where it goes, as the row's `learned:` names it from the project
	learned project.Learned
	// the track's file beside it, from the project, and its text (candump); '' for a bus
	// with no message on no cycle
	track_file string
	track      string
}

// Created is the project and what there is to say about it: what each bus simulates and leaves
// out, then what the recording taught each, then what was chosen where its databases do not
// settle it, then what the reader said about the files. `profiles` are the files the rows name
// with `learned:`, to be written beside the project (create_file does).
pub struct Created {
pub:
	project  project.Project
	notes    []string
	profiles []Profile
}

// parse_plan reads a plan written a line at a time, the form a C or Python caller hands over:
// `name=<project name>`, `under_test=<ECU>` (repeatable), per bus
// `bus=<name>|<interface>|<database>[|<database>...]`, name and interface each empty for its
// default, and for a rest bus that learns from a recording `recording=<file>` and, where a
// bus's recorded bus is to be named, `recorded=<bus name>|<recorded bus>` after that bus's line;
// `diagnostics=no` leaves out the servers that answer the ECU under test (`yes`, the default).
pub fn parse_plan(text string) !Plan {
	mut plan := Plan{}
	for raw in text.split_into_lines() {
		line := raw.trim_space()
		if line == '' {
			continue
		}
		key, value := line.split_once('=') or { return error('not a key=value line: ${line}') }
		match key.trim_space() {
			'name' {
				plan.name = value.trim_space()
			}
			'under_test' {
				plan.under_test << value.trim_space()
			}
			'bus' {
				parts := value.split('|').map(it.trim_space())
				if parts.len < 3 {
					return error('bus=<name>|<interface>|<database>, got: ${value}')
				}
				plan.buses << BusPlan{
					name:      parts[0]
					iface:     parts[1]
					databases: parts[2..].clone()
				}
			}
			'recording' {
				plan.recording = value.trim_space()
			}
			'diagnostics' {
				plan.diagnostics = match value.trim_space() {
					'yes' { true }
					'no' { false }
					else { return error('diagnostics=yes or diagnostics=no, got: ${value}') }
				}
			}
			'recorded' {
				bus, recorded := value.split_once('|') or {
					return error('recorded=<bus name>|<recorded bus>, got: ${value}')
				}
				i := bus_named(plan.buses, bus.trim_space()) or {
					return error('recorded=${value}: ${err.msg()}')
				}
				plan.buses[i].recorded = recorded.trim_space()
			}
			else {
				return error('unknown key `${key.trim_space()}` (name, under_test, bus, recording, recorded, diagnostics)')
			}
		}
	}
	return plan
}

// stem is a database reference's file name without directory, extension or `#Cluster`; for one
// cluster of an ARXML, the cluster.
fn stem(ref string) string {
	file, cluster := candb.split_database_ref(ref)
	if cluster != '' {
		return cluster
	}
	return os.file_name(file).all_before_last('.')
}

// file_stem is a name as a file's: every character but ASCII letters, digits, `.`, `_` and `-`
// an underscore.
pub fn file_stem(name string) string {
	mut out := []u8{cap: name.len}
	for c in name.bytes() {
		out << if c.is_alnum() || c in [`.`, `_`, `-`] { c } else { `_` }
	}
	return out.bytestr()
}

// profile_file is the file a bus's profile goes in under `folder`: the bus's name as a file's,
// numbered where that is one of `taken` — lower-cased, since a file system may fold case.
fn profile_file(folder string, name string, taken []string) string {
	mut file := '${folder}/${file_stem(name)}.yaml'
	for n := 2; file.to_lower() in taken; n++ {
		file = '${folder}/${file_stem(name)}_${n}.yaml'
	}
	return file
}

// tracked_words says a bus's track in its note: how many messages came on no cycle, how many
// came as transfers, how many frames of them the track `file` holds, and, where the tracks hold
// only the recording's first `first_s` seconds (Report.tracks_s), that.
fn tracked_words(messages int, carried int, frames int, file string, first_s f64) string {
	of := if first_s > 0 { ', the recording\'s first ${first_s:.1f} s' } else { '' }
	mut what := []string{}
	if messages > 0 {
		what << counted(messages, 'message that came on no cycle', 'messages that came on no cycle')
	}
	if carried > 0 {
		what << if messages > 0 {
			'${carried} that came as transfers'
		} else {
			counted(carried, 'message that came as transfers', 'messages that came as transfers')
		}
	}
	return '${what.join(' and ')} (${counted(frames, 'frame', 'frames')} in ${file}${of})'
}

// track_file is the file the track of the profile at `profile` goes in: beside it, named as it is.
fn track_file(profile string) string {
	return profile.all_before_last('.') + '.log'
}

// learned_files is every file a create of the plan for the project file `path` may write for
// a bus, from the project's directory: each bus's profile and its track, as if every bus
// learned something and left messages to a track.
pub fn (plan Plan) learned_files(path string) []string {
	folder := learned_dir(path)
	mut profiles := []string{}
	for bp in plan.buses {
		profiles << profile_file(folder, bp.called(), profiles.map(it.to_lower()))
	}
	mut files := []string{}
	for f in profiles {
		files << [f, track_file(f)]
	}
	return files
}

// counted is `n` of a thing, in the singular for one.
fn counted(n int, one string, many string) string {
	return '${n} ${if n == 1 { one } else { many }}'
}

// learn reads the plan's recording through each row's databases and gives the rows their
// profiles (the project's `learned:` references, under `folder`) and the notes: per bus, the
// recorded bus it learned from and what it learned; the recorded buses read through no
// database; and what cover_file says of the whole. A bus is learned from the recorded bus its
// plan names, else the one whose ids its databases define — of several, the one with the most
// frames, the rest said. A bus that learns nothing gets no file; one with messages that came
// on no cycle gets their frames as its track, in a file beside its profile. Also returned: per
// row, the diagnostics of the recorded bus it learned from (diag.v), empty for a row with none.
fn learn(plan Plan, mut p project.Project, row_dbs []candb.Database, folder string) !([]Profile, []DiagRead, []string) {
	recording := plan.recording.trim_space()
	mut pins := []Pin{}
	for i, bp in plan.buses {
		if bp.recorded.trim_space() != '' {
			pins << Pin{
				bus:    bp.recorded.trim_space()
				source: i
			}
		}
	}
	mut sources := []Source{}
	for i, db in row_dbs {
		sources << Source{
			name: p.channels[i].name
			db:   db
		}
	}
	rep := cover_file(recording, Options{
		under_test: p.under_test
		sources:    sources
		pins:       pins
		learn:      true
		stop:       plan.stop
	}) or {
		if err is Stopped {
			return err
		}
		return error('${recording}: ${err.msg()}')
	}
	mut profiles := []Profile{}
	mut notes := []string{}
	mut files := []string{}
	mut diag := []DiagRead{len: p.channels.len}
	for i, row in p.channels {
		// every row takes its name, learned or not, so a file is named as learned_files says
		file := profile_file(folder, row.name, files)
		files << file.to_lower()
		read := rep.buses.filter(it.database == row.name)
		if read.len == 0 {
			continue // cover_file's own note says no recorded bus is read through it
		}
		mut b := read[0]
		for other in read {
			if (other.pinned && !b.pinned) || (other.pinned == b.pinned && other.frames > b.frames) {
				b = other
			}
		}
		l := b.learnt
		diag[i] = b.diag
		mut what := []string{}
		if l.cycles > 0 {
			what << counted(l.cycles, 'cycle its databases do not state', 'cycles its databases do not state')
		}
		if l.changed > 0 {
			what << counted(l.changed, 'cycle they state otherwise', 'cycles they state otherwise')
		}
		if l.values > 0 {
			what << counted(l.values, 'signal value', 'signal values')
		}
		if l.windows > 0 {
			what << counted(l.windows, 'protected window its sender does not populate',
				'protected windows their senders do not populate')
		}
		tracks := l.tracked.len > 0
		if tracks {
			// a message that came both ways is one that came on no cycle
			only := l.carried.filter(it.only).len
			what << tracked_words(l.tracked.len - only, only, b.track.frames.len, track_file(file),
				rep.tracks_s)
		}
		mut line := '${row.name}: learned from recorded bus ${b.bus} (${b.span_s:.1f} s, ${b.frames} frames): '
		if l.messages.len == 0 {
			line += 'nothing its databases do not state'
		} else {
			// the track as its file gives it back, so the project made is the project read
			text := if tracks { b.track.to_log(b.bus) } else { '' }
			span_s := b.track.span_ms / 1000.0
			profile := project.Learned{
				recording:  os.file_name(recording)
				bus:        b.bus
				messages:   l.messages
				track_file: if tracks { os.file_name(track_file(file)) } else { '' }
				track_s:    if tracks { span_s } else { 0.0 }
			}.with_layouts(row_dbs[i], b.track)
			p.channels[i].learned = file
			p.channels[i].profile = profile
			if tracks {
				p.channels[i].track, _ = project.track_of(text, span_s)
			}
			profiles << Profile{
				row:        i
				file:       file
				learned:    profile
				track_file: if tracks { track_file(file) } else { '' }
				track:      text
			}
			line += '${what.join(', ')}, in ${file}'
		}
		notes << line
		if l.misfits > 0 {
			notes << '${row.name}: ${counted(l.misfits, 'message', 'messages')} came as transfers of another length, or to another address, than the database gives: sent as the database says'
		}
		rest := read.filter(it.bus != b.bus).map(it.bus)
		if rest.len > 0 {
			notes << '${row.name}: recorded bus ${rest.join(', ')} reads through its databases too; not learned from'
		}
	}
	for m in rep.unread {
		notes << 'recorded bus ${m.bus}: read through no database: ${m.why}'
	}
	notes << rep.notes
	return profiles, diag, notes
}

// create builds the project of a rest bus. `dir` is the directory its file will be in, which the
// database references are written relative to. Refused, before anything is built, for a plan
// with no bus or no ECU under test, a bus with no database or one that does not load, two buses
// of one name or on one wire, an interface a CAN row cannot be moved onto
// (project.iface_override_refusal: another kind, or one carrying a rate or a mode), and an ECU
// under test no database names (player.unknown_everywhere: a misspelt name leaves nothing out,
// and the result looks like a working rest bus). One that only receives here is named and sends
// nothing, so every sender is simulated; that is said.
pub fn create(plan Plan, dir string) !Created {
	if plan.buses.len == 0 {
		return error('no bus: a rest bus needs at least one database')
	}
	under_test := plan.under_test.map(it.trim_space()).filter(it != '')
	if under_test.len == 0 {
		return error('no ECU under test: name the node that is real on the bench')
	}
	mut rows := []project.Channel{}
	mut row_dbs := []candb.Database{} // each row's databases merged
	mut notes := []string{} // what was chosen for a bus its databases do not settle
	mut said := []string{} // what the reader said about the files, each line once
	mut wires := map[string]string{} // wire -> the row on it
	for bp in plan.buses {
		refs := bp.databases.map(it.trim_space()).filter(it != '')
		if refs.len == 0 {
			return error('${if bp.name != '' { bp.name } else { 'a bus' }} has no database')
		}
		name := bp.called()
		if rows.any(it.name == name) {
			return error('two buses are named ${name}')
		}
		mut dbs := []candb.Database{}
		mut rates := []string{} // what each file states its bus runs at, and its data phase
		mut data_rates := []string{}
		for k, ref in refs {
			loaded := if bp.loaded.len == refs.len {
				bp.loaded[k]
			} else {
				candb.open_database(ref) or { return error('${name}: ${ref}: ${err.msg()}') }
			}
			dbs << loaded.db
			// but for the records it does not read; an ARXML's report is its file's, whichever
			// cluster is asked for
			for n in loaded.notes {
				if n !in loaded.unread && n !in said {
					said << n
				}
			}
			b, d := project.stated_rates(loaded.db)
			if b > 0 {
				rates << '${os.file_name(ref)} ${b}'
			}
			if d > 0 {
				data_rates << '${os.file_name(ref)} ${d}'
			}
			if loaded.db.arxml.name == '' && loaded.db.bus.bus_type != ''
				&& !loaded.db.bus.bus_type.to_lower().starts_with('can') {
				notes << '${name}: ${os.file_name(ref)} calls its bus "${loaded.db.bus.bus_type}", not CAN; created as a CAN bus all the same'
			}
		}
		stated := project.database_rates(dbs)
		mut row := project.Channel{
			name:         name
			adapter:      'virtual'
			address:      name
			iface:        project.compose_iface('virtual', name)
			typ:          if stated.fd { 'canfd' } else { 'can' }
			fd:           stated.fd
			bitrate:      stated.bitrate
			data_bitrate: if stated.fd { stated.data_bitrate } else { 0 }
			databases:    refs.map(project.asset_ref(dir, it))
			// the ECU under test is real: no built-in diagnostic server answers beside it
			builtin_uds: false
		}
		// attached where the plan says, by the rule a row's interface is replaced for a run
		if bp.iface.trim_space() != '' {
			if why := project.iface_override_refusal(row, bp.iface) {
				return error('${name}: ${why}')
			}
			row.adapter, row.address = project.decompose_iface(bp.iface)
			row.iface = project.compose_iface(row.adapter, row.address)
		}
		if why := row.address_config_error() {
			return error('${name} on ${row.iface}: ${why}')
		}
		wire := project.import_wire(row.adapter, row.iface)
		if other := wires[wire] {
			return error('${other} and ${name} are both on ${row.iface}: a wire carries one bus')
		}
		wires[wire] = name
		if stated.no_baudrate {
			notes << '${name}: its databases state no baudrate; set to ${project.default_bitrate}'
		}
		if rates.map(it.all_after_last(' ')).any(it != '${stated.bitrate}') {
			notes << '${name}: its databases state different baudrates (${rates.join(', ')}); set to the first, ${stated.bitrate}'
		}
		if stated.fd && data_rates.map(it.all_after_last(' ')).any(it != '${stated.data_bitrate}') {
			notes << '${name}: its databases state different CAN-FD data rates (${data_rates.join(', ')}); set to the first, ${stated.data_bitrate}'
		}
		if stated.fd && row.data_bitrate == 0 {
			notes << '${name}: CAN-FD with no data rate stated; the data phase runs at the arbitration rate'
		}
		rows << row
		row_dbs << candb.merge_dbs(dbs)
	}
	unknown := player.unknown_everywhere(row_dbs, under_test)
	if unknown.len > 0 {
		mut named := []string{}
		for db in row_dbs {
			for n in arrays.append(project.db_senders(db), db.nodes) {
				if n !in named {
					named << n
				}
			}
		}
		return error('${unknown.join(', ')}: no database names such a node, so nothing would be left out for it; the nodes they name: ${named.join(', ')}')
	}
	mut p := project.Project{
		name:       if plan.name.trim_space() != '' { plan.name.trim_space() } else { 'Rest bus' }
		under_test: under_test
		channels:   rows
	}
	p.version = project.version_for(p)
	for c in project.destination_conflicts(rows) {
		return error(c)
	}
	// what each bus will simulate, as a run derives it
	mut made := []string{}
	for i, db in row_dbs {
		p.derive_rest(i, db)
		rest := p.channels[i].rest
		real := under_test.filter(it in project.db_senders(db))
		left := if real.len > 0 {
			'${real.join(', ')} left out'
		} else {
			'${under_test.join(', ')} sends nothing here'
		}
		rate := if rows[i].fd { 'CAN-FD ${rows[i].bitrate}' } else { '${rows[i].bitrate}' }
		sim := if rest.len > 0 { rest.join(', ') } else { 'no node' }
		made << '${rows[i].name} on ${rows[i].iface} (${rate}): simulates ${sim}; ${left}'
		p.channels[i].rest = []
	}
	made << project.under_test_notes(under_test, row_dbs)
	// what the recording teaches each bus
	mut profiles := []Profile{}
	mut diag := []DiagRead{len: rows.len}
	if plan.recording.trim_space() == '' {
		for bp in plan.buses {
			if bp.recorded.trim_space() != '' {
				return error('${bp.called()}: recorded bus ${bp.recorded.trim_space()} is named and no recording is given')
			}
		}
	} else {
		folder := if plan.profiles_dir.trim_space() != '' {
			plan.profiles_dir.trim_space()
		} else {
			'restbus'
		}
		learnt, read, taught := learn(plan, mut p, row_dbs, folder)!
		profiles = learnt.clone()
		diag = read.clone()
		made << taught
	}
	// the nodes that answer the ECU under test's diagnostic requests, each with its server
	for i, db in row_dbs {
		nodes, said_of := diagnostics(db, under_test, p.channels[i], diag[i])
		if !plan.diagnostics {
			if nodes.len > 0 {
				made << '${p.channels[i].name}: diagnostics left out: the requests the ECU under test sends ${nodes.map(it.name).join(', ')} get no answer'
			}
			// one the database does not mark as an answer is a message like any other to a run
			for n in nodes {
				u := n.uds or { continue }
				m := db.messages[db.message_index(u32(u.tx), u.tx > 0x7FF) or { continue }]
				if m.cyclic_period() > 0 {
					made << '${p.channels[i].name}: ${n.name} sends ${m.name}, which it answers on, every ${m.cyclic_period()} ms: its database gives it that cycle and does not mark it as a diagnostic answer; untick it in the Simulation panel'
				}
			}
			continue
		}
		p.channels[i].nodes << nodes
		made << said_of.map('${p.channels[i].name}: ${it}')
	}
	p.version = project.version_for(p)
	return Created{
		project:  p
		notes:    arrays.append(arrays.append(made, notes), said)
		profiles: profiles
	}
}

// learned_dir is the folder beside the project file `path` its buses' learned files go in: named
// as the file is, without its extension.
pub fn learned_dir(path string) string {
	file := os.file_name(path)
	// a project file with no extension is not its own folder
	return if file.contains('.') { file.all_before_last('.') } else { '${file}_learned' }
}

// create_at is create for a rest bus whose project file will be `path`: the database references
// from its directory, and the profiles in a folder beside it named as the file is, without its
// extension. Nothing is written.
pub fn create_at(path string, plan Plan) !Created {
	mut named := plan
	if named.profiles_dir.trim_space() == '' {
		named.profiles_dir = learned_dir(path)
	}
	// the directory as named: asset_ref resolves it through its links, which abs_path's
	// collapsing of `..` on paper would get wrong
	return create(named, os.dir(path))
}

// write writes what create_at made for `path`: each bus's profile and its track, then the
// project. Refused, with nothing written, where the project file, a profile's or a track's
// exists unless `overwrite`.
pub fn (c Created) write(path string, overwrite bool) ! {
	dir := os.dir(path)
	if !overwrite {
		if os.exists(path) {
			return error('${path} exists; name another file, or say to overwrite it')
		}
		for pr in c.profiles {
			for f in [pr.file, pr.track_file] {
				if f != '' && os.exists(os.join_path(dir, f)) {
					return error('${os.join_path(dir, f)} exists; name another project file, or say to overwrite it')
				}
			}
		}
	}
	for pr in c.profiles {
		file := os.join_path(dir, pr.file)
		os.mkdir_all(os.dir(file))!
		os.write_file(file, pr.learned.to_yaml())!
		if pr.track_file != '' {
			os.write_file(os.join_path(dir, pr.track_file), pr.track)!
		}
	}
	c.project.save(path)!
}

// create_file creates the rest bus and writes its project to `path` — and, where the plan names
// a recording, each bus's profile beside it (create_at, write). An existing project file is
// refused before anything is read.
pub fn create_file(path string, plan Plan, overwrite bool) !Created {
	if os.exists(path) && !overwrite {
		return error('${path} exists; name another file, or say to overwrite it')
	}
	c := create_at(path, plan)!
	if plan.stop != unsafe { nil } && plan.stop() {
		return Stopped{}
	}
	c.write(path, overwrite)!
	return c
}

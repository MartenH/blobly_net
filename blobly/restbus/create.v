// A rest bus created from its databases and the ECU under test: the project `restbus --create`,
// the C ABI's `bb_restbus_create` and Python's `blobly.restbus.create` all get from `create`. One bus
// per plan entry, its rates and CAN-FD setting as its databases state them, the ECU under test
// named once (`under_test:`) so every bus simulates each other node its database gives a
// message to send. It writes references, never a copy of a database.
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
}

// Plan is what a rest bus is created from.
pub struct Plan {
pub mut:
	name       string // the project's name; '' is 'Rest bus'
	under_test []string
	buses      []BusPlan
}

// Created is the project and what there is to say about it: what each bus simulates and leaves
// out, then what was chosen where its databases do not settle it, then what the reader said
// about the files.
pub struct Created {
pub:
	project project.Project
	notes   []string
}

// parse_plan reads a plan written a line at a time, the form a C or Python caller hands over:
// `name=<project name>`, `under_test=<ECU>` (repeatable), and per bus
// `bus=<name>|<interface>|<database>[|<database>...]`, name and interface each empty for its
// default.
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
			else {
				return error('unknown key `${key.trim_space()}` (name, under_test, bus)')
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
		name := if bp.name.trim_space() != '' { bp.name.trim_space() } else { stem(refs[0]) }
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
	return Created{
		project: p
		notes:   arrays.append(arrays.append(made, notes), said)
	}
}

// create_file creates the rest bus and writes its project to `path`, refused where the file
// exists unless `overwrite`.
pub fn create_file(path string, plan Plan, overwrite bool) !Created {
	if os.exists(path) && !overwrite {
		return error('${path} exists; name another file, or say to overwrite it')
	}
	// the directory as named: asset_ref resolves it through its links, which abs_path's
	// collapsing of `..` on paper would get wrong
	c := create(plan, os.dir(path))!
	c.project.save(path)!
	return c
}

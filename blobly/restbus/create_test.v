module restbus

import os
import blobly.project

const repo = os.join_path(os.dir(@FILE), '..', '..')

// scratch is an empty directory holding copies of the two fixture databases under `dbs/`.
fn scratch(name string) string {
	dir := os.join_path(os.vtmp_dir(), 'restbus_create_${name}_${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(os.join_path(dir, 'dbs')) or { panic(err) }
	for f in ['e2e_places.dbc', 'nm_attrs.dbc'] {
		os.cp(os.join_path(repo, 'dbc', f), os.join_path(dir, 'dbs', f)) or { panic(err) }
	}
	return dir
}

fn two_buses(dir string) Plan {
	return Plan{
		under_test: ['Body']
		buses:      [BusPlan{
			databases: [os.join_path(dir, 'dbs', 'e2e_places.dbc')]
		}, BusPlan{
			name:      'cabin'
			databases: [os.join_path(dir, 'dbs', 'nm_attrs.dbc')]
		}]
	}
}

// One row per bus, named after its database unless the plan names it, on an in-process bus of
// its name, its database a reference from the project's directory; the ECU named once.
fn test_a_rest_bus_is_a_row_per_bus_and_the_ecu_named_once() {
	dir := scratch('rows')
	defer {
		os.rmdir_all(dir) or {}
	}
	c := create(two_buses(dir), dir)!
	p := c.project
	assert p.name == 'Rest bus'
	assert p.under_test == ['Body']
	assert p.channels.map(it.name) == ['e2e_places', 'cabin']
	assert p.channels.map(it.iface) == ['inproc:e2e_places', 'inproc:cabin']
	assert p.channels.all(it.simulate.len == 0 && it.rest.len == 0 && !it.builtin_uds)
	assert p.channels.map(it.databases) == [['dbs/e2e_places.dbc'], ['dbs/nm_attrs.dbc']]
	assert c.notes == [
		'e2e_places on inproc:e2e_places (500000): simulates Brake; Body sends nothing here',
		'cabin on inproc:cabin (500000): simulates Door, Seat; Body left out',
		'e2e_places: its databases state no baudrate; set to 500000',
		'cabin: its databases state no baudrate; set to 500000',
	]
	// what is written reads back as the same project
	back := project.parse(p.to_yaml())!
	assert back.under_test == ['Body'] && back.version == 15
	assert back.channels.map(it.name) == ['e2e_places', 'cabin']
	assert back.channels.all(!it.builtin_uds)
	assert back.notes == []
	// a project name YAML would read otherwise is written quoted
	mut named := two_buses(dir)
	named.name = 'Rig: left #2'
	assert project.parse(create(named, dir)!.project.to_yaml())!.name == 'Rig: left #2'
}

fn refusal(plan Plan) string {
	create(plan, os.vtmp_dir()) or { return err.msg() }
	return ''
}

fn test_a_plan_that_cannot_be_a_rest_bus_is_refused() {
	dir := scratch('refused')
	defer {
		os.rmdir_all(dir) or {}
	}
	assert refusal(Plan{ under_test: ['Body'] }).starts_with('no bus')
	mut p := two_buses(dir)
	p.under_test = []
	assert refusal(p).starts_with('no ECU under test')
	p = two_buses(dir)
	p.under_test = ['Body', 'Bdoy']
	assert refusal(p) == 'Bdoy: no database names such a node, so nothing would be left out for it; the nodes they name: Brake, Body, Door, Seat'
	p = two_buses(dir)
	p.buses[0].databases = ['nowhere.dbc']
	assert refusal(p).starts_with('nowhere: nowhere.dbc: ')
	p = two_buses(dir)
	p.buses[0].name = 'cabin'
	assert refusal(p) == 'two buses are named cabin'
	p = two_buses(dir)
	p.buses[0].iface = 'inproc:X'
	p.buses[1].iface = 'inproc:X'
	assert refusal(p) == 'e2e_places and cabin are both on inproc:X: a wire carries one bus'
	p = two_buses(dir)
	p.buses[0].iface = 'doip:127.0.0.1:13400'
	assert refusal(p) == 'e2e_places: row "e2e_places" is a CAN bus; "doip:127.0.0.1:13400" is a DoIP interface'
	p = two_buses(dir)
	p.buses[0].iface = 'pcan:PCAN_USBBUS1@250000'
	assert refusal(p).contains("the rate is the row's")
	p = two_buses(dir)
	p.buses[0].iface = 'vector:1,silent'
	assert refusal(p).contains("listen-only is the row's")
}

// The rates and CAN-FD are the database's own word.
fn test_a_bus_is_opened_as_its_database_states() {
	dir := scratch('rates')
	defer {
		os.rmdir_all(dir) or {}
	}
	db := os.join_path(dir, 'body.dbc')
	os.write_file(db, 'BU_: Body Door\nBO_ 256 DoorState: 2 Door\n SG_ Open : 0|8@1+ (1,0) [0|255] "" Body\nBA_DEF_ "Baudrate" INT 0 1000000;\nBA_DEF_ "BaudrateCANFD" INT 0 16000000;\nBA_DEF_ "BusType" STRING ;\nBA_DEF_DEF_ "Baudrate" 500000;\nBA_DEF_DEF_ "BaudrateCANFD" 2000000;\nBA_DEF_DEF_ "BusType" "CAN";\nBA_ "Baudrate" 250000;\nBA_ "BusType" "CAN FD";\n')!
	mut plan := Plan{
		name:       'Bench'
		under_test: ['Door']
		buses:      [BusPlan{
			databases: [db]
			iface:     'can0'
		}]
	}
	c := create(plan, dir)!
	row := c.project.channels[0]
	assert row.name == 'body' && row.adapter == 'socketcan' && row.iface == 'can0'
	assert row.fd && row.typ == 'canfd' && row.bitrate == 250000 && row.data_bitrate == 2000000
	assert row.databases == ['body.dbc']
	assert c.notes == [
		'body on can0 (CAN-FD 250000): simulates no node; Door left out',
	]
	// an ECU under test that only receives here is named by the database: every sender is
	// simulated, and that it leaves nothing out is said
	plan.under_test = ['Body']
	listens := create(plan, dir)!
	assert listens.notes == [
		'body on can0 (CAN-FD 250000): simulates Door; Body sends nothing here',
		"under_test: Body sends no message of the databases a rest bus is derived from, so nothing is left out for it",
	]
	// a second file of the bus stating another rate, and one whose rate is not a number
	other := os.join_path(dir, 'other.dbc')
	os.write_file(other, 'BU_: Seat\nBO_ 257 SeatState: 2 Seat\n SG_ Occupied : 0|8@1+ (1,0) [0|255] "" Body\nBA_DEF_ "Baudrate" INT 0 1000000;\nBA_DEF_ "BaudrateCANFD" INT 0 16000000;\nBA_ "Baudrate" 500000;\nBA_ "BaudrateCANFD" 4000000;\n')!
	bad := os.join_path(dir, 'bad.dbc')
	os.write_file(bad, 'BU_: Roof\nBO_ 258 RoofState: 2 Roof\n SG_ Open : 0|8@1+ (1,0) [0|255] "" Body\nBA_DEF_ "Baudrate" INT 0 1000000;\nBA_ "Baudrate" fast;\n')!
	plan.under_test = ['Door']
	plan.buses[0].databases << [other, bad]
	several := create(plan, dir)!
	assert several.project.channels[0].bitrate == 250000
	assert several.notes == [
		'body on can0 (CAN-FD 250000): simulates Seat, Roof; Door left out',
		'body: its databases state different baudrates (body.dbc 250000, other.dbc 500000); set to the first, 250000',
		'body: its databases state different CAN-FD data rates (body.dbc 2000000, other.dbc 4000000); set to the first, 2000000',
		'bad.dbc: Baudrate fast is not a rate in bit/s; not read, and a Save drops it',
	]
}

fn test_a_plan_is_read_a_line_at_a_time() {
	plan := parse_plan('name=Bench\nunder_test=Body\nunder_test = Gateway\n\nbus=cabin|can0|a.dbc|b.dbc\nbus=||c.dbc\n')!
	assert plan.name == 'Bench' && plan.under_test == ['Body', 'Gateway']
	assert plan.buses.len == 2
	assert plan.buses[0].name == 'cabin' && plan.buses[0].iface == 'can0'
	assert plan.buses[0].databases == ['a.dbc', 'b.dbc']
	assert plan.buses[1].name == '' && plan.buses[1].iface == '' && plan.buses[1].databases == ['c.dbc']
	assert plan.diagnostics && parse_plan('diagnostics = yes')!.diagnostics
	assert !parse_plan('diagnostics=no')!.diagnostics
	if _ := parse_plan('diagnostics=maybe') {
		assert false, 'neither yes nor no'
	}
	if _ := parse_plan('bus=cabin|can0') {
		assert false, 'a bus with no database'
	}
	if _ := parse_plan('colour=red') {
		assert false, 'an unknown key'
	}
}

fn test_the_project_is_written_and_an_existing_file_kept() {
	dir := scratch('file')
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'bench.blobnet')
	create_file(path, two_buses(dir), false)!
	p := project.load(path)!
	assert p.under_test == ['Body'] && p.channels.len == 2
	assert p.notes == [], 'the references resolve from the project'
	if _ := create_file(path, two_buses(dir), false) {
		assert false, 'the file exists'
	}
	create_file(path, two_buses(dir), true)!
}

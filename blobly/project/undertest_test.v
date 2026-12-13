module project

import blobly.candb

const ut_db = 'BU_: Body Door Seat Idle
BO_ 256 DoorState: 2 Door
 SG_ Open : 0|8@1+ (1,0) [0|255] "" Body
BO_ 257 SeatState: 2 Seat
 SG_ Pos : 0|8@1+ (1,0) [0|255] "" Body
BO_ 258 BodyState: 2 Body
 SG_ Mode : 0|8@1+ (1,0) [0|255] "" Door
BO_ 259 Shared: 2 Door
 SG_ X : 0|8@1+ (1,0) [0|255] "" Body
BO_TX_BU_ 259 : Door,Gateway;
'

const ut_project = 'project:
  name: t
  version: 15
  under_test: [Body]
buses:
  - name: cabin
    adapter: virtual
    address: UT1
    databases: [cabin.dbc]
  - name: tap
    adapter: virtual
    address: UT1
    databases: [cabin.dbc]
  - name: chassis
    adapter: virtual
    address: UT2
    databases: [chassis.dbc]
    simulation:
      - name: Seat
  - name: bare
    adapter: virtual
    address: UT3
  - name: listed
    adapter: virtual
    address: UT4
    databases: [cabin.dbc]
    simulate: [Seat]
'

fn test_under_test_round_trips_and_declares_v15() {
	p := parse(ut_project)!
	assert p.under_test == ['Body']
	assert version_for(p) == 15
	text := p.to_yaml()
	assert text.contains('  under_test: [Body]')
	assert parse(text)!.under_test == ['Body']
	assert unknown_keys_of(ut_project) == []
	// one name needs no brackets
	one := parse('project:\n  name: t\n  under_test: Body\nbuses:\n  - name: a\n    adapter: virtual\n    address: X\n')!
	assert one.under_test == ['Body']
	// a name spelled like YAML's null stays a name
	odd := parse('project:\n  name: t\n  under_test: ["NULL", Body]\nbuses:\n  - name: a\n    adapter: virtual\n    address: X\n')!
	assert odd.under_test == ['NULL', 'Body']
	assert parse(odd.to_yaml())!.under_test == ['NULL', 'Body']
	// a project naming none says nothing of it
	plain := parse('project:\n  name: t\nbuses:\n  - name: a\n    adapter: virtual\n    address: X\n')!
	assert plain.under_test == []
	assert !plain.to_yaml().contains('under_test')
}

fn unknown_keys_of(text string) []string {
	p := parse(text) or { return [err.msg()] }
	return p.unknown_keys
}

fn test_the_rest_bus_is_every_sender_but_the_ecu_under_test() {
	db := candb.parse_dbc(ut_db)!
	// in the order the messages first name them; Idle sends nothing, Gateway only as a second
	// transmitter
	assert db_senders(db) == ['Door', 'Seat', 'Body', 'Gateway']
	assert rest_nodes(db, ['Body']) == ['Door', 'Seat', 'Gateway']
	assert rest_nodes(db, ['Body', 'Gateway']) == ['Door', 'Seat']
	assert rest_nodes(db, []) == []
}

fn test_the_first_enabled_row_with_databases_on_a_wire_takes_the_rest_bus() {
	mut p := parse(ut_project)!
	db := candb.parse_dbc(ut_db)!
	assert p.derives_rest(0)
	assert !p.derives_rest(1), 'a second row on the wire'
	assert p.derives_rest(2)
	assert !p.derives_rest(3), 'no databases'
	assert !p.derives_rest(4), 'a simulate: list of its own'
	for i in 0 .. p.channels.len {
		p.derive_rest(i, db)
	}
	assert p.channels[0].all_nodes().map(it.name) == ['Door', 'Seat', 'Gateway']
	assert p.channels[1].all_nodes().len == 0
	// the node the row configures first, a name in both once
	assert p.channels[2].all_nodes().map(it.name) == ['Seat', 'Door', 'Gateway']
	assert p.channels[3].all_nodes().len == 0
	// a simulate: list is the wire's whole rest bus
	assert p.channels[4].all_nodes().map(it.name) == ['Seat']
	// Seat is the row's own word, Door the project's alone
	assert !p.channels[2].rest_only('Seat')
	assert p.channels[2].rest_only('Door')
	// what was derived is not written
	assert !p.to_yaml().contains('Gateway')
	// with no ECU under test a row keeps to its own list
	p.under_test = []
	for i in 0 .. p.channels.len {
		p.derive_rest(i, db)
	}
	assert p.channels[0].all_nodes().len == 0
	assert p.channels[2].all_nodes().map(it.name) == ['Seat']
	assert p.channels[4].all_nodes().map(it.name) == ['Seat']
}

// A row switched off states nothing about its wire: the next enabled row with databases takes
// the rest bus. A wire an enabled row only listens on, replays a recording onto or lists its own
// `simulate:` for takes none, and a node another row of the wire configures is that row's.
fn test_the_other_rows_of_a_wire_change_who_takes_the_rest_bus() {
	mut p := parse(ut_project)!
	p.channels[0].enabled = false
	assert !p.derives_rest(0)
	assert p.derives_rest(1), 'the enabled row on the wire'
	p.channels[0].enabled = true
	p.channels[1].listen_only = true
	assert !p.derives_rest(0), 'the wire only listens'
	assert !p.derives_rest(1)
	p.channels[1].listen_only = false
	p.channels[1].mode = .replay
	assert !p.derives_rest(0), 'the wire is replayed onto'
	p.channels[1].enabled = false
	assert p.derives_rest(0), 'a replay row switched off'
	p.channels[1].enabled = true
	p.channels[1].mode = .normal
	p.channels[1].simulate = ['Door']
	assert !p.derives_rest(0), 'the wire has a list of its own'
	p.channels[1].simulate = []
	db := candb.parse_dbc(ut_db)!
	p.channels[1].nodes = [NodeCfg{
		name: 'Door'
	}]
	p.derive_rest(0, db)
	assert p.channels[0].rest == ['Seat', 'Gateway'], 'Door is the other row\'s'
	// a row that stops deriving loses what it had
	p.channels[1].nodes = []
	p.derive_rest(0, db)
	assert p.channels[0].rest.len == 3
	p.channels[0].enabled = false
	p.derive_rest(0, db)
	assert p.channels[0].rest.len == 0
}

fn test_an_ecu_under_test_a_row_simulates_is_said() {
	p := parse('project:
  name: t
  under_test: [Body, Door]
buses:
  - name: cabin
    adapter: virtual
    address: UT1
    databases: [cabin.dbc]
    simulate: [Body]
    simulation:
      - name: Door
')!
	assert p.notes == [
		'cabin: Body is under test (under_test:) and simulated by this row all the same',
		'cabin: Door is under test (under_test:) and simulated by this row all the same',
	]
}

fn test_an_ecu_under_test_no_database_names_is_said() {
	db := candb.parse_dbc(ut_db)!
	assert under_test_notes(['Body', 'Bdoy', 'Idle'], [db]) == [
		"under_test: Bdoy sends no message of the databases a rest bus is derived from, so nothing is left out for it",
		"under_test: Idle sends no message of the databases a rest bus is derived from, so nothing is left out for it",
	]
	assert under_test_notes(['Body'], [db]) == []
}

// A message with several transmitters is sent by each simulated one, so one an ECU under test
// shares with a simulated node goes out beside the ECU's own: said, per pair of nodes.
fn test_a_message_shared_with_a_simulated_node_is_said() {
	db := candb.parse_dbc(ut_db + 'BO_ 260 Also: 2 Gateway\n SG_ Y : 0|8@1+ (1,0) [0|255] "" Body\nBO_TX_BU_ 260 : Gateway,Door;\n')!
	assert under_test_notes(['Door'], [db]) == [
		"under_test: Gateway is simulated and sends Shared and 1 more, which Door sends too: sent beside the ECU's own",
	]
	assert under_test_notes(['Door', 'Gateway'], [db]) == []
}

// The nodes simulated on a wire are those of its enabled CAN rows, each once.
fn test_live_on_wire_is_every_enabled_row_of_the_wire() {
	p := parse('project:
  name: t
buses:
  - name: rec
    adapter: virtual
    address: W
    mode: replay
    nodes: [{ name: Door }, { name: Seat }]
  - name: other
    adapter: virtual
    address: W
    nodes: [{ name: Seat }, { name: Gate }]
  - name: off
    adapter: virtual
    address: W
    enabled: false
    nodes: [{ name: Idle }]
  - name: elsewhere
    adapter: virtual
    address: X
    nodes: [{ name: Far }]
') or { panic(err) }
	assert p.live_on_wire(0) == ['Door', 'Seat', 'Gate']
	assert p.live_on_wire(3) == ['Far']
	assert p.live_on_wire(9) == []
}

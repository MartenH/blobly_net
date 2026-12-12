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
    simulate: [Seat]
  - name: bare
    adapter: virtual
    address: UT3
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

fn test_the_first_row_with_databases_on_a_wire_takes_the_rest_bus() {
	mut p := parse(ut_project)!
	db := candb.parse_dbc(ut_db)!
	assert p.derives_rest(0)
	assert !p.derives_rest(1), 'a second row on the wire'
	assert p.derives_rest(2)
	assert !p.derives_rest(3), 'no databases'
	for i in 0 .. p.channels.len {
		p.derive_rest(i, db)
	}
	assert p.channels[0].all_nodes().map(it.name) == ['Door', 'Seat', 'Gateway']
	assert p.channels[1].all_nodes().len == 0
	// the row's own simulate: first, a name in both once
	assert p.channels[2].all_nodes().map(it.name) == ['Seat', 'Door', 'Gateway']
	assert p.channels[3].all_nodes().len == 0
	// what was derived is not written
	assert !p.to_yaml().contains('Gateway')
	// with no ECU under test a row keeps to its own list
	p.under_test = []
	for i in 0 .. p.channels.len {
		p.derive_rest(i, db)
	}
	assert p.channels[0].all_nodes().len == 0
	assert p.channels[2].all_nodes().map(it.name) == ['Seat']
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
	assert under_test_unknown(['Body', 'Bdoy', 'Idle'], [db]) == [
		"under_test: Bdoy sends no message of any row's databases, so nothing is left out for it",
		"under_test: Idle sends no message of any row's databases, so nothing is left out for it",
	]
	assert under_test_unknown(['Body'], [db]) == []
}

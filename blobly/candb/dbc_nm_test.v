module candb

import os

// dbc/nm_attrs.dbc states an AUTOSAR NM cluster as Vector's tools write it: three nodes, each
// with a one-byte NM message and a node identifier, the cycle and the timeout once for the file.
const nm_dbc = os.read_file(os.join_path(os.dir(@FILE), '..', '..', 'dbc', 'nm_attrs.dbc')) or {
	panic(err)
}

fn test_the_nm_attributes_are_read() {
	db := parse_dbc(nm_dbc)!
	assert db.messages.filter(it.nm).map(it.name) == ['NM_Door', 'NM_Seat', 'NM_Body']
	assert db.nm.nids == {
		'Door': 16
		'Seat': 17
		'Body': 18
	}
	assert db.nm.cycle_ms == 200 && db.nm.timeout_ms == 5000
	assert db.read_notes == [] && db.unread == []
	door := db.message_named('NM_Door') or { panic('') }
	assert db.announce_period(door) == 200
	state := db.message_named('DoorState') or { panic('') }
	assert db.announce_period(state) == 0
}

fn test_the_networks_own_value_wins_and_a_choice_is_read_like_its_index() {
	db := parse_dbc(nm_dbc.replace('BA_ "NmAsrMessage" BO_ 2566848529 1;', 'BA_ "NmAsrMessage" BO_ 2566848529 "Yes";\nBA_ "NmAsrMessage" BO_ 256 0;') +
		'BA_ "NmAsrCanMsgCycleTime" 500;\n')!
	assert db.messages.filter(it.nm).map(it.name) == ['NM_Door', 'NM_Seat', 'NM_Body']
	assert db.nm.cycle_ms == 500 && db.nm.timeout_ms == 5000
	// the file's default marks every message that states nothing
	all := parse_dbc(nm_dbc.replace('BA_DEF_DEF_ "NmAsrMessage" "No";', 'BA_DEF_DEF_ "NmAsrMessage" "Yes";'))!
	assert all.messages.all(it.nm)
}

fn test_a_node_identifier_is_a_nodes_own_never_the_files_default() {
	db := parse_dbc(nm_dbc.replace('BA_ "NmAsrNodeIdentifier" BU_ Seat 17;', ''))!
	assert 'Seat' !in db.nm.nids
	seat := db.message_named('NM_Seat') or { panic('') }
	assert db.announce_period(seat) == 0
}

fn test_a_value_that_is_not_one_is_said() {
	db := parse_dbc(nm_dbc.replace('BU_ Door 16;', 'BU_ Door 300;').replace('BO_ 2566848530 1;',
		'BO_ 2566848530 7;') + 'BA_ "NmAsrTimeoutTime" soon;\n')!
	assert db.read_notes == [
		'Door: NmAsrNodeIdentifier 300 is not a node identifier (0..255); not read, and a Save drops it',
		'NM_Body: NmAsrMessage 7 is past the 2 choices the file declares; not read, and a Save drops it',
		'NmAsrTimeoutTime soon is not a number of ms; not read, and a Save drops it',
	]
	assert 'Door' !in db.nm.nids && db.nm.timeout_ms == 0
	assert db.messages.filter(it.nm).map(it.name) == ['NM_Door', 'NM_Seat']
}

fn test_a_save_keeps_the_cluster() {
	mut db := parse_dbc(nm_dbc)!
	back := parse_dbc(db.to_dbc())!
	assert back.messages.filter(it.nm).map(it.name) == ['NM_Door', 'NM_Seat', 'NM_Body']
	assert back.nm.nids == db.nm.nids
	assert back.nm.cycle_ms == 200 && back.nm.timeout_ms == 5000
	assert back.read_notes == [] && back.unread == [] && back.to_dbc() == db.to_dbc()
	// a node deleted in the editor takes its identifier with it, out of this copy alone
	before := db
	db.remove_node('Seat')
	assert 'Seat' !in parse_dbc(db.to_dbc())!.nm.nids && 'Seat' in before.nm.nids
	// the file's default identifier is written back as stated
	assert parse_dbc(nm_dbc.replace('BA_DEF_DEF_ "NmAsrNodeIdentifier" 0;', 'BA_DEF_DEF_ "NmAsrNodeIdentifier" 50;'))!.to_dbc().contains('BA_DEF_DEF_ "NmAsrNodeIdentifier" 50;')
	// a database that states no NM writes none of it
	assert !parse_dbc('BO_ 256 M: 1 A\n SG_ S : 0|8@1+ (1,0) [0|255] "" B\n')!.to_dbc().contains('NmAsr')
}

module candb

import os

// dbc/e2e_places.dbc states E2E as a DBC converted from an AUTOSAR system description does: on
// each group's CRC signal a profile, a Data ID and the data length, the fields' places once for
// the file, and no signal named.
const places_dbc = os.read_file(os.join_path(os.dir(@FILE), '..', '..', 'dbc', 'e2e_places.dbc')) or {
	panic(err)
}

// named is each declaration of a message as `signal: crc/counter`, in the file's order.
fn named(db Database, msg string) []string {
	m := db.message_named(msg) or { panic('no ${msg}') }
	return m.e2e.map('${it.signal}: ${it.crc}/${it.counter}')
}

fn test_a_declaration_naming_no_signals_takes_them_at_the_files_places() {
	db := parse_dbc(places_dbc)!
	assert named(db, 'Chassis') == ['Speed_CRC: Speed_CRC/Speed_Counter',
		'Torque_CRC: Torque_CRC/Torque_Counter']
	// Profile 5's CRC at the window's first byte, its counter in the byte after the CRC's two
	assert named(db, 'Turning') == ['Yaw_CRC: Yaw_CRC/Yaw_Counter']
	assert db.e2e_notes() == []
}

fn test_the_networks_own_place_wins_over_the_default() {
	moved := places_dbc.replace('Speed_Counter : 8|4@1+', 'Speed_Counter : 12|4@1+').replace('Torque_Counter : 40|4@1+',
		'Torque_Counter : 44|4@1+')
	// by the file's default the counter is looked for at bit 8 of the window
	assert parse_dbc(moved)!.e2e_notes().len == 2
	db := parse_dbc(moved + 'BA_ "E2EP01CounterOffset" 12;\n')!
	assert named(db, 'Chassis') == ['Speed_CRC: Speed_CRC/Speed_Counter',
		'Torque_CRC: Torque_CRC/Torque_Counter']
	assert db.e2e_notes() == []
}

fn test_a_declaration_whose_signals_are_not_found_is_said_and_not_applied() {
	// a data length that is not the signal group's
	short := parse_dbc(places_dbc.replace('SG_ 291 Speed_CRC 32;', 'SG_ 291 Speed_CRC 24;'))!
	assert named(short, 'Chassis') == ['Speed_CRC: /', 'Torque_CRC: Torque_CRC/Torque_Counter']
	assert short.e2e_notes() == [
		'Chassis.Speed_CRC: E2EDataLength is 24 bits, and its signal group SpeedGroup spans 32 — its E2E declaration is not applied, and a Save drops it',
	]
	// no signal of the group, of the counter's width, where the file puts it
	wide := parse_dbc(places_dbc.replace('Torque_Counter : 40|4@1+', 'Torque_Counter : 40|8@1+'))!
	assert wide.e2e_notes() == [
		'Chassis.Torque_CRC: signal group TorqueGroup has no 4-bit signal at bit 40, where the file puts its profile\'s counter — its E2E declaration is not applied, and a Save drops it',
	]
	other := parse_dbc(places_dbc.replace('TorqueGroup 1 : Torque_CRC Torque_Counter Torque;',
		'TorqueGroup 1 : Torque_CRC Torque;'))!
	assert other.e2e_notes().len == 1 && other.e2e_notes()[0].contains('has no 4-bit signal at bit 40')
	// the file's own data length holds a declaration that states none
	whole := parse_dbc(places_dbc.replace('BA_ "E2EDataLength" SG_ 292 Yaw_CRC 40;', '').replace('BA_DEF_DEF_ "E2EDataLength" 0;',
		'BA_DEF_DEF_ "E2EDataLength" 32;'))!
	assert whole.e2e_notes().len == 1
		&& whole.e2e_notes()[0].contains('E2EDataLength is 32 bits, and its signal group YawGroup spans 40')
	// the declaration sits on a signal that is not at the CRC's place
	off := parse_dbc(places_dbc.replace('SG_ 292 Yaw_CRC', 'SG_ 292 Yaw'))!
	assert off.e2e_notes() == [
		'Turning.Yaw: it is not the 16-bit signal at bit 8, where the file puts its profile\'s CRC — its E2E declaration is not applied, and a Save drops it',
	]
}

fn test_profile_1_is_placed_in_the_one_data_id_mode_this_app_computes() {
	// the default as a choice, the network's own value as an index into the file's ENUM
	for said in ['BA_DEF_DEF_ "E2EP01DataIdMode" "lower8Bit";', 'BA_ "E2EP01DataIdMode" 3;'] {
		db := parse_dbc(places_dbc + said + '\n')!
		assert named(db, 'Chassis') == ['Speed_CRC: /', 'Torque_CRC: /']
		assert named(db, 'Turning') == ['Yaw_CRC: Yaw_CRC/Yaw_Counter']
		assert db.e2e_notes()[0].contains('E2EP01DataIdMode "lower8Bit" is not read (all16Bit is)')
	}
	assert parse_dbc(places_dbc + 'BA_ "E2EP01DataIdMode" 0;\n')!.e2e_notes() == []
	spaced := parse_dbc(places_dbc + 'BA_ "E2EP01DataIdMode" "no mode";\n')!
	assert spaced.e2e_notes()[0].contains('E2EP01DataIdMode "no mode" is not read')
}

fn test_a_file_that_states_no_places_has_none_guessed() {
	// without the profile's place attributes the declaration stays one that names no signals
	bare := parse_dbc(places_dbc.replace('BA_DEF_DEF_ "E2EP01CounterOffset" 8;', '').replace('BA_DEF_DEF_ "E2EP05Offset" 0;',
		''))!
	assert named(bare, 'Chassis') == ['Speed_CRC: /', 'Torque_CRC: /']
	assert named(bare, 'Turning') == ['Yaw_CRC: /']
	assert bare.e2e_placed == 0 && bare.e2e_notes() == []
}

fn test_a_network_place_no_declaration_is_held_to_is_said() {
	db := parse_dbc(places_dbc.replace('BA_ "E2EProfile" SG_ 292 Yaw_CRC "P05";', '') +
		'BA_ "E2EP05Offset" 0;\nBA_ "E2EP01CrcOffset" 0;\n')!
	assert db.e2e_notes() == [
		'"E2EP05Offset" at network scope places no E2E declaration of this file — not applied, and a Save drops it',
	]
}

fn test_an_e2e_attribute_no_declaration_is_read_from_is_counted_or_said() {
	db := parse_dbc(places_dbc +
		'BA_ "E2EP01MaxDeltaCounter" 3;\nBA_ "E2EP05Offset" SG_ 292 Yaw_CRC 8;\nBA_ "E2EDataLength" BO_ 292 64;\n')!
	assert db.unread == ['attribute "E2EP01MaxDeltaCounter" × 1', 'attribute "E2EP05Offset" × 1']
	assert db.e2e_notes() == [
		'"E2EDataLength" at BO_ scope is not read (a data length is read on a signal group\'s declaration) — not applied, and a Save drops it',
	]
	assert named(db, 'Turning') == ['Yaw_CRC: Yaw_CRC/Yaw_Counter']
}

fn test_a_save_writes_the_signals_by_name_and_drops_what_was_not_placed() {
	db := parse_dbc(places_dbc.replace('SG_ 291 Speed_CRC 32;', 'SG_ 291 Speed_CRC 24;'))!
	assert db.save_drops() == [
		'Chassis.Speed_CRC: E2EDataLength is 24 bits, and its signal group SpeedGroup spans 32 — its E2E declaration is not saved',
		'2 E2E declarations that name no signals are saved naming the signals found at the file\'s places, and the attributes they were found by are not written',
	]
	back := parse_dbc(db.to_dbc())!
	assert named(back, 'Chassis') == ['Torque_CRC: Torque_CRC/Torque_Counter']
	assert named(back, 'Turning') == ['Yaw_CRC: Yaw_CRC/Yaw_Counter']
	assert back.e2e_notes() == [] && back.save_drops() == []
	assert back.to_dbc() == db.to_dbc()
}

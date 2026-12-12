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
	// by the default the counter is looked for at bit 8 of the window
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
	// no signal of the counter's width where the file puts it
	wide := parse_dbc(places_dbc.replace('Torque_Counter : 40|4@1+', 'Torque_Counter : 40|8@1+'))!
	assert wide.e2e_notes() == [
		'Chassis.Torque_CRC: no 4-bit signal at bit 40, where the file puts its profile\'s counter — its E2E declaration is not applied, and a Save drops it',
	]
	// a Data ID mode this app does not compute: Profile 1 only
	mode := parse_dbc(places_dbc.replace('"all16Bit"', '"lower8Bit"'))!
	assert named(mode, 'Chassis') == ['Speed_CRC: /', 'Torque_CRC: /']
	assert named(mode, 'Turning') == ['Yaw_CRC: Yaw_CRC/Yaw_Counter']
	assert mode.e2e_notes()[0].contains('E2EP01DataIdMode "lower8Bit" is not read (all16Bit is)')
}

fn test_a_save_writes_the_signals_by_name_and_drops_what_was_not_placed() {
	db := parse_dbc(places_dbc.replace('SG_ 291 Speed_CRC 32;', 'SG_ 291 Speed_CRC 24;'))!
	assert db.save_drops() == [
		'Chassis.Speed_CRC: E2EDataLength is 24 bits, and its signal group SpeedGroup spans 32 — its E2E declaration is not saved',
		'2 E2E declarations found their signals at the file\'s places: saved naming their signals, without E2EDataLength and the E2EP01 / E2EP05 attributes',
	]
	back := parse_dbc(db.to_dbc())!
	assert named(back, 'Chassis') == ['Torque_CRC: Torque_CRC/Torque_Counter']
	assert named(back, 'Turning') == ['Yaw_CRC: Yaw_CRC/Yaw_Counter']
	assert back.e2e_notes() == [] && back.save_drops() == []
	assert back.to_dbc() == db.to_dbc()
}

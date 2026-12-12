module sim

import os
import blobly.candb

// dbc/e2e_places.dbc declares its protection by place, naming no signal (candb/e2e_places.v).
const places_file = os.join_path(os.dir(@FILE), '..', '..', 'dbc', 'e2e_places.dbc')

fn placed(name string) (candb.Message, []E2e) {
	db := candb.load_dbc_file(places_file) or { panic(err) }
	m := db.message_named(name) or { panic('no ${name}') }
	windows, refused := declared_set(m)
	assert refused.len == 0
	return m, windows
}

fn test_profile_1_declared_by_place_is_stamped_and_checked_per_window() {
	m, windows := placed('Chassis')
	assert windows.map('${it.group} ${it.offset}+${it.length} ${it.crc}/${it.counter}') == [
		'SpeedGroup 0+4 Speed_CRC/Speed_Counter',
		'TorqueGroup 4+4 Torque_CRC/Torque_Counter',
	]
	mut st := E2eStamper{}
	mut v := new_verifier(m, windows)
	for n in 0 .. 3 {
		mut data := [u8(0), 0, 0x34, 0x12, 0, 0, 0x78, 0x56]
		assert st.stamp(m, mut data)!
		// each window as if it were the frame: its CRC in its first byte, its counter in the next
		assert data[1] == n && data[5] == n
		assert data[0] == p01_crc_bytes(data[0..4], 0, 68, 'both', u8(n))!
		assert data[4] == p01_crc_bytes(data[4..8], 0, 69, 'both', u8(n))!
		assert v.check(data) == .ok
	}
}

fn test_profile_5_declared_by_place_is_stamped_and_checked_in_its_window() {
	m, windows := placed('Turning')
	assert windows.map('${it.group} ${it.offset}+${it.length} ${it.crc}/${it.counter}') == [
		'YawGroup 1+5 Yaw_CRC/Yaw_Counter',
	]
	mut st := E2eStamper{}
	mut v := new_verifier(m, windows)
	for n in 0 .. 3 {
		mut data := [u8(0xAA), 0, 0, 0, 0x34, 0x12, 0, 0]
		assert st.stamp(m, mut data)!
		// the header at the window's first byte: the CRC low byte first, then the counter
		assert data[3] == n
		crc := p05_crc_bytes(data[1..6], 0, 500)!
		assert data[1] == u8(crc) && data[2] == u8(crc >> 8)
		assert v.check(data) == .ok
	}
}

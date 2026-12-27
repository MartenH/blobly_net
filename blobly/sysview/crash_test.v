module sysview

import toml

const crash_toml = '
[ecu]
name = "zone_a"

[[did]]
id    = 0x0121
crash = true

[[did]]
id     = 0x0122
crash  = false
signal = "Speed"

[[did]]
id             = 0x0123
tx_saturations = false
signal         = "Speed"

[[fault]]
name   = "Crashed"
dtc    = 0x060600
on     = "crash"
freeze = [0x0121]
'

fn hex(s string) []u8 {
	mut out := []u8{}
	for i := 0; i < s.len; i += 2 {
		out << u8('0x${s[i..i + 2]}'.u32())
	}
	return out
}

const crash_sigs = {
	'Speed': [Field{'value', 'u16'}]
}

// the bytes blobly_emb's ecu/crash_test.v holds its layout to
const crash_golden = '01020702' + '01040300' + '08021234' + '08025679' + '90000004' + '00008200' + '40000000'

fn test_a_crash_did_is_read_in_words() {
	d := parse_ecu_desc(toml.parse_text(crash_toml) or { panic(err) }, crash_sigs)
	assert d.errs == []
	x := d.did(0x0121) or { panic('no crash DID') }
	assert x.name == 'crash record' && x.size == 28
	assert d.decode_did(0x0121, hex(crash_golden)) == 'core 1, thread 7, handler 260: HardFault at 0x08021234, called from 0x08025679, reaching for 0x90000004, CFSR 0x00008200, HFSR 0x40000000, 2 crashes in a row'
	assert d.decode_did(0x0121, []u8{len: 28}) == 'no crash'
	assert d.decode_did(0x0121, []u8{len: 27}) == '', 'not its size: the caller shows the bytes'
	// the fields are the value's parts, by name, for a script
	assert x.parts().map(it.label) == ['core', 'cores', 'thread', 'count', 'handler', 'exception',
		'interrupt', 'pc', 'lr', 'address', 'cfsr', 'hfsr']
	assert x.texts(hex(crash_golden)) or { panic(err) }[..5] == ['1', '2', '7', '2', '260']
	// a source stated as false is not the DID's source
	for id in [u16(0x0122), 0x0123] {
		live := d.did(id) or { panic('no DID ${id}') }
		assert !live.crash && live.kind == .signal && live.name == 'Speed' && live.size == 2
	}
	assert (d.fault(0x060600) or { panic('no crash DTC') }).source == 'crash'
}

// Where it was when it was no handler of a thread's.
fn test_a_crash_outside_a_handler() {
	d := parse_ecu_desc(toml.parse_text(crash_toml) or { panic(err) }, crash_sigs)
	rest := '08021234' + '08025679' + '00000000' + '00010000' + '40000000'
	assert d.decode_did(0x0121, hex('00010101' + 'ffff0300' + rest)) == 'core 0, thread 1: HardFault at 0x08021234, called from 0x08025679, CFSR 0x00010000, HFSR 0x40000000'
	assert d.decode_did(0x0121, hex('00010001' + 'ffff031b' + rest)).starts_with('core 0, interrupt 27: HardFault at ')
	assert d.decode_did(0x0121, hex('00010001' + 'ffff0300' + rest)).starts_with('core 0, no thread: HardFault at ')
	assert d.decode_did(0x0121, hex('0001ff01' + 'ffff2d00' + rest)).starts_with('core 0, an unnamed thread: exception 45 at ')
}

// Both cores of one part crashed: the value is one core's record, and the other core is named.
fn test_both_cores_are_named() {
	d := parse_ecu_desc(toml.parse_text(crash_toml) or { panic(err) }, crash_sigs)
	rest := '08021234' + '08025679' + '00000000' + '00010000' + '40000000'
	assert d.decode_did(0x0121, hex('00030702' + 'ffff0300' + rest)) == 'core 0, thread 7: HardFault at 0x08021234, called from 0x08025679, CFSR 0x00010000, HFSR 0x40000000, core 1 crashed too, 2 crashes in a row'
}

// The chip refused an access: whose, where to, and the program only where a core took a fault for it.
fn test_a_refused_access_is_told_as_one() {
	d := parse_ecu_desc(toml.parse_text(crash_toml) or { panic(err) }, crash_sigs)
	// the bytes blobly_emb's ecu/crash_test.v holds its layout to
	golden := '00010001' + 'ffff0d00' + '00000000' + '00000000' + '20400100' + '00000000' + '00000802'
	assert d.decode_did(0x0121, hex(golden)) == 'the chip refused a write to 0x20400100 by DMA or another bus master, access 0x00000802'
	for access, whose in {
		'00000001': 'core 1'
		'00000003': 'the security core'
	} {
		assert d.decode_did(0x0121, hex(golden[..48] + access)) == 'the chip refused a read of 0x20400100 by ${whose}, access 0x${access}'
	}
	own := '01020702' + '01040d00' + '08021234' + '08025679' + '20400100' + '00008200' + '00000801'
	assert d.decode_did(0x0121, hex(own)) == 'core 1, thread 7, handler 260: the chip refused its write to 0x20400100, at 0x08021234, called from 0x08025679, CFSR 0x00008200, access 0x00000801, 2 crashes in a row'
}

// The watchdog ended the run: which threads were late, and what ran when that was found.
fn test_a_hang_says_who_was_late_and_what_ran() {
	d := parse_ecu_desc(toml.parse_text(crash_toml) or { panic(err) }, crash_sigs)
	at := '08021234' + '08025679' + '00000000' + '00000000'
	nowhere := '00'.repeat(16)
	// the bytes blobly_emb's ecu/crash_test.v holds its layout to: the comm thread loops above two others
	assert d.decode_did(0x0121, hex('00010101' + 'ffff0800' + at + '00000006')) == 'core 0: threads 2 and 3 made no pass in time; thread 1 was running, at 0x08021234, called from 0x08025679'
	assert d.decode_did(0x0121, hex('00010202' + '00040800' + at + '00000002')) == 'core 0: thread 2 made no pass in time; thread 2, handler 4 was running, at 0x08021234, called from 0x08025679, 2 crashes in a row'
	assert d.decode_did(0x0121, hex('00010001' + 'ffff0800' + nowhere + '80000005')) == 'core 0: threads 1, 3 and 32 made no pass in time; nothing was running'
	assert d.decode_did(0x0121, hex('00010001' + 'ffff081b' + at + '00000001')) == 'core 0: thread 1 made no pass in time; interrupt 27 was running, at 0x08021234, called from 0x08025679'
}

// The hardware watchdog: what ran, on a chip that warns before it resets, else no more than that.
fn test_a_reset_by_the_hardware_watchdog() {
	d := parse_ecu_desc(toml.parse_text(crash_toml) or { panic(err) }, crash_sigs)
	assert d.decode_did(0x0121, hex('00010101' + 'ffff0900' + '08021234' + '08025679' + '00'.repeat(12))) == 'core 0: the hardware watchdog was not fed; thread 1 was running, at 0x08021234, called from 0x08025679'
	assert d.decode_did(0x0121, hex('00010001' + 'ffff0900' + '00'.repeat(20))) == 'core 0: the hardware watchdog was not fed; what was running is not known'
}

// A second core that stopped altogether: its record is the main core's, and says that and no more.
fn test_a_second_core_that_stopped() {
	d := parse_ecu_desc(toml.parse_text(crash_toml) or { panic(err) }, crash_sigs)
	assert d.decode_did(0x0121, hex('01020001' + 'ffff0a00' + '00'.repeat(20))) == 'core 1 stopped altogether, and nothing more is known of it'
	assert d.decode_did(0x0121, hex('01020003' + 'ffff0a00' + '00'.repeat(20))) == 'core 1 stopped altogether, and nothing more is known of it, 3 crashes in a row'
}

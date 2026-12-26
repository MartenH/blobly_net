module sysview

import toml

const can_errors_toml = '
[ecu]
name = "sysnode"

[[did]]
id         = 0x0122
can_errors = "can0"

[[did]]
id         = 0x0123
can_errors = "can1"
'

// The value as blobly_emb's comm/uds can_errors_test.v holds it: what the CAN driver counted on one
// bus since start, two u32 big-endian. A node on two buses has one per bus, told apart by name.
fn test_a_can_errors_did_is_read_by_name() {
	d := parse_ecu_desc(toml.parse_text(can_errors_toml) or { panic(err) }, map[string][]Field{})
	assert d.errs == []
	x := d.did(0x0122) or { panic('no DID') }
	assert x.name == 'CAN errors on can0' && x.size == 8
	assert x.parts().map(it.label) == ['rx_overruns', 'busoff_recoveries']
	assert !x.write_gate.declared, 'only read'
	assert d.decode_did(0x0122, [u8(0), 0, 0, 3, 0, 0, 0, 1]) == 'rx_overruns=3 busoff_recoveries=1'
	assert d.decode_did(0x0122, []u8{len: 4}) == '', 'not its size: the caller shows the bytes'
	assert (d.listed_did('CAN errors on can1') or { panic(err) }).id == 0x0123
	// a simulation loses nothing: it serves zeros, and says so
	spec, notes := d.server_spec(false)
	assert spec.dids.filter(it.id == 0x0122)[0].data == []u8{len: 8}
	assert notes.any(it.contains('0x0122') && it.contains('serves zeros'))
}

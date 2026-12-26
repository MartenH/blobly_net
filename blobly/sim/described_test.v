module sim

import blobly.candb
import os
import blobly.project
import toml
import blobly.transport
import blobly.sysview
import blobly.uds

// A trimmed copy of blobly_emb's examples/system_full (origin/main a8728c9): zone_a and sysnode as
// written there — their DIDs, parameter, faults, `[uds]` and `[boot]` — and a domain node given an
// OEM key and a read-gated DID, which no system_full node has, to cover the other side of 0x27.

const dx_system = '
[bus.compute]
interface = "can0"
fd        = false
bitrate   = 500000

[bus.edge]
interface = "can1"
fd        = true
bitrate   = 500000

[[signal]]
name     = "SteeringAngle"
fields   = { deg = "u32" }
producer = "zone_a"
bus      = "edge"
frame    = "SteeringFrame"
cycle_ms = 50

[[signal]]
name     = "GwUptime"
fields   = { s = "u32" }
producer = "sysnode"
bus      = "compute"
frame    = "GwStatusFrame"
cycle_ms = 1000

[[node]]
name     = "sysnode"
ecu      = "nodes/sysnode/ecu.toml"
buses    = ["compute", "edge", "tel"]
diag     = { req = 0x7A0, rsp = 0x7A8 }
doip     = { logical = 0x07A0, testers = [0x0E00], allow_bench_key = true }

[[node]]
name  = "domain"
ecu   = "nodes/domain/ecu.toml"
buses = ["compute"]
diag  = { req = 0x7B0, rsp = 0x7B8 }

[[node]]
name  = "zone_a"
ecu   = "nodes/zone_a/ecu.toml"
buses = ["edge"]
diag  = { req = 0x7C0, rsp = 0x7C8 }
'

const dx_zone_a = '
[[param]]
name    = "SteerLimit"
fields  = { deg = "u16" }
default = { deg = 360 }
range   = { deg = { min = 0, max = 360 } }   # refused at 0x2E (0x31) and at restore
apply   = "reset"

[[fault]]
name     = "SpeedImplausible"
dtc      = 0xC40100
from     = "SteerLimiter.on_50ms"
freeze   = [0xF1A0]

[[fault]]
name   = "SafetyCmdTimeout"
dtc    = 0xC16400
signal = "SafetyCmd"
on     = "timeout"

[uds]
s3_ms             = 5000
security_attempts = 3
security_delay_ms = 3000
security_key      = "reference"

[boot]
image_key   = "03a1"

[isotp]
bus   = "can0"
rx_id = 0x7C0
tx_id = 0x7C8

[[did]]
id    = 0xF190
ascii = "BLOBLY-ZONE_A-H723"

[[did]]
id    = 0xF189
ascii = "system_full"

[[did]]
id     = 0xF1A0
signal = "SteeringAngle"

[[did]]
id    = 0x0110
param = "SteerLimit"
write = { session = ["extended"], security = 1 }

[[did]]
id           = 0x0111
param_status = true

[[did]]
id             = 0x0120
tx_saturations = true

[[did]]
id    = 0x0102
bytes = "00"
write = { session = ["extended"], security = 1 }
'

const dx_sysnode = '
[uds]
s3_ms             = 5000
security_key      = "reference"

[uds.services]
"0x10" = {}
"0x10 02" = { security = 1 }
"0x11" = { sessions = ["extended"], security = 1 }
"0x22" = {}
"0x27" = {}
"0x2E" = {}
"0x3E" = {}

[boot]
image_key = "03a1"

[isotp]
rx_id = 0x7A0
tx_id = 0x7A8

[[did]]
id    = 0xF190
ascii = "BLOBLYSYSNODEH735"

[[did]]
id     = 0x0130
signal = "GwUptime"

[[did]]
id    = 0x0102
bytes = "00"
write = { session = ["extended"], security = 1 }
'

const dx_domain = '
[uds]

[isotp]
rx_id = 0x7B0
tx_id = 0x7B8

[[did]]
id    = 0x0200
bytes = "AA BB"
read  = { session = ["extended"], security = 1 }
'

fn dx_load(name string) sysview.System {
	dir := os.join_path(os.temp_dir(), 'sim_described_${name}_${os.getpid()}')
	os.rmdir_all(dir) or {}
	for n in ['sysnode', 'domain', 'zone_a'] {
		os.mkdir_all(os.join_path(dir, 'nodes', n)) or { panic(err) }
	}
	os.write_file(os.join_path(dir, 'system.toml'), dx_system) or { panic(err) }
	os.write_file(os.join_path(dir, 'nodes', 'zone_a', 'ecu.toml'), dx_zone_a) or { panic(err) }
	os.write_file(os.join_path(dir, 'nodes', 'sysnode', 'ecu.toml'), dx_sysnode) or { panic(err) }
	os.write_file(os.join_path(dir, 'nodes', 'domain', 'ecu.toml'), dx_domain) or { panic(err) }
	sys := sysview.load(os.join_path(dir, 'system.toml')) or { panic(err) }
	os.rmdir_all(dir) or {}
	return sys
}

fn zone_a(sys sysview.System) uds.Server {
	d := describe(&sys, sysview.TargetAddr{ req: 0x7C0, rsp: 0x7C8, bus: 'edge' }, 'zone_a',
		none, false)
	assert d.ok, d.notes.str()
	assert d.node == 'zone_a'
	return d.server
}

fn h(mut s uds.Server, req []u8) []u8 {
	return s.handle(req)
}

// the key blobly_net's client computes for a seed answer
fn ref_key(resp []u8) []u8 {
	return uds.security_key(resp[2..])
}

fn unlock(mut s uds.Server) {
	assert h(mut s, [u8(0x10), 0x03])[0] == 0x50
	seed := h(mut s, [u8(0x27), 0x01])
	assert seed[0] == 0x67
	mut key := [u8(0x27), 0x02]
	key << ref_key(seed)
	assert h(mut s, key) == [u8(0x67), 0x02]
}

fn test_values_and_sizes_are_the_descriptions() {
	sys := dx_load('values')
	mut s := zone_a(sys)
	mut want := [u8(0x62), 0xF1, 0x90]
	want << 'BLOBLY-ZONE_A-H723'.bytes()
	assert h(mut s, [u8(0x22), 0xF1, 0x90]) == want
	assert h(mut s, [u8(0x22), 0x01, 0x10]) == [u8(0x62), 0x01, 0x10, 0x01, 0x68] // the default, 360
	assert h(mut s, [u8(0x22), 0x01, 0x11]) == [u8(0x62), 0x01, 0x11, 0x00] // uncoded
	assert h(mut s, [u8(0x22), 0x01, 0x20]) == [u8(0x62), 0x01, 0x20, 0, 0, 0, 0]
	assert h(mut s, [u8(0x22), 0xF1, 0xA0]) == [u8(0x62), 0xF1, 0xA0, 0, 0, 0, 0] // no simulation: zeros
	assert h(mut s, [u8(0x22), 0xF1, 0x95]) == [u8(0x62), 0xF1, 0x95, 0, 0, 0, 0] // [boot]: the image version
	// several DIDs in one request, an undeclared one among them skipped
	r := h(mut s, [u8(0x22), 0x01, 0x02, 0x12, 0x34, 0xF1, 0x89])
	assert r[..6] == [u8(0x62), 0x01, 0x02, 0x00, 0xF1, 0x89]
	assert h(mut s, [u8(0x22), 0x12, 0x34]) == [u8(0x7F), 0x22, 0x31]
	assert h(mut s, [u8(0x22), 0xF1]) == [u8(0x7F), 0x22, 0x13]
	// the fault memory: every declared DTC at its power-on status, availability 0x7F
	assert h(mut s, [u8(0x19), 0x0A]) == [u8(0x59), 0x0A, 0x7F, 0xC4, 0x01, 0x00, 0x50, 0xC1,
		0x64, 0x00, 0x50]
	assert h(mut s, [u8(0x19), 0x03]) == [u8(0x59), 0x03] // nothing failed, nothing frozen
}

fn test_a_gated_write_needs_extended_and_the_level() {
	sys := dx_load('gate')
	mut s := zone_a(sys)
	assert h(mut s, [u8(0x2E), 0x01, 0x02, 0x05]) == [u8(0x7F), 0x2E, 0x31] // not writable in default
	assert h(mut s, [u8(0x27), 0x01]) == [u8(0x7F), 0x27, 0x7F] // 0x27 is not served in default
	assert h(mut s, [u8(0x10), 0x03])[0] == 0x50
	assert h(mut s, [u8(0x2E), 0x01, 0x02, 0x05]) == [u8(0x7F), 0x2E, 0x33] // locked
	assert h(mut s, [u8(0x27), 0x03]) == [u8(0x7F), 0x27, 0x12] // level 2: nothing is gated on it
	assert h(mut s, [u8(0x27), 0x02, 0, 0, 0, 0]) == [u8(0x7F), 0x27, 0x24] // no seed outstanding
	unlock(mut s)
	assert h(mut s, [u8(0x27), 0x01]) == [u8(0x67), 0x01, 0, 0, 0, 0] // unlocked: the zero seed
	assert h(mut s, [u8(0x2E), 0x01, 0x02, 0x05]) == [u8(0x6E), 0x01, 0x02]
	assert h(mut s, [u8(0x22), 0x01, 0x02]) == [u8(0x62), 0x01, 0x02, 0x05]
	assert h(mut s, [u8(0x2E), 0xF1, 0x90, 0x41]) == [u8(0x7F), 0x2E, 0x31] // never writable
	// a session entry relocks: back in default, the write is out of its session again
	assert h(mut s, [u8(0x10), 0x01])[0] == 0x50
	assert h(mut s, [u8(0x2E), 0x01, 0x02, 0x05]) == [u8(0x7F), 0x2E, 0x31]
}

fn test_a_parameter_is_written_within_its_range() {
	sys := dx_load('param')
	mut s := zone_a(sys)
	unlock(mut s)
	assert h(mut s, [u8(0x2E), 0x01, 0x10, 0x01, 0x90]) == [u8(0x7F), 0x2E, 0x31] // 400 > 360
	assert h(mut s, [u8(0x2E), 0x01, 0x10, 0x00]) == [u8(0x7F), 0x2E, 0x13] // a u16 is two bytes
	assert h(mut s, [u8(0x22), 0x01, 0x11]) == [u8(0x62), 0x01, 0x11, 0x00] // still uncoded
	assert h(mut s, [u8(0x2E), 0x01, 0x10, 0x00, 0x64]) == [u8(0x6E), 0x01, 0x10]
	assert h(mut s, [u8(0x22), 0x01, 0x10]) == [u8(0x62), 0x01, 0x10, 0x00, 0x64]
	assert h(mut s, [u8(0x22), 0x01, 0x11]) == [u8(0x62), 0x01, 0x11, 0x01] // coded
}

fn test_services_outside_the_description_are_refused() {
	sys := dx_load('svc')
	mut s := zone_a(sys)
	assert h(mut s, [u8(0x31), 0x01, 0xFF, 0x00]) == [u8(0x7F), 0x31, 0x11]
	assert h(mut s, [u8(0x28), 0x00, 0x01]) == [u8(0x7F), 0x28, 0x11] // nothing gates the sim's traffic
	assert h(mut s, [u8(0x85), 0x02]) == [u8(0x7F), 0x85, 0x7F] // served, outside default only
	assert h(mut s, [u8(0x11), 0x02]) == [u8(0x7F), 0x11, 0x12]
	// sysnode states its table: 0x19 is not in it (and it has no fault memory), 0x11 needs
	// extended and level 1
	d := describe(&sys, sysview.TargetAddr{ req: 0x7A0, rsp: 0x7A8, bus: 'compute' }, '',
		none, false)
	assert d.ok && d.node == 'sysnode'
	mut n := d.server
	assert h(mut n, [u8(0x19), 0x0A]) == [u8(0x7F), 0x19, 0x11]
	assert h(mut n, [u8(0x11), 0x01]) == [u8(0x7F), 0x11, 0x7F]
	assert h(mut n, [u8(0x10), 0x02]) == [u8(0x7F), 0x10, 0x7E] // the handoff: extended only
	unlock(mut n)
	assert h(mut n, [u8(0x11), 0x01]) == [u8(0x51), 0x01]
	unlock(mut n)
	assert h(mut n, [u8(0x10), 0x02]) == [u8(0x7F), 0x10, 0x22] // no bootloader simulated
}

fn test_the_reference_key_is_refused_where_none_is_named() {
	sys := dx_load('oem')
	d := describe(&sys, sysview.TargetAddr{ req: 0x7B0, rsp: 0x7B8, bus: 'compute' }, '',
		none, false)
	assert d.ok && d.node == 'domain'
	assert d.notes.any(it.contains('refuses the reference key'))
	mut s := d.server
	assert h(mut s, [u8(0x22), 0x02, 0x00]) == [u8(0x7F), 0x22, 0x31] // not readable in default
	assert h(mut s, [u8(0x10), 0x03])[0] == 0x50
	assert h(mut s, [u8(0x22), 0x02, 0x00]) == [u8(0x7F), 0x22, 0x33]
	seed := h(mut s, [u8(0x27), 0x01])
	mut key := [u8(0x27), 0x02]
	key << ref_key(seed)
	assert h(mut s, key) == [u8(0x7F), 0x27, 0x35]
	// the OEM's (oem_key) unlocks it, and the read gate opens
	seed2 := h(mut s, [u8(0x27), 0x01])
	mut okey := [u8(0x27), 0x02]
	okey << uds.oem_key(seed2[2..])
	assert h(mut s, okey) == [u8(0x67), 0x02]
	assert h(mut s, [u8(0x22), 0x02, 0x00]) == [u8(0x62), 0x02, 0x00, 0xAA, 0xBB]
}

fn test_over_doip_the_reference_key_needs_allow_bench_key() {
	sys := dx_load('doip')
	d := describe(&sys, sysview.TargetAddr{ doip: true, logical: 0x07A0 }, '', none, true)
	assert d.ok && d.node == 'sysnode'
	mut s := d.server
	unlock(mut s) // sysnode allows the bench key over the network
	z := sys.nodes.filter(it.name == 'zone_a')[0]
	spec, notes := z.desc.server_spec(true)
	assert !spec.reference_key // zone_a does not
	assert notes.any(it.contains('allow_bench_key'))
}

fn test_over_doip_the_entity_announces_the_described_vin_and_serves_no_reset() {
	sys := dx_load('entity')
	ch := project.Channel{
		name:     'DoIP1'
		typ:      'doip'
		iface:    'doip:127.0.0.1:13400'
		ecu_addr: 0x07A0
	}
	e := doip_entity_described(ch, [], &sys, []) or { panic(err) }
	assert e.described == 'sysnode' && e.node_label() == 'sysnode (described)'
	assert e.announce == 'BLOBLYSYSNODEH735'
	mut s := e.server
	unlock(mut s)
	assert h(mut s, [u8(0x11), 0x01]) == [u8(0x7F), 0x11, 0x11] // a DoIP connection performs no reset
	// a channel VIN where the description has none is served as well as announced
	ch2 := project.Channel{
		...ch
		ecu_addr: 0x0999
		vin:      'CHANNELVIN0000001'
	}
	e2 := doip_entity_described(ch2, [], &sys, []) or { panic(err) }
	mut s2 := e2.server
	assert h(mut s2, [u8(0x22), 0xF1, 0x90])[3..] == 'CHANNELVIN0000001'.bytes()
}

fn test_an_unknown_session_name_closes_the_gate() {
	g := sysview.Gate{
		declared: true
		sessions: ['extended ']
		level:    0
	}
	d := sysview.EcuDesc{
		server: true
		dids:   [
			sysview.DidDesc{
				id:         0x0300
				kind:       .bytes
				size:       1
				data:       [u8(7)]
				write_gate: g
			},
		]
	}
	spec, notes := d.server_spec(false)
	assert notes.any(it.contains('is no session'))
	mut s := uds.server_from(spec)
	for sess in [u8(1), 3] {
		assert h(mut s, [u8(0x10), sess])[0] == 0x50
		assert h(mut s, [u8(0x2E), 0x03, 0x00, 0x01]) == [u8(0x7F), 0x2E, 0x31]
	}
}

fn test_a_bool_parameter_is_read_and_written_as_one() {
	d := sysview.EcuDesc{
		server: true
		params: [sysview.ParamDesc{
			name:     'Flag'
			fields:   [sysview.Field{'on', 'bool'}]
			defaults: {
				'on': i64(1)
			}
		}]
		dids:   [
			sysview.DidDesc{
				id:         0x0400
				kind:       .param
				name:       'Flag'
				size:       1
				fields:     [sysview.Field{'on', 'bool'}]
				write_gate: sysview.Gate{
					declared: true
				}
			},
		]
	}
	spec, _ := d.server_spec(false)
	mut s := uds.server_from(spec)
	assert h(mut s, [u8(0x22), 0x04, 0x00]) == [u8(0x62), 0x04, 0x00, 0x01]
	assert h(mut s, [u8(0x2E), 0x04, 0x00, 0x02]) == [u8(0x7F), 0x2E, 0x31] // a bool is 0 or 1
	assert h(mut s, [u8(0x2E), 0x04, 0x00, 0x00]) == [u8(0x6E), 0x04, 0x00]
}

fn test_the_link_is_addressing_then_name() {
	sys := dx_load('link')
	// addressing wins over the name
	a := describe(&sys, sysview.TargetAddr{ req: 0x7C0, rsp: 0x7C8, bus: 'edge' }, 'whatever',
		none, false)
	assert a.ok && a.node == 'zone_a'
	// no node addressed so: the one of that name
	b := describe(&sys, sysview.TargetAddr{ req: 0x7E0, rsp: 0x7E8, bus: 'edge' }, 'zone_a',
		none, false)
	assert b.ok && b.node == 'zone_a'
	// neither: not described, the project's content stands
	c := describe(&sys, sysview.TargetAddr{ req: 0x7E0, rsp: 0x7E8, bus: 'edge' }, 'SUT', none,
		false)
	assert !c.ok && c.notes.len == 0
}

// The name stands in for the addressing only in the server's own format: a node declared 29-bit on
// 0x123/0x124 is not what a simulated server on 11-bit 0x123/0x124 of its name answers as — node_for,
// which the Diagnostics panel asks, finds no node there — and the note says why.
fn test_the_name_link_keeps_to_the_servers_format() {
	dir := os.join_path(os.temp_dir(), 'sim_described_format_${os.getpid()}')
	os.rmdir_all(dir) or {}
	defer {
		os.rmdir_all(dir) or {}
	}
	os.mkdir_all(os.join_path(dir, 'nodes', 'n29')) or { panic(err) }
	os.write_file(os.join_path(dir, 'system.toml'), '[bus.body]\ninterface = "can0"\n\n[[node]]\nname = "n29"\necu = "nodes/n29/ecu.toml"\nbuses = ["body"]\ndiag = { req = 0x123, rsp = 0x124, ext = true }\n') or {
		panic(err)
	}
	os.write_file(os.join_path(dir, 'nodes', 'n29', 'ecu.toml'), '[uds]\n\n[isotp]\nrx_id = 0x123\ntx_id = 0x124\next = true\n\n[[did]]\nid = 0xF190\nascii = "N29"\n') or {
		panic(err)
	}
	sys := sysview.load(os.join_path(dir, 'system.toml')) or { panic(err) }
	// 11-bit on the node's numbers, by its name: another frame, not described
	a := describe(&sys, sysview.TargetAddr{ req: 0x123, rsp: 0x124, bus: 'body' }, 'n29', none,
		false)
	assert !a.ok
	assert a.notes == ['n29: system.toml addresses n29 on 29-bit ids 0x123/0x124, and this simulated server is on 11-bit ids 0x123/0x124; not described as it — served from the project']
	// 11-bit on other ids, by its name: still the other format
	b := describe(&sys, sysview.TargetAddr{ req: 0x7E0, rsp: 0x7E8, bus: 'body' }, 'n29', none,
		false)
	assert !b.ok && b.notes.len == 1 && b.notes[0].contains('11-bit ids 0x7E0/0x7E8')
	// 29-bit on the node's numbers: by addressing
	c := describe(&sys, sysview.TargetAddr{ req: 0x123, rsp: 0x124, bus: 'body', ext: true },
		'other', none, false)
	assert c.ok && c.node == 'n29'
	// 29-bit on other ids, by its name: the same format, so the name holds
	d := describe(&sys, sysview.TargetAddr{ req: 0x18DA10F1, rsp: 0x18DAF110, bus: 'body' }, 'n29',
		none, false)
	assert d.ok && d.node == 'n29'
	// the simulated servers the project configures: 11-bit, so n29's name does not describe one
	mut nodes := uds_nodes([project.NodeCfg{
		name: 'n29'
		uds:  project.UdsCfg{
			rx: 0x123
			tx: 0x124
		}
	}])
	notes := describe_uds_nodes(&sys, mut nodes, [project.NodeCfg{
		name: 'n29'
		uds:  project.UdsCfg{
			rx: 0x123
			tx: 0x124
		}
	}], ['body'], 'inproc:DX_FORMAT', [])
	assert nodes[0].described == '' && notes.len == 1 && notes[0].contains('not described as it'), notes.str()
}

fn test_the_project_block_overlays_values_and_seeds_faults() {
	sys := dx_load('overlay')
	cfg := project.UdsCfg{
		rx:   0x7C0
		tx:   0x7C8
		dids: [project.DidCfg{
			id:   0xF189
			text: 'bench_copy'
		}, project.DidCfg{
			id:    0x4242
			bytes: [u8(0x01)]
		}, project.DidCfg{
			id:    0x0102
			bytes: [u8(0x00), 0x07]
		}]
		dtcs: [project.DtcCfg{
			code:   0xC40100
			status: 0x09
		}]
	}
	d := describe(&sys, sysview.TargetAddr{ req: 0x7C0, rsp: 0x7C8, bus: 'edge' }, 'zone_a',
		cfg, false)
	assert d.ok
	mut s := d.server
	mut want := [u8(0x62), 0xF1, 0x89]
	want << 'bench_copy'.bytes()
	assert h(mut s, [u8(0x22), 0xF1, 0x89]) == want
	assert h(mut s, [u8(0x22), 0x42, 0x42]) == [u8(0x62), 0x42, 0x42, 0x01]
	assert h(mut s, [u8(0x19), 0x02, 0x08]) == [u8(0x59), 0x02, 0x7F, 0xC4, 0x01, 0x00, 0x09]
	assert h(mut s, [u8(0x19), 0x03]) == [u8(0x59), 0x03, 0xC4, 0x01, 0x00, 0x01] // frozen at failure
	assert h(mut s, [u8(0x14), 0xFF, 0xFF, 0xFF]) == [u8(0x54)]
	assert h(mut s, [u8(0x19), 0x02, 0x08]) == [u8(0x59), 0x02, 0x7F]
	// a writable DID given another size reads the project's value, and 0x2E still takes the
	// described size — said at Start
	assert d.notes.any(it.contains('DID 0x0102') && it.contains('0x2E takes 1'))
	assert h(mut s, [u8(0x22), 0x01, 0x02]) == [u8(0x62), 0x01, 0x02, 0x00, 0x07]
	unlock(mut s)
	assert h(mut s, [u8(0x2E), 0x01, 0x02, 0x00, 0x08]) == [u8(0x7F), 0x2E, 0x13]
	assert h(mut s, [u8(0x2E), 0x01, 0x02, 0x05]) == [u8(0x6E), 0x01, 0x02]
}

// candb_msg is an 8-byte frame carrying `signal` as a u32 at bit 0, range 0..360 (SteeringFrame's).
fn candb_msg(signal string) candb.Message {
	return candb.Message{
		name:    'F'
		id:      0x132
		dlc:     8
		signals: [candb.Signal{
			name:    signal
			length:  32
			maximum: 360
		}]
	}
}

// edge_node is the simulated node `name` on the row 'edge' of inproc:EDGE.
fn edge_node(name string) string {
	return sim_node_key('inproc:EDGE', 'edge', name)
}

fn one_signal_engine(node string, signal string, value f64, f Fault) Engine {
	return Engine{
		ecus: [
			SimEcu{
				name:     node
				messages: [
					SimMessage{
						msg:       candb_msg(signal)
						period_ms: 50
						fault:     f
						signals:   [SimSignal{
							name: signal
							gen:  gen_const(value)
						}]
					},
				]
			},
		]
	}
}

fn test_a_live_did_reads_the_simulated_signal() {
	sys := dx_load('live')
	mut s := zone_a(sys)
	clear_live()
	wire_live(mut s, 'zone_a', edge_node('zone_a'), [])
	assert h(mut s, [u8(0x22), 0xF1, 0xA0]) == [u8(0x62), 0xF1, 0xA0, 0, 0, 0, 0] // not sent yet
	mut e := one_signal_engine('zone_a', 'SteeringAngle', 300, Fault{})
	assert e.due_frames(0).len == 1
	publish_live('inproc:EDGE', 'edge', &e)
	assert h(mut s, [u8(0x22), 0xF1, 0xA0]) == [u8(0x62), 0xF1, 0xA0, 0, 0, 0x01, 0x2C]
	clear_live()
}

// which simulated nodes are a described ECU: by what a node's own server answers as, never by a
// name two ECUs carry
fn test_the_simulated_nodes_of_a_described_ecu() {
	sys := dx_load('simulations')
	uds_at := fn (rx u64) ?project.UdsCfg {
		return project.UdsCfg{
			rx: rx
			tx: rx + 8
		}
	}
	row := fn (channel string, nodes []project.NodeCfg) FaultTarget {
		return FaultTarget{
			channel: channel
			iface:   'inproc:${channel}'
			nodes:   nodes
		}
	}
	found := fn [sys] (ecu string, rows []FaultTarget) []string {
		return simulations_of(&sys, ecu, rows).map('${it.row.channel}/${it.name}')
	}
	sut := project.NodeCfg{
		name: 'SUT'
	}
	zone := project.NodeCfg{
		...sut
		uds: uds_at(0x7C0)
	}
	domain := project.NodeCfg{
		...sut
		uds: uds_at(0x7B0)
	}
	named := project.NodeCfg{
		name: 'zone_a'
	}
	// two ECUs under one name, and a third node of that name which may be either
	rows := [row('edge', [zone]), row('compute', [domain, named]), row('body', [sut])]
	assert found('zone_a', rows) == ['edge/SUT', 'compute/zone_a']
	assert found('domain', rows) == ['compute/SUT']
	assert found('sysnode', rows) == []
	// one ECU under it: the node with no server of its own is that one's
	assert found('zone_a', [rows[0], rows[2]]) == ['edge/SUT', 'body/SUT']
	// a server of that name no description covers is another ECU
	unknown := project.NodeCfg{
		...sut
		uds: uds_at(0x700)
	}
	assert found('zone_a', [rows[0], rows[2], row('tel', [unknown])]) == ['edge/SUT']
	// a node whose server does not start has none
	broken := project.NodeCfg{
		...named
		uds: uds_at(0)
	}
	assert found('zone_a', [row('edge', [broken])]) == ['edge/zone_a']
}

fn test_a_dropped_frame_publishes_nothing() {
	sys := dx_load('drop')
	mut s := zone_a(sys)
	clear_live()
	wire_live(mut s, 'zone_a', edge_node('zone_a'), [])
	mut e := one_signal_engine('zone_a', 'SteeringAngle', 300, Fault{
		kind: .drop
	})
	assert e.due_frames(0).len == 0 // dropped: nothing reached the bus
	publish_live('inproc:EDGE', 'edge', &e)
	assert h(mut s, [u8(0x22), 0xF1, 0xA0]) == [u8(0x62), 0xF1, 0xA0, 0, 0, 0, 0]
	clear_live()
}

fn test_a_described_doip_entity_reads_its_node_simulated_on_can() {
	sys := dx_load('doiplive')
	ch := project.Channel{
		name:     'DoIP1'
		typ:      'doip'
		iface:    'doip:127.0.0.1:13400'
		ecu_addr: 0x07A0
	}
	// nothing simulates sysnode: said, and it reads zeros
	lone := doip_entity_described(ch, [], &sys, []) or { panic(err) }
	assert lone.notes.any(it.contains('GwUptime') && it.contains('reads zeros'))
	sims := [project.NodeCfg{
		name:    'sysnode'
		signals: [project.GenCfg{
			signal: 'GwUptime'
			value:  7
		}]
	}]
	clear_live()
	e := doip_entity_described(ch, [], &sys, [FaultTarget{
		channel: 'compute'
		iface:   'inproc:COMPUTE'
		nodes:   sims
	}]) or { panic(err) }
	assert !e.notes.any(it.contains('reads zeros'))
	mut s := e.server
	assert h(mut s, [u8(0x22), 0x01, 0x30]) == [u8(0x62), 0x01, 0x30, 0, 0, 0, 0]
	mut eng := one_signal_engine('sysnode', 'GwUptime', 7, Fault{})
	eng.due_frames(0)
	publish_live('inproc:COMPUTE', 'compute', &eng)
	assert h(mut s, [u8(0x22), 0x01, 0x30]) == [u8(0x62), 0x01, 0x30, 0, 0, 0, 7]
	clear_live()
}

fn test_bytes_that_are_not_hex_are_not_served() {
	doc := toml.parse_text('[uds]\n[isotp]\nrx_id = 0x700\ntx_id = 0x708\n[[did]]\nid = 0x0500\nbytes = "ZZ FF"\n') or {
		panic(err)
	}
	d := sysview.parse_ecu_desc(doc, map[string][]sysview.Field{})
	assert d.errs.any(it.contains('0x0500'))
	spec, notes := d.server_spec(false)
	assert notes.any(it.contains('0x0500') && it.contains('not served'))
	mut s := uds.server_from(spec)
	assert h(mut s, [u8(0x22), 0x05, 0x00]) == [u8(0x7F), 0x22, 0x31]
}

fn test_a_bool_range_narrows_but_never_widens_the_type() {
	d := sysview.EcuDesc{
		server: true
		dids:   [
			sysview.DidDesc{
				id:         0x0400
				kind:       .param
				name:       'Flag'
				size:       1
				fields:     [sysview.Field{'on', 'bool'}]
				ranges:     {
					'on': sysview.Range{0, 5}
				}
				write_gate: sysview.Gate{
					declared: true
				}
			},
		]
	}
	spec, _ := d.server_spec(false)
	mut s := uds.server_from(spec)
	assert h(mut s, [u8(0x2E), 0x04, 0x00, 0x02]) == [u8(0x7F), 0x2E, 0x31]
	assert h(mut s, [u8(0x2E), 0x04, 0x00, 0x01]) == [u8(0x6E), 0x04, 0x00]
}

fn test_an_entity_whose_vin_cannot_be_read_is_refused() {
	mut sys := dx_load('novin')
	// sysnode with a services table that leaves 0x22 out
	for i, n in sys.nodes {
		if n.name == 'sysnode' {
			mut desc := n.desc
			desc.services = desc.services.filter(it.sid != 0x22)
			sys.nodes[i] = sysview.SysNode{
				...n
				desc: desc
			}
		}
	}
	ch := project.Channel{
		name:     'DoIP1'
		typ:      'doip'
		iface:    'doip:127.0.0.1:13400'
		ecu_addr: 0x07A0
		vin:      'BLOBLYSYSNODEH735'
	}
	doip_entity_described(ch, [], &sys, []) or {
		assert err.msg().contains('0xF190') && err.msg().contains('leaves out 0x22')
		return
	}
	assert false, 'an entity announcing a VIN it cannot serve was started'
}

fn test_a_doip_functional_security_access_is_ignored_and_keeps_s3() {
	sys := dx_load('doipfunc')
	ch := project.Channel{
		name:     'DoIP1'
		typ:      'doip'
		iface:    'doip:127.0.0.1:13400'
		ecu_addr: 0x07A0
	}
	e := doip_entity_described(ch, [], &sys, []) or { panic(err) }
	mut host := DoipHost{
		server: e.server
	}
	assert host.handle([u8(0x10), 0x03])[0] == 0x50
	assert host.handle_functional([u8(0x27), 0x01]) == []u8{} // ignored: physical only
	assert host.server.seed_lvl == 0
	assert host.server.rx_seen // but it is a request: S3 saw it
}

// a frame the transport refuses (listen-only, a bus that is down) is not what the ECU sent
fn test_a_refused_send_publishes_nothing() {
	sys := dx_load('refused')
	mut s := zone_a(sys)
	clear_live()
	wire_live(mut s, 'zone_a', edge_node('zone_a'), [])
	mut e := one_signal_engine('zone_a', 'SteeringAngle', 300, Fault{})
	e.step(0, fn (f transport.CanFrame) bool {
		return false
	})
	publish_live('inproc:EDGE', 'edge', &e)
	assert h(mut s, [u8(0x22), 0xF1, 0xA0]) == [u8(0x62), 0xF1, 0xA0, 0, 0, 0, 0]
	e.step(50, fn (f transport.CanFrame) bool {
		return true
	})
	publish_live('inproc:EDGE', 'edge', &e)
	assert h(mut s, [u8(0x22), 0xF1, 0xA0]) == [u8(0x62), 0xF1, 0xA0, 0, 0, 0x01, 0x2C]
	clear_live()
}

// a value set on the signal is what the live DID reads once a frame carries it; a refused frame
// leaves the value the last sent one carried
fn test_a_live_did_reads_the_value_set_on_its_signal() {
	sys := dx_load('liveset')
	mut s := zone_a(sys)
	clear_live()
	wire_live(mut s, 'zone_a', edge_node('zone_a'), [])
	mut e := one_signal_engine('zone_a', 'SteeringAngle', 300, Fault{})
	e.step(0, fn (f transport.CanFrame) bool {
		return true
	})
	publish_live('inproc:EDGE', 'edge', &e)
	assert h(mut s, [u8(0x22), 0xF1, 0xA0]) == [u8(0x62), 0xF1, 0xA0, 0, 0, 0x01, 0x2C]
	e.ecus[0].messages[0].set = [SetValue{ signal: 'SteeringAngle', value: 400 }]
	e.step(50, fn (f transport.CanFrame) bool {
		return false
	})
	publish_live('inproc:EDGE', 'edge', &e)
	assert h(mut s, [u8(0x22), 0xF1, 0xA0]) == [u8(0x62), 0xF1, 0xA0, 0, 0, 0x01, 0x2C]
	e.step(100, fn (f transport.CanFrame) bool {
		return true
	})
	publish_live('inproc:EDGE', 'edge', &e)
	assert h(mut s, [u8(0x22), 0xF1, 0xA0]) == [u8(0x62), 0xF1, 0xA0, 0, 0, 0x01, 0x90]
	clear_live()
}

// a signal with no generator and no value set reads what the frame carried: its start value
fn test_a_live_did_reads_the_start_value_the_frame_carries() {
	sys := dx_load('livestart')
	mut s := zone_a(sys)
	clear_live()
	wire_live(mut s, 'zone_a', edge_node('zone_a'), [])
	mut e := one_signal_engine('zone_a', 'SteeringAngle', 300, Fault{})
	e.ecus[0].messages[0].signals = []
	e.ecus[0].messages[0].msg.signals[0].has_start = true
	e.ecus[0].messages[0].msg.signals[0].start_raw = 0x5A
	e.step(0, fn (f transport.CanFrame) bool {
		assert f.data[0] == 0x5A
		return true
	})
	publish_live('inproc:EDGE', 'edge', &e)
	assert h(mut s, [u8(0x22), 0xF1, 0xA0]) == [u8(0x62), 0xF1, 0xA0, 0, 0, 0, 0x5A]
	clear_live()
}

// the payload's bits are published as they are: an integer past 2^53 keeps its last bit
fn test_a_wide_start_value_is_published_bit_for_bit() {
	mut e := one_signal_engine('zone_a', 'Wide', 0, Fault{})
	e.ecus[0].messages[0].signals = []
	e.ecus[0].messages[0].msg.signals[0] = candb.Signal{
		name:      'Wide'
		length:    64
		has_start: true
		start_raw: 9007199254740993
	}
	clear_live()
	want_live(edge_node('zone_a'), 'Wide')
	e.step(0, fn (f transport.CanFrame) bool {
		return true
	})
	publish_live('inproc:EDGE', 'edge', &e)
	v := live_value('', [edge_node('zone_a')], 'Wide') or { panic('not published') }
	assert v.bits == 9007199254740993
	clear_live()
}

// a described server judges a VIN write itself: its gates first, then the declared size
fn test_a_described_vin_write_takes_the_servers_size_check() {
	mut host := DoipHost{
		server: uds.server_from(uds.ServerSpec{
			dids: [
				uds.DidSpec{
					id:       0xF190
					data:     'BLOBLYSYSNODEH735'.bytes()
					writable: true
					write:    uds.GateSpec{
						sessions: uds.in_extended
					}
				},
			]
		})
	}
	short := [u8(0x2E), 0xF1, 0x90, 0x41]
	assert host.handle(short) == [u8(0x7F), 0x2E, 0x31] // default session: not writable here
	assert host.handle([u8(0x10), 0x03])[0] == 0x50
	assert host.handle(short) == [u8(0x7F), 0x2E, 0x13]
	mut vin := [u8(0x2E), 0xF1, 0x90]
	vin << 'BLOBLYSYSNODE0001'.bytes()
	assert host.handle(vin) == [u8(0x6E), 0xF1, 0x90]
	assert host.server.dids[u16(0xF190)].bytestr() == 'BLOBLYSYSNODE0001'
}

// sysnode's 0xF190 declared writable at 18 bytes, and its `[uds] services` table stated as
// `rows` when `table` is set
fn vin18_system(name string, table bool, rows []sysview.ServiceRow) sysview.System {
	mut sys := dx_load(name)
	for i, n in sys.nodes {
		if n.name == 'sysnode' {
			mut desc := n.desc
			desc.services_table = table
			desc.services = rows
			desc.dids = desc.dids.map(if it.id == 0xF190 {
				sysview.DidDesc{
					...it
					text:       'BLOBLYSYSNODEH7350'
					size:       18
					write:      'extended'
					write_gate: sysview.Gate{
						declared: true
						sessions: ['extended']
					}
				}
			} else {
				it
			})
			sys.nodes[i] = sysview.SysNode{
				...n
				desc: desc
			}
		}
	}
	return sys
}

const vin18_channel = project.Channel{
	name:     'DoIP1'
	typ:      'doip'
	iface:    'doip:127.0.0.1:13400'
	ecu_addr: 0x07A0
}

// a VIN written at the declared size must be one discovery can announce
fn test_an_entity_whose_vin_is_writable_at_another_size_is_refused() {
	sys := vin18_system('vin18', false, [])
	doip_entity_described(vin18_channel, [], &sys, []) or {
		assert err.msg().contains('writable at 18 bytes'), err.msg()
		return
	}
	assert false, 'an entity whose VIN write would split served from announced was started'
}

// a server that does not serve 0x2E answers every write 0x11, so its write size cannot split
// served from announced
fn test_a_vin_writable_at_another_size_is_no_refusal_where_0x2e_is_not_served() {
	sys := vin18_system('vin18_no2e', true, [
		sysview.ServiceRow{
			sid: 0x10
		},
		sysview.ServiceRow{
			sid: 0x22
		},
	])
	vin := 'BLOBLYSYSNODE0001'
	nodes := [
		project.NodeCfg{
			name: 'sysnode'
			uds:  project.UdsCfg{
				dids: [project.DidCfg{
					id:   0xF190
					text: vin
				}]
			}
		},
	]
	e := doip_entity_described(vin18_channel, nodes, &sys, []) or { panic(err) }
	assert e.announce == vin
	mut host := DoipHost{
		server: e.server
	}
	mut write := [u8(0x2E), 0xF1, 0x90]
	write << 'BLOBLYSYSNODEH7350'.bytes()
	assert host.handle(write) == [u8(0x7F), 0x2E, 0x11]
}

fn live_did(id u16, signal string, f uds.FieldSpec) uds.DidSpec {
	return uds.DidSpec{
		id:     id
		source: .live
		data:   []u8{len: f.width}
		signal: signal
		fields: [f]
	}
}

fn live_msg(id u32, sig candb.Signal, value f64) SimMessage {
	return SimMessage{
		msg:       candb.Message{
			name:    sig.name
			id:      id
			dlc:     8
			signals: [sig]
		}
		period_ms: 50
		signals:   [SimSignal{
			name: sig.name
			gen:  gen_const(value)
		}]
	}
}

fn test_a_published_live_value_keeps_a_u64_past_i64_and_rounds_a_fraction() {
	mut s := uds.server_from(uds.ServerSpec{
		dids: [
			live_did(0x0101, 'Odo', uds.FieldSpec{ width: 8 }),
			live_did(0x0102, 'Temp', uds.FieldSpec{ width: 2, signed: true }),
			live_did(0x0103, 'Speed', uds.FieldSpec{ width: 1 }),
			live_did(0x0104, 'Delta', uds.FieldSpec{ width: 8, signed: true }),
		]
	})
	clear_live()
	wire_live(mut s, 'big', edge_node('big'), [])
	mut e := Engine{
		ecus: [
			SimEcu{
				name:     'big'
				messages: [
					live_msg(0x140, candb.Signal{ name: 'Odo', length: 64 }, 9223372036854779904.0), // 2^63 + 4096
					live_msg(0x141, candb.Signal{
						name:      'Temp'
						length:    16
						is_signed: true
						factor:    0.5
					}, -40.5),
					// 90 * 0.7 is 62.99999999999999 in f64: the frame carries 63
					live_msg(0x142, candb.Signal{ name: 'Speed', length: 8, factor: 0.7 }, 63),
					live_msg(0x143, candb.Signal{ name: 'Delta', length: 64, is_signed: true }, -5),
				]
			},
		]
	}
	assert e.due_frames(0).len == 4
	publish_live('inproc:EDGE', 'edge', &e)
	assert h(mut s, [u8(0x22), 0x01, 0x01]) == [u8(0x62), 0x01, 0x01, 0x80, 0, 0, 0, 0, 0, 0x10,
		0]
	assert h(mut s, [u8(0x22), 0x01, 0x02]) == [u8(0x62), 0x01, 0x02, 0xFF, 0xD7] // -41
	assert h(mut s, [u8(0x22), 0x01, 0x03]) == [u8(0x62), 0x01, 0x03, 63]
	assert h(mut s, [u8(0x22), 0x01, 0x04]) == [u8(0x62), 0x01, 0x04, 0xFF, 0xFF, 0xFF, 0xFF,
		0xFF, 0xFF, 0xFF, 0xFB]
	clear_live()
}

// a signal no generator drives reads the value set on it, and once that is let go of, what the
// frame carries again: raw 0, here -40 through the offset
fn test_a_live_did_follows_a_signal_without_a_generator_back_to_raw_zero() {
	mut s := uds.server_from(uds.ServerSpec{
		dids: [live_did(0x0102, 'Temp', uds.FieldSpec{ width: 2, signed: true })]
	})
	clear_live()
	wire_live(mut s, 'bare', edge_node('bare'), [])
	mut m := live_msg(0x141, candb.Signal{
		name:   'Temp'
		length: 8
		factor: 1
		offset: -40
	}, 0)
	m.signals = []
	m.set = [SetValue{ signal: 'Temp', value: 25 }]
	mut e := Engine{
		ecus: [SimEcu{
			name:     'bare'
			messages: [m]
		}]
	}
	assert e.due_frames(0).len == 1
	publish_live('inproc:EDGE', 'edge', &e)
	assert h(mut s, [u8(0x22), 0x01, 0x02]) == [u8(0x62), 0x01, 0x02, 0, 25]
	e.ecus[0].messages[0].set = []
	assert e.due_frames(50).len == 1
	publish_live('inproc:EDGE', 'edge', &e)
	assert h(mut s, [u8(0x22), 0x01, 0x02]) == [u8(0x62), 0x01, 0x02, 0xFF, 0xD8]
	clear_live()
}

// a multiplexed signal's live DID reads what the last frame carrying its page said: a value set on
// it, or its generator's, does not reach the DID while another page goes out
fn test_a_live_did_on_a_multiplexed_signal_waits_for_its_page() {
	mut s := uds.server_from(uds.ServerSpec{
		dids: [live_did(0x0201, 'Page1', uds.FieldSpec{ width: 1 }),
			live_did(0x0202, 'Page2', uds.FieldSpec{ width: 1 })]
	})
	clear_live()
	wire_live(mut s, 'mux', edge_node('mux'), [])
	page := fn (name string, v int) candb.Signal {
		return candb.Signal{
			name:              name
			start_bit:         8
			length:            8
			byte_order:        .little_endian
			factor:            1
			is_multiplexed:    true
			multiplexor_value: v
		}
	}
	mut e := Engine{
		ecus: [SimEcu{
			name:     'mux'
			messages: [SimMessage{
				msg:       candb.Message{
					name:    'Mux'
					id:      0x200
					dlc:     2
					signals: [candb.Signal{
						name:           'Mode'
						length:         8
						byte_order:     .little_endian
						factor:         1
						is_multiplexor: true
					}, page('Page1', 1), page('Page2', 2)]
				}
				period_ms: 50
				signals:   [SimSignal{
					name: 'Page1'
					gen:  gen_const(3)
				}]
				set:       [SetValue{ signal: 'Mode', value: 2 }, SetValue{ signal: 'Page2', value: 5 }]
			}]
		}]
	}
	assert e.due_frames(0).map(it.data) == [[u8(2), 5]]
	publish_live('inproc:EDGE', 'edge', &e)
	assert h(mut s, [u8(0x22), 0x02, 0x02]) == [u8(0x62), 0x02, 0x02, 5]
	assert h(mut s, [u8(0x22), 0x02, 0x01]) == [u8(0x62), 0x02, 0x01, 0], 'page 1 not sent yet'
	e.ecus[0].messages[0].set = [SetValue{ signal: 'Mode', value: 1 },
		SetValue{ signal: 'Page2', value: 9 }]
	assert e.due_frames(50).map(it.data) == [[u8(1), 3]]
	publish_live('inproc:EDGE', 'edge', &e)
	assert h(mut s, [u8(0x22), 0x02, 0x02]) == [u8(0x62), 0x02, 0x02, 5], 'page 2 not carried'
	assert h(mut s, [u8(0x22), 0x02, 0x01]) == [u8(0x62), 0x02, 0x01, 3]
	e.ecus[0].messages[0].set = [SetValue{ signal: 'Mode', value: 2 },
		SetValue{ signal: 'Page2', value: 9 }]
	e.ecus[0].messages[0].signals = [SimSignal{
		name: 'Page1'
		gen:  gen_const(4)
	}]
	assert e.due_frames(100).map(it.data) == [[u8(2), 9]]
	publish_live('inproc:EDGE', 'edge', &e)
	assert h(mut s, [u8(0x22), 0x02, 0x02]) == [u8(0x62), 0x02, 0x02, 9]
	assert h(mut s, [u8(0x22), 0x02, 0x01]) == [u8(0x62), 0x02, 0x01, 3], 'page 1 not carried'
	clear_live()
}

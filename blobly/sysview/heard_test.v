module sysview

import os

// A compute bus with NM, a DBC whose frames name their transmitters every way a DBC can (one node,
// a node not on the bus, two transmitters, the placeholder), a frame whose id is also a node's
// diagnostic response, and a SOME/IP segment where two nodes give one address.
fn heard_fixture() System {
	dir := os.join_path(os.temp_dir(), 'sysview_heard_${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir) or { panic(err) }
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, 'system.toml'), '
[bus.compute]
interface = "can0"
dbc       = "compute.dbc"
nm        = { peers = [0x500, 0x53F], timeout_ms = 3000, msg_cycle_ms = 1000 }

[bus.edge]
interface = "can1"
dbc       = "compute.dbc"

[bus.tel]
kind    = "someip"
service = 0x0100
version = 1

[[node]]
name  = "gw"
buses = ["compute", "tel"]
nm    = 0x11
diag  = { req = 0x7A0, rsp = 0x7A8 }
endpoint = { address = "192.168.77.50", port = 30490 }

[[node]]
name  = "dom"
buses = ["compute"]
nm    = 0x12
diag  = { req = 0x7B0, rsp = 0x140 }

[[node]]
name  = "far"
buses = ["edge"]

[[node]]
name     = "telem"
buses    = ["tel"]
endpoint = { address = "192.168.77.51", port = 30490 }

[[node]]
name     = "twin_a"
buses    = ["tel"]
endpoint = { address = "192.168.77.60", port = 30490 }

[[node]]
name     = "twin_b"
buses    = ["tel"]
endpoint = { address = "192.168.77.60", port = 30491 }

[[node]]
name     = "quiet"
buses    = ["tel"]
endpoint = { address = "192.168.77.52", someip = false }

[[node]]
name     = "offseg"
buses    = ["compute"]
endpoint = { address = "192.168.77.53" }
') or {
		panic(err)
	}
	os.write_file(os.join_path(dir, 'compute.dbc'), 'VERSION ""

BU_: gw dom far

BO_ 256 Speed: 8 dom
 SG_ V : 0|8@1+ (1,0) [0|0] "" Vector__XXX

BO_ 257 Routed: 8 far

BO_ 258 Both: 8 dom

BO_ 259 Nobody: 8 Vector__XXX

BO_ 320 Clash: 8 gw

BO_ 2147484160 Wide: 8 gw

BO_ 1968 AtRequest: 8 gw

BO_ 260 Twice: 8 dom

BO_ 260 Twice: 8 gw

BO_ 1298 AtNm: 8 dom

BO_TX_BU_ 258 : dom,gw;

BO_TX_BU_ 1298 : dom,gw;
') or {
		panic(err)
	}
	return load(os.join_path(dir, 'system.toml')) or { panic(err) }
}

fn test_speakers_name_one_sender_per_identity() {
	sys := heard_fixture()
	sp := sys.speakers('compute')
	mut got := map[string]string{}
	for s in sp {
		got['${s.id:X}${if s.ext { 'x' } else { '' }}'] = '${s.node} ${s.what}'
		assert s.bus == 'compute'
	}
	assert got['100'] == 'dom Speed'
	assert got['200x'] == 'gw Wide'
	assert got['511'] == 'gw NM'
	// dom's NM id is also a DBC frame both dom and gw transmit: nobody named
	assert '512' !in got
	assert got['7A8'] == 'gw diagnostic response'
	// a transmitter not on the bus, two transmitters, the placeholder: nobody named
	assert '101' !in got
	assert '102' !in got
	assert '103' !in got
	// gw's Clash frame and dom's diagnostic response are one identity: neither is named
	assert '140' !in got
	// the requests are a tester's, and so is a frame defined at one (dom's request 0x7B0)
	assert '7A0' !in got && '7B0' !in got
	// an identity defined twice with two transmitters names neither
	assert '104' !in got
	assert got.len == 4, '${got}'
	// a bus no NM cluster is on gives no NM id, a someip segment no CAN speakers
	assert sys.speakers('edge').all(it.what != 'NM')
	assert sys.speakers('tel').len == 0
}

fn test_ear_asks_by_wire_and_kind() {
	sys := heard_fixture()
	e := sys.ear([EarWire{'cansub:x/2', 'compute'}, EarWire{'cansub:x/2', 'alias'},
		EarWire{'vcan9', 'unnamed'}], false)
	s := e.frame('cansub:x/2', 0x100, false) or { panic('Speed not named') }
	assert s.node == 'dom' && s.what == 'Speed' && s.bus == 'compute'
	assert e.frame('cansub:x/2', 0x100, true) == none // the extended twin is another frame
	assert (e.frame('cansub:x/2', 0x200, true) or { panic('Wide') }).node == 'gw'
	assert e.frame('vcan9', 0x100, false) == none // a wire whose rows name no system bus
	assert e.frame('nowhere', 0x100, false) == none
	assert e.known['dom'] && e.known['gw']
	assert !e.known['telem'] // no SOME/IP row: its address is not heard
	assert e.datagram('192.168.77.51:30490') == none
}

fn test_ear_names_a_datagram_by_its_source_address() {
	sys := heard_fixture()
	e := sys.ear([], true)
	assert e.datagram('192.168.77.51:30490') or { '' } == 'telem'
	assert e.datagram('192.168.77.51:40000') or { '' } == 'telem' // the port is not the node
	assert e.datagram('192.168.77.50:30490') or { '' } == 'gw'
	assert e.datagram('[::ffff:192.168.77.50]:30490') or { '' } == 'gw'
	// two nodes at one address: neither
	assert e.datagram('192.168.77.60:30490') == none
	assert e.datagram('10.0.0.1:30490') == none
	assert e.known['telem'] && e.known['gw'] && !e.known['twin_a']
	// an endpoint speaking no SOME/IP, and an address of a node on no segment: nobody
	assert e.datagram('192.168.77.52:1') == none && !e.known['quiet']
	assert e.datagram('192.168.77.53:1') == none && !e.known['offseg']
}

fn test_host_of() {
	assert host_of('192.168.77.51:30490') == '192.168.77.51'
	assert host_of('[fe80::1]:30490') == 'fe80::1'
	assert host_of('fe80::1') == 'fe80::1'
	assert host_of('board.local:1') == 'board.local'
	assert host_of('192.168.77.51') == '192.168.77.51'
}

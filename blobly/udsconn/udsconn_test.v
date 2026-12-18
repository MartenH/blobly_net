module udsconn

import blobly.isotp
import blobly.project
import blobly.transport
import blobly.uds

fn ask(has_tx bool, tx i64, has_rx bool, rx i64) Ask {
	return Ask{
		what:   'uds.open'
		has_tx: has_tx
		tx:     tx
		has_rx: has_rx
		rx:     rx
	}
}

fn test_omitted_ids_take_the_defaults_and_given_ones_are_kept() {
	t := resolve(ask(false, 0, false, 0), 'CAN1', Carrier{})!
	assert t == Target{
		tx: 0x7E0
		rx: 0x7E8
	}
	// 0 is an id, not "omitted"
	z := resolve(ask(true, 0, true, 0), 'CAN1', Carrier{})!
	assert z.tx == 0 && z.rx == 0 && !z.ext
	// the caller's own defaults (flash.program's pair)
	f := resolve(Ask{
		what: 'flash.program'
		dtx:  0x7B0
		drx:  0x7B8
	}, 'CAN1', Carrier{})!
	assert f.tx == 0x7B0 && f.rx == 0x7B8
	// a caller's default is held to the rule an id given is
	resolve(Ask{
		what: 'x'
		drx:  0x2000_0000
	}, 'CAN1', Carrier{}) or { return }
	assert false, 'a default past 29 bits resolved'
}

fn test_29_bit_ids_are_inferred_from_either_id() {
	assert resolve(ask(true, 0x18DA10F1, true, 0x18DAF110), 'CAN1', Carrier{})!.ext
	assert resolve(ask(true, 0x7E0, true, 0x800), 'CAN1', Carrier{})!.ext
	assert !resolve(ask(true, 0x7FF, true, 0x7FF), 'CAN1', Carrier{})!.ext
}

// A width the caller states is the connection's: 29-bit on ids at or below 0x7FF (a node declared
// so), 11-bit refused for an id no 11-bit frame carries, and refused on a DoIP row like its ids.
fn test_a_stated_width_is_kept_and_an_impossible_one_refused() {
	wide := Ask{
		...ask(true, 0x123, true, 0x124)
		ext: true
	}
	assert resolve(wide, 'CAN1', Carrier{})!.ext
	narrow := Ask{
		...ask(true, 0x7E0, true, 0x7E8)
		ext: false
	}
	assert !resolve(narrow, 'CAN1', Carrier{})!.ext
	// a default pair takes the stated width too
	assert resolve(Ask{
		what: 'uds.open'
		ext:  true
	}, 'CAN1', Carrier{})!.ext
	resolve(Ask{
		...ask(true, 0x7E0, true, 0x18DAF110)
		ext: false
	}, 'CAN1', Carrier{}) or {
		assert err.msg() == 'uds.open("CAN1"): ext = false, but rx = 0x18DAF110 is past 0x7FF, the largest 11-bit id'
		resolve(Ask{
			what: 'uds.open'
			ext:  true
		}, 'D', Carrier{ kind: .doip }) or {
			assert err.msg() == 'uds.open("D"): DoIP addressing comes from the channel (tester_address/ecu_address); drop ext'
			return
		}
		assert false, 'a width on a DoIP row resolved'
	}
	assert false, 'an 11-bit width on a 29-bit id resolved'
}

// A 29-bit connection on small ids reaches the 29-bit ECU and not the 11-bit one on the same
// numbers: the width is part of the frame.
fn test_a_stated_29_bit_width_opens_29_bit() {
	wire := 'inproc:UDSCONN_EXT'
	mut e11 := isotp.open_software(wire, 0x124, 0x123, false)!
	mut e29 := isotp.open_software(wire, 0x124, 0x123, true)!
	d29 := chan bool{cap: 1}
	spawn serve(mut e29, d29)
	t := resolve(Ask{
		...ask(true, 0x123, true, 0x124)
		ext: true
	}, 'CAN1', Carrier{})!
	mut c := open(t, 'CAN1', wire, Carrier{}, opener)!
	assert c.cli.read_data_by_identifier(0xF190)!.bytestr() == 'BLOBLYNETV0SUT001'
	served := <-d29
	assert served
	c.ch.close()
	// nothing reached the 11-bit server on the same numbers
	e11.recv(0) or {
		e11.close()
		return
	}
	assert false, 'the 11-bit ECU heard a 29-bit request'
}

fn test_an_id_that_is_not_a_can_identifier_is_refused_before_the_row() {
	check_ids(ask(true, -2, false, 0), 'X') or {
		assert err.msg() == 'uds.open("X"): tx = -2 is not a CAN identifier (0..0x1FFFFFFF)'
		resolve(ask(false, 0, true, 0x2000_0000), 'X', Carrier{}) or {
			assert err.msg() == 'uds.open("X"): rx = 536870912 is not a CAN identifier (0..0x1FFFFFFF)'
			return
		}
		assert false, 'rx past 29 bits resolved'
	}
	assert false, 'tx = -2 passed'
}

fn test_a_someip_row_is_no_carrier_and_a_doip_row_takes_no_ids() {
	resolve(ask(false, 0, false, 0), 'S', Carrier{ kind: .someip }) or {
		assert err.msg() == '"S" is a SOME/IP channel — not a diagnostics carrier'
		resolve(ask(true, 0x7E0, false, 0), 'D', Carrier{ kind: .doip }) or {
			assert err.msg().contains('DoIP addressing comes from the channel')
			t := resolve(ask(false, 0, false, 0), 'D', Carrier{ kind: .doip })!
			assert t.doip
			return
		}
		assert false, 'ids on a DoIP row resolved'
	}
	assert false, 'a SOME/IP row resolved'
}

fn test_carrier_of_reads_the_row() {
	assert carrier_of(project.Channel{
		name:  'CAN1'
		iface: 'inproc:CAN1'
	}) == Carrier{}
	assert carrier_of(project.Channel{
		name:  'FD1'
		iface: 'inproc:FD1'
		fd:    true
	}).fd
	d := carrier_of(project.Channel{
		name:        'D'
		typ:         'doip'
		iface:       'doip:127.0.0.1:13401'
		tester_addr: 0x0E80
		ecu_addr:    0x1000
	})
	assert d.kind == .doip && d.host == '127.0.0.1' && d.port == 13401 && d.tester == 0x0E80 && d.ecu == 0x1000
	assert d.not_can()? == 'DoIP'
	s := carrier_of(project.Channel{
		name:  'S'
		iface: 'someip:0.0.0.0:30490'
	})
	assert s.kind == .someip && s.not_can()? == 'SOME/IP'
}

fn opener(iface string, _ string) !transport.Bus {
	return transport.open(iface)
}

// serve answers one request on the server side of the pair, as the simulated ECUs do
fn serve(mut ch isotp.Channel, done chan bool) {
	mut srv := uds.default_server()
	req := ch.recv(2000) or {
		done <- false
		return
	}
	ch.send(srv.handle(req)) or {}
	ch.close()
	done <- true
}

fn test_open_reaches_the_ecu_on_the_rows_bus() {
	mut ecu := isotp.open_software('inproc:UDSCONN', 0x7E8, 0x7E0, false)!
	done := chan bool{cap: 1}
	spawn serve(mut ecu, done)
	t := resolve(ask(false, 0, false, 0), 'CAN1', Carrier{})!
	mut c := open(t, 'CAN1', 'inproc:UDSCONN', Carrier{}, opener)!
	assert c.ch.tx_id == 0x7E0 && c.ch.rx_id == 0x7E8
	assert c.cli.read_data_by_identifier(0xF190)!.bytestr() == 'BLOBLYNETV0SUT001' // multi-frame
	served := <-done
	assert served
	c.ch.close()
}

fn test_an_open_that_fails_names_the_row() {
	failing := fn (iface string, name string) !transport.Bus {
		return error('no such device')
	}
	open(Target{ tx: 1, rx: 2 }, 'CAN9', 'vcan99', Carrier{}, failing) or {
		assert err.msg() == 'isotp open failed on CAN9: no such device'
		return
	}
	assert false, 'opened over a failing opener'
}

// A DoIP listener on a row: its port, and its address's family as well as the one asked for.
fn test_doip_listener_takes_the_rows_port_and_family() {
	p, v6 := doip_listener(0, false, '', none)!
	assert p == 13400 && !v6
	p2, v62 := doip_listener(13555, true, '', none)!
	assert p2 == 13555 && v62
	alt := Carrier{
		kind: .doip
		host: '127.0.0.4'
		port: 13555
	}
	p3, v63 := doip_listener(0, false, 'Alt', alt)!
	assert p3 == 13555 && !v63
	six := Carrier{
		kind: .doip
		host: '::1'
		port: 13401
	}
	_, v64 := doip_listener(0, false, 'Six', six)!
	assert v64, 'an IPv6 row listens over IPv6'
	// a row is a row whatever it is called: an unnamed one is not "no row"
	unnamed := Carrier{
		kind: .doip
		host: '127.0.0.1'
		port: 13600
	}
	p5, _ := doip_listener(0, false, '', unnamed)!
	assert p5 == 13600
	doip_listener(13400, false, '', unnamed) or {
		assert err.msg().contains('contradicts')
		doip_listener(0, false, 'CAN1', Carrier{}) or {
			assert err.msg() == '"CAN1" is not a DoIP channel'
			return
		}
		assert false, 'a CAN row gave a DoIP listener'
	}
	assert false, 'a port contradicting an unnamed row was accepted'
}

fn test_a_someip_listener_takes_its_row_or_refuses_a_contradiction() {
	a := someip_listener(0, '', '', '', none)!
	assert a.host == '' && a.port == 30490 && a.group == '' && a.group_iface == ''
	b := someip_listener(4000, '239.1.1.1', 'eth1', '', none)!
	assert b.port == 4000 && b.group == '239.1.1.1' && b.group_iface == 'eth1'
	row := Carrier{
		kind:  .someip
		host:  '127.0.0.1'
		port:  30509
		group: ''
	}
	c := someip_listener(0, '', '', 'ETH1', row)!
	assert c.host == '127.0.0.1' && c.port == 30509 && c.group == ''
	if _ := someip_listener(0, '239.1.1.1', '', 'ETH1', row) {
		assert false, 'a group on a unicast row'
	}
	if _ := someip_listener(4000, '', '', 'ETH1', row) {
		assert false, 'another port than the row'
	}
	if _ := someip_listener(0, '', '', 'DoIP1', Carrier{ kind: .doip }) {
		assert false, 'a DoIP row'
	}
}

// the interface a row joins its group on is the row's; another asked of it is refused
fn test_a_someip_listener_takes_the_rows_group_interface() {
	row := Carrier{
		kind:        .someip
		host:        '0.0.0.0'
		port:        30490
		group:       '239.1.1.1'
		group_iface: 'eth1'
	}
	a := someip_listener(0, '', '', 'SD', row)!
	assert a.group == '239.1.1.1' && a.group_iface == 'eth1'
	b := someip_listener(0, '239.1.1.1', 'eth1', 'SD', row)!
	assert b.group_iface == 'eth1'
	someip_listener(0, '', 'eth2', 'SD', row) or {
		assert err.msg().contains('joins 239.1.1.1 on eth1'), err.msg()
		return
	}
	assert false, 'another interface than the row'
}

// an interface asked by an address it holds is the row's interface named by name
fn test_a_someip_listener_takes_another_spelling_of_the_rows_interface() {
	$if !linux {
		return
	}
	row := Carrier{
		kind:        .someip
		port:        30490
		group:       '239.1.1.1'
		group_iface: 'lo'
	}
	a := someip_listener(0, '', '127.0.0.1', 'SD', row)!
	assert a.group_iface == 'lo'
}

fn test_a_someip_listener_refuses_an_interface_a_default_row_does_not_name() {
	row := Carrier{
		kind:  .someip
		port:  30490
		group: '239.1.1.1'
	}
	someip_listener(0, '', 'eth1', 'SD', row) or {
		assert err.msg().contains('on the default interface'), err.msg()
		return
	}
	assert false, 'an interface the row does not join on'
}

// a raw ISO-TP channel: a CAN row only, both ids given, 29-bit as a UDS connection's
fn test_a_raw_isotp_channel_needs_both_ids_on_a_can_row() {
	for car in [Carrier{
		kind: .doip
	}, Carrier{
		kind: .someip
	}] {
		resolve_isotp(ask(true, 0x700, true, 0x708), 'E', car) or {
			assert err.msg().contains('carries no ISO-TP; a raw ISO-TP channel opens on a CAN row'), err.msg()
			continue
		}
		assert false, 'a raw ISO-TP channel resolved on ${car}'
	}
	for a in [ask(false, 0, true, 0x708), ask(true, 0x700, false, 0)] {
		resolve_isotp(a, 'CAN1', Carrier{}) or {
			assert err.msg() == 'uds.open("CAN1"): give both tx and rx; a raw ISO-TP channel has no default pair'
			continue
		}
		assert false, 'an omitted id resolved'
	}
	resolve_isotp(ask(true, -1, true, 0x708), 'CAN1', Carrier{}) or {
		assert err.msg().contains('is not a CAN identifier')
		t := resolve_isotp(ask(true, 0, true, 0x18DAF110), 'CAN1', Carrier{})!
		assert t == Target{
			tx:  0
			rx:  0x18DAF110
			ext: true
		}
		return
	}
	assert false, 'tx -1 resolved'
}

// what a UDS client rides is the raw channel: a request's whole answer comes back reassembled
fn test_a_raw_isotp_channel_carries_whole_messages() {
	mut ecu := isotp.open_software('inproc:UDSCONN-RAW', 0x7E8, 0x7E0, false)!
	done := chan bool{cap: 1}
	spawn serve(mut ecu, done)
	t := resolve_isotp(ask(true, 0x7E0, true, 0x7E8), 'CAN1', Carrier{})!
	mut c := open_isotp(t, 'CAN1', 'inproc:UDSCONN-RAW', opener)!
	c.send([u8(0x22), 0xF1, 0x90])!
	mut want := [u8(0x62), 0xF1, 0x90]
	want << 'BLOBLYNETV0SUT001'.bytes()
	assert c.recv(2000)! == want
	served := <-done
	assert served
	c.close()
	open_isotp(t, 'CAN9', 'vcan99', fn (iface string, name string) !transport.Bus {
		return error('no such device')
	}) or {
		assert err.msg() == 'isotp open failed on CAN9: no such device'
		return
	}
	assert false, 'opened over a failing opener'
}

// the settings asked for reach the channel on a CAN row; a DoIP row refuses them
fn test_isotp_settings_reach_the_channel_and_a_doip_row_refuses_them() {
	s := isotp.settings_of(isotp.no_padding, 4, 0.2)!
	a := Ask{
		what:     'uds.open'
		settings: s
	}
	t := resolve(a, 'CAN1', Carrier{})!
	assert t.settings == s
	mut c := open_isotp(t, 'CAN1', 'inproc:UDSCONN-SET', opener)!
	assert c.settings == s
	c.close()
	resolve(a, 'D', Carrier{ kind: .doip }) or {
		assert err.msg() == doip_settings_refusal('uds.open', 'D')
		return
	}
	assert false, 'settings on a DoIP row resolved'
}

// a TX_DL above 8 is refused on a classic row unless an FD format is stated, and the row's
// declaration reaches the channel, which judges later settings by it
fn test_a_long_tx_dl_needs_a_can_fd_row_or_format() {
	s := isotp.settings_with(0, 0, 0, 64, .wire)!
	a := Ask{
		what:     'uds.open'
		settings: s
	}
	resolve(a, 'CAN1', Carrier{}) or {
		assert err.msg().contains('uds.open("CAN1"): tx_dl 64 on a classic row')
		t := resolve(a, 'FD1', Carrier{ fd: true })!
		assert t.fd
		mut c := open_isotp(t, 'FD1', 'inproc:UDSCONN-FD', opener)!
		assert c.row_fd && c.settings.tx_dl == 64
		c.close()
		stated := resolve(Ask{
			what:     'uds.open'
			settings: isotp.settings_with(0, 0, 0, 64, .fd)!
		}, 'CAN1', Carrier{})!
		assert !stated.fd
		return
	}
	assert false, 'tx_dl 64 resolved on a classic row'
}

// on a wire an FD row and a classic row dispute (left undeclared), the FD row's ISO-TP channel
// sends as the row's emitter: its long frames go out FD, as Carrier.fd promised resolve
fn test_an_fd_row_on_a_disputed_wire_sends_its_isotp_frames_fd() {
	rows := [
		project.Channel{
			name:  'FD1'
			iface: 'inproc:UDSCONN-DISPUTE'
			fd:    true
		},
		project.Channel{
			name:  'C1'
			iface: 'inproc:UDSCONN-DISPUTE'
		},
	]
	project.apply_listen_only(rows)
	defer {
		project.apply_listen_only([]project.Channel{})
	}
	car := carrier_of(rows[0])
	assert car.fd && !carrier_of(rows[1]).fd
	assert !carrier_of(project.Channel{ ...rows[0], enabled: false }).fd
	t := resolve(Ask{
		what:     'uds.open'
		settings: isotp.settings_with(0, 0, 0, 64, .wire)!
	}, 'FD1', car)!
	mut wire := transport.open('inproc:UDSCONN-DISPUTE')!
	defer {
		wire.close()
	}
	mut c := open_isotp(t, 'FD1', 'inproc:UDSCONN-DISPUTE', opener)!
	defer {
		c.close()
	}
	c.send([]u8{len: 20, init: u8(index)})!
	f := wire.recv(1000)!
	assert f.fd && f.data.len == 24 && f.data[0] == 0x00 && f.data[1] == 20
}

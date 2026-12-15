module transport

import net
import os

fn sample_ifaces() []NetIface {
	return [
		NetIface{
			index4: 1
			index6: 1
			name:   'lo'
			addr:   '127.0.0.1'
		},
		NetIface{
			index4: 2
			index6: 2
			name:   'eth1'
			addr:   '192.168.0.191'
		},
		NetIface{
			index4: 2
			index6: 2
			name:   'eth1'
			addr:   'fe80::1e36:cc8d:9811:d04d%eth1'
		},
		NetIface{
			index4: 3
			index6: 3
			name:   'tap1'
			addr:   '192.168.62.3'
		},
		NetIface{
			index4: 4
			index6: 4
			name:   'tap2'
			addr:   '192.168.62.3'
		},
		NetIface{
			index4: 7
			index6: 0
			name:   'Ethernet 2'
			alias:  '{4D36E972-E325-11CE-BFC1-08002BE10318}'
			addr:   '10.0.0.5'
		},
		NetIface{
			index4: 9
			index6: 9
			name:   'wg0'
		},
	]
}

fn test_an_interface_is_found_by_name_or_by_an_address_it_holds() {
	f := sample_ifaces()
	assert join_index(f, 'eth1', false)! == 2
	assert join_index(f, '192.168.0.191', false)! == 2
	assert join_index(f, '192.168.0.191', true)! == 2, 'an address names the interface, not the family'
	assert join_index(f, 'fe80::1e36:cc8d:9811:d04d', true)! == 2
	assert join_index(f, 'fe80::1e36:cc8d:9811:d04d%eth1', true)! == 2
	assert join_index(f, 'Ethernet 2', false)! == 7
	assert join_index(f, '{4D36E972-E325-11CE-BFC1-08002BE10318}', false)! == 7
	assert join_index(f, '{4d36e972-e325-11ce-bfc1-08002be10318}', false)! == 7, 'a GUID in any case'
	assert join_index(f, 'wg0', true)! == 9, 'an interface with no address is joined by name'
}

fn test_an_ipv6_address_names_its_interface_in_any_spelling() {
	f := sample_ifaces()
	assert join_index(f, 'FE80:0:0:0:1E36:CC8D:9811:D04D', true)! == 2
	assert join_index(f, 'fe80:0::1e36:cc8d:9811:d04d%eth1', true)! == 2
	if _ := join_index(f, 'fe80::1e36:cc8d:9811:d04d%eth9', true) {
		assert false, 'an address of another scope'
	}
	lo6 := [NetIface{
		index4: 1
		index6: 1
		name:   'lo'
		addr:   '::1'
	}]
	assert join_index(lo6, '0:0:0:0:0:0:0:1', true)! == 1
}

// a zone is the interface index it names, given by number or by name, on either side
fn test_an_ipv6_zone_names_its_interface_by_number_or_by_name() {
	f := sample_ifaces()
	assert join_index(f, 'fe80::1e36:cc8d:9811:d04d%2', true)! == 2
	if _ := join_index(f, 'fe80::1e36:cc8d:9811:d04d%3', true) {
		assert false, 'a zone of another interface'
	}
	win := [NetIface{
		index4: 12
		index6: 12
		name:   'Ethernet 2'
		addr:   'fe80::1%12'
	}]
	assert join_index(win, 'fe80::1%Ethernet 2', true)! == 12
	assert join_index(win, 'fe80::1%12', true)! == 12
	// a number no index can be names no interface, rather than one it wraps to
	if _ := join_index(f, 'fe80::1e36:cc8d:9811:d04d%4294967298', true) {
		assert false, 'a zone past 32 bits'
	}
}

// two spellings of one interface name one join; an unknown one names none
fn test_two_spellings_of_one_interface_are_one_join() {
	f := sample_ifaces()
	assert same_join(f, 'eth1', '192.168.0.191', false)
	assert same_join(f, 'fe80::1e36:cc8d:9811:d04d', 'eth1', true)
	assert !same_join(f, 'eth1', 'tap1', false)
	assert !same_join(f, 'eth1', 'eth9', false)
}

fn test_an_interface_the_host_does_not_have_is_refused_naming_those_it_has() {
	join_index(sample_ifaces(), 'eth9', false) or {
		assert err.msg() == 'no network interface "eth9" on this host (by name or address; it has lo, eth1, tap1, tap2, Ethernet 2, wg0)'
		return
	}
	assert false, 'an unknown interface was joined on'
}

fn test_an_address_two_interfaces_hold_is_refused() {
	join_index(sample_ifaces(), '192.168.62.3', false) or {
		assert err.msg().contains('several interfaces (tap1, tap2)'), err.msg()
		return
	}
	assert false, 'an ambiguous address was joined on'
}

fn test_an_interface_without_the_groups_family_is_refused() {
	join_index(sample_ifaces(), 'Ethernet 2', true) or {
		assert err.msg() == 'interface "Ethernet 2" has no IPv6 on this host'
		return
	}
	assert false, 'an IPv6 group joined on an interface with no IPv6 index'
}

// a zone given beside an address that carries none of its own is the interface's index
fn test_a_zone_beside_an_address_without_one_is_its_interfaces() {
	lo6 := [
		NetIface{
			index4: 1
			index6: 1
			name:   'lo'
			addr:   '::1'
		},
		NetIface{
			index4: 2
			index6: 2
			name:   'eth0'
			addr:   '192.168.0.2'
		},
	]
	assert join_index(lo6, '::1%lo', true)! == 1
	assert join_index(lo6, '::1%1', true)! == 1
	assert join_index(lo6, '::1%00000000001', true)! == 1, 'a number however it is padded'
	for spec in ['::1%eth0', '::1%nosuch0'] {
		if _ := join_index(lo6, spec, true) {
			assert false, '${spec} names another interface or none'
		}
	}
}

// records of one interface by its index (Linux's address label `lo:0`) are one interface
fn test_an_address_label_of_one_interface_is_that_interface() {
	f := [
		NetIface{
			index4: 1
			index6: 1
			name:   'lo'
			addr:   '192.0.2.1'
		},
		NetIface{
			index4: 1
			index6: 1
			name:   'lo:0'
			addr:   '192.0.2.1'
		},
	]
	assert join_index(f, '192.0.2.1', false)! == 1
}

// a name holding a NUL is refused, never joined on what precedes it
fn test_a_selector_holding_a_nul_is_refused() {
	for spec in ['lo\0nosuch', '::1\0x'] {
		join_index(sample_ifaces(), spec, false) or {
			assert err.msg().contains('holds a NUL byte'), err.msg()
			continue
		}
		assert false, 'a selector with a NUL was joined on'
	}
}

fn test_the_shims_lines_are_read() {
	got := parse_netifaces('1\t1\tlo\t\t127.0.0.1\n7\t0\tEthernet 2\t{G}\t10.0.0.5\n2\t2\teth0\t\t\nbroken\n')
	assert got.len == 3
	assert got[1] == NetIface{
		index4: 7
		index6: 0
		name:   'Ethernet 2'
		alias:  '{G}'
		addr:   '10.0.0.5'
	}
	assert got[2].addr == ''
}

fn test_the_host_lists_its_loopback() {
	f := local_netifaces()!
	assert f.any(it.addr == '127.0.0.1'), '${f}'
}

fn test_an_interface_without_a_group_is_refused() {
	udp_bind('0.0.0.0:0', '', 'lo') or {
		assert err.msg().contains('needs a multicast group'), err.msg()
		return
	}
	assert false, 'an interface with no group was accepted'
}

fn test_a_group_on_an_unknown_interface_is_refused_by_name() {
	udp_bind('0.0.0.0:0', '239.14.0.1', 'nosuch0') or {
		assert err.msg().starts_with('cannot join 239.14.0.1 on nosuch0: no network interface "nosuch0" on this host'), err.msg()
		return
	}
	assert false, 'a group joined on an interface the host does not have'
}

fn test_a_unicast_address_is_not_a_group() {
	udp_bind('0.0.0.0:0', '10.1.2.3', 'lo') or {
		assert err.msg().contains('10.1.2.3 is not a multicast address'), err.msg()
		return
	}
	assert false, 'a unicast address joined as a group'
}

fn test_a_group_with_a_leading_zero_octet_is_refused() {
	udp_bind('0.0.0.0:0', '239.010.0.1', 'lo') or {
		assert err.msg().contains('239.010.0.1 is not a multicast address'), err.msg()
		return
	}
	assert false, 'a group the resolver reads as octal'
}

fn test_a_group_with_a_zone_is_refused_beside_a_named_interface() {
	udp_bind('[::]:0', 'ff12::b10b:334%eth1', 'lo') or {
		assert err.msg().contains('names a zone'), err.msg()
		return
	}
	assert false, 'a group naming an interface beside the named one'
}

// a loopback group of this process's own: the port the OS gave the listener keeps other runs out
fn loop_group(second int) string {
	pid := os.getpid()
	return '239.${second}.${(pid >> 8) & 0xFF}.${1 + pid % 254}'
}

// send_to_group sends `data` to group:port out of the loopback interface.
fn send_to_group(group string, port int, data []u8) ! {
	mut s := net.dial_udp('${group}:${port}')!
	defer {
		s.close() or {}
	}
	s.set_multicast_interface('127.0.0.1')!
	s.set_multicast_loop(true)!
	s.write(data)!
}

fn bound_port(mut c net.UdpConn) int {
	return int(net.addr_from_socket_handle(c.sock.handle).port() or { 0 })
}

// Linux joins a group on `lo` (by name or by its address) and delivers what is sent out of it;
// a group joined on another interface hears none of it, though another socket joined it on `lo`.
fn test_a_group_joined_on_loopback_hears_what_loopback_carries() ! {
	$if !linux {
		return
	}
	for i, spec in ['lo', '127.0.0.1'] {
		group := loop_group(14 + i)
		mut c := udp_bind('0.0.0.0:0', group, spec)!
		port := bound_port(mut c)
		send_to_group(group, port, 'hi'.bytes())!
		d := udp_read(mut c, 1000) or {
			c.close() or {}
			assert false, 'nothing heard on ${group}:${port} joined on ${spec}'
			return
		}
		c.close() or {}
		assert d.data == 'hi'.bytes()
	}
	// another interface with an IPv4 address, where this host has one
	other := local_netifaces()!.filter(it.name != 'lo' && it.addr.count('.') == 3)
	if other.len == 0 {
		return
	}
	group := loop_group(16)
	mut c := udp_bind('0.0.0.0:0', group, other[0].name)!
	defer {
		c.close() or {}
	}
	port := bound_port(mut c)
	// another socket on the port joins the group on loopback: the host is a member there now
	mut lo := udp_bind('0.0.0.0:${port}', group, 'lo')!
	defer {
		lo.close() or {}
	}
	send_to_group(group, port, 'hi'.bytes())!
	if d := udp_read(mut c, 300) {
		assert false, 'a group joined on ${other[0].name} heard loopback: ${d.data}'
	}
	got := udp_read(mut lo, 1000) or {
		assert false, 'nothing heard on ${group}:${port} joined on lo'
		return
	}
	assert got.data == 'hi'.bytes()
}

// what a socket queued from another interface before its join is not read as the group's
fn test_a_socket_for_a_named_join_hears_no_group_before_it_joins() ! {
	$if !linux {
		return
	}
	other := local_netifaces()!.filter(it.name != 'lo' && it.addr.count('.') == 3)
	if other.len == 0 {
		return
	}
	group := loop_group(17)
	mut c := listen_udp_own('0.0.0.0:0', named_join(group, other[0].name)!)!
	defer {
		c.close() or {}
	}
	port := bound_port(mut c)
	mut lo := udp_bind('0.0.0.0:${port}', group, 'lo')!
	defer {
		lo.close() or {}
	}
	// the host is a member on loopback, so a socket with the kernel's multicast-all on queues this
	send_to_group(group, port, 'early'.bytes())!
	udp_read(mut lo, 1000) or {
		assert false, 'nothing heard on ${group}:${port} joined on lo'
		return
	}
	if d := udp_read(mut c, 300) {
		assert false, 'a socket that joined nothing read the loopback group: ${d.data}'
	}
	join_on(mut c, named_join(group, other[0].name)!)!
	if d := udp_read(mut c, 300) {
		assert false, 'a group joined on ${other[0].name} read what loopback carried: ${d.data}'
	}
}

// Linux's IPv6 filter matches a group by address alone, so a socket that joined an IPv6 group on
// loopback hears none of what another interface carries only because it is bound to its interface
// (IPv6 multicast cannot be sent out of loopback, which has no MULTICAST flag)
fn test_an_ipv6_group_joined_on_loopback_hears_nothing_from_another_interface() ! {
	$if !linux {
		return
	}
	other := local_netifaces()!.filter(it.name != 'lo' && it.addr.contains(':'))
	if other.len == 0 {
		return
	}
	group := 'ff12::1:7704'
	mut on := udp_bind('[::]:0', group, other[0].name) or {
		if err.msg().contains('cannot listen') {
			return // no IPv6 on this host
		}
		return err
	}
	defer {
		on.close() or {}
	}
	port := bound_port(mut on)
	mut c := udp_bind('[::]:${port}', group, 'lo')!
	defer {
		c.close() or {}
	}
	mut s := net.listen_udp('[::]:0')!
	defer {
		s.close() or {}
	}
	s.set_multicast_interface('${join_index(local_netifaces()!, other[0].name, true)!}')!
	s.set_multicast_loop(true)!
	s.write_to(net.resolve_addrs('[${group}]:${port}', .ip6, .udp)![0], 'v6'.bytes()) or {
		return // this host cannot send IPv6 multicast out of ${other[0].name}
	}
	udp_read(mut on, 1000) or {
		return // nor deliver it back to itself
	}
	if d := udp_read(mut c, 300) {
		assert false, 'an IPv6 group joined on lo read what ${other[0].name} carried: ${d.data}'
	}
}

// macOS delivers the all-hosts group past a socket's own memberships: no interface narrows it there
fn test_the_all_hosts_group_is_refused_on_a_named_interface_on_macos() {
	why := named_join_refusal('224.0.0.1', true) or {
		assert false, '224.0.0.1 was not refused on macOS'
		return
	}
	assert why.contains('the all-hosts group'), why
	assert named_join_refusal('224.0.0.1', false) == none
	assert named_join_refusal('224.0.0.2', true) == none
}

// a group of one family on a socket of the other is refused by name before a socket is made
fn test_an_ipv6_group_on_an_ipv4_address_is_refused_by_name() {
	$if !linux {
		return
	}
	udp_bind('0.0.0.0:0', 'ff12::1:7703', 'lo') or {
		assert err.msg().contains('is an IPv6 group, and 0.0.0.0:0 an IPv4 address'), err.msg()
		return
	}
	assert false, 'an IPv6 group was joined on an IPv4 socket'
}

// an IPv6 group is joined on an interface by name (its index) as an IPv4 one is
fn test_an_ipv6_group_is_joined_on_loopback_by_name() {
	$if !linux {
		return
	}
	for group in ['ff12::1:7701', '[ff12::1:7701]'] {
		mut c := udp_bind('[::]:0', group, 'lo') or {
			if err.msg().contains('cannot listen') {
				return // no IPv6 on this host
			}
			assert false, err.msg()
			return
		}
		c.close() or {}
	}
}

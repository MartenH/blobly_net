// netif — the host's network interfaces, and a multicast group joined on the one a caller names.
// A SOME/IP listener's group is joined on the default interface unless the row says which
// (`group_iface`, #334): on a host with a bench NIC beside a WSL, VPN or docker interface, a
// group offered on the bench NIC is otherwise not heard. The name is resolved to an interface
// INDEX and joined with MCAST_JOIN_GROUP, which takes an index for either family on Linux,
// macOS and Windows alike (netif_shim.h); the resolution is pure and tested (join_index).
module transport

import net

#flag windows -liphlpapi
#include "netif_shim.h"

fn C.ct_netif_list(buf &char, cap i32) i32
fn C.ct_netif_join(fd i64, v6 i32, group voidptr, len i32, ifindex u32) i32
fn C.ct_netif_bind_own(addr voidptr, len i32, v6 i32, group_v6 i32, ifindex u32, target i32) i32
fn C.ct_netif_strerror(code i32, buf &char, cap i32)

// NetIface is one address of one interface: its index for an IPv4 and for an IPv6 join (the same
// number but on Windows, where either may be 0 when the family is off), its name (Windows' friendly
// name, `Ethernet 2`), an alias it also answers to (Windows' adapter GUID; '' elsewhere), and the
// address as text ('' for an interface with none; an IPv6 link-local one carries its `%scope`).
pub struct NetIface {
pub:
	index4 u32
	index6 u32
	name   string
	alias  string
	addr   string
}

fn netif_error(code i32) string {
	mut buf := []u8{len: 256}
	C.ct_netif_strerror(-code, &char(buf.data), i32(buf.len))
	return unsafe { cstring_to_vstring(&char(buf.data)) }
}

// local_netifaces lists the host's interfaces, one entry per address.
pub fn local_netifaces() ![]NetIface {
	mut cap := 16384
	for _ in 0 .. 4 {
		mut buf := []u8{len: cap}
		n := C.ct_netif_list(&char(buf.data), i32(cap))
		if n < 0 {
			return error('cannot list the network interfaces: ${netif_error(n)}')
		}
		if int(n) > cap {
			cap = int(n) + 1024 // interfaces came and went between the two asks
			continue
		}
		return parse_netifaces(buf[..int(n)].bytestr())
	}
	return error('cannot list the network interfaces: the list kept growing')
}

// parse_netifaces reads ct_netif_list's lines.
fn parse_netifaces(text string) []NetIface {
	mut out := []NetIface{}
	for line in text.split('\n') {
		f := line.split('\t')
		if f.len != 5 {
			continue
		}
		out << NetIface{
			index4: u32(f[0].u64())
			index6: u32(f[1].u64())
			name:   f[2]
			alias:  f[3]
			addr:   f[4]
		}
	}
	return out
}

// join_index is the interface index a group of the family `v6` is joined on for `spec`: an
// interface by its name (or Windows' GUID), or by an address it holds (an IPv6 link-local one
// with or without its `%scope`). Refused by name: an interface the host does not have (naming
// the ones it has), an address several interfaces hold, an interface with no index for the
// group's family, and a name holding a NUL, which a C call would read cut short. Records of one
// interface (an address label such as Linux's `lo:0`, by its index) are one interface.
pub fn join_index(ifaces []NetIface, spec string, v6 bool) !u32 {
	if spec.contains_u8(0) {
		return error('interface "${spec.replace('\0', '\\0')}" holds a NUL byte')
	}
	mut hit := []NetIface{}
	for f in ifaces {
		if f.name == spec || alias_names(f, spec) || addr_names(ifaces, f, spec) {
			mut same := false
			for i, h in hit {
				if h.name == f.name || (h.index4 != 0 && h.index4 == f.index4)
					|| (h.index6 != 0 && h.index6 == f.index6) {
					hit[i] = NetIface{
						...h
						index4: if h.index4 != 0 { h.index4 } else { f.index4 }
						index6: if h.index6 != 0 { h.index6 } else { f.index6 }
					}
					same = true
					break
				}
			}
			if !same {
				hit << f
			}
		}
	}
	if hit.len == 0 {
		mut names := []string{}
		for f in ifaces {
			if f.name !in names {
				names << f.name
			}
		}
		return error('no network interface "${spec}" on this host (by name or address; it has ${names.join(', ')})')
	}
	if hit.len > 1 {
		return error('${spec} is an address of several interfaces (${hit.map(it.name).join(', ')}); name the interface')
	}
	idx := if v6 { hit[0].index6 } else { hit[0].index4 }
	if idx == 0 {
		fam := if v6 { 'IPv6' } else { 'IPv4' }
		return error('interface "${hit[0].name}" has no ${fam} on this host')
	}
	return idx
}

// alias_names is whether `spec` is the interface's alias, Windows' adapter GUID, in any case.
fn alias_names(f NetIface, spec string) bool {
	return f.alias != '' && f.alias.to_lower() == spec.to_lower()
}

// addr_names is whether the address of the interface record `f` (as getnameinfo spells it) is
// the one `spec` names: an IPv6 address by value, whatever its spelling, a `%scope` in `spec`
// compared as the interface index it names (a zone by name or by number, scope_index) with the
// address's own, else with the interface's.
fn addr_names(ifaces []NetIface, f NetIface, spec string) bool {
	addr := f.addr
	if addr == '' {
		return false
	}
	a, s := addr.all_before('%'), spec.all_before('%')
	if spec.contains('%') {
		zs := scope_index(ifaces, spec.all_after('%')) or { return false }
		za := if addr.contains('%') {
			scope_index(ifaces, addr.all_after('%')) or { return false }
		} else {
			f.index6
		}
		if za != zs {
			return false
		}
	}
	if a == s {
		return true
	}
	if !a.contains(':') || !s.contains(':') {
		return false
	}
	ka := ip6_text(a) or { return false }
	return ip6_text(s) or { return false } == ka
}

// scope_index is the interface index an IPv6 zone names: a number as itself, else the IPv6 index
// of the interface of that name (or Windows' GUID); none for a zone no interface answers to, or a
// number no index can be.
fn scope_index(ifaces []NetIface, zone string) ?u32 {
	if zone != '' && zone.bytes().all(it.is_digit()) {
		digits := zone.trim_left('0')
		if digits.len > 10 || digits.u64() > 0xFFFF_FFFF {
			return none
		}
		return u32(digits.u64())
	}
	for f in ifaces {
		if f.name == zone || alias_names(f, zone) {
			return f.index6
		}
	}
	return none
}

// same_join is whether `a` and `b` name one interface to join a group of the family `v6` on —
// two spellings of it, a name and an address it holds; false where either names none.
pub fn same_join(ifaces []NetIface, a string, b string, v6 bool) bool {
	if a == b {
		return true
	}
	ia := join_index(ifaces, a, v6) or { return false }
	return join_index(ifaces, b, v6) or { return false } == ia
}

// same_netif is same_join over this host's interfaces, for a group `group`.
pub fn same_netif(a string, b string, group string) bool {
	if a == b {
		return true
	}
	return same_join(local_netifaces() or { return false }, a, b, group.contains(':'))
}

// ip6_text is an IPv6 literal in one spelling, none for a string that is not one.
fn ip6_text(s string) ?string {
	addrs := net.resolve_addrs('[${s}]:0', .ip6, .udp) or { return none }
	if addrs.len == 0 {
		return none
	}
	return addrs[0].str()
}

// NamedJoin is a multicast group to join on one interface, checked and resolved before a socket
// is made: the group unbracketed, its family, the interface's index and the group's address.
struct NamedJoin {
	group string
	v6    bool
	index u32
	addr  net.Addr
}

// named_join checks `group_in` and resolves the interface `spec` names (join_index) for it. An
// IPv6 group may be bracketed; one with a `%zone` is refused, since the interface is `spec`'s.
fn named_join(group_in string, spec string) !NamedJoin {
	group := if group_in.starts_with('[') && group_in.ends_with(']') {
		group_in[1..group_in.len - 1]
	} else {
		group_in
	}
	v6 := group.contains(':')
	if group.contains_u8(0) {
		return error('group ${group_in.replace('\0', '\\0')} holds a NUL byte')
	}
	if group.contains('%') {
		return error('${group_in} names a zone, and the interface is the one ${spec} names; drop the zone')
	}
	if !is_multicast_addr(group) {
		return error('${group_in} is not a multicast address')
	}
	if why := named_join_refusal(group, $if macos { true } $else { false }) {
		return error(why)
	}
	idx := join_index(local_netifaces()!, spec, v6)!
	at := if v6 { '[${group}]:0' } else { '${group}:0' }
	addrs := net.resolve_addrs(at, if v6 { net.AddrFamily.ip6 } else { net.AddrFamily.ip },
		.udp) or { return error('${group} is not a multicast address') }
	if addrs.len == 0 {
		return error('${group} is not a multicast address')
	}
	return NamedJoin{
		group: group
		v6:    v6
		index: idx
		addr:  addrs[0]
	}
}

// named_join_refusal: why `group` (a multicast literal, unbracketed) cannot be narrowed to one
// interface on this OS — on macOS (`macos`) the all-hosts group, which Darwin delivers past a
// socket's own memberships.
fn named_join_refusal(group string, macos bool) ?string {
	if macos && group == '224.0.0.1' {
		return '${group} is the all-hosts group, which macOS delivers from every interface, so it cannot be joined on one alone'
	}
	return none
}

// listen_udp_own is listen_udp_shared for a socket that joins `j` on its interface (join_on): on
// Linux made in C (netif_shim.h's ct_netif_bind_own) with the kernel's multicast-all off before
// the bind, so it hears a group only where it joined it, not even before the join, and for an
// IPv6 group bound to that interface too, since Linux's IPv6 filter matches a group by address
// alone (so unicast arriving on another interface is not heard either); elsewhere a socket hears
// only its own joins already. vlib binds inside its private constructor, so the connection is made
// on an ephemeral port of the same family and the socket bound here put in its descriptor's place,
// as udpshared_macos.v does.
fn listen_udp_own(laddr string, j NamedJoin) !&net.UdpConn {
	addrs := net.resolve_addrs_fuzzy(laddr, .udp)!
	if addrs.len == 0 {
		return error('udp: ${laddr} resolves to no address')
	}
	addr := addrs[0] // net.listen_udp binds the first too
	v6 := addr.family() == .ip6
	if j.v6 && !v6 {
		return error('${j.group} is an IPv6 group, and ${laddr} an IPv4 address: bind an IPv6 one ([::])')
	}
	$if linux {
		mut c := net.listen_udp(if v6 { '[::]:0' } else { '0.0.0.0:0' })!
		r := C.ct_netif_bind_own(voidptr(&addr), i32(addr.len()), i32(if v6 { 1 } else { 0 }),
			i32(if j.v6 { 1 } else { 0 }), if j.v6 { j.index } else { u32(0) }, i32(c.sock.handle))
		if r < 0 {
			c.close() or {}
			return error('udp: listen ${laddr}: ${netif_error(r)}')
		}
		return c
	} $else {
		return listen_udp_shared(laddr)
	}
}

// join_on joins `j` on the socket `c`, which comes from listen_udp_own, so that interface's group
// is all it hears.
fn join_on(mut c net.UdpConn, j NamedJoin) ! {
	r := C.ct_netif_join(i64(c.sock.handle), i32(if j.v6 { 1 } else { 0 }), voidptr(&j.addr),
		i32(j.addr.len()), j.index)
	if r < 0 {
		return error(netif_error(r))
	}
}

// is_multicast_addr is whether `a` is an IPv4 (224.0.0.0/4, dotted decimal: an octet with a
// leading zero is refused, since the resolver reads it as octal) or IPv6 (ff00::/8) multicast literal.
fn is_multicast_addr(a string) bool {
	if a.contains(':') {
		return a.to_lower().starts_with('ff')
	}
	p := a.split('.')
	if p.len != 4 || p.any(it == '' || !it.bytes().all(it.is_digit()) || it.len > 3 || it.int() > 255
		|| (it.len > 1 && it[0] == `0`)) {
		return false
	}
	return p[0].int() >= 224 && p[0].int() <= 239
}

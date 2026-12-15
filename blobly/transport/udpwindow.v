// udpwindow — ONE listening window for every UDP observer: bind, optionally join a group, read
// until the deadline, hand back what arrived (`udp_exchange` sends from that socket first). doip's announcement collector and
// someip's listener both sit on this, so the policy of what ends a window lives in one place.
//
// Only the DEADLINE ends the window: an empty datagram is a datagram (zero bytes, with its
// sender), and any other fault is waited out, since the window is the bound the caller asked for.
module transport

import net
import time

// Datagram is one UDP datagram as a listening window saw it: when (ms into the window), from
// whom (host:port), and the bytes.
pub struct Datagram {
pub:
	at_ms i64
	from  string
	data  []u8
}

// udp_bind binds `addr` and, when `group` is given, joins it — on the default interface, or on
// the interface `iface` names (an interface name or an address it holds, netif.v's join_index);
// an `iface` without a group joins nothing and is refused. A failed join is RETURNED rather than
// swallowed: a listener that silently failed to join would wait out its window and report an
// empty success, indistinguishable from a peer that stayed quiet.
//
// NOTE what this canNOT promise. This V sets SO_REUSEADDR inside its private socket constructor,
// before the bind, so nothing reachable from the public net API turns it off — a second binder
// on a held UDP port SUCCEEDS, and the kernel then delivers each unicast datagram to exactly one
// of the sockets. So a successful bind here does NOT mean this process is the only reader; it
// means it is A reader. Callers that need "nobody else has this endpoint" have to arrange it
// themselves, and callers that document their behaviour must not promise a refusal.
pub fn udp_bind(addr string, group string, iface string) !&net.UdpConn {
	if iface != '' && group == '' {
		return error('an interface to join a group on (${iface}) needs a multicast group to join')
	}
	if iface != '' {
		j := named_join(group, iface) or { return error('cannot join ${group} on ${iface}: ${err}') }
		mut c := listen_udp_own(addr, j) or { return error('cannot listen on ${addr}: ${err}') }
		join_on(mut c, j) or {
			c.close() or {}
			return error('cannot join ${group} on ${iface}: ${err}')
		}
		return c
	}
	mut c := listen_udp_shared(addr) or { return error('cannot listen on ${addr}: ${err}') }
	if group != '' {
		// THE DEFAULT SELECTOR'S FORM FOLLOWS THE GROUP'S FAMILY: V parses the IPv6 argument as a
		// numeric interface INDEX, not an address, so a v6 group joined with the v4 spelling
		// `0.0.0.0` never receives anything.
		sel := if group.contains(':') { '0' } else { '0.0.0.0' }
		c.join_multicast_group(group, sel) or {
			// close before returning, or the descriptor leaks and holds the port; these are
			// opened in a loop by suites that retry.
			c.close() or {}
			return error('cannot join ${group} on ${addr}: ${err}')
		}
	}
	return c
}

// udp_read returns the next datagram, or none when `timeout_ms` passes with nothing; 0 is a look
// at what is already queued. A read deadline set on `c` wins over `timeout_ms` (V's rule since
// vlang/v#30831); no socket here has one.
//
// ONLY A TIMEOUT IS none: an empty datagram comes back as a Datagram with no bytes, and any other
// fault pauses briefly (so a persistent one cannot spin a caller's loop) and reports none,
// leaving the caller's own clock to decide when to stop.
pub fn udp_read(mut c net.UdpConn, timeout_ms int) ?Datagram {
	// One datagram. 64 KiB is the UDP maximum: `recvfrom` gives no MSG_TRUNC here, so a buffer
	// smaller than the largest datagram silently cuts it, and the cut then reads as a malformed
	// wire rather than as the reader's own limit. One allocation per call, at the caller's
	// cadence — the window below hoists it out of its loop.
	mut buf := []u8{len: 65535}
	return udp_read_into(mut c, timeout_ms, mut buf)
}

// udp_read_into is udp_read with the caller's buffer, for a loop that reads continuously.
pub fn udp_read_into(mut c net.UdpConn, timeout_ms int, mut buf []u8) ?Datagram {
	c.set_read_timeout(socket_wait(c.sock.handle, timeout_ms)?)
	n, peer := c.read(mut buf) or {
		if err.code() != net.err_timed_out_code {
			time.sleep(1 * time.millisecond)
		}
		return none
	}
	return Datagram{
		from: peer.str()
		data: buf[..n].clone()
	}
}

// udp_window binds, reads for `window_ms`, and closes — the one-shot form.
pub fn udp_window(addr string, group string, iface string, window_ms int) ![]Datagram {
	mut c := udp_bind(addr, group, iface)!
	defer {
		c.close() or {}
	}
	return udp_window_on(mut c, window_ms)
}

// udp_exchange binds `addr`, sends each of `out` to `to` FROM that socket, then reads for
// `window_ms`. One socket for both directions, because a peer that filters by source endpoint
// (a SOME/IP node with a static peer) answers only the port it was addressed from, and the
// answer comes back to that same port.
pub fn udp_exchange(addr string, to string, out [][]u8, window_ms int) ![]Datagram {
	mut c := udp_bind(addr, '', '')!
	defer {
		c.close() or {}
	}
	// A broadcast destination needs SO_BROADCAST or the send fails EACCES (DoIP's
	// identification request to the segment). IPv4 only: IPv6 has no broadcast.
	if !addr.starts_with('[') {
		c.sock.set_option_bool(.broadcast, true) or {
			return error('udp: cannot enable broadcast: ${err}')
		}
	}
	// the family of the bind: an IPv6 first answer could never be sent from a v4 socket
	fam := if addr.starts_with('[') { net.AddrFamily.ip6 } else { net.AddrFamily.ip }
	dst := net.resolve_addrs(to, fam, .udp) or { return error('udp: cannot resolve ${to}: ${err}') }
	if dst.len == 0 {
		return error('udp: ${to} resolves to nothing')
	}
	for d in out {
		c.write_to(dst[0], d) or { return error('udp: send to ${to}: ${err}') }
	}
	return udp_window_on(mut c, window_ms)
}

// udp_exchange_many is udp_exchange to several resolved destinations of the bind's family:
// `out` goes to each from one socket, and the ONE window hears all their answers — the window
// is not multiplied by the destinations. A send that fails is skipped (a destination may be
// unroutable while another answers); every send failing is the error.
pub fn udp_exchange_many(addr string, tos []net.Addr, out [][]u8, window_ms int) ![]Datagram {
	mut c := udp_bind(addr, '', '')!
	defer {
		c.close() or {}
	}
	if !addr.starts_with('[') {
		c.sock.set_option_bool(.broadcast, true) or {
			return error('udp: cannot enable broadcast: ${err}')
		}
	}
	mut sent := 0
	mut last_err := ''
	for to in tos {
		for d in out {
			c.write_to(to, d) or {
				last_err = 'udp: send to ${to}: ${err}'
				continue
			}
			sent++
		}
	}
	if sent == 0 && tos.len > 0 && out.len > 0 {
		return error(last_err)
	}
	return udp_window_on(mut c, window_ms)
}

// Window is one listening window's clock. MONOTONIC: a wall-clock deadline moves under NTP or a
// VM time correction, and either ends the window early or stretches the next read timeout far
// past it.
struct Window {
	start    i64
	deadline i64
}

fn window_of(window_ms int) Window {
	start := time.ticks()
	return Window{
		start:    start
		deadline: start + i64(window_ms)
	}
}

// left is the milliseconds the window has still to run, 0 or less once it has ended.
fn (w Window) left() i64 {
	return w.deadline - time.ticks()
}

// stamped is `d` with its time in the window.
fn (w Window) stamped(d Datagram) Datagram {
	return Datagram{
		...d
		at_ms: time.ticks() - w.start
	}
}

// udp_window_on reads from an already-bound socket until the deadline.
fn udp_window_on(mut c net.UdpConn, window_ms int) []Datagram {
	mut out := []Datagram{}
	w := window_of(window_ms)
	mut buf := []u8{len: 65535}
	for {
		left := w.left()
		if left <= 0 {
			break
		}
		d := udp_read_into(mut c, int(left), mut buf) or { continue }
		out << w.stamped(d)
	}
	return out
}

// listen_port is the port a passive listener binds: the port of the channel `from` (`from_port`)
// decides when one is given, and a `requested` port that disagrees with it is refused rather than
// overruled — two answers to one question. Without a channel, the request (0: none) or `dflt`.
// `what` names what is on the channel's port in the refusal. doip.listen and someip.listen alike.
pub fn listen_port(requested int, from string, from_port ?int, dflt int, what string) !int {
	fp := from_port or { return if requested == 0 { dflt } else { requested } }
	if requested != 0 && requested != fp {
		return error('port ${requested} contradicts from = "${from}", whose ${what} is on port ${fp}; give one or the other')
	}
	return fp
}

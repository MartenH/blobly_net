module someip

import net
import time
import blobly.transport

// call runs ONE request through `cli` over UDP: the local `port` claimed and bound (a node with a
// static peer endpoint accepts requests only from that port and answers it), the request sent to
// `to` ("host:port", IPv4 like the bind), and only `to` heard — on a shared bench another node
// could otherwise forge matching correlation fields. Returns once `cli` is done or failed (its
// deadline); an error is only for what kept the request from going out. The GUI's eth shell and
// Lua's someip.call both go through here, so correlation, the drain, the version check and the
// sender filter have one home. The session `cli` used stays burned in `cli.session` either way.
// A port a listener of this process reads and lends (a GUI SOME/IP row, transport/udplend.v) is
// used through that listener: the request leaves from its socket and the answer is taken from
// its stream.
pub fn call(port int, to string, mut cli RpcClient, payload []u8, owner string) ! {
	// claimed like every other listener in this process: two sockets on one UDP port split the
	// answers between them (transport/udpclaims.v)
	canon := transport.claim_endpoint('', port, owner, .tool, '') or {
		if err is transport.ClaimHeld {
			if err.lend != unsafe { nil } {
				mut l := unsafe { err.lend }
				return call_lent(mut l, to, mut cli, payload)
			}
		}
		return err
	}
	defer {
		transport.release_endpoint(canon, port, owner)
	}
	// bound on what was claimed, the IPv4 wildcard — so the peer is resolved as IPv4 too
	mut sock := transport.listen_udp_shared(bind_addr(canon, port)) or {
		return error('bind :${port}: ${err} — the node answers only its configured peer endpoint')
	}
	defer {
		sock.close() or {}
	}
	addrs := net.resolve_addrs(to, .ip, .udp) or { return error('resolve ${to}: ${err}') }
	if addrs.len == 0 {
		return error('${to} has no IPv4 address')
	}
	sw := time.new_stopwatch()
	req := cli.send(payload, 0) or { return error('a request is already in flight') }
	sock.write_to(addrs[0], req) or { return error('send to ${to}: ${err}') }
	// one FULL UDP datagram: a truncated read would fail the header-length check and read as a
	// timeout, not as truncation
	mut buf := []u8{len: 65536}
	want := addrs[0].str()
	for cli.state == .waiting {
		// each read bounded by what is left of the deadline, so a short one is honoured
		left := i64(cli.timeout_us) - sw.elapsed().microseconds()
		sock.set_read_timeout(time.Duration(if left > 50_000 {
			50_000
		} else if left > 1000 {
			left
		} else {
			1000
		}) * time.microsecond)
		n, from := sock.read(mut buf) or {
			cli.poll(u64(sw.elapsed().microseconds()))
			continue
		}
		// the deadline first: a reply read after it (a wake-up that overshot) does not count
		cli.poll(u64(sw.elapsed().microseconds()))
		if cli.state == .waiting && from.str() == want {
			take_answer(mut cli, buf[..n], want, sw)
		}
		cli.poll(u64(sw.elapsed().microseconds()))
	}
}

// call_lent is call through a lent listener: the request from its socket, the answer from its
// stream, only `to` heard.
fn call_lent(mut l transport.UdpLend, to string, mut cli RpcClient, payload []u8) ! {
	addr := l.resolve(to)!
	want := addr.str()
	mut tap := l.tap(want)!
	defer {
		l.untap(tap)
	}
	sw := time.new_stopwatch()
	req := cli.send(payload, 0) or { return error('a request is already in flight') }
	key := [request_key(cli.service, cli.method, cli.client_id, cli.session)]
	l.hold(key) or {
		return error('${err} (service 0x${cli.service:04X} method 0x${cli.method:04X} client 0x${cli.client_id:04X} session ${cli.session})')
	}
	defer {
		l.let_go(key)
	}
	l.send(addr, req)!
	for cli.state == .waiting {
		left := i64(cli.timeout_us) - sw.elapsed().microseconds()
		d := tap.take(time.Duration(if left > 1000 { left } else { 1000 }) * time.microsecond) or {
			cli.poll(u64(sw.elapsed().microseconds()))
			if cli.state == .waiting && tap.closed() {
				return error('${l.owner} stopped listening before the answer')
			}
			continue
		}
		cli.poll(u64(sw.elapsed().microseconds()))
		if cli.state == .waiting {
			take_answer(mut cli, d.data, want, sw)
		}
		cli.poll(u64(sw.elapsed().microseconds()))
	}
}

// take_answer offers each message of a datagram from `from` to `cli`; a datagram may pack several
// (vsomeip does under load), and any may be the answer.
fn take_answer(mut cli RpcClient, data []u8, from string, sw time.StopWatch) {
	msgs, _ := split(data)
	for msg in msgs {
		if cli.on_message(msg) {
			cli.result.from = from
			cli.result.at_us = u64(sw.elapsed().microseconds())
			return
		}
	}
}

// request_key is a request's identity as its answer carries it: service, method, client and
// session (what RpcClient matches an answer by).
fn request_key(service u16, method u16, client u16, session u16) u64 {
	return u64(service) << 48 | u64(method) << 32 | u64(client) << 16 | u64(session)
}

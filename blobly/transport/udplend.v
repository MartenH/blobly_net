// udplend — a listener's UDP socket lent to an exchange that must use its port.
//
// Some exchanges have to leave from one port: a SOME/IP node with a static peer accepts requests
// only from its configured peer endpoint and answers that endpoint. When a listener of this
// process already reads that port (a GUI SOME/IP row), a second socket would split the stream
// (udpclaims.v) and is refused. A listener that LENDS its socket instead lets the exchange send
// from it and hear its answers: the exchange taps the listener's stream, and the listener hands
// every datagram it reads to its taps as well as to its own consumer.
module transport

import net
import sync
import time

// UdpLend is one listener's socket on loan. The listener creates it after its bind, registers it
// on its claim (lend_endpoint), calls deliver for every datagram it reads, and calls close before
// it closes the socket.
@[heap]
pub struct UdpLend {
pub:
	owner string // 'channel tel' — named when the lend is gone
mut:
	v6     bool // the bind's family: a destination is resolved in it
	dual   bool // bound on `::`, which this V makes dual-stack: an IPv4 peer is IPv4-mapped
	mu     &sync.Mutex = sync.new_mutex()
	sock   &net.UdpConn = unsafe { nil }
	taps   []&UdpTap
	held   map[u64]bool // the answers exchanges through the loan await (hold)
	closed bool
}

// UdpTap is one exchange's share of a lent stream: the datagrams from `from` ('' every sender),
// at most tap_max of them waiting.
@[heap]
pub struct UdpTap {
pub:
	from string
mut:
	mu   &sync.Mutex     = sync.new_mutex()
	sem  &sync.Semaphore = sync.new_semaphore()
	got  []Datagram
	gone bool
}

// tap_max bounds what a tap holds unread; past it the oldest go.
const tap_max = 256

// new_udp_lend lends `sock`, bound on `canon` (the host claim_endpoint returned). An IPv4 socket
// may then send to a broadcast address, as udp_exchange's own socket may.
pub fn new_udp_lend(owner string, canon string, sock &net.UdpConn) &UdpLend {
	v6 := canon.contains(':')
	if !v6 && sock != unsafe { nil } {
		mut s := unsafe { sock }
		s.sock.set_option_bool(.broadcast, true) or {}
	}
	return &UdpLend{
		owner: owner
		v6:    v6
		dual:  canon == '::'
		sock:  unsafe { sock }
	}
}

// lend_endpoint puts `l` on the claim `owner` holds on canon:port, so a refused claim on that
// endpoint carries it (ClaimHeld.lend). The claim's release drops it.
pub fn lend_endpoint(canon string, port int, owner string, l &UdpLend) {
	lock udp_claims {
		for i, c in udp_claims.live {
			if c.owner == owner && c.host == canon && c.port == port {
				udp_claims.live[i].lend = unsafe { l }
				return
			}
		}
	}
}

// resolve is `to` ("host:port") as an address of the lent socket's family; on a dual-stack
// socket an IPv4 peer is its IPv4-mapped address, the form its answers arrive from.
pub fn (l &UdpLend) resolve(to string) !net.Addr {
	if l.dual {
		if a := first_addr(to, .ip6) {
			return a
		}
		v4 := first_addr(to, .ip) or { return error('resolve ${to}: ${err}') }
		s := v4.str()
		i := s.last_index(':') or { return error('resolve ${to}: no port in ${s}') }
		return first_addr('[::ffff:${s[..i]}]:${s[i + 1..]}', .ip6)
	}
	fam := if l.v6 { net.AddrFamily.ip6 } else { net.AddrFamily.ip }
	return first_addr(to, fam) or {
		return error('${err} (${l.owner} listens on ${if l.v6 { 'IPv6' } else { 'IPv4' }})')
	}
}

fn first_addr(to string, fam net.AddrFamily) !net.Addr {
	addrs := net.resolve_addrs(to, fam, .udp) or { return error('resolve ${to}: ${err}') }
	if addrs.len == 0 {
		return error('${to} has no ${if fam == .ip6 { 'IPv6' } else { 'IPv4' }} address')
	}
	return addrs[0]
}

// hold marks `keys` (the caller's identity of an answer, such as a SOME/IP request id) as awaited
// through the loan, refusing them all when another exchange already awaits one: both would take
// its answer. let_go ends the hold.
pub fn (mut l UdpLend) hold(keys []u64) ! {
	l.mu.lock()
	defer {
		l.mu.unlock()
	}
	for k in keys {
		if k in l.held {
			return error('another exchange through ${l.owner} awaits the same answer')
		}
	}
	for k in keys {
		l.held[k] = true
	}
}

pub fn (mut l UdpLend) let_go(keys []u64) {
	l.mu.lock()
	defer {
		l.mu.unlock()
	}
	for k in keys {
		l.held.delete(k)
	}
}

// send writes `data` to `to` from the lent socket. Taken under the lend's lock, so close cannot
// let the socket go under it; a write touches only the handle and the write deadline, which the
// listener's reads never set.
pub fn (mut l UdpLend) send(to net.Addr, data []u8) ! {
	l.mu.lock()
	defer {
		l.mu.unlock()
	}
	if l.closed {
		return error('${l.owner} stopped listening')
	}
	mut s := unsafe { l.sock }
	s.write_to(to, data) or { return error('send to ${to}: ${err}') }
}

// tap starts a share of the stream: every datagram from `from` ('' every sender) the listener
// reads from now on.
pub fn (mut l UdpLend) tap(from string) !&UdpTap {
	t := &UdpTap{
		from: from
	}
	l.mu.lock()
	defer {
		l.mu.unlock()
	}
	if l.closed {
		return error('${l.owner} stopped listening')
	}
	l.taps << t
	return t
}

// untap ends a share.
pub fn (mut l UdpLend) untap(t &UdpTap) {
	l.mu.lock()
	defer {
		l.mu.unlock()
	}
	for i, x in l.taps {
		if voidptr(x) == voidptr(t) {
			l.taps.delete(i)
			return
		}
	}
}

// deliver hands `d` to every tap it is for. The listener's reader calls it; it never waits on a
// tap.
pub fn (mut l UdpLend) deliver(d Datagram) {
	l.mu.lock()
	defer {
		l.mu.unlock()
	}
	for mut t in l.taps {
		if t.from == '' || t.from == d.from {
			t.put(d)
		}
	}
}

// close ends the loan: no send after it, and every tap is told. The listener calls it before it
// closes the socket.
pub fn (mut l UdpLend) close() {
	l.mu.lock()
	defer {
		l.mu.unlock()
	}
	l.closed = true
	for mut t in l.taps {
		t.end()
	}
	l.taps.clear()
}

fn (mut t UdpTap) put(d Datagram) {
	t.mu.lock()
	if t.got.len >= tap_max {
		t.got.delete(0)
	} else {
		t.sem.post()
	}
	t.got << d
	t.mu.unlock()
}

fn (mut t UdpTap) end() {
	t.mu.lock()
	t.gone = true
	t.mu.unlock()
	t.sem.post()
}

// take is the next datagram, waiting at most `wait` for one; none when nothing came or the loan
// ended (closed says which).
pub fn (mut t UdpTap) take(wait time.Duration) ?Datagram {
	sw := time.new_stopwatch()
	for {
		t.mu.lock()
		if t.got.len > 0 {
			d := t.got[0]
			t.got.delete(0)
			t.mu.unlock()
			return d
		}
		if t.gone {
			t.mu.unlock()
			return none
		}
		t.mu.unlock()
		// a post may be for a datagram an earlier take already had, so wait out what is left
		left := wait - sw.elapsed()
		if left <= 0 || !t.sem.timed_wait(left) {
			return none
		}
	}
	return none
}

// closed says whether the loan this tap shares has ended.
pub fn (mut t UdpTap) closed() bool {
	t.mu.lock()
	defer {
		t.mu.unlock()
	}
	return t.gone
}

// udp_exchange_lent is udp_exchange through a lent socket: each of `out` sent to `to` from it,
// then everything it reads for `window_ms` — all the port carries, the listener's multicast group
// and another exchange's answers included. The loan ending inside the window is an error, since
// what the window heard is then not all the port carried.
pub fn udp_exchange_lent(mut l UdpLend, to string, out [][]u8, window_ms int) ![]Datagram {
	dst := l.resolve(to)!
	mut tap := l.tap('')!
	defer {
		l.untap(tap)
	}
	for d in out {
		l.send(dst, d)!
	}
	mut got := []Datagram{}
	w := window_of(window_ms)
	for {
		left := w.left()
		if left <= 0 {
			break
		}
		d := tap.take(left * time.millisecond) or {
			if tap.closed() {
				return error('${l.owner} stopped listening inside the window')
			}
			continue
		}
		got << w.stamped(d)
	}
	return got
}

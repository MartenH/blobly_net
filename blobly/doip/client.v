// client.v — DoipClient, a DoIP tester over TCP. It implements the SAME shape as
// isotp.Channel (iface/tx_id/rx_id + send/recv/close), so the existing uds.Client
// rides it unchanged: `uds.new_client(open_doip(...)!)` speaks UDS over Ethernet.
//
// open_doip() does the TCP connect + routing activation handshake; send() wraps a
// UDS request in a 0x8001 diagnostic message; recv() returns the UDS user-data of
// the response, transparently skipping the 0x8002 positive ack. GUI-free.
module doip

import blobly.transport
import net
import strconv
import time

// discover sends a UDP vehicle-identification request to host:port and returns the
// entity's announcement, or an error on timeout (0: only an answer already queued) / wrong reply. Unicast — works on
// loopback and against a known gateway IP; a subnet broadcast scan can layer on
// later. Driver-free; no TCP connection / routing activation needed.
pub fn discover(host string, port int, timeout_ms int) !VehicleInfo {
	return (discover_from(host, port, timeout_ms)!).info
}

// discover_from is discover with where the answer came from, which need not be where the request
// went.
pub fn discover_from(host string, port int, timeout_ms int) !Announcement {
	addr := join_host_port(host, port) // brackets an IPv6 literal
	mut u := net.dial_udp(addr)!
	defer {
		u.close() or {}
	}
	u.write(vehicle_id_request())!
	u.set_read_timeout(transport.socket_wait(u.sock.handle, timeout_ms) or {
		return net.err_timed_out
	})
	mut buf := []u8{len: 64}
	n, from := u.read(mut buf)!
	msg := parse(buf[..n])!
	if msg.payload_type != pt_vehicle_announcement {
		return error('expected vehicle announcement, got 0x${msg.payload_type:04X}')
	}
	return Announcement{
		info: parse_vehicle_announcement(msg.payload)!
		from: from.str()
	}
}

// DoipClient is a connected DoIP tester. The isotp.Channel fields map as:
//   tx_id = our (tester) source logical address, rx_id = the ECU target address.
pub struct DoipClient {
pub:
	iface string // "host:port" for logging/identification
	tx_id u32    // source (tester) logical address
pub mut:
	// the target (ECU) logical address: where diagnostic messages go and whose answers recv takes —
	// the one statement of it, so the Channel view names the ECU the traffic is with. Set at open,
	// moved by retarget (a node behind a DoIP gateway).
	rx_id u32
	// what opening it cost, on the monotonic clock: the TCP connect, then the routing activation
	// exchange — apart, because on a real entity they differ by orders of magnitude and only one
	// of them is the network
	connect_us  i64
	activate_us i64
	// stop_requested, when set, is asked while this client waits — for the TCP connect, the
	// routing activation answer and every recv — every `stop_poll_ms`; a true answer ends the
	// wait with `stopped_note`. For a worker that must leave when told (the GUI's panel holder);
	// unset, every wait is the plain blocking one but the connect, which ends at `connect_ms`.
	stop_requested fn () bool = unsafe { nil }
mut:
	conn   &net.TcpConn = unsafe { nil }
	source u16
	// while the client opens, the open's deadline (time.ticks; 0 none), asked as its stop is
	until i64
}

// Announcement is one heard announcement AND where it came from.
//
// VIN and logical address are not routable: a tester that discovers an ECU passively still has
// to dial it, and `doip:<host>:<port>` needs the peer. Dropping it made passive discovery
// unable to reach what it had just found.
pub struct Announcement {
pub:
	info VehicleInfo
	from string // the sender's host:port, ready for open_doip / a channel interface
}

// collect_announcements listens for unsolicited announcements for `window_ms`.
//
// Binds the IPv6 wildcard when asked for v6 (`ip6: true`), which on a dual-stack host also
// receives IPv4 senders; an IPv4-only bind cannot see IPv6 announcements at all. And JOINS the
// group: binding the wildcard receives unicast, but an entity announcing to the derived ff02::1
// is multicast — without a join this socket never sees it and the window simply times out.
// The join is on the default interface (transport.udp_bind). The window itself — what ends it, a failed
// join returned rather than waited out — is transport.udp_window, shared with someip's listener.
pub fn collect_announcements_af(port_ int, window_ms int, ip6 bool) ![]Announcement {
	addr := if ip6 { '[::]:${port_}' } else { '0.0.0.0:${port_}' }
	group := if ip6 { 'ff02::1' } else { '' }
	// CLAIMED AS A SHARER, not as an exclusive reader. ISO 13400 puts the entity and every
	// tester on one discovery port (13400), so several readers there is the protocol's design
	// rather than a mistake — this repo's own entity tests listen on the port an entity is bound
	// to. What the claim buys is the other direction: an EXCLUSIVE reader (a SOME/IP row) on
	// that port would split the announcements in silence, and it is now refused.
	owner := 'a DoIP announcement listener'
	canon := transport.claim_endpoint(if ip6 { '::' } else { '' }, port_, owner, .shared, doip_discovery_medium)!
	defer {
		transport.release_endpoint(canon, port_, owner)
	}
	got := transport.udp_window(addr, group, '', window_ms) or {
		return error('cannot listen for announcements: ${err}')
	}
	return announcements_in(got, false)
}

// announcements_in keeps the datagrams that are well-formed vehicle announcements. With `once`,
// an entity is kept once — a broadcast request heard on two interfaces is answered twice — and
// without it every announcement is kept, since an entity repeating itself is what a passive
// listener is there to see.
fn announcements_in(got []transport.Datagram, once bool) []Announcement {
	mut out := []Announcement{}
	for d in got {
		if d.data.len < header_len {
			continue
		}
		msg := parse(d.data) or { continue }
		if msg.payload_type != pt_vehicle_announcement {
			continue
		}
		info := parse_vehicle_announcement(msg.payload) or { continue }
		if once && out.any(it.from == d.from && it.info.logical_address == info.logical_address
			&& it.info.vin == info.vin) {
			continue
		}
		out << Announcement{
			info: info
			from: d.from
		}
	}
	return out
}

// identify sends ONE vehicle identification request to `host:port` and returns every entity
// that answers within `window_ms`, each with the address it answered from. `host` is one
// entity's address (ask this host) or a broadcast address (find on the network: every entity on
// the segment that hears it answers). The whole window is waited out either way, since nothing
// says how many entities will answer.
//
// The answers come back to the socket the request left from, which is what lets a host that
// drops unsolicited UDP (WSL's mirrored networking) still hear a unicast answer — a broadcast
// request's answers come from addresses it never sent to, and such a host may drop them.
//
// The destination is RESOLVED first and the socket bound in the family it resolved to, so a
// hostname with only an AAAA record is asked over IPv6 — the family is not guessed from the
// spelling.
//
// EVERY address the name resolves to is asked, in the same window: a name with an A and an AAAA
// record, or several A records, reaches its entity through whichever one it listens on.
pub fn identify(host string, port int, window_ms int) ![]Announcement {
	h := bare_host(host)!
	addrs := net.resolve_addrs(join_host_port(h, port), .unspec, .udp) or {
		return error('cannot resolve ${h}: ${err}')
	}
	if addrs.len == 0 {
		return error('${h} resolves to nothing')
	}
	return identify_addrs(addrs, window_ms)
}

// bare_host is `host` without the brackets an IPv6 literal may carry — a MATCHING outer pair
// only. A bracket without its partner (`[::1`, `::1]`), or one inside the name, is refused:
// stripping it would ask some other spelling than the one typed.
pub fn bare_host(host string) !string {
	h := host.trim_space()
	if h.starts_with('[') && h.ends_with(']') {
		inner := h[1..h.len - 1]
		if !inner.contains('[') && !inner.contains(']') {
			return inner
		}
	} else if !h.contains('[') && !h.contains(']') {
		return h
	}
	return error('"${h}" is not a host: a bracket must enclose an IPv6 address')
}

// ExchangeOutcome is one family's exchange, carried out of its thread whole.
struct ExchangeOutcome {
	got []transport.Datagram
	err string
}

fn exchange_family(bind string, tos []net.Addr, window_ms int) ExchangeOutcome {
	got := transport.udp_exchange_many(bind, tos, [vehicle_id_request()], window_ms) or {
		return ExchangeOutcome{
			err: err.msg()
		}
	}
	return ExchangeOutcome{
		got: got
	}
}

// identify_addrs asks every one of `addrs` in ONE window: one socket per address family, the
// families concurrently, so two families do not take two windows. An error only when no
// family could be asked at all.
fn identify_addrs(addrs []net.Addr, window_ms int) ![]Announcement {
	v4 := addrs.filter(it.family() == .ip)
	v6 := addrs.filter(it.family() == .ip6)
	mut threads := []thread ExchangeOutcome{}
	if v4.len > 0 {
		threads << spawn exchange_family('0.0.0.0:0', v4, window_ms)
	}
	if v6.len > 0 {
		threads << spawn exchange_family('[::]:0', v6, window_ms)
	}
	mut got := []transport.Datagram{}
	mut errs := []string{}
	for t in threads {
		o := t.wait()
		if o.err != '' {
			errs << o.err
		}
		got << o.got
	}
	if errs.len == threads.len && errs.len > 0 {
		return error(errs.join('; '))
	}
	return announcements_in(got, true)
}

// dial_address is where a tester reaches this entity over TCP: the host it answered from, on
// `port` — the port the request was sent to, which ISO 13400 makes the TCP port as well. Not
// the answer's source port, which an entity may send from an ephemeral socket.
pub fn (a Announcement) dial_address(port int) string {
	mut host := a.from
	if host.starts_with('[') {
		host = host.all_before(']') + ']'
	} else if host.count(':') == 1 {
		host = host.all_before(':')
	}
	return '${host}:${port}'
}

// collect_announcements is the IPv4 form, kept for callers that do not care.
pub fn collect_announcements(port_ int, window_ms int) ![]Announcement {
	return collect_announcements_af(port_, window_ms, false)
}

pub fn open_doip(host string, port int, source u16, target u16) !&DoipClient {
	return open_doip_stoppable(host, port, source, target, unsafe { nil })
}

// stopped_note is the error a stoppable wait ends with when its stop was requested.
pub const stopped_note = 'DoIP: stopped — stop requested'

// stop_poll_ms is how often a stoppable wait asks its stop: the bound on how long it outlives one.
pub const stop_poll_ms = 20

// open_doip_stoppable is open_doip whose TCP connect and routing activation both end when `stop`
// answers true; the client keeps `stop` for its recvs. The connect gives up after connect_ms.
pub fn open_doip_stoppable(host string, port int, source u16, target u16, stop fn () bool) !&DoipClient {
	return open_doip_within(host, port, source, target, stop, 0)
}

// open_doip_within is open_doip_stoppable whose TCP connect and routing activation also end, as at
// a stop, once time.ticks() reaches `until` (0: never); the client keeps `stop` and not `until`.
pub fn open_doip_within(host string, port int, source u16, target u16, stop fn () bool, until i64) !&DoipClient {
	addr := join_host_port(host, port) // brackets an IPv6 literal for dial_tcp
	t0 := time.sys_mono_now()
	conn := dial_doip(addr, connect_by(until), stop) or {
		if past(until) {
			return error(stopped_note)
		}
		return err
	}
	t1 := time.sys_mono_now()
	mut c := &DoipClient{
		stop_requested: stop
		iface:          addr
		tx_id:          source
		rx_id:          target
		conn:           conn
		source:         source
		connect_us:     i64(t1 - t0) / 1000
		until:          until
	}
	c.activate_routing() or {
		c.close()
		return err // a RoutingDenied stays one: the caller says what to do about its code
	}
	c.until = 0
	c.activate_us = i64(time.sys_mono_now() - t1) / 1000
	return c
}

// connect_ms bounds a DoIP TCP connect: an entity that drops the attempt is given up on after it,
// where the blocking net.dial_tcp waited out the OS's connect timeout (about two minutes on
// Linux). Three SYN retransmissions fit within it.
pub const connect_ms = 5000

// connect_by is when an open's TCP connect is given up: connect_ms from now, or the open's
// deadline `until` (time.ticks; 0 none) where that comes first.
fn connect_by(until i64) time.Time {
	by := time.now().add(connect_ms * time.millisecond)
	if until == 0 {
		return by
	}
	open_by := time.now().add(time.Duration(until - time.ticks()) * time.millisecond)
	return if open_by < by { open_by } else { by }
}

// dial_doip connects to `addr` by `deadline`, or within transport.dial_stop_poll_ms of `stop`
// answering true (nil: never asked) — a non-blocking connect, so nothing is left running when it
// gives up. A stop ends it with stopped_note, the words every stoppable wait here ends with.
fn dial_doip(addr string, deadline time.Time, stop fn () bool) !&net.TcpConn {
	return transport.dial_tcp_within(addr, deadline, stop) or {
		if err is transport.DialStopped {
			return error(stopped_note)
		}
		return err
	}
}

// past is whether time.ticks() has reached `until` (0: never).
fn past(until i64) bool {
	return until != 0 && time.ticks() >= until
}

// stopping is whether the client's waits end now: its stop answers true, or the open's deadline has
// passed.
fn (c &DoipClient) stopping() bool {
	return transport.stop_asked(c.stop_requested) || past(c.until)
}

// await_readable waits up to `ms` for the connection to have something to read, in slices that
// ask the client's stop: true when it has, false when `ms` ran out.
fn (mut c DoipClient) await_readable(ms int) !bool {
	deadline := time.ticks() + i64(ms)
	for {
		if c.stopping() {
			return error(stopped_note)
		}
		left := deadline - time.ticks()
		if left <= 0 {
			return false
		}
		if transport.readable_within(c.conn.sock.handle, if left < stop_poll_ms {
			int(left)
		} else {
			stop_poll_ms
		}) {
			return true
		}
	}
	return false
}

// activate_routing sends a routing activation request and validates the response. An alive
// check asked meanwhile is answered and the wait goes on.
fn (mut c DoipClient) activate_routing() ! {
	c.write(routing_activation_request(c.source))!
	deadline := time.ticks() + i64(ra_timeout_ms)
	mut msg := Message{}
	for {
		left := int(deadline - time.ticks())
		if left <= 0 || ((c.stop_requested != unsafe { nil } || c.until != 0)
			&& !c.await_readable(left)!) {
			return error('DoIP: no routing activation response within ${ra_timeout_ms} ms')
		}
		msg = c.read_opening(left)!
		if !c.serve_control(msg)! {
			break
		}
	}
	if msg.payload_type != pt_routing_activation_response {
		return error('DoIP: expected routing activation response, got 0x${msg.payload_type:04X}')
	}
	if msg.payload.len < 5 || msg.payload[4] != ra_success {
		if msg.payload.len < 5 {
			return error('DoIP: routing activation response too short (${msg.payload.len} bytes)')
		}
		return RoutingDenied{
			code:   msg.payload[4]
			tester: c.source
		}
	}
}

const ra_timeout_ms = 2000

// read_opening reads one message of the routing activation within `left` ms, ended by the client's
// stop and by the open's deadline as by a stop.
fn (mut c DoipClient) read_opening(left int) !Message {
	if c.until == 0 {
		return read_message_stoppable(mut c.conn, left, c.stop_requested)
	}
	rest := int(c.until - time.ticks())
	if rest <= 0 {
		return error(stopped_note)
	}
	// a stop is given, so the message is read in slices with no more than `rest` in all
	stop := if c.stop_requested != unsafe { nil } { c.stop_requested } else { never }
	return read_message_stoppable(mut c.conn, if rest < left { rest } else { left }, stop) or {
		if past(c.until) {
			return error(stopped_note)
		}
		return err
	}
}

// never is a stop never asked for: a sliced wait that its deadline alone ends.
fn never() bool {
	return false
}

// write_timeout_ms bounds how long a write waits for the entity to take anything.
const write_timeout_ms = 2000

// write_chunk is the most one send is handed once the socket is writable: little enough that the
// send finds room for it rather than blocking.
const write_chunk = 512

// send wraps `data` (a UDS request) in a 0x8001 diagnostic message and writes it.
pub fn (mut c DoipClient) send(data []u8) ! {
	if c.rx_id > 0xFFFF {
		// rx_id is writable: a value past 16 bits would otherwise address another ECU
		return transport.not_written('DoIP: 0x${c.rx_id:X} is not a logical address')
	}
	c.write(diagnostic_message(c.source, u16(c.rx_id), data))!
}

// send_to wraps `data` in a 0x8001 diagnostic message to `target` instead of the connection's own
// target — a functional logical address, which the entity acks from that address and answers from
// its own, so recv() takes the answer as usual. On one TCP connection that is one entity's answer.
pub fn (mut c DoipClient) send_to(target u32, data []u8) ! {
	if target > 0xFFFF {
		return transport.not_written('DoIP: 0x${target:X} is not a logical address')
	}
	c.write(diagnostic_message(c.source, u16(target), data))!
}

// write puts `msg` on the connection, a chunk at a time once the socket can take one, so it never
// blocks in a send: an entity that reads nothing for write_timeout_ms is the connection lost, and
// a stop is asked between chunks (a blocking send consults neither). A write that fails is the
// connection lost.
fn (mut c DoipClient) write(msg []u8) ! {
	mut sent := 0
	for sent < msg.len {
		deadline := time.ticks() + write_timeout_ms
		for {
			if c.stopping() {
				return error(stopped_note)
			}
			if transport.writable_within(c.conn.sock.handle, stop_poll_ms) {
				break
			}
			if time.ticks() >= deadline {
				return lost_connection('DoIP: the entity took nothing written for ${write_timeout_ms} ms')
			}
		}
		end := if msg.len - sent > write_chunk { sent + write_chunk } else { msg.len }
		c.conn.write(msg[sent..end]) or { return lost_connection(err.msg()) }
		sent = end
	}
}

// nack_note begins the error of a request the entity negatively acknowledged (ISO 13400-2),
// followed by its code: ` (0x03)`.
pub const nack_note = 'DoIP: diagnostic message negative ack'

// nack_alive: `msg` says a request was negatively acknowledged by an entity that keeps the
// connection — any code but 0x02, invalid source address, on which ISO 13400-2 has it close the
// socket (an unknown or unreachable target, a message too large, ...): the entity answered.
pub fn nack_alive(msg string) bool {
	i := msg.index(nack_note) or { return false }
	rest := msg[i + nack_note.len..]
	if rest.len < 7 || !rest.starts_with(' (0x') || rest[6] != `)` {
		return false
	}
	code := strconv.parse_uint(rest[4..6], 16, 8) or { return false }
	return u8(code) != diag_nack_invalid_source
}

// retarget: the logical address this connection's diagnostic messages go to from now on, and whose
// answers recv takes — the entity itself, or a node behind it that a DoIP gateway routes to (ISO
// 13400-2). One TCP connection: a gateway may tie what a tester reaches through it to what the
// tester unlocked on the gateway over that same connection, so the tester unlocks the gateway
// first and then retargets, rather than opening a second connection.
pub fn (mut c DoipClient) retarget(target u16) {
	c.rx_id = target
}

// recv returns the UDS user-data of the next diagnostic message (0x8001), skipping
// the positive ack (0x8002) the entity sends first. A negative ack (0x8003) errors.
pub fn (mut c DoipClient) recv(timeout_ms int) ![]u8 {
	deadline := time.ticks() + i64(timeout_ms)
	for {
		mut rem := int(deadline - time.ticks())
		if timeout_ms <= 0 {
			// A POLL (#358): only what has already arrived — the UDS client's pre-send drain.
			// Asked before reading, never by reading with a zero deadline, which would stop
			// partway through a message and desynchronise the stream; once something is there,
			// the whole message is read with an ordinary deadline, since its rest is in flight.
			if !transport.readable_now(c.conn.sock.handle) {
				return error('DoIP recv timeout')
			}
			// what is readable must be read whole; a failure here (the peer closed, or a message
			// stalled partway) leaves no stream to poll again, and must not read as one more
			// drained answer
			msg := read_message_stoppable(mut c.conn, poll_read_ms, c.stop_requested) or {
				if err.msg() == stopped_note {
					return err
				}
				return lost_connection(err.msg())
			}
			data, mine := c.own_answer(msg)!
			if mine {
				return data
			}
			continue
		} else if rem <= 0 {
			return error('DoIP recv timeout')
		}
		// a stoppable client waits for the message to begin, and then for each piece of it, in
		// slices its stop can end — a peer that stalls partway cannot hold it past a stop
		if c.stop_requested != unsafe { nil } {
			if !c.await_readable(rem)! {
				return error('DoIP recv timeout')
			}
			rem = int(deadline - time.ticks())
			if rem < stop_poll_ms {
				rem = stop_poll_ms
			}
		}
		// the socket's own timeout is this carrier's silence, said the one way a caller reads it
		msg := read_message_stoppable(mut c.conn, rem, c.stop_requested) or {
			if err.code() == net.err_timed_out_code {
				return error('DoIP recv timeout')
			}
			if err.msg() == stopped_note {
				return err
			}
			// closed, reset, or stalled inside a message: the stream cannot be read any further
			return lost_connection(err.msg())
		}
		data, mine := c.own_answer(msg)!
		if mine {
			return data
		}
	}
	return error('DoIP recv timeout')
}

// own_answer is a received message's diagnostic payload and true when it is this connection's
// answer; false for what is skipped (another logical address's response, a positive ack, an
// alive check — answered on the way — anything else); an error for a negative ack.
fn (mut c DoipClient) own_answer(msg Message) !([]u8, bool) {
	if c.serve_control(msg)! {
		return []u8{}, false
	}
	match msg.payload_type {
		pt_diagnostic_message {
			dm := parse_diagnostic_message(msg.payload)!
			// compared at full width: a target past 16 bits matches no answer, never another ECU's
			if u32(dm.source) != c.rx_id || dm.target != c.source {
				return []u8{}, false // a response for another logical address — not ours
			}
			return dm.data, true
		}
		pt_diagnostic_message_ack {
			return []u8{}, false // positive ack — wait for the real response
		}
		pt_diagnostic_message_nack {
			nack := if msg.payload.len >= 5 { msg.payload[4] } else { u8(0xFF) }
			return error('${nack_note} (0x${nack:02X})')
		}
		else {
			return []u8{}, false // ignore anything else on this connection
		}
	}
}

// serve_control answers what the entity asks of the connection itself rather than of the ECU —
// an Alive Check Request (0x0007), answered with an Alive Check Response (0x0008) carrying the
// tester's source address (ISO 13400-2). An entity that asks and hears nothing closes the
// connection, so it is answered wherever this client reads: inside an exchange, during routing
// activation, and on an idle connection (`idle`). True when `msg` was such a message.
fn (mut c DoipClient) serve_control(msg Message) !bool {
	if msg.payload_type != pt_alive_check_request {
		return false
	}
	c.write(alive_check_response(c.source))!
	return true
}

// idle_max_messages bounds one `idle` call, so a peer that never stops sending cannot hold it.
const idle_max_messages = 16

// idle serves an IDLE connection: what has already arrived is read without waiting for more, an
// alive check is answered, and anything else is dropped — nothing is waiting for it, and a late
// answer would be dropped by the next exchange's pre-send drain anyway. For a holder that keeps
// the connection open between exchanges and polls it on its own rhythm (an entity's alive check
// timeout is 500 ms). An error when the connection cannot be read any further (`doip_connection_lost`,
// the peer closed or a message stalled), or `stopped_note` when the client's stop ended a read.
pub fn (mut c DoipClient) idle() ! {
	for _ in 0 .. idle_max_messages {
		if !transport.readable_now(c.conn.sock.handle) {
			return
		}
		msg := read_message_stoppable(mut c.conn, poll_read_ms, c.stop_requested) or {
			if err.msg() == stopped_note {
				return err
			}
			return lost_connection(err.msg())
		}
		c.serve_control(msg)!
	}
}

// doip_connection_lost prefixes the error a read or a write returns when the connection cannot be
// used any further (closed, reset, or stalled inside a message) — a failure of the carrier, which a
// pre-send drain must pass on, not count as an answer, and which a new connection is the answer to.
pub const doip_connection_lost = 'DoIP connection lost: '

// lost_connection is that error, typed as the carrier gone (transport.CarrierGone) for a caller
// that asks the type, its text prefixed for one that hands it on.
fn lost_connection(why string) IError {
	return transport.carrier_gone('${doip_connection_lost}${why}')
}

// poll_read_ms: how long a zero-timeout recv waits for the REST of a message whose first bytes
// have arrived — TCP delivers it promptly, so this bounds a peer that stalls mid-message.
const poll_read_ms = 1000

pub fn (mut c DoipClient) close() {
	if !isnil(c.conn) {
		c.conn.close() or {}
	}
}

// diagnostics: a TCP connection has no controller and drops nothing; nothing to say (#213).
pub fn (mut c DoipClient) diagnostics() transport.BusDiagnostics {
	return transport.BusDiagnostics{}
}

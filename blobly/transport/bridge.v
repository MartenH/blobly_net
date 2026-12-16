// The app's side of a CAN bridge: the listener bridges dial in to, one session per connected
// bridge, and the `bridge:<name>/<channel>` backend that opens a channel on one (#451).
//
// The listener is process-wide, on loopback unless BLOBLY_BRIDGE_LISTEN binds it elsewhere
// (bridge_listen.v). `bridge_listen` starts it once and hands back where a bridge on this machine
// dials and the token; whatever launches a bridge passes both on its command line, and a
// connection whose hello does not carry the token is told so and closed. A bridge's name is the
// session's identity — `bridge:Ubuntu-24.04/vcan0` survives the port changing on every launch —
// and a bridge that dials in under a name already connected REPLACES that session: a bridge
// restarted after its host went away without closing the connection (WSL shut down under it)
// must not be refused by the ghost of itself.
//
// On Windows a bridge in a WSL distribution is STARTED by this side: `bridge_start` runs it through
// `wsl.exe` with the listener's port and token, and opening a channel of a bridge that is not
// connected starts it when its name is a WSL distribution, then waits for it to dial in. That is
// what lets a saved project's `bridge:Ubuntu-24.04/vcan0` row open at Start with nothing done by
// hand, though the port and token change with every launch of the app.
//
// A channel is opened through `shared_open_events`, like a CANsub's: one driver per wire however
// many handles a Start opens on it. The driver asks the bridge to open the channel, sends frames
// over the session's connection and waits for each one's acknowledgement, and receives what the
// session's reader thread files under the channel. The acknowledgement comes back on the receive
// stream marked as a TX ack, which is how the hub tells this process's frames from the bus's.
module transport

import crypto.hmac
import crypto.rand as crypto_rand
import io
import net
import os
import sync
import time

// How long a new connection may take to say hello before it is dropped.
const bridge_hello_ms = 5000

// How many connections may be saying hello at once; one past it is closed as it is accepted. A
// listener on the LAN accepts whoever connects, and each costs a thread until its hello.
const bridge_max_handshakes = 16

// How long a channel open waits for the bridge's answer.
const bridge_open_ms = 3000

// How long a started bridge has to dial in. A WSL distribution that is not running boots first,
// which takes seconds.
const bridge_launch_ms = 20000

// The vcan interfaces a bridge started in WSL makes sure exist.
const bridge_wsl_vcans = 2

// How long a send waits for its acknowledgement, and how long one write to the connection may
// take. A bridge answers every frame it is sent, so running out means the bridge has stopped, not
// that the bus is slow, and the session is ended.
const bridge_send_ms = 2000

// The ceiling on one wait inside recv and send, so a dead session is noticed.
const bridge_poll_ms = i64(100)

// Received frames queued per channel before further arrivals are dropped and counted.
const bridge_queue_cap = 4096

// Room beyond that kept for TX acknowledgements alone: a send reports success when its
// acknowledgement arrives, so the hub must get that acknowledgement too, however far behind the
// bus has left it. Order is kept — nothing is evicted — and only a hub this many acknowledgements
// behind on top of a full queue loses one.
const bridge_ack_reserve = 256

// BridgeSpec is a parsed `bridge:<name>/<channel>`.
pub struct BridgeSpec {
pub:
	name    string
	channel string
}

// parse_bridge_iface reads `bridge:<name>/<channel>`. The channel is everything after the last
// '/', since an interface name cannot contain one.
pub fn parse_bridge_iface(iface string) !BridgeSpec {
	if !iface.starts_with('bridge:') {
		return error('"${iface}" is not a bridge interface')
	}
	body := iface['bridge:'.len..]
	name := body.all_before_last('/')
	ch := body.all_after_last('/')
	if !body.contains('/') || name == '' || ch == '' {
		return error('"${iface}" is not bridge:<name>/<channel>')
	}
	if body.contains('@') {
		return error('"${iface}": a bridge channel takes no bitrate here; it is set on the bridge\'s host')
	}
	return BridgeSpec{
		name:    name
		channel: ch
	}
}

// bridge_address_error is why an address is not a bridge channel, or none — for the editor, so a
// malformed one is said where it is typed rather than at Start.
pub fn bridge_address_error(iface string) ?string {
	spec := parse_bridge_iface(iface) or { return err.msg() }
	// The rule a bridge's own hello is held to: an address no bridge could ever answer to is
	// said here, not at Start.
	return bridge_label_error(spec.name, [spec.channel])
}

// bridge_domain is the clock domain of one session of a bridge: its host's monotonic clock, in
// the epoch that session started in. Per SESSION, because a bridge that reconnects may do so after
// its host restarted, with a clock that started again; one domain is one clock and one epoch.
pub fn bridge_domain(name string, session u64) string {
	return 'bridge:${name}#${session}'
}

// BridgeEndpoint is what a bridge on this machine needs to dial in.
pub struct BridgeEndpoint {
pub:
	host  string = '127.0.0.1' // the address it dials, IPv6 without brackets
	port  int
	token string
}

struct BridgeResult {
	seq      u32
	failed   bool
	definite bool // the frame certainly did not reach the wire
	err      string
}

struct BridgeChanState {
mut:
	health BusHealth
	// What the bridge read of the interface's controller (canlink.v).
	mode ControllerMode
	// The (mode, mark) pair last held against the wire (BridgeChan.hold); unknown when none was.
	held_mode ControllerMode
	held_want bool
	// What the bridge reported about its own side of the channel.
	remote BusDiagnostics
	// Frames this side dropped because the channel's queue was full.
	dropped u64
	// Why the bridge closed the channel, once it has.
	lost      bool
	lost_why  string
	closed    bool
}

// BridgeChan is one open channel's mailboxes, filled by the session's reader thread.
@[heap]
struct BridgeChan {
	// This open's number: every record about it carries it, and one carrying another is from a
	// previous open of the channel, still in the stream.
	gen u32
	// The channel's address here, and its interface's name on the bridge's host: what a
	// controller's mode is held against and named by.
	iface   string
	host_if string
	bridge  string
	// Serialises BridgeChan.hold, so two holds of different pairs reach silence.v in order.
	hold_mu &sync.Mutex = sync.new_mutex()
	rx      chan SharedIngress
	results chan BridgeResult
	opened  chan string
mut:
	st shared BridgeChanState
}

struct BridgeSessionState {
mut:
	chans map[u8]&BridgeChan
	ended bool
	err   string
	seq   u32
	// When the write in progress began, or 0. A write to a bridge that stopped reading (its host
	// asleep) blocks once the socket's buffer is full, whatever timeout is set, so the reader —
	// which wakes at least once a second — cuts a session whose write has stalled.
	writing_since i64
}

// BridgeSession is one connected bridge. Its reader thread owns the connection's receive side
// and closes the connection when it ends; writers serialise on `wmu`. Anything else that has to
// stop the session shuts the socket down through `cut`, under `cmu`, which no I/O ever holds —
// so a write stalled on a bridge that stopped reading cannot hold up its own teardown.
@[heap]
struct BridgeSession {
	name     string
	channels []string // every channel offered, by its place in the hello
	buses    []u8     // each one's bus
	domain   string
mut:
	conn   &net.TcpConn
	wmu    &sync.Mutex = sync.new_mutex()
	cmu    &sync.Mutex = sync.new_mutex()
	closed bool // under cmu: the socket is closed, so its descriptor may already be reused
	st     shared BridgeSessionState
}

struct BridgeRegistry {
mut:
	host     string // where a bridge on this machine dials
	// Started as BLOBLY_BRIDGE_LISTEN asks, so bridges on other machines may dial in.
	configured bool
	port     int
	token    string
	// Connections accepted and not yet past their hello.
	handshakes int
	sessions map[string]&BridgeSession
	// Sessions accepted so far: each gets its own clock domain.
	session_count u64
	// Bridges started and not yet dialled in, by name: when they run out of time.
	launching map[string]i64
	// Why a bridge could not start, by name, as it said in its hello or as its launch failed.
	failed map[string]string
}

// BridgeState is where a bridge of a given name stands.
pub enum BridgeState {
	idle      // not connected, not starting
	starting  // started; not dialled in yet
	connected // dialled in; its channels can open
	failed    // could not start; bridge_state says why
}

__global (
	bridge_reg shared BridgeRegistry
)

// bridge_listen starts the process's bridge listener, once, where BLOBLY_BRIDGE_LISTEN says or on
// loopback, and returns where a bridge on this machine dials and the token it must present.
pub fn bridge_listen() !BridgeEndpoint {
	if ep := bridge_listening() {
		return ep
	}
	return bridge_listen_on(bridge_listen_cfg(os.getenv(bridge_listen_env), os.getenv(bridge_token_env))!)
}

// bridge_listen_configured starts the listener when BLOBLY_BRIDGE_LISTEN asks for one, for a
// program to call at startup: the address it listens on, '' when it was not asked, or why the
// settings cannot be used.
pub fn bridge_listen_configured() !string {
	cfg := bridge_listen_cfg(os.getenv(bridge_listen_env), os.getenv(bridge_token_env))!
	if !cfg.configured {
		return ''
	}
	bridge_listen_on(cfg) or {
		return error('${bridge_listen_env}=${os.getenv(bridge_listen_env)}: ${err.msg()} — one program at a time can listen on a port, so set it only for the one the bridges should reach')
	}
	return bridge_host_port(cfg.host, cfg.port)
}

// bridge_listening is the listener's endpoint once it has started.
fn bridge_listening() ?BridgeEndpoint {
	return rlock bridge_reg {
		if bridge_reg.port == 0 {
			?BridgeEndpoint(none)
		} else {
			BridgeEndpoint{
				host:  bridge_reg.host
				port:  bridge_reg.port
				token: bridge_reg.token
			}
		}
	}
}

// bridge_listen_on starts the listener as `cfg` says, unless it has started already.
fn bridge_listen_on(cfg BridgeListenCfg) !BridgeEndpoint {
	mut ep := BridgeEndpoint{}
	lock bridge_reg {
		if bridge_reg.port == 0 {
			// Everything that can fail first, so a failure leaves nothing half-published.
			token := if cfg.token != '' { cfg.token } else { (crypto_rand.bytes(16)!).hex() }
			mut l := bridge_bind(cfg.host, cfg.port)!
			port := int(l.addr()!.port()!)
			spawn bridge_accept_loop(mut l, token)
			bridge_reg.configured = cfg.configured
			bridge_reg.host = bridge_dial_host(cfg.host)
			bridge_reg.token = token
			bridge_reg.port = port
		}
		ep = BridgeEndpoint{
			host:  bridge_reg.host
			port:  bridge_reg.port
			token: bridge_reg.token
		}
	}
	return ep
}

fn bridge_accept_loop(mut l net.TcpListener, token string) {
	for {
		mut c := l.accept() or {
			time.sleep(50 * time.millisecond)
			continue
		}
		admitted := lock bridge_reg {
			if bridge_reg.handshakes < bridge_max_handshakes {
				bridge_reg.handshakes++
				true
			} else {
				false
			}
		}
		if !admitted {
			c.close() or {}
			continue
		}
		spawn bridge_session_run(mut c, token)
	}
}

// bridge_token_is is whether a hello's token is the listener's, in a time that does not depend on
// where they differ.
fn bridge_token_is(got string, token string) bool {
	return hmac.equal(got.bytes(), token.bytes())
}

// bridge_session reports the connected bridge of that name.
fn bridge_session(name string) ?&BridgeSession {
	return rlock bridge_reg {
		bridge_reg.sessions[name] or { none }
	}
}

// bridge_names lists the connected bridges.
pub fn bridge_names() []string {
	mut out := rlock bridge_reg {
		bridge_reg.sessions.keys()
	}
	out.sort()
	return out
}

// bridge_channels is the CAN channels the connected bridge of that name offers; [] when it is not
// connected.
pub fn bridge_channels(name string) []string {
	s := bridge_session(name) or { return [] }
	return s.can_channels()
}

// can_channels is the channels this side can open: those on a CAN bus.
fn (s &BridgeSession) can_channels() []string {
	mut out := []string{}
	for k, ch in s.channels {
		if s.buses[k] == bridge_bus_can {
			out << ch
		}
	}
	return out
}

// bridge_rows is one Discover row per channel of every connected bridge.
pub fn bridge_rows() []Iface {
	mut out := []Iface{}
	for name in bridge_names() {
		s := bridge_session(name) or { continue }
		for ch in s.can_channels() {
			out << Iface{
				name:  '${ch} (${name})'
				iface: 'bridge:${name}/${ch}'
				kind:  'bridge'
			}
		}
	}
	return out
}

// bridge_drop disconnects the named bridge, which ends it: a bridge exits when its connection
// closes. Every channel open on it fails.
pub fn bridge_drop(name string) {
	if mut s := bridge_session(name) {
		s.cut('disconnected by this app')
	}
}

// bridge_failures is why each bridge not connected now could not start, by name, as it said in
// its hello or as its launch failed: WSL distributions and bridges on the LAN alike.
pub fn bridge_failures() map[string]string {
	mut out := map[string]string{}
	rlock bridge_reg {
		for name, why in bridge_reg.failed {
			if name !in bridge_reg.sessions {
				out[name] = why
			}
		}
	}
	return out
}

// bridge_state is where the bridge of that name stands, with the reason when it failed.
pub fn bridge_state(name string) (BridgeState, string) {
	now := time.ticks()
	mut st := BridgeState.idle
	mut why := ''
	rlock bridge_reg {
		if name in bridge_reg.sessions {
			st = .connected
		} else if name in bridge_reg.failed {
			st = .failed
			why = bridge_reg.failed[name]
		} else if name in bridge_reg.launching {
			if now < bridge_reg.launching[name] {
				st = .starting
			} else {
				st = .failed
				why = bridge_silence_note(name, bridge_reg.host)
			}
		}
	}
	return st, why
}

// bridge_silence_note is what a started bridge that never dialled in is reported as, `at` being
// where it dials. Takes it rather than reading the registry: the caller holds its lock.
fn bridge_silence_note(name string, at string) string {
	need := if at == '127.0.0.1' {
		'WSL must run with networkingMode=mirrored for it to reach this app on 127.0.0.1'
	} else {
		'mirrored WSL reaches this app on ${at} only with hostAddressLoopback=true under [experimental] in .wslconfig (IPv4 only) — or listen on 0.0.0.0, which a WSL bridge reaches on 127.0.0.1'
	}
	return 'started in WSL "${name}" but it did not dial in within ${bridge_launch_ms / 1000} s — ${need}; run the canbridge command by hand in the distribution to see why'
}

// bridge_launch_args are canbridge's arguments for a bridge started in WSL distribution `distro`.
pub fn bridge_launch_args(distro string, ep BridgeEndpoint) []string {
	return ['--vcan', '${bridge_wsl_vcans}', '--connect', bridge_host_port(ep.host, ep.port),
		'--token', ep.token, '--name', distro]
}

// canbridge_in is the `canbridge` a bridge started from here runs: the first of `dirs` that holds
// one, or none, when the launcher falls back to the distribution's PATH.
pub fn canbridge_in(dirs []string, is_file fn (string) bool) ?string {
	for d in dirs {
		if d == '' {
			continue
		}
		p := os.join_path(d, 'canbridge')
		if is_file(p) {
			return p
		}
	}
	return none
}

// bridge_program is the `canbridge` bridge_start would run, from the folders bridge_program_dirs
// names: beside the module this code is in (blobly.dll for a library host), then beside the
// executable. None where there is none, or where bridges are not started from this platform.
pub fn bridge_program() ?string {
	return canbridge_in(bridge_program_dirs(), os.is_file)
}

// BridgeStopTimeout is bridge_stop's answer when the cut connection did not end within the wait;
// every other refusal is a plain error about the bridge's state.
pub struct BridgeStopTimeout {
	Error
	name       string
	timeout_ms int
}

pub fn (e BridgeStopTimeout) msg() string {
	return 'bridge "${e.name}" did not let go of its connection within ${e.timeout_ms} ms'
}

// bridge_stop disconnects the connected bridge of that name, which ends it (a bridge exits when
// its connection closes; every channel open on it fails), and returns once its session has left
// the registry, so a bridge_start after it launches a new one. A bridge that is not connected is
// refused: one still starting is not reachable until it dials in.
pub fn bridge_stop(name string, timeout_ms int) ! {
	mut s := bridge_session(name) or { return error('no bridge named "${name}" is connected') }
	s.cut('disconnected by this app')
	deadline := time.ticks() + timeout_ms
	for {
		cur := bridge_session(name) or { return }
		if voidptr(cur) != voidptr(s) {
			return error('bridge "${name}" dialled in again while it was being stopped')
		}
		if time.ticks() >= deadline {
			return BridgeStopTimeout{
				name:       name
				timeout_ms: timeout_ms
			}
		}
		time.sleep(10 * time.millisecond)
	}
}

// bridge_start starts the bridge in WSL distribution `name`, unless it is connected or already
// starting. It returns once the bridge has been launched, not once it has dialled in:
// bridge_state follows it from there.
pub fn bridge_start(name string) ! {
	if why := bridge_start_refusal() {
		return error(why)
	}
	if name !in wsl_distros() {
		return error('there is no WSL distribution named "${name}" to start a bridge in')
	}
	ep := bridge_listen()!
	// Claimed in ONE lock: two channels of one distribution open on two threads at Start, and
	// both must not launch a bridge.
	now := time.ticks()
	go_ahead := lock bridge_reg {
		mut claim := true
		if name in bridge_reg.sessions {
			claim = false
		} else if name in bridge_reg.launching {
			claim = now >= bridge_reg.launching[name]
		}
		if claim {
			bridge_reg.failed.delete(name)
			bridge_reg.launching[name] = now + bridge_launch_ms
		}
		claim
	}
	if !go_ahead {
		return
	}
	bridge_launch_wsl(name, ep) or {
		lock bridge_reg {
			bridge_reg.launching.delete(name)
			bridge_reg.failed[name] = err.msg()
		}
		return err
	}
}

// bridge_await waits for the bridge of that name to dial in, start it first if it is a WSL
// distribution that has not been started.
fn bridge_await(name string) !&BridgeSession {
	if s := bridge_session(name) {
		return s
	}
	bridge_start(name) or {
		if name !in wsl_distros() {
			return bridge_await_dial(name)
		}
		return err
	}
	// Bounded by the launch's budget; a run worker opens through transport.open_stoppable, so its
	// Stop does not wait this out.
	for {
		if s := bridge_session(name) {
			return s
		}
		st, why := bridge_state(name)
		match st {
			.failed { return error('bridge "${name}": ${why}') }
			.idle { return error('bridge "${name}" is not connected') }
			else {}
		}
		time.sleep(50 * time.millisecond)
	}
	return error('unreachable')
}

// bridge_await_dial waits for a bridge this side does not start, on another machine, to dial in:
// one started with the app may not have reached it yet. Only where BLOBLY_BRIDGE_LISTEN let such a
// bridge in at all; a run worker opens through transport.open_stoppable, so its Stop does not
// wait this out.
fn bridge_await_dial(name string) !&BridgeSession {
	lan := rlock bridge_reg {
		bridge_reg.configured
	}
	if !lan {
		return error('no bridge named "${name}" is connected')
	}
	// what an earlier attempt said is not this one's answer
	lock bridge_reg {
		bridge_reg.failed.delete(name)
	}
	deadline := time.ticks() + bridge_launch_ms
	for time.ticks() < deadline {
		if s := bridge_session(name) {
			return s
		}
		// a bridge that could not start says why in its hello
		why := rlock bridge_reg {
			bridge_reg.failed[name] or { '' }
		}
		if why != '' {
			return error('bridge "${name}": ${why}')
		}
		time.sleep(50 * time.millisecond)
	}
	return error('no bridge named "${name}" dialled in within ${bridge_launch_ms / 1000} s')
}

// bridge_hello reads a new connection's hello and the records that came with it, or [] when the
// connection is refused, failed or said why its bridge could not start; it is closed then.
fn bridge_hello(mut c net.TcpConn, token string, mut dec BridgeDecoder, mut buf []u8) []BridgeRecord {
	c.set_write_timeout(bridge_send_ms * time.millisecond)
	// The first record must be a hello carrying the token, and must arrive in time.
	deadline := time.ticks() + bridge_hello_ms
	mut recs := []BridgeRecord{}
	for recs.len == 0 {
		left := deadline - time.ticks()
		if left <= 0 {
			c.close() or {}
			return []
		}
		c.set_read_timeout(left * time.millisecond)
		recs = bridge_read(mut c, mut dec, mut buf) or {
			// Bytes that are not a record this side can read are most likely a canbridge of
			// another version: say so, rather than leave it to time out unexplained.
			if !bridge_is_timeout(err) && err !is io.Eof {
				c.write(bridge_encode_refused('cannot read the hello (${err.msg()}) — is canbridge the same version as this app?')) or {}
			}
			c.close() or {}
			return []
		}
	}
	hello := recs[0]
	// A bridge that could not start says why in place of offering channels.
	// Not recorded while that bridge is connected: a duplicate that failed is no news about it.
	if hello.kind == .hello && bridge_speaks(hello) && bridge_token_is(hello.token, token)
		&& hello.error != '' && hello.name != '' {
		lock bridge_reg {
			if hello.name !in bridge_reg.sessions {
				bridge_reg.launching.delete(hello.name)
				bridge_reg.failed[hello.name] = hello.error
			}
		}
		c.close() or {}
		return []
	}
	if why := bridge_refusal(hello, token) {
		c.write(bridge_encode_refused(why)) or {}
		c.close() or {}
		return []
	}
	c.write(bridge_encode_welcome(bridge_version)) or {
		c.close() or {}
		return []
	}
	return recs
}

// bridge_speaks is whether a hello's versions include the one this side speaks.
fn bridge_speaks(hello BridgeRecord) bool {
	return hello.oldest <= bridge_version && bridge_version <= hello.version
}

// bridge_read reads once from the connection and returns the records it completed.
fn bridge_read(mut c net.TcpConn, mut dec BridgeDecoder, mut buf []u8) ![]BridgeRecord {
	n := c.read(mut buf)!
	return dec.feed(buf[..n])!
}

fn bridge_is_timeout(err IError) bool {
	return err.code() == net.err_timed_out_code
}

// bridge_refusal is why a hello is not accepted, or none.
fn bridge_refusal(hello BridgeRecord, token string) ?string {
	if hello.kind != .hello {
		return 'the first record was ${hello.kind}, not a hello'
	}
	if !bridge_speaks(hello) {
		versions := if hello.oldest == hello.version {
			'${hello.version}'
		} else {
			'${hello.oldest} to ${hello.version}'
		}
		return 'protocol version ${versions}; this app speaks ${bridge_version}'
	}
	if !bridge_token_is(hello.token, token) {
		return 'wrong token'
	}
	if hello.channels.len == 0 {
		return 'no channels offered'
	}
	if why := bridge_label_error(hello.name, hello.channels) {
		return why
	}
	return none
}

// bridge_max_label is the longest bridge or channel name: one is a WSL distribution's name, the
// other an interface's, and both are part of an address.
pub const bridge_max_label = 255

// bridge_label_error is why a bridge name and its channel names cannot all be spelled as
// `bridge:<name>/<channel>`, or none. Asked by the bridge before it says hello and by the app of
// the hello it hears, so a channel is never offered that no address could open.
pub fn bridge_label_error(name string, channels []string) ?string {
	for label in [name] {
		if label == '' || label.len > bridge_max_label || label.contains('/') || label.contains('@') {
			return 'the bridge name "${label}" cannot be part of an address bridge:<name>/<channel>'
		}
	}
	mut seen := map[string]bool{}
	for ch in channels {
		if ch == '' || ch.len > bridge_max_label || ch.contains('/') || ch.contains('@') {
			return 'the channel name "${ch}" cannot be part of an address bridge:<name>/<channel>'
		}
		if ch in seen {
			return 'the channel ${ch} is offered twice'
		}
		seen[ch] = true
	}
	return none
}

// bridge_session_run serves one connection: the hello, then every record until it ends.
fn bridge_session_run(mut c net.TcpConn, token string) {
	bridge_keepalive(mut c)
	mut dec := BridgeDecoder{}
	mut buf := []u8{len: 65536}
	recs := bridge_hello(mut c, token, mut dec, mut buf)
	lock bridge_reg {
		bridge_reg.handshakes--
	}
	if recs.len == 0 {
		return
	}
	hello := recs[0]
	session := lock bridge_reg {
		bridge_reg.session_count++
		bridge_reg.session_count
	}
	mut s := &BridgeSession{
		name:     hello.name
		channels: hello.channels
		buses:    hello.buses
		domain:   bridge_domain(hello.name, session)
		conn:     c
	}
	mut replaced := ?&BridgeSession(none)
	lock bridge_reg {
		replaced = bridge_reg.sessions[hello.name] or { none }
		bridge_reg.sessions[hello.name] = s
		bridge_reg.launching.delete(hello.name)
		bridge_reg.failed.delete(hello.name)
	}
	if mut old := replaced {
		old.cut('replaced by a new connection from the same bridge')
	}
	c.set_read_timeout(time.second)
	mut why := ''
	for rec in recs[1..] {
		s.dispatch(rec) or {
			why = err.msg()
			break
		}
	}
	// Records until the bridge goes away or says something this side cannot follow.
	for why == '' {
		s.check_stall()
		more := bridge_read(mut c, mut dec, mut buf) or {
			if bridge_is_timeout(err) {
				continue
			}
			why = if err is io.Eof { 'the bridge disconnected' } else { err.msg() }
			break
		}
		for rec in more {
			s.dispatch(rec) or {
				why = err.msg()
				break
			}
		}
	}
	s.end(why)
}

// dispatch files one record from the bridge.
fn (mut s BridgeSession) dispatch(rec BridgeRecord) ! {
	if rec.kind == .unknown {
		return
	}
	if rec.kind in [.hello, .open, .close, .welcome] {
		return error('the bridge sent a ${rec.kind} record')
	}
	ch := rlock s.st {
		s.st.chans[rec.channel] or { unsafe { nil } }
	}
	if isnil(ch) {
		// A record for a channel this side has closed: its answer, or traffic still in flight.
		return
	}
	// A record about a previous open of this channel, still in the stream (a send's failure is
	// matched by its own sequence number instead).
	if rec.kind != .senderr && rec.gen != ch.gen {
		return
	}
	match rec.kind {
		.frame {
			ingress := SharedIngress{
				frame:  placed_at_ingress(CanFrame{
					...rec.frame
					hw_ns:     rec.stamp_ns
					hw_domain: s.domain
				}, i64(time.sys_mono_now()))
				tx_ack: rec.tx
			}
			// One producer, this thread, so the length read and the push cannot be overtaken.
			room := if rec.tx { bridge_queue_cap + bridge_ack_reserve } else { bridge_queue_cap }
			if ch.rx.len >= room || ch.rx.try_push(ingress) != .success {
				lock ch.st {
					ch.st.dropped++
				}
			}
			if rec.tx {
				_ := ch.results.try_push(BridgeResult{ seq: rec.seq })
			}
		}
		.senderr {
			_ := ch.results.try_push(BridgeResult{
				seq:      rec.seq
				failed:   true
				definite: rec.definite
				err:      if rec.error == '' { 'the bridge could not send the frame' } else { rec.error }
			})
		}
		.opened {
			_ := ch.opened.try_push(rec.error)
		}
		.status {
			lock ch.st {
				ch.st.health = rec.health
				ch.st.remote = rec.diag
				ch.st.mode = rec.mode
			}
			// a passive listener never sends, so the reading is held against the mark here
			ch.hold(is_listen_only(ch.iface)) or {}
		}
		.lost {
			lock ch.st {
				ch.st.lost = true
				ch.st.lost_why = if rec.error == '' { 'the bridge closed the channel' } else { rec.error }
			}
		}
		else {}
	}
}

// cut stops the session from outside its reader thread: the socket is shut down, which ends the
// reader's read and any write in progress, and the reader then ends the session. `why` is what
// every channel on it reports, unless the session had already ended for another reason.
fn (mut s BridgeSession) cut(why string) {
	lock s.st {
		if !s.st.ended && s.st.err == '' {
			s.st.err = why
		}
	}
	s.cmu.lock()
	if !s.closed {
		net.shutdown(s.conn.sock.handle)
	}
	s.cmu.unlock()
}

// end retires the session, on its reader thread: it leaves the registry (unless a newer
// connection from the same bridge has taken its place), every channel on it fails, and the
// socket is closed once no write is using it.
fn (mut s BridgeSession) end(why string) {
	lock s.st {
		s.st.ended = true
		if s.st.err == '' {
			s.st.err = why
		}
	}
	lock bridge_reg {
		if cur := bridge_reg.sessions[s.name] {
			if voidptr(cur) == voidptr(s) {
				bridge_reg.sessions.delete(s.name)
			}
		}
	}
	// Shut down first so a write stalled on the socket gives up, then close under both locks.
	s.cut(why)
	s.wmu.lock()
	s.cmu.lock()
	s.conn.close() or {}
	s.closed = true
	s.cmu.unlock()
	s.wmu.unlock()
}

// failure is why the session can no longer carry anything, if it cannot.
fn (s &BridgeSession) failure() ?string {
	return rlock s.st {
		if s.st.ended {
			'bridge "${s.name}": ${s.st.err}'
		} else {
			none
		}
	}
}

// write sends one record. A write that fails may have left part of a record on the stream, so
// it ends the session: the bridge could not find the next record boundary.
fn (mut s BridgeSession) write(rec []u8) ! {
	s.wmu.lock()
	defer {
		s.wmu.unlock()
	}
	s.write_locked(rec)!
}

fn (mut s BridgeSession) write_locked(rec []u8) ! {
	if e := s.failure() {
		return error(e)
	}
	lock s.st {
		s.st.writing_since = time.ticks()
	}
	s.conn.write(rec) or {
		s.cut('write failed: ${err}')
		return error('bridge "${s.name}": write failed: ${err}')
	}
	lock s.st {
		s.st.writing_since = 0
	}
}

// check_stall cuts the session when a write has been blocked longer than a send may take.
fn (mut s BridgeSession) check_stall() {
	since := rlock s.st {
		s.st.writing_since
	}
	if since != 0 && time.ticks() - since > bridge_send_ms {
		s.cut('a write to the bridge stalled for more than ${bridge_send_ms} ms')
	}
}

fn (mut s BridgeSession) next_seq() u32 {
	return lock s.st {
		s.st.seq++
		if s.st.seq == 0 {
			s.st.seq = 1
		}
		s.st.seq
	}
}

fn (mut s BridgeSession) forget(ch u8, c &BridgeChan) {
	lock s.st {
		if cur := s.st.chans[ch] {
			if voidptr(cur) == voidptr(c) {
				s.st.chans.delete(ch)
			}
		}
	}
}

// BridgeBus is one channel of a connected bridge — the raw driver behind the shared hub.
struct BridgeBus {
	iface string
	ch    u8
mut:
	sess &BridgeSession
	c    &BridgeChan
}

// open_bridge_bus is what shared_open_events calls: it asks the bridge to open the channel and
// waits for the answer.
fn open_bridge_bus(iface string) !SharedDriver {
	spec := parse_bridge_iface(iface)!
	mut s := bridge_await(spec.name) or { return error('${iface}: ${err}') }
	idx := s.channels.index(spec.channel)
	if idx < 0 {
		return error('${iface}: bridge "${spec.name}" offers ${s.can_channels().join(', ')}, not ${spec.channel}')
	}
	if s.buses[idx] != bridge_bus_can {
		return error('${iface}: bridge "${spec.name}" offers ${spec.channel} on a bus this app does not open (bus ${s.buses[idx]}), not CAN')
	}
	ch := u8(idx)
	mut c := &BridgeChan{
		gen:     s.next_seq()
		iface:   iface
		host_if: spec.channel
		bridge:  spec.name
		rx:      chan SharedIngress{cap: bridge_queue_cap + bridge_ack_reserve}
		results: chan BridgeResult{cap: 64}
		opened:  chan string{cap: 1}
	}
	lock s.st {
		s.st.chans[ch] = c
	}
	s.write(bridge_encode_open(ch, c.gen)) or {
		s.forget(ch, c)
		return error('${iface}: ${err}')
	}
	deadline := time.ticks() + bridge_open_ms
	for {
		mut answer := ?string(none)
		select {
			e := <-c.opened {
				answer = e
			}
			bridge_poll_ms * time.millisecond {}
		}
		if e := answer {
			if e != '' {
				s.forget(ch, c)
				return error('${iface}: ${e}')
			}
			break
		}
		if e := s.failure() {
			s.forget(ch, c)
			return error('${iface}: ${e}')
		}
		if time.ticks() >= deadline {
			// Ended, not retried: a late answer to this open would be taken for the next one's.
			why := 'the bridge did not answer an open within ${bridge_open_ms} ms'
			s.forget(ch, c)
			s.cut(why)
			return error('${iface}: ${why}')
		}
	}
	return &BridgeBus{
		iface: iface
		ch:    ch
		sess:  s
		c:     c
	}
}

// failure is why this channel can carry nothing more, if it cannot.
fn (b &BridgeBus) failure() ?string {
	if e := b.sess.failure() {
		return '${b.iface}: ${e}'
	}
	return rlock b.c.st {
		if b.c.st.closed {
			'bus is closed'
		} else if b.c.st.lost {
			'${b.iface}: ${b.c.st.lost_why}'
		} else {
			none
		}
	}
}

// send puts a frame on the bridge's channel and waits for the bridge to say it went out.
fn (mut b BridgeBus) send(frame CanFrame, mut commit SharedCommit) ! {
	// REFUSED, not clamped: the interface on the bridge's side clamps what SocketCAN clamps, and
	// this side's record of the frame would then not be what went out.
	if why := frame_shape_error(frame) {
		return not_written('${b.iface}: ${why}')
	}
	seq := b.sess.next_seq()
	rec := bridge_encode_frame(b.ch, b.c.gen, frame, seq, false, 0)
	b.sess.wmu.lock()
	if e := b.failure() {
		b.sess.wmu.unlock()
		return not_written(e)
	}
	commit.publish()
	b.sess.write_locked(rec) or {
		b.sess.wmu.unlock()
		return error('${b.iface}: ${err}')
	}
	b.sess.wmu.unlock()
	// The answer to THIS send; one left over from a send that ran out of time is passed over.
	deadline := time.ticks() + bridge_send_ms
	for {
		mut got := ?BridgeResult(none)
		select {
			r := <-b.c.results {
				got = r
			}
			bridge_poll_ms * time.millisecond {}
		}
		if r := got {
			if r.seq == seq {
				// Refused on the bridge's side: the frame did not go out, and no acknowledgement
				// will come for it, so the hub must not hold this send's token open.
				if r.failed {
					// A failure the bridge is sure of means nothing went out, and the hub drops
					// this send's token; otherwise the frame may be on the wire, and the hub keeps
					// it matchable for its grace.
					if r.definite {
						return not_written('${b.iface}: ${r.err}')
					}
					return error('${b.iface}: ${r.err}')
				}
				return
			}
		}
		if e := b.failure() {
			return error(e)
		}
		if time.ticks() >= deadline {
			why := 'the bridge did not confirm a send within ${bridge_send_ms} ms'
			b.sess.cut(why)
			return error('${b.iface}: ${why}')
		}
	}
}

// recv_shared returns the next frame the bridge filed under this channel, a TX ack included.
// Frames already queued are delivered before a failure is reported.
fn (mut b BridgeBus) recv_shared(timeout_ms int) !SharedIngress {
	deadline := time.ticks() + i64(timeout_ms)
	mut first := true
	for {
		wait := if first {
			cansub_first_wait(timeout_ms, deadline, time.ticks()) or { return error('timeout') }
		} else {
			cansub_wait_slice(timeout_ms, deadline, time.ticks()) or { return error('timeout') }
		}
		first = false
		mut got := ?SharedIngress(none)
		select {
			ing := <-b.c.rx {
				got = ing
			}
			wait * time.millisecond {}
		}
		if g := got {
			return g
		}
		if e := b.failure() {
			return error(e)
		}
	}
	return error('timeout')
}

fn (mut b BridgeBus) recv(timeout_ms int) !CanFrame {
	return b.recv_shared(timeout_ms)!.frame
}

// health is the ladder the bridge last reported for its interface. The bridge reads the
// interface all the time, so this is current whether or not anything here receives.
fn (mut b BridgeBus) health() BusHealth {
	return rlock b.c.st {
		b.c.st.health
	}
}

// diagnostics is the bridge's own counts for the interface plus the frames this side dropped.
fn (mut b BridgeBus) diagnostics() BusDiagnostics {
	return rlock b.c.st {
		BusDiagnostics{
			...b.c.st.remote
			dropped: b.c.st.remote.dropped + b.c.st.dropped
		}
	}
}

// error_counters: the bridge protocol carries the ladder, not the counters.
fn (mut b BridgeBus) error_counters() ErrorCounters {
	return ErrorCounters{}
}

// reconcile_silence holds the wire's mark against what the bridge READ of its interface's
// controller (canlink.v) — the mode is set on the bridge's host, as for SocketCAN, and is never
// changed from here. Unknown until the bridge's first status, and always from an older bridge.
fn (mut b BridgeBus) reconcile_silence(want bool) ! {
	b.c.hold(want)!
}

// hold holds `want` against the controller mode the bridge last stated: through
// apply_controller_mode only when the (mode, mark) pair moved since it was last held, so a send on
// a wire whose pair stands costs a lock and no record; a pair that still disagrees refuses as the
// first hold did (controller_send_refusal). Nothing once the channel is closed, so a status still
// in the stream cannot record a fault after the close forgot the wire's.
fn (c &BridgeChan) hold(want bool) ! {
	mut hm := c.hold_mu
	hm.@lock()
	defer {
		hm.unlock()
	}
	mut mode := ControllerMode.unknown
	mut moved := false
	lock c.st {
		if !c.st.closed {
			mode = c.st.mode
			moved = c.st.held_mode != mode || c.st.held_want != want
			c.st.held_mode = mode
			c.st.held_want = want
		}
	}
	if !mode_holds_against(mode) {
		return
	}
	if moved {
		apply_controller_mode(c.iface, c.host_if, c.bridge, mode, want)!
		return
	}
	controller_send_refusal(c.host_if, c.bridge, mode, want)!
}

fn (mut b BridgeBus) reports_tx_ack() bool {
	return true
}

fn (mut b BridgeBus) close() {
	already := lock b.c.st {
		was := b.c.st.closed
		b.c.st.closed = true
		was
	}
	if already {
		return
	}
	b.sess.forget(b.ch, b.c)
	b.sess.write(bridge_encode_close(b.ch)) or {}
	// the wire's last handle has gone (a shared driver closes once): a fault about its controller
	// must not outlive it, and the next open holds the mark afresh. Taken under the hold's lock, so
	// a hold in progress finishes first and a later one sees the channel closed.
	mut hm := b.c.hold_mu
	hm.@lock()
	forget_wire_silence(b.iface)
	hm.unlock()
}

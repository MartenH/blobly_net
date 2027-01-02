// script — the blobly_net scripting runtime: an embedded Lua 5.4 interpreter
// (blobly/lua) wired to the GUI-free protocol stack so test scripts can drive
// diagnostics (UDS over ISO-TP), send/receive raw CAN frames, and decode/encode
// DBC signals. The professional ergonomics (test()/check/uds:/bus.) live in the
// Lua prelude; this file is the thin host side — it registers scalar/string
// primitives and owns the channels, ISO-TP connections and buses a script uses.
//
// It is deliberately GUI-free: both the headless runner (cmd/script) and the
// GUI Script panel construct an Env, point its output sink wherever they want
// (stdout vs a log panel), and run a file. The same script behaves identically.
module script

import os
import sync
import time
import blobly.lua
import blobly.transport
import blobly.isotp
import blobly.doip
import blobly.someip
import blobly.sim
import blobly.uds
import blobly.candb
import blobly.project
import blobly.udsconn
import blobly.cyclic
import blobly.sysview
import blobly.replay
import blobly.j1939
import blobly.nm
import blobly.lin

// ChanInfo is one channel a script may address by name: its bus interface and
// the DBC catalog used for decode/encode on it.
pub struct ChanInfo {
pub:
	name string
	// The string a transport is OPENED with — it may carry a vendor bitrate suffix.
	iface string
	// The LOGICAL interface, without that suffix. Faults are keyed on this: the GUI opened
	// with `pcan:…@250000` and the simulation loop looks up `pcan:…`, so a scripted fault on a
	// vendor channel reported success and was stored under a key nothing would ever read.
	key_iface string
	db        candb.Database
	// The simulated nodes on this channel. Carried so a script can be told that a fault cannot
	// work — `bad_crc` on a message with no configured checksum changes no bits, and silently
	// succeeding there is the difference between a test that fails and a test that lies.
	nodes []project.NodeCfg
	// The nodes this row itself simulates, where `nodes` is every node on its wire (the GUI's
	// faults are keyed by the wire): what nm.release / nm.request act on.
	row_nodes []project.NodeCfg
	// the row's index in the project, which those nodes' NM requests are keyed on
	row int
	// the row's verify: entries: what a received frame's E2E is judged by first (e2e.v)
	verify []project.ProtectCfg
	// How UDS reaches this channel. uds.open() built an ISO-TP-over-CAN transport for every
	// channel whatever its type, so a DoIP channel failed with "No such device" from the CAN
	// layer: the tool could simulate a DoIP ECU it could not then test.
	carrier Carrier
	// what a frame on this channel's wire is priced at for bus.load, bit/s (project.wire_rates);
	// 0 is project.default_bitrate, and no data rate is the nominal one
	nominal   int
	data_rate int
	// the row's `replay:` block, its source resolved against the project: what replay.start
	// plays when the script names no source
	replay ?project.Replay
	// a DoIP row hosting its entity in the run (project.Channel.hosts_doip_entity): uds.node takes
	// it for a simulation of the node, at an address of its own
	hosts bool
	// the row's wire reads as J1939 (j1939.v): a row on it — enabled or not, which only the host
	// knows — ticked `j1939:` or with a database declaring it (headless.Run.reads_j1939, the
	// GUI's census); the channels here are asked too
	j1939 bool
	// each of the row's databases as it was opened, the files `db` merges: what a rejoined J1939
	// message is judged by per file (candb.pgn_message_in_catalog); empty asks `db` alone
	sources []candb.Database
	// the row's wire's NM configuration (nm.configure, the Network Management panel's rule, which
	// only the host can ask: the system model and every row on the wire); none where it has none
	nm ?nm.Config
	// what the project switches off of the row's simulation (`switched_off:`), so a fault on it is
	// refused; empty from the GUI, whose ticks move under a running script
	off project.SwitchedOff
}

// Carrier is the transport UDS rides on this channel (udsconn.Carrier). Derived from the project
// channel by carrier_of() rather than assembled by each caller — the runner and the GUI build
// ChanInfo separately, and a carrier only one of them filled in would make scripts behave
// differently depending on which one launched them.
pub type Carrier = udsconn.Carrier

// carrier_of derives the UDS carrier from a project channel (udsconn.carrier_of).
pub fn carrier_of(ch project.Channel) Carrier {
	return udsconn.carrier_of(ch)
}

// TestResult is one test() outcome collected during a run.
pub struct TestResult {
pub:
	name   string
	ok     bool
	msg    string
	script string // the file run_file was given, '' for source text
	// the line of the script the failure was raised at (the innermost frame in that file), 0 when
	// none is known
	line int
	ms   f64 // from test() to its verdict
	// the run's deadline passed while the test ran (set_deadline); `ok` is then false
	timed_out bool
}

struct UdsConn {
mut:
	// The INTERFACE, not the CAN implementation: a connection may ride ISO-TP or DoIP, and
	// uds.Client already accepts either (cmd/doip_smoke hands it a DoipClient directly).
	ch isotp.Channel
	// at an address of its own, held for every exchange by `mu`, so its keep-alive (cyclic.v)
	// never sends inside one
	cli  &uds.Client
	mu   &sync.Mutex = sync.new_mutex()
	ka    &uds.KeepAlive = unsafe { nil }
	ka_ms int    // its period, 0 when none runs
	ka_said string // a failure of a keep-alive stopped before it was said
	ka_late []&uds.KeepAlive // stopped while inside a keep-alive: asked for a failure later
	chan  string // the channel this connection belongs to (DoIP reuse; see l_uds_open)
	// the CAN response id, for a functional request to recognise this connection's answers;
	// DoIP addresses by logical address and has none (`can` false)
	can bool
	rx  u32
	ext bool
	// opened by flash.program for a channel NAME: a later flash on the same ids takes it again
	// rather than adding a subscriber per call that nobody reads
	flashing bool
	// let go by diag:close(): its channel is closed, the handle refuses, and a later uds.open on
	// the channel opens afresh (a DoIP entity serves one connection at a time)
	closed bool
}

// Env is one scripting session: a Lua state plus the channels/connections it can
// reach. Construct with new_env, optionally set `on_output`, then run a script.

pub struct Env {
mut:
	st    lua.State
	chans []ChanInfo
	conns []UdsConn
	buses map[string]&transport.MeteredBus
	// the raw ISO-TP channels isotp.open opened (isotp.v)
	isotps []IsotpConn
	// every SOME/IP request session this run has sent: none is sent twice, so a late reply to a
	// timed-out call cannot complete a later one
	someip_sessions someip.Sessions
	// the script run_file is running: paths a script names (flash.program's image and seed file)
	// resolve from its directory; '' for source text
	script_path string
	// the channel after the one run() served last, so a flooding channel cannot starve the others
	rr int
	// the script file as run_file was given it, which is its chunk name; '' for source text
	script_arg string
	// the test() calls begun and not yet reported, innermost last
	running []Running
	// sys_mono_now when the run ends (set_deadline); 0 is none
	deadline u64
	// whether the deadline has passed, built once by set_deadline (V never frees a closure); nil
	// while there is none
	at_deadline fn () bool = unsafe { nil }
	// per channel: the E2E verdicts on what its handle reads, and the declared E2E counters of
	// what the script sends by name (e2e.v)
	e2e_rx map[string]&sim.E2eReader
	e2e_tx map[string]&sim.E2eStamper
	// per channel: the J1939 reading of what its handle reads (j1939.v)
	j1939_rx map[string]&j1939.Listener
	// the channels whose wire does not read as J1939, asked once
	j1939_off map[string]bool
	// per channel: the NM reading of what its handle reads (nm.v), and the channels with none
	nm_rx  map[string]&nm.Listener
	nm_off map[string]bool
	// the coroutine (its lua_State) the deadline was first raised in; 0 before
	timeout_co u64
	// the replays and recordings the script started, stopped by close (replay.v)
	replays []&replay.Session
	records []&replay.Recorder
	// the channels bus.open_iface made of addresses (ifaces.v)
	by_address map[string]bool
	// the background senders the script started, by handle, stopped by close (cyclic.v)
	senders []&cyclic.Sender
	// the LIN handles lin.open made, by handle, closed by close (lin.v)
	lins []&LinHandle
pub mut:
	// The run's generators, which gen.* controls (generators.v): cmd/script's headless run; none in
	// the GUI, whose generators are its panel's.
	gens sim.GenControl = sim.NoGens{}
	// Who a background sender belongs to (cyclic.v): cmd/script's headless run, whose stop ends
	// it; nobody in the GUI, where the script's close stops it.
	cyclic_host cyclic.Host = cyclic.Free{}
	// The system model uds.node reaches a node by (nodes.v): the run's (headless.Run.sys), or the
	// one the GUI's Diagnostics panel reads, with the nodes the rows name by ODX
	// (sysview.System.with_odx_nodes); empty when neither describes a node.
	sys sysview.System
	// The run's LIN rows lin.open reaches by name (lin.v), asked at each open: cmd/script's headless
	// run, or the GUI's run while it is on (lin_panel.v).
	lin_rows ?fn () []&lin.Row
	// Waits at most its ms (< 0: until it happens) for none of the run's loops to be opening its
	// bus, answering '' when every one is up, else which are not and why (headless.ready_note):
	// cmd/script's headless run; none in the GUI, where sim.wait_ready returns at once.
	ready ?fn (int) string
	// Whether a run has its wires in this process — cmd/script's headless run, or the GUI's
	// measurement, started or still letting go of them. vector.assign is refused while it does
	// (transport.assign_run_refusal).
	run_active fn () bool = fn () bool {
		return false
	}
	// Whether the project's run is started, so its simulated nodes are sending: cmd/script's
	// headless run, or the GUI's measurement. nm.release / nm.request are refused otherwise, since
	// the next Start requests the network for every node again.
	run_started fn () bool = fn () bool {
		return false
	}
	// How every bus this engine touches is opened. See BusOpener.
	opener    BusOpener = default_opener
	// How a replay's buses are opened (replay.start): they REPRODUCE a recording, framed as it was
	// recorded. Unset, `opener`; the GUI supplies a tap that files them as its simulation's.
	reproducer BusOpener = unsafe { nil }
	results   []TestResult
	on_output fn (string) = fn (s string) {
		println(s)
	}
}

// open_bus is how the engine reaches a bus. The default is transport.open; a host that has to
// account for every frame it puts on the wire (the GUI attributes traffic by origin in its
// trace) supplies its own, so script sends are not the one emitter it cannot see.
//
// `chan_name` rides along because two configured channels may share one physical interface: the
// interface alone cannot say which of them a script selected, and a host resolving it back from
// the interface would pick the first and attribute the second channel's traffic to its neighbour.
pub type BusOpener = fn (iface string, chan_name string) !transport.Bus

fn default_opener(iface string, _ string) !transport.Bus {
	return transport.open(iface)
}

// new_env creates a scripting session over the given channels, loads the prelude
// and registers the host primitives. The returned pointer is stable (heap) so it
// can be stashed in the Lua state for the host callbacks to reach.
pub fn new_env(chans []ChanInfo) !&Env {
	mut env := &Env{
		st:    lua.new()
		chans: chans
	}
	env.st.set_ctx(env)
	env.register_all()
	env.st.do_string(prelude) or { return error('prelude load failed: ${err}') }
	return env
}

// run_file loads and executes a Lua script file (after the prelude).
pub fn (mut env Env) run_file(path string) ! {
	env.script_path = os.abs_path(path)
	env.script_arg = path
	defer {
		env.script_path = ''
		env.script_arg = ''
	}
	env.st.do_file(path)!
}

// run_source loads and executes Lua source text (after the prelude).
pub fn (mut env Env) run_source(src string) ! {
	env.st.do_string(src)!
}

// passed/failed/total summarise the collected test() results.
pub fn (env &Env) passed() int {
	return env.results.filter(it.ok).len
}

pub fn (env &Env) failed() int {
	return env.results.filter(!it.ok).len
}

pub fn (env &Env) total() int {
	return env.results.len
}

// close_reporting is close() that also answers what each bus and connection the script opened
// counted that no frame carried (#213), by key, non-empty ones only -- sampled AFTER the handles
// are closed, because on a shared wire a subscriber's close is where its last ring gap is booked
// and a closed handle still answers with the wire's totals (codex on #231). Sampled before the
// close, the loss booked by the close itself was never reported.
pub fn (mut env Env) close_reporting() map[string]transport.BusDiagnostics {
	mut out := map[string]transport.BusDiagnostics{}
	for e in env.stop_replays() {
		env.emit('record: ${e}')
	}
	env.stop_senders()
	for i, mut c in env.conns {
		if !c.closed {
			c.stop_keep_alive()
			c.close_held()
		}
		d := c.ch.diagnostics()
		if !d.is_empty() {
			// Its own key per CONNECTION: on a backend that counts per handle, two connections
			// on one channel are two answers, and so are two opens of one address pair
			// (codex rounds 10 and 13 on #231).
			out['${c.chan} (uds #${i} 0x${c.ch.tx_id:X}/0x${c.ch.rx_id:X})'] = d
		}
	}
	for i, mut c in env.isotps {
		if !c.closed {
			c.ch.close()
		}
		d := c.ch.diagnostics()
		if !d.is_empty() {
			out['${c.chan} (isotp #${i} 0x${c.ch.tx_id:X}/0x${c.ch.rx_id:X})'] = d
		}
	}
	env.close_lin(mut out)
	for name, mut b in env.buses {
		b.close()
		d := b.diagnostics()
		if !d.is_empty() {
			out[name] = d
		}
	}
	env.st.close()
	return out
}

// close tears down the ISO-TP connections, buses and the interpreter; what they counted is
// discarded -- see close_reporting.
pub fn (mut env Env) close() {
	_ = env.close_reporting()
}

// emit is every line the script produces — log(), print(), a test's verdict — handed to the
// host's sink: stdout by default (the headless runner), the Script panel in the GUI. Nothing
// is buffered here; a host that wants the lines keeps them itself.
fn (mut env Env) emit(s string) {
	env.on_output(s)
}

// find_chan resolves a channel BY NAME — and refuses a name that resolves to more than one.
//
// Nothing makes channel names unique: a project may carry two rows called `ETH`, and this
// returned the FIRST, so every primitive here acted on whichever row happened to be written
// first. On one kind of row that is a silent substitution (a send goes to the wrong wire); on
// two kinds it is worse, because the refusals this file makes are per-carrier — `someip.listen`
// would reject a perfectly good SOME/IP row for not being one, having found the CAN row of the
// same name, and `uds.open` would open the wrong carrier entirely. The repo already records the
// same trap for NODE names (cmd/blobly_net/run.v, sim/uds_nodes.v), where it went wrong twice.
//
// Refusing is the only answer available: no argument distinguishes the rows, so guessing is all
// the alternative offers. Pre-existing and shared by all nine callers here, which is why it is
// fixed HERE rather than inside the one primitive that made it visible.
fn (env &Env) find_chan(name string) !int {
	mut found := -1
	for i, c in env.chans {
		if c.name != name {
			continue
		}
		if found >= 0 {
			return error('"${name}" names more than one channel in this project; rename one, because nothing here can tell which you mean')
		}
		found = i
	}
	if found < 0 {
		return error('unknown channel "${name}"')
	}
	return found
}

// bus_for returns (opening once, lazily) a persistent monitor bus for the named
// channel, so bus.recv sees traffic from sims/other nodes on the same interface.
fn (mut env Env) bus_for(name string) !&transport.MeteredBus {
	ci := env.find_chan(name) or { return err }
	// EVERY CAN primitive enters here (can.send, can.recv, the taps), so the "not a CAN wire"
	// refusal belongs here rather than on each of them. Without it the opener is handed
	// `someip:0.0.0.0:30490` / `doip:127.0.0.1:13400` as an interface NAME: on Linux that falls
	// through to SocketCAN and fails with an ioctl error about a device of that spelling, which
	// tells the author nothing about what they actually did. Guarding uds.open alone (where this
	// started) left the same mistake reachable through three other doors.
	if k := env.chans[ci].carrier.not_can() {
		return error('"${name}" is a ${k} channel — not a CAN bus; nothing is transmitted or received as frames on it')
	}
	if b := env.buses[name] {
		return b
	}
	ch := env.chans[ci]
	nominal := if ch.nominal > 0 { ch.nominal } else { project.default_bitrate }
	b := transport.metered(env.row_bus(ch.iface, name)!, ch.iface, nominal, ch.data_rate)
	env.buses[name] = b
	return b
}

// row_bus opens `iface` for channel `name`'s own frames: as that row's emitter (transport.row_framed,
// #384), so on a wire two rows dispute it sends in its row's format; a bus.open_iface address is
// no row.
fn (mut env Env) row_bus(iface string, name string) !transport.Bus {
	return transport.row_framed(env.opener(iface, name)!, iface, env.row_of(name))
}

// row_of is the row channel `name` sends as: itself, or none for a bus.open_iface address.
fn (env &Env) row_of(name string) string {
	return if name in env.by_address { '' } else { name }
}

// register_all binds every host primitive the prelude relies on.
fn (mut env Env) register_all() {
	env.st.register('__report', l_report)
	env.st.register('__test_begin', l_test_begin)
	env.st.register('__expired', l_expired)
	env.st.register('__script_chunk', l_script_chunk)
	env.st.register('__log', l_log)
	env.st.register('__sleep', l_sleep)
	env.st.register('__sim_fault', l_sim_fault)
	env.st.register('__sim_set', l_sim_set)
	env.st.register('__sim_clear', l_sim_clear)
	env.st.register('__sim_clear_signals', l_sim_clear_signals)
	env.st.register('__sim_wait_ready', l_sim_wait_ready)
	env.st.register('__uds_open', l_uds_open)
	env.st.register('__doip_discover', l_doip_discover)
	env.st.register('__doip_listen', l_doip_listen)
	env.st.register('__someip_listen', l_someip_listen)
	env.st.register('__someip_send', l_someip_send)
	env.st.register('__someip_call', l_someip_call)
	env.st.register('__uds_session', l_uds_session)
	env.st.register('__uds_close', l_uds_close)
	env.st.register('__uds_read_did', l_uds_read_did)
	env.st.register('__uds_tester_present', l_uds_tester_present)
	env.st.register('__uds_raw', l_uds_raw)
	env.st.register('__bus_send', l_bus_send)
	env.st.register('__bus_send_message', l_bus_send_message)
	env.st.register('__bus_recv', l_bus_recv)
	env.st.register('__msg_template', l_msg_template)
	env.st.register('__encode_signal', l_encode_signal)
	env.st.register('__msg_fill', l_msg_fill)
	env.st.register('__decode', l_decode)
	env.st.register('__dbc_messages', l_dbc_messages)
	env.st.register('__dbc_message', l_dbc_message)
	env.st.register('__dbc_signal', l_dbc_signal)
	env.st.register('__now_ms', l_now_ms)
	env.st.register('now_ms', l_clock_ms)
	env.st.register('__uds_write_did', l_uds_write_did)
	env.st.register('__uds_sec_seed', l_uds_sec_seed)
	env.st.register('__uds_sec_key', l_uds_sec_key)
	env.st.register('__uds_authenticate', l_uds_authenticate)
	env.st.register('__uds_read_dtc', l_uds_read_dtc)
	env.st.register('__uds_reset', l_uds_reset)
	env.st.register('__uds_comm_control', l_uds_comm_control)
	env.st.register('__uds_dtc_setting', l_uds_dtc_setting)
	env.st.register('__uds_clear_dtc', l_uds_clear_dtc)
	env.st.register('__uds_routine', l_uds_routine)
	env.st.register('__uds_io_control', l_uds_io_control)
	env.st.register('__uds_read_memory', l_uds_read_memory)
	env.st.register('__uds_write_memory', l_uds_write_memory)
	env.st.register('__uds_raw_suppressed', l_uds_raw_suppressed)
	env.st.register('__uds_functional', l_uds_functional)
	env.st.register('__e2e_p01_crc', l_e2e_p01_crc)
	env.st.register('__e2e_p01_protect', l_e2e_p01_protect)
	env.st.register('__e2e_p05_crc', l_e2e_p05_crc)
	env.st.register('__e2e_p05_protect', l_e2e_p05_protect)
	env.st.register('__uds_dtcs', l_uds_dtcs)
	env.st.register('__uds_supported_dtcs', l_uds_supported_dtcs)
	env.st.register('__uds_dtc_count', l_uds_dtc_count)
	env.st.register('__uds_dtc_code', l_uds_dtc_code)
	env.st.register('__uds_snapshot_ids', l_uds_snapshot_ids)
	env.st.register('__uds_snapshot', l_uds_snapshot)
	env.st.register('__uds_extended', l_uds_extended)
	env.st.register('__uds_did_size', l_uds_did_size)
	env.st.register('__uds_ext_size', l_uds_ext_size)
	env.st.register('__flash_open', l_flash_open)
	env.st.register('__flash_program', l_flash_program)
	env.st.register('__wait_frame', l_wait_frame)
	env.st.register('__listen', l_listen)
	env.st.register('__bus_health', l_bus_health)
	env.register_metrics()
	env.register_gens()
	env.register_nodes()
	env.register_isotp()
	env.register_replay()
	env.register_e2e()
	env.register_ifaces()
	env.register_cyclic()
	env.register_j1939()
	env.register_nm()
	env.register_lin()
}

// env_of recovers the &Env stashed in the Lua state by new_env.
fn env_of(l lua.State) &Env {
	return unsafe { &Env(l.get_ctx()) }
}

// ============================ host primitives ============================

fn l_report(l lua.State) i32 {
	mut env := env_of(l)
	name := l.arg_str(1)
	// a test still running at the deadline is the timeout's, with its own message when it failed
	timed_out := env.expired()
	ok := l.arg_bool(2) && !timed_out
	msg := if l.arg_bool(2) && timed_out { timeout_note } else { l.arg_str(3) }
	begun := env.test_ended(thread_of(l))
	env.results << TestResult{
		name:      name
		ok:        ok
		msg:       msg
		script:    begun.script
		line:      int(l.arg_int(4))
		ms:        f64(time.sys_mono_now() - begun.t0) / 1_000_000.0
		timed_out: timed_out
	}
	if ok {
		env.emit('  ok   ${name}')
	} else {
		env.emit('  FAIL ${name}: ${msg}')
	}
	return 0
}

fn l_log(l lua.State) i32 {
	mut env := env_of(l)
	env.emit(l.arg_str(1))
	return 0
}

fn l_sleep(l lua.State) i32 {
	asked := ms_up(l, 1)
	ms := env_of(l).bounded(if asked > 0 { asked } else { 0 })
	if ms > 0 {
		time.sleep(ms * time.millisecond)
	}
	if env_of(l).expired() {
		return timeout_at(l) // the sleep was cut
	}
	return 0
}

// l_sim_fault injects (or clears) a fault: sim_fault(channel, node, message, kind [, ms [, signal]]).
//
// Injecting from a script is the point — a fault a human has to click is a demo, while a fault
// a test can raise and clear is a regression check: drop the frame, assert the DTC appears,
// clear it, assert it goes away. Which faults may be stored is sim.FaultTarget.arm's to say.
fn l_sim_fault(l lua.State) i32 {
	mut env := env_of(l)
	ci := env.find_chan(l.arg_str(1)) or { return l.fail(err.msg()) }
	env.chans[ci].fault_target().arm(l.arg_str(2), l.arg_str(3), l.arg_str(4), int(ms_up(l, 5)),
		l.arg_str(6)) or { return l.fail(err.msg()) }
	return 0
}

// l_sim_set holds a signal of a simulated message at a value: sim_set(channel, node, message,
// signal, value). Which values may be set is sim.FaultTarget.set_signal's to say.
fn l_sim_set(l lua.State) i32 {
	mut env := env_of(l)
	ci := env.find_chan(l.arg_str(1)) or { return l.fail('sim.set: ${err.msg()}') }
	if !l.arg_is_number(5) {
		return l.fail('sim.set: the value is a number, not ${l.arg_given(5)}')
	}
	env.chans[ci].fault_target().set_signal(l.arg_str(2), l.arg_str(3), l.arg_str(4),
		l.arg_num(5)) or { return l.fail('sim.set: ${err.msg()}') }
	return 0
}

// l_sim_clear lets go of a value set: sim_clear(channel, node, message, signal), '' every signal
// of the message.
fn l_sim_clear(l lua.State) i32 {
	mut env := env_of(l)
	ci := env.find_chan(l.arg_str(1)) or { return l.fail('sim.clear: ${err.msg()}') }
	env.chans[ci].fault_target().clear_signal(l.arg_str(2), l.arg_str(3), l.arg_str(4)) or {
		return l.fail('sim.clear: ${err.msg()}')
	}
	return 0
}

// l_sim_wait_ready is sim.wait_ready: raises naming every loop of the run not up once none is
// opening or the wait (cut to the run's deadline) has passed.
fn l_sim_wait_ready(l lua.State) i32 {
	mut env := env_of(l)
	wait := env.ready or { return 0 }
	note := wait(int(env.bounded(ms_up(l, 1))))
	if note != '' {
		return l.fail('sim.wait_ready: ${note}')
	}
	return 0
}

fn l_sim_clear_signals(l lua.State) i32 {
	sim.clear_signal_values()
	return 0
}

// fault_iface is the key faults are stored under — the logical interface, falling back to the
// transport string for channels that never had a separate one.
pub fn (c ChanInfo) fault_iface() string {
	return if c.key_iface != '' { c.key_iface } else { c.iface }
}

// fault_target is this channel as sim.FaultTarget.arm judges a fault on it.
fn (c ChanInfo) fault_target() sim.FaultTarget {
	return sim.FaultTarget{
		channel:  c.name
		not_can: c.carrier.not_can() or { '' }
		iface:    c.fault_iface()
		db:       c.db
		nodes:    c.nodes
		nm:       c.nm
		off:      c.off
		row:      c.row
	}
}

// nm_target is this channel as sim.FaultTarget.nm_request releases and requests its nodes: the
// row's own simulated nodes, never another row's on the same wire.
fn (c ChanInfo) nm_target() sim.FaultTarget {
	return sim.FaultTarget{
		...c.fault_target()
		nodes: c.row_nodes
	}
}

fn l_uds_open(l lua.State) i32 {
	return open_conn(l, 'uds.open', 0x7E0, 0x7E8, false)
}

// open_conn is uds.open: a diagnostic connection on the channel named by argument 1, CAN ids
// tx/rx from arguments 2 and 3 (nil = the caller's defaults — uds.open's 0x7E0/0x7E8,
// flash.program's 0x7B0/0x7B8, cmd/flash's), pushed as a handle. One body for both, so a flash
// reaches a channel exactly as a diagnostic does: the ISO-TP channel on the bus the opener gives,
// framed as the wire declares (a CAN-FD channel stamps its frames FD), or the channel's DoIP
// connection. Arguments 4 .. 8 are the ISO-TP channel's settings (isotp_settings_arg), argument 9
// the ids' width (width_arg). `what` names the caller in the refusals; `for_flash` marks a CAN
// connection as flash.program's, and takes one it opened before on the same ids.
fn open_conn(l lua.State, what string, dtx u32, drx u32, for_flash bool) i32 {
	mut env := env_of(l)
	name := l.arg_str(1)
	// Presence is carried by nil, not by a magic value: 0 is a valid arbitration id, and a
	// negative one is a caller mistake — treating either as "omitted" silently redirects the
	// request to 0x7E0/0x7E8 and reports a result from an ECU the script never addressed.
	has_tx := !l.arg_is_nil(2)
	has_rx := !l.arg_is_nil(3)
	// exact: a value that is not an integer must not become id 0 — for a flash, that addresses
	// an erase at an endpoint the script never named
	txi := if has_tx { id_arg(l, 2, 'tx', min_i64, max_i64) or { return l.fail('${what}("${name}"): ${err}') } } else { 0 }
	rxi := if has_rx { id_arg(l, 3, 'rx', min_i64, max_i64) or { return l.fail('${what}("${name}"): ${err}') } } else { 0 }
	settings := isotp_settings_arg(l, 4) or { return l.fail('${what}("${name}"): ${err}') }
	ext := width_arg(l, 9) or { return l.fail('${what}("${name}"): ${err}') }
	ask := udsconn.Ask{
		what:     what
		has_tx:   has_tx
		tx:       txi
		has_rx:   has_rx
		rx:       rxi
		dtx:      dtx
		drx:      drx
		ext:      udsconn.ext_of(ext)
		settings: settings
	}
	h := env.open_uds(name, ask, for_flash) or {
		if err is Expired {
			return timeout_at(l)
		}
		return l.fail(err.msg())
	}
	l.push_int(h)
	return 1
}

// Expired is an open the run's deadline ended (set_deadline): the caller raises the timeout.
struct Expired {
	Error
}

// open_uds is a connection on the channel `name` by `ask` (open_conn's rule), its handle: the
// channel's live DoIP connection where it has one, or (`for_flash`) the CAN connection a flash
// opened before on the same ids.
fn (mut env Env) open_uds(name string, ask udsconn.Ask, for_flash bool) !int {
	// a bad id is refused before a bad name; resolve asks it again, for callers that have the row
	udsconn.check_ids(ask, name)!
	ci := env.find_chan(name)!
	info := env.chans[ci]
	// the connection's carrier and ids, by the one rule the C ABI's bb_uds_open uses too
	t := udsconn.resolve(ask, name, info.carrier) or {
		return error(if info.carrier.kind == .someip { '${err.msg()}; use someip.listen' } else { err.msg() })
	}
	// A DoIP entity serves ONE TCP connection at a time — accept_and_serve stays inside the
	// accepted connection until the peer disconnects, and nothing here closes a connection
	// before the session ends. A second uds.open() on the same channel therefore connected and
	// then timed out waiting for a routing activation that would never come. Hand back the
	// live connection instead: it addresses the same entity, from the same tester address.
	if t.doip {
		for i, mut c in env.conns {
			if c.chan != name || c.closed {
				continue
			}
			// Prove it is still there. The entity closes an idle connection after 60s
			// (server.v read_message), and handing back a dead socket would fail the next
			// request on a channel that is in fact accepting connections again.
			c.cli.tester_present() or {
				// A NEGATIVE RESPONSE is proof of life: the ECU received the request and
				// refused it (wrong session, service unavailable). Reconnecting on that would
				// tear down a healthy connection and reset the session and security state of
				// every handle sharing this slot, turning a legitimate refusal into a silently
				// unauthenticated retry. ONLY a transport failure means death.
				if !probe_says_dead(err) {
					return i
				}
				// Past the run's deadline the probe was abandoned, not refused: no reconnect.
				if env.expired() {
					return Expired{}
				}
				// Stale: reconnect INTO THE SAME SLOT, so the handle a script is already
				// holding keeps working rather than being orphaned by the repair; its requests go
				// where they went (a retarget) and the client keeps what it knew of the ECU.
				target := u16(c.ch.rx_id)
				ka_ms := c.stop_keep_alive() // out of the connection before it is closed
				c.close_held()
				mut fresh := udsconn.open_doip(info.carrier) or {
					return error('doip reconnect failed on ${name} (${info.carrier.host}:${info.carrier.port}): ${err}')
				}
				fresh.retarget(target)
				mut fresh_ch := isotp.Channel(fresh)
				// what was stated on the old connection (its sizes, a node's description, its timing)
				// holds on the new one; what it established does not
				mut fresh_cli := uds.new_client(fresh_ch)
				fresh_cli.carry_from(c.cli)
				env.conns[i] = c.succeeded_by(new_conn(UdsConn{
					ch:   fresh_ch
					cli:  env.bound_client(mut fresh_ch, fresh_cli).on_heap()
					chan: name
				}))
				env.conns[i].keep_alive(ka_ms) or {}
				return i
			}
			return i
		}
	}
	if for_flash && !t.doip {
		for i, c in env.conns {
			if c.flashing && !c.closed && c.chan == name && c.rx == t.rx && c.ch.tx_id == t.tx
				&& c.ext == t.ext {
				return i
			}
		}
	}
	mut conn := udsconn.open(t, name, info.iface, info.carrier, env.opener)!
	env.conns << new_conn(UdsConn{
		ch:       conn.ch
		cli:      env.bound_client(mut conn.ch, conn.cli).on_heap()
		chan:     name
		can:      !t.doip
		rx:       t.rx
		ext:      t.ext
		flashing: for_flash && !t.doip
	})
	return env.conns.len - 1
}

// conn is connection h, a keep-alive failure since its previous call said first.
fn (mut env Env) conn(h int) ?&UdsConn {
	if h < 0 || h >= env.conns.len || env.conns[h].closed {
		return none
	}
	env.say_keep_alive(mut env.conns[h])
	return unsafe { &env.conns[h] }
}

// l_uds_close is diag:close(): the connection let go, so the next uds.open on its channel opens
// a new one — a DoIP entity serving one connection at a time accepts it only once this one is
// gone. Closing a closed handle does nothing.
fn l_uds_close(l lua.State) i32 {
	mut env := env_of(l)
	h := handle_arg(l, 1, 'the uds handle') or { return l.fail('diag:close: ${err}') }
	if h >= env.conns.len {
		return l.fail('diag:close: the uds handle ${h} names no connection')
	}
	if !env.conns[h].closed {
		env.conns[h].stop_keep_alive()
		env.conns[h].close_held()
		env.conns[h].closed = true
	}
	return 0
}

fn l_uds_session(l lua.State) i32 {
	mut env := env_of(l)
	mut c, _ := env.conn_arg(l, 1) or { return l.fail('diag:session: ${err}') }
	sub := byte_arg(l, 2, 'the session') or { return l.fail('diag:session: ${err}') }
	params := c.cli.diagnostic_session(sub) or { return l.fail(err.msg()) }
	l.push_bytes(params)
	return 1
}

fn l_uds_read_did(l lua.State) i32 {
	mut env := env_of(l)
	mut c, _ := env.conn_arg(l, 1) or { return l.fail('diag:read_did: ${err}') }
	did := did_id_arg(l, 2) or { return l.fail('diag:read_did: ${err}') }
	data := c.cli.read_data_by_identifier(did) or { return l.fail(err.msg()) }
	l.push_bytes(data)
	return 1
}

// l_doip_discover asks a DoIP channel's endpoint to identify itself (ISO 13400 vehicle
// identification). Scriptable because the ANNOUNCED identity and the SERVED identity are
// separate values that can disagree — and a test that can only read DID 0xF190 cannot see
// half of that.
// doip_chan resolves a channel a DoIP primitive names, with the two refusals every one of them
// makes — ONE lookup and one wording, where discover and listen each had their own.
fn (env &Env) doip_chan(name string) !ChanInfo {
	ci := env.find_chan(name) or { return err }
	info := env.chans[ci]
	if info.carrier.kind != .doip {
		return error('"${name}" is not a DoIP channel')
	}
	return info
}

// someip_chan resolves a channel a SOME/IP primitive names — doip_chan's twin, one wording.
fn (env &Env) someip_chan(name string) !ChanInfo {
	ci := env.find_chan(name) or { return err }
	info := env.chans[ci]
	if info.carrier.kind != .someip {
		return error('"${name}" is not a SOME/IP channel')
	}
	// WHO holds this endpoint is not asked here. It was, through a `live` flag the GUI filled in
	// when it built the environment, and a snapshot can only answer one ordering: a script that
	// began while the GUI was stopped carried `live = false` for its whole window, and a Start
	// during it spawned the row onto the same port. transport.claim_endpoint answers both orderings
	// from one registry, at the moment either side actually binds (transport/udpclaims.v).
	return info
}

fn l_doip_discover(l lua.State) i32 {
	env := env_of(l)
	name := l.arg_str(1)
	info := env.doip_chan(name) or { return l.fail('doip.discover: ${err}') }
	v := doip.discover(info.carrier.host, info.carrier.port, int(env.bounded(1200))) or {
		if env.expired() {
			return timeout_at(l) // the wait was cut
		}
		return l.fail('doip.discover("${name}") on ${info.carrier.host}:${info.carrier.port}: ${err}')
	}
	l.push_str(v.vin)
	l.push_int(i64(v.logical_address))
	return 2
}

// probe_says_dead decides whether a failed liveness probe means the connection is gone.
//
// A NEGATIVE RESPONSE is proof of life: the ECU received the request and refused it (wrong
// session, service unavailable). Reconnecting on that tears down a healthy connection and
// resets the session and security state of every handle sharing the slot — turning a
// legitimate refusal into a silently unauthenticated retry. Only a TRANSPORT failure is death.
//
// A named predicate because the simulated server always answers 0x3E positively, so no project
// can reach this from a Lua suite: it fires against a real ECU on a bench, where it cannot be
// caught by CI. The distinction is at least pinned by a unit test.
fn probe_says_dead(err IError) bool {
	// a DoIP negative acknowledgement the entity keeps the connection after is it answering too: a
	// target it does not route (a node behind a gateway the probe was retargeted to)
	return err !is uds.NegativeResponse && !doip.nack_alive(err.msg())
}

// l_doip_listen collects UNSOLICITED announcements — discovery the way a real tester does it,
// by listening rather than asking. Returns "vin|0xADDR" lines; the prelude shapes them.
fn l_doip_listen(l lua.State) i32 {
	port := int(int_arg(l, 1, 'the port', 0, 0xFFFF) or { return l.fail('doip.listen: ${err}') })
	window := int(env_of(l).bounded_window(ms_up(l, 2)))
	ip6 := l.arg_bool(3)
	from := l.arg_str(4)
	// `from` names a channel: the listener takes THAT channel's own port, so a suite does not
	// repeat a number the project already states (#233), and its address family (udsconn's rule)
	mut car := ?udsconn.Carrier(none)
	if from != '' {
		ci := env_of(l).find_chan(from) or { return l.fail('doip.listen: ${err}') }
		car = ?udsconn.Carrier(env_of(l).chans[ci].carrier)
	}
	use_port, use_ip6 := udsconn.doip_listener(port, ip6, from, car) or {
		return l.fail('doip.listen: ${err}')
	}
	found := doip.collect_announcements_af(use_port, window, use_ip6) or {
		return l.fail('doip.listen(${use_port}): ${err}')
	}
	if env_of(l).expired() {
		return timeout_at(l) // the wait was cut
	}
	mut out := []string{}
	for f in found {
		// the sender endpoint travels with it: a tester that discovers an ECU passively still
		// has to dial it, and vin+address are not routable
		out << '${f.info.vin}|0x${f.info.logical_address:04X}|${f.from}'
	}
	l.push_str(out.join('\n'))
	return 1
}

// l_someip_listen hears whatever SOME/IP the port (and a joined group) already carries — the
// passive tester, no channel and no subscription. Returns one line per message plus the count
// of malformed datagrams; the prelude shapes the lines. The payload travels as hex: the line
// format is delimited text, and a payload byte can be anything.
fn l_someip_listen(l lua.State) i32 {
	port := int(int_arg(l, 1, 'the port', 0, 0xFFFF) or { return l.fail('someip.listen: ${err}') })
	window := int(env_of(l).bounded_window(ms_up(l, 2)))
	group := l.arg_str(3)
	from := l.arg_str(4)
	group_iface := l.arg_str(5)
	mut car := ?udsconn.Carrier(none)
	if from != '' {
		info := env_of(l).someip_chan(from) or { return l.fail('someip.listen: ${err}') }
		car = ?udsconn.Carrier(info.carrier)
	}
	at := udsconn.someip_listener(port, group, group_iface, from, car) or {
		return l.fail('someip.listen: ${err}')
	}
	// The claim inside collect() refuses an endpoint another listener in this process holds,
	// however the script named it — by channel or by bare port, both reach the same socket.
	cap := someip.collect(at.host, at.port, window, at.group, at.group_iface) or {
		return l.fail('someip.listen(${at.port}): ${err}')
	}
	if env_of(l).expired() {
		return timeout_at(l) // the wait was cut
	}
	l.push_str(capture_lines(cap))
	l.push_int(i64(cap.malformed))
	return 2
}

// l_someip_send sends each message (one `svc|method|iface|type|client|session|payloadhex` line,
// fields hex, empty for a field left to its default — someip.Sessions.encode_out's) to `to` from
// the local port and hears that port for the window. Returns what listen returns.
fn l_someip_send(l lua.State) i32 {
	mut env := env_of(l)
	port := int(int_arg(l, 1, 'the port', 0, 0xFFFF) or { return l.fail('someip.send: ${err}') })
	to := l.arg_str(2)
	spec := l.arg_str(3)
	window := int(env_of(l).bounded_window(ms_up(l, 4)))
	mut msgs := []someip.Outgoing{}
	for line in spec.split_into_lines() {
		f := line.split('|')
		if f.len != 7 {
			return l.fail('someip.send: malformed message spec')
		}
		mut v := []?u64{}
		limits := [u64(0xFFFF), 0xFFFF, 0xFF, 0xFF, 0xFFFF, 0xFFFF]
		names := ['service', 'method', 'iface', 'type', 'client', 'session']
		for i, x in f[..6] {
			if x == '' {
				v << none
				continue
			}
			n := strconv_hex(x) or { return l.fail('someip.send: ${x} is not hex') }
			if n > limits[i] {
				return l.fail('someip.send: ${names[i]} 0x${n:X} does not fit')
			}
			v << n
		}
		payload := hex_bytes(f[6]) or { return l.fail('someip.send: payload is not hex') }
		msgs << someip.Outgoing{
			service:  u16(v[0] or { 0 })
			method:   u16(v[1] or { 0 })
			iface:    if n := v[2] { ?u8(u8(n)) } else { none }
			msg_type: if n := v[3] { ?u8(u8(n)) } else { none }
			client:   if n := v[4] { ?u16(u16(n)) } else { none }
			session:  if n := v[5] { ?u16(u16(n)) } else { none }
			payload:  payload
		}
	}
	cap := env.someip_sessions.send_messages(port, to, msgs, window) or {
		return l.fail('someip.send(${to}): ${err}')
	}
	if env_of(l).expired() {
		return timeout_at(l) // the wait was cut
	}
	l.push_str(capture_lines(cap))
	l.push_int(i64(cap.malformed))
	return 2
}

// l_someip_call is one request through someip.Sessions.call_once: args port, to, service, method,
// iface, client, session (nil each for its default), payload hex, timeout ms. Returns the outcome
// ("response", "error" or "timeout"), the return code, the payload, the session and the client.
fn l_someip_call(l lua.State) i32 {
	mut env := env_of(l)
	port := int(int_arg(l, 1, 'the port', 0, 0xFFFF) or { return l.fail('someip.call: ${err}') })
	to := l.arg_str(2)
	limits := [i64(0xFFFF), 0xFFFF, 0xFF, 0xFFFF, 0xFFFF]
	names := ['service', 'method', 'iface', 'client', 'session']
	mut vals := []?i64{}
	for i, lim in limits {
		if i >= 2 && l.arg_is_nil(3 + i) {
			vals << none
			continue
		}
		vals << id_arg(l, 3 + i, names[i], 0, lim) or { return l.fail('someip.call: ${err}') }
	}
	payload := hex_bytes(l.arg_str(8)) or { return l.fail('someip.call: payload is not hex') }
	timeout := int(env.bounded_window(ms_up(l, 9)))
	if env.expired() {
		return timeout_at(l)
	}
	m := someip.Outgoing{
		service: u16(vals[0] or { 0 })
		method:  u16(vals[1] or { 0 })
		iface:   if n := vals[2] { ?u8(u8(n)) } else { none }
		client:  if n := vals[3] { ?u16(u16(n)) } else { none }
		session: if n := vals[4] { ?u16(u16(n)) } else { none }
		payload: payload
	}
	a := env.someip_sessions.call_once(port, to, m, timeout, 'a script') or {
		return l.fail('someip.call(${to}): ${err}')
	}
	if env.expired() {
		return timeout_at(l) // the wait was cut
	}
	l.push_str(if a.timed_out {
		'timeout'
	} else if a.header.msg_type == someip.mt_response {
		'response'
	} else {
		'error'
	})
	l.push_int(i64(a.header.return_code))
	l.push_bytes(a.payload)
	l.push_int(i64(a.header.session))
	l.push_int(i64(a.header.client))
	return 5
}

// capture_lines is one line per message, the shape the prelude reads back (shape_someip).
fn capture_lines(cap someip.Capture) string {
	mut lines := []string{}
	for m in cap.messages {
		h := m.header
		lines << '${m.at_ms}|${m.from}|${h.service:04X}|${h.method:04X}|${h.interface_version:02X}|${someip.msg_type_name(h.msg_type)}|${h.client:04X}|${h.session:04X}|${h.return_code:02X}|${m.payload.hex()}'
	}
	return lines.join('\n')
}

// strconv_hex reads a non-empty run of hex digits.
fn strconv_hex(x string) ?u64 {
	if x == '' || x.len > 16 || !x.bytes().all(it.is_hex_digit()) {
		return none
	}
	return x.parse_uint(16, 64) or { return none }
}

// hex_bytes reads an even run of hex digits as bytes ('' is no bytes).
fn hex_bytes(x string) ?[]u8 {
	if x.len % 2 != 0 || !x.bytes().all(it.is_hex_digit()) {
		return none
	}
	mut b := []u8{cap: x.len / 2}
	for i := 0; i < x.len; i += 2 {
		b << u8(x[i..i + 2].parse_uint(16, 8) or { return none })
	}
	return b
}

fn l_uds_tester_present(l lua.State) i32 {
	mut env := env_of(l)
	mut c, _ := env.conn_arg(l, 1) or { return l.fail('diag:tester_present: ${err}') }
	c.cli.tester_present() or { return l.fail(err.msg()) }
	return 0
}

fn l_uds_raw(l lua.State) i32 {
	mut env := env_of(l)
	mut c, _ := env.conn_arg(l, 1) or { return l.fail('diag:raw: ${err}') }
	resp := c.cli.raw(l.arg_bytes(2)) or { return l.fail(err.msg()) }
	l.push_bytes(resp)
	return 1
}

fn l_uds_reset(l lua.State) i32 {
	mut env := env_of(l)
	mut c, _ := env.conn_arg(l, 1) or { return l.fail('diag:reset: ${err}') }
	kind := byte_arg(l, 2, 'the reset kind') or { return l.fail('diag:reset: ${err}') }
	resp := c.cli.ecu_reset(kind) or { return l.fail(err.msg()) }
	l.push_bytes(resp)
	return 1
}

fn l_uds_comm_control(l lua.State) i32 {
	mut env := env_of(l)
	mut c, _ := env.conn_arg(l, 1) or { return l.fail('diag:comm_control: ${err}') }
	control := byte_arg(l, 2, 'the control') or { return l.fail('diag:comm_control: ${err}') }
	ctype := byte_arg(l, 3, 'the communication type') or {
		return l.fail('diag:comm_control: ${err}')
	}
	c.cli.communication_control(control, ctype) or { return l.fail(err.msg()) }
	return 0
}

fn l_uds_dtc_setting(l lua.State) i32 {
	mut env := env_of(l)
	mut c, _ := env.conn_arg(l, 1) or { return l.fail('diag:dtc_setting: ${err}') }
	c.cli.control_dtc_setting(l.arg_int(2) != 0) or { return l.fail(err.msg()) }
	return 0
}

fn l_uds_clear_dtc(l lua.State) i32 {
	mut env := env_of(l)
	mut c, _ := env.conn_arg(l, 1) or { return l.fail('diag:clear_dtcs: ${err}') }
	group := id_arg(l, 2, 'the DTC group', 0, 0xFF_FFFF) or {
		return l.fail('diag:clear_dtcs: ${err}')
	}
	c.cli.clear_dtc(u32(group)) or { return l.fail(err.msg()) }
	return 0
}

// l_uds_routine(h, rid, option, control): 0x31, the status record
fn l_uds_routine(l lua.State) i32 {
	mut env := env_of(l)
	mut c, _ := env.conn_arg(l, 1) or { return l.fail('diag:routine: ${err}') }
	rid := u16(id_arg(l, 2, 'the routine identifier', 0, 0xFFFF) or {
		return l.fail('diag:routine: ${err}')
	})
	control := byte_arg(l, 4, 'the control') or { return l.fail('diag:routine: ${err}') }
	status := c.cli.routine(rid, l.arg_bytes(3), control) or { return l.fail(err.msg()) }
	l.push_bytes(status)
	return 1
}

// l_uds_io_control(h, did, parameter, state, mask): 0x2F, the state after the echoed parameter
fn l_uds_io_control(l lua.State) i32 {
	mut env := env_of(l)
	mut c, _ := env.conn_arg(l, 1) or { return l.fail('diag:io_control: ${err}') }
	did := did_id_arg(l, 2) or { return l.fail('diag:io_control: ${err}') }
	parameter := byte_arg(l, 3, 'the parameter') or { return l.fail('diag:io_control: ${err}') }
	state := c.cli.io_control(did, parameter, l.arg_bytes(4), l.arg_bytes(5)) or {
		return l.fail(err.msg())
	}
	l.push_bytes(state)
	return 1
}

// memory_arg is argument i as a memory address: its 64 bits as Lua holds them, so a hex literal
// past 0x7FFFFFFFFFFFFFFF (negative in Lua) is the address it spells
fn memory_arg(l lua.State, i int) !u64 {
	return u64(id_arg(l, i, 'the address', min_i64, max_i64)!)
}

// l_uds_read_memory(h, address, size, address_bytes, size_bytes): 0x23, the bytes read
fn l_uds_read_memory(l lua.State) i32 {
	mut env := env_of(l)
	mut c, _ := env.conn_arg(l, 1) or { return l.fail('diag:read_memory: ${err}') }
	address := memory_arg(l, 2) or { return l.fail('diag:read_memory: ${err}') }
	size := int_arg(l, 3, 'the size', 0, max_i64) or { return l.fail('diag:read_memory: ${err}') }
	ab := int_arg(l, 4, 'address_bytes', 0, 0xFF) or { return l.fail('diag:read_memory: ${err}') }
	sb := int_arg(l, 5, 'size_bytes', 0, 0xFF) or { return l.fail('diag:read_memory: ${err}') }
	data := c.cli.read_memory(address, u64(size), int(ab), int(sb)) or { return l.fail(err.msg()) }
	l.push_bytes(data)
	return 1
}

// l_uds_write_memory(h, address, data, address_bytes, size_bytes): 0x3D
fn l_uds_write_memory(l lua.State) i32 {
	mut env := env_of(l)
	mut c, _ := env.conn_arg(l, 1) or { return l.fail('diag:write_memory: ${err}') }
	address := memory_arg(l, 2) or { return l.fail('diag:write_memory: ${err}') }
	ab := int_arg(l, 4, 'address_bytes', 0, 0xFF) or { return l.fail('diag:write_memory: ${err}') }
	sb := int_arg(l, 5, 'size_bytes', 0, 0xFF) or { return l.fail('diag:write_memory: ${err}') }
	c.cli.write_memory(address, l.arg_bytes(3), int(ab), int(sb)) or { return l.fail(err.msg()) }
	return 0
}

// l_uds_functional(channel, functional_id, req, window_ms, handle...): one request to every
// connection named, as uds.functional does it; an array of replies in the handles' order. On a
// DoIP channel the id is a functional LOGICAL address (nil: 0xE400) and the one connection named
// carries it (uds_functional_doip).
fn l_uds_functional(l lua.State) i32 {
	mut env := env_of(l)
	name := l.arg_str(1)
	// exact: 0 is a CAN id, so a value that is not an integer must not become one. nil is the
	// DoIP default address, and on a CAN channel the same refusal as any other non-integer
	nil_id := l.arg_is_nil(2)
	fid := if nil_id {
		i64(doip.default_functional_address)
	} else {
		id_arg(l, 2, 'the functional id', min_i64, max_i64) or { return l.fail('uds.functional: ${err}') }
	}
	req := l.arg_bytes(3)
	window := int(env.bounded_window(ms_up(l, 4)))
	ci := env.find_chan(name) or { return l.fail(err.msg()) }
	info := env.chans[ci]
	if info.carrier.kind == .doip {
		return env.uds_functional_doip(l, name, fid, req, window)
	}
	if nil_id {
		return l.fail('uds.functional: the functional id is not an integer')
	}
	if k := info.carrier.not_can() {
		return l.fail('uds.functional("${name}"): a ${k} channel — functional addressing here is CAN or DoIP only')
	}
	if fid < 0 || fid > 0x1FFF_FFFF {
		return l.fail('uds.functional("${name}"): ${fid} is not a CAN identifier')
	}
	mut targets := []uds.FunctionalTarget{}
	for i in 5 .. l.nargs() + 1 {
		mut c, _ := env.conn_arg(l, i) or { return l.fail('uds.functional: ${err}') }
		if !c.can || c.chan != name {
			return l.fail('uds.functional("${name}"): a connection opened on "${c.chan}" is not a CAN target here')
		}
		targets << uds.FunctionalTarget{
			client: c.cli
			rsp_id: c.rx
			ext:    c.ext
		}
	}
	ext := u32(fid) > 0x7FF
	mut tap := env.opener(info.iface, name) or { return l.fail('uds.functional: ${err}') }
	defer {
		tap.close()
	}
	// the request sent as the row's emitter, in the row's format as the targets' requests are
	mut fch := isotp.Channel(isotp.on_bus(env.row_bus(info.iface, name) or {
		return l.fail('uds.functional: ${err}')
	}, info.iface, u32(fid), u32(fid), ext) or { return l.fail('uds.functional: ${err}') })
	defer {
		fch.close()
	}
	replies := uds.functional(mut fch, mut tap, targets, req, if window > 0 { window } else { 1000 }) or {
		return l.fail(err.msg())
	}
	push_functional_replies(l, replies)
	return 1
}

// uds_functional_doip is uds.functional on a DoIP channel: the request goes out on the channel's
// one connection with the functional address as its TARGET, and the entity that connection is
// routed to answers from its own address — one TCP connection is one entity, so exactly one
// handle, and one reply. Same outcomes as the CAN form (uds.functional_addressed).
fn (mut env Env) uds_functional_doip(l lua.State, name string, fa i64, req []u8, window int) int {
	if fa < 0 || fa > 0xFFFF {
		return l.fail('uds.functional("${name}"): ${fa} is not a DoIP logical address')
	}
	if l.nargs() != 5 {
		return l.fail('uds.functional("${name}"): a DoIP channel is one connection to one entity — pass its one uds.open connection')
	}
	mut c, _ := env.conn_arg(l, 5) or { return l.fail('uds.functional: ${err}') }
	if c.chan != name || c.ch !is doip.DoipClient {
		return l.fail('uds.functional("${name}"): a connection opened on "${c.chan}" is not this DoIP channel')
	}
	mut via := uds.AddressedSend(c.ch as doip.DoipClient)
	r := uds.functional_addressed(mut c.cli, mut via, u32(fa), req, if window > 0 {
		window
	} else {
		1000
	}) or { return l.fail(err.msg()) }
	push_functional_replies(l, [r])
	return 1
}

// push_functional_replies is the reply array both forms return, one table per target.
fn push_functional_replies(l lua.State, replies []uds.FunctionalReply) {
	l.new_table()
	for i, r in replies {
		l.new_table()
		l.set_str('outcome', r.outcome.str())
		l.set_str('resp', r.resp.bytestr())
		l.set_int('nrc', r.nrc)
		l.set_bool('pended', r.pended)
		if r.err != '' {
			l.set_str('err', r.err)
		}
		l.set_index(i + 1)
	}
}

// l_e2e_p01_crc(frame, data_id, crc_pos, counter_pos, mode): AUTOSAR E2E Profile 1's CRC for a
// frame as it stands (sim.p01_frame_crc, what the simulation stamps with).
fn l_e2e_p01_crc(l lua.State) i32 {
	data := l.arg_bytes(1)
	id := l.arg_int_exact(2) or { return l.fail('data_id is not an integer') }
	crc_pos := l.arg_int_exact(3) or { return l.fail('crc_pos is not an integer') }
	ctr_pos := l.arg_int_exact(4) or { return l.fail('counter_pos is not an integer') }
	crc := sim.p01_frame_crc(data, id, crc_pos, ctr_pos, l.arg_str(5)) or { return l.fail(err.msg()) }
	l.push_int(crc)
	return 1
}

// l_e2e_p01_protect(frame, data_id, crc_pos, counter_pos, counter, mode): the frame with the
// counter written and the Profile 1 CRC stamped (sim.p01_protect).
fn l_e2e_p01_protect(l lua.State) i32 {
	data := l.arg_bytes(1)
	id := l.arg_int_exact(2) or { return l.fail('data_id is not an integer') }
	crc_pos := l.arg_int_exact(3) or { return l.fail('crc_pos is not an integer') }
	ctr_pos := l.arg_int_exact(4) or { return l.fail('counter_pos is not an integer') }
	counter := l.arg_int_exact(5) or { return l.fail('counter is not an integer') }
	out := sim.p01_protect(data, id, crc_pos, ctr_pos, counter, l.arg_str(6)) or {
		return l.fail(err.msg())
	}
	l.push_bytes(out)
	return 1
}

// l_e2e_p05_crc(frame, data_id, offset): AUTOSAR E2E Profile 5's CRC for a frame as it stands
// (sim.p05_frame_crc, what the simulation stamps with).
fn l_e2e_p05_crc(l lua.State) i32 {
	data := l.arg_bytes(1)
	id := l.arg_int_exact(2) or { return l.fail('data_id is not an integer') }
	offset := l.arg_int_exact(3) or { return l.fail('offset is not an integer') }
	crc := sim.p05_frame_crc(data, id, offset) or { return l.fail(err.msg()) }
	l.push_int(crc)
	return 1
}

// l_e2e_p05_protect(frame, data_id, counter, offset): the frame with the counter written and the
// Profile 5 CRC stamped (sim.p05_protect).
fn l_e2e_p05_protect(l lua.State) i32 {
	data := l.arg_bytes(1)
	id := l.arg_int_exact(2) or { return l.fail('data_id is not an integer') }
	counter := l.arg_int_exact(3) or { return l.fail('counter is not an integer') }
	offset := l.arg_int_exact(4) or { return l.fail('offset is not an integer') }
	out := sim.p05_protect(data, id, counter, offset) or { return l.fail(err.msg()) }
	l.push_bytes(out)
	return 1
}

fn l_uds_raw_suppressed(l lua.State) i32 {
	mut env := env_of(l)
	mut c, _ := env.conn_arg(l, 1) or { return l.fail('diag:raw_suppressed: ${err}') }
	answered := c.cli.raw_suppressed(l.arg_bytes(2)) or { return l.fail(err.msg()) }
	l.push_bool(answered)
	return 1
}

// push_dtc_report leaves an array of DTC records on the Lua stack: each a table of its `code`,
// display `name` (U0121-00), `status` byte, the report's `availability` mask, and one boolean per
// ISO 14229-1 status bit the server supports, named as uds.dtc_status_bits names them — a bit
// outside the availability mask is absent (nil), since the server says nothing about it.
fn push_dtc_report(l lua.State, r uds.DtcReport) {
	l.new_table()
	for i, rec in r.records {
		l.new_table()
		push_dtc_head(l, rec, r.availability)
		l.set_int('availability', r.availability)
		l.set_index(i + 1)
	}
}

fn l_uds_dtcs(l lua.State) i32 {
	mut env := env_of(l)
	mut c, _ := env.conn_arg(l, 1) or { return l.fail('diag:dtcs: ${err}') }
	mask := byte_arg(l, 2, 'the status mask') or { return l.fail('diag:dtcs: ${err}') }
	r := c.cli.dtcs(mask) or { return l.fail(err.msg()) }
	push_dtc_report(l, r)
	return 1
}

fn l_uds_supported_dtcs(l lua.State) i32 {
	mut env := env_of(l)
	mut c, _ := env.conn_arg(l, 1) or { return l.fail('diag:supported_dtcs: ${err}') }
	r := c.cli.supported_dtcs() or { return l.fail(err.msg()) }
	push_dtc_report(l, r)
	return 1
}

// push_dtc_head sets a DTC's identity and status on the table on top: code, name, status, and a
// boolean per ISO status bit the server supports (`avail`; 0xFF for a 0x19 04 / 06 answer, which
// carries no availability mask).
fn push_dtc_head(l lua.State, rec uds.DtcRecord, avail u8) {
	l.set_int('code', rec.code)
	l.set_str('name', rec.name())
	l.set_int('status', rec.status)
	for bit in uds.dtc_status_bits {
		if avail & bit.mask != 0 {
			l.set_bool(bit.name, rec.status & bit.mask != 0)
		}
	}
}

// l_uds_snapshot_ids (0x19 03): an array of {code, name, record}.
fn l_uds_snapshot_ids(l lua.State) i32 {
	mut env := env_of(l)
	mut c, _ := env.conn_arg(l, 1) or { return l.fail('diag:snapshot_ids: ${err}') }
	ids := c.cli.snapshot_ids() or { return l.fail(err.msg()) }
	l.new_table()
	for i, s in ids {
		l.new_table()
		l.set_int('code', s.code)
		l.set_str('name', s.name())
		l.set_int('record', s.record)
		l.set_index(i + 1)
	}
	return 1
}

// dtc_args: the DTC code and the record number of a 0x19 04 / 06 call (args 2 and 3).
fn dtc_args(l lua.State) !(u32, u8) {
	code := id_arg(l, 2, 'the DTC', 0, 0xFF_FFFF)!
	return u32(code), byte_arg(l, 3, 'the record number')!
}

// l_uds_snapshot (0x19 04): the DTC's identity and status, and `records`, an array of
// {number, dids = array of {id, data}}.
fn l_uds_snapshot(l lua.State) i32 {
	mut env := env_of(l)
	mut c, _ := env.conn_arg(l, 1) or { return l.fail('diag:snapshot: ${err}') }
	code, rec := dtc_args(l) or { return l.fail('diag:snapshot: ${err}') }
	s := c.cli.snapshot(code, rec) or { return l.fail(err.msg()) }
	l.new_table()
	push_dtc_head(l, s.dtc, 0xFF)
	l.new_table()
	for i, r in s.records {
		l.new_table()
		l.set_int('number', r.number)
		l.new_table()
		for k, d in r.dids {
			l.new_table()
			l.set_int('id', d.id)
			l.set_str('data', d.data.bytestr())
			l.set_index(k + 1)
		}
		l.set_field('dids')
		l.set_index(i + 1)
	}
	l.set_field('records')
	return 1
}

// l_uds_extended (0x19 06): the DTC's identity and status, `records` keyed by record number (the
// bytes), and blobly_emb's counters by name where the answer carries them — occurrence (0x01),
// aging (0x02), failed_cycles (0x03).
fn l_uds_extended(l lua.State) i32 {
	mut env := env_of(l)
	mut c, _ := env.conn_arg(l, 1) or { return l.fail('diag:extended: ${err}') }
	code, rec := dtc_args(l) or { return l.fail('diag:extended: ${err}') }
	e := c.cli.extended(code, rec) or { return l.fail(err.msg()) }
	l.new_table()
	push_dtc_head(l, e.dtc, 0xFF)
	for r in e.records {
		match r.number {
			0x01 { l.set_int('occurrence', i64(r.value())) }
			0x02 { l.set_int('aging', i64(r.value())) }
			0x03 { l.set_int('failed_cycles', i64(r.value())) }
			else {}
		}
	}
	l.new_table()
	for r in e.records {
		l.push_str(r.data.bytestr())
		l.set_index(r.number)
	}
	l.set_field('records')
	return 1
}

// l_uds_did_size states a snapshot DID's size (args: handle, DID, bytes).
fn l_uds_did_size(l lua.State) i32 {
	mut env := env_of(l)
	mut c, _ := env.conn_arg(l, 1) or { return l.fail('diag:did_size: ${err}') }
	id := did_id_arg(l, 2) or { return l.fail('diag:did_size: ${err}') }
	n := int_arg(l, 3, 'the size', 0, max_i32) or { return l.fail('diag:did_size: ${err}') }
	if why := udsconn.did_size_refusal(n, c.ch is doip.DoipClient) {
		return l.fail('diag:did_size: ${why}')
	}
	c.cli.set_did_size(id, int(n))
	return 0
}

// l_uds_ext_size states an extended data record's size (args: handle, record number, bytes).
fn l_uds_ext_size(l lua.State) i32 {
	mut env := env_of(l)
	mut c, _ := env.conn_arg(l, 1) or { return l.fail('diag:ext_record_size: ${err}') }
	rec := byte_arg(l, 2, 'the record number') or { return l.fail('diag:ext_record_size: ${err}') }
	n := int_arg(l, 3, 'the size', 0, max_i32) or { return l.fail('diag:ext_record_size: ${err}') }
	if why := udsconn.ext_size_refusal(n, c.ch is doip.DoipClient) {
		return l.fail('diag:ext_record_size: ${why}')
	}
	c.cli.set_ext_record_size(rec, int(n))
	return 0
}

// l_uds_dtc_code: a DTC display name (`U0121-00`, `U0121`, any case) as its 24-bit code, or nil
fn l_uds_dtc_code(l lua.State) i32 {
	code := uds.dtc_code(l.arg_str(1)) or {
		l.push_nil()
		return 1
	}
	l.push_int(code)
	return 1
}

fn l_uds_dtc_count(l lua.State) i32 {
	mut env := env_of(l)
	mut c, _ := env.conn_arg(l, 1) or { return l.fail('diag:dtc_count: ${err}') }
	mask := byte_arg(l, 2, 'the status mask') or { return l.fail('diag:dtc_count: ${err}') }
	n := c.cli.dtc_count(mask) or { return l.fail(err.msg()) }
	l.push_int(n.count)
	return 1
}

fn l_uds_write_did(l lua.State) i32 {
	mut env := env_of(l)
	mut c, _ := env.conn_arg(l, 1) or { return l.fail('diag:write_did: ${err}') }
	did := did_id_arg(l, 2) or { return l.fail('diag:write_did: ${err}') }
	c.cli.write_data_by_identifier(did, l.arg_bytes(3)) or {
		return l.fail(err.msg())
	}
	return 0
}

// l_uds_sec_seed: the seed, and whether it says the level is unlocked already (no key is sent)
fn l_uds_sec_seed(l lua.State) i32 {
	mut env := env_of(l)
	mut c, _ := env.conn_arg(l, 1) or { return l.fail('diag:security_access: ${err}') }
	level := byte_arg(l, 2, 'the level') or { return l.fail('diag:security_access: ${err}') }
	seed := c.cli.security_request_seed(level) or { return l.fail(err.msg()) }
	l.push_bytes(seed)
	l.push_bool(uds.already_unlocked(seed))
	return 2
}

fn l_uds_sec_key(l lua.State) i32 {
	mut env := env_of(l)
	mut c, _ := env.conn_arg(l, 1) or { return l.fail('diag:security_access: ${err}') }
	level := byte_arg(l, 2, 'the level') or { return l.fail('diag:security_access: ${err}') }
	c.cli.security_send_key(level, l.arg_bytes(3)) or { return l.fail(err.msg()) }
	return 0
}

fn l_uds_read_dtc(l lua.State) i32 {
	mut env := env_of(l)
	mut c, _ := env.conn_arg(l, 1) or { return l.fail('diag:read_dtcs: ${err}') }
	mask := byte_arg(l, 2, 'the status mask') or { return l.fail('diag:read_dtcs: ${err}') }
	dtcs := c.cli.read_dtc_by_status_mask(mask) or { return l.fail(err.msg()) }
	l.push_bytes(dtcs)
	return 1
}

// __now_ms() -> now_ms() in WHOLE milliseconds, for the prelude's expect/run/timers: the budgets
// they compute reach recv as integers, and a fractional one would be read as 0, a busy poll
fn l_now_ms(l lua.State) i32 {
	l.push_int(i64(time.sys_mono_now() / 1_000_000))
	return 1
}

// now_ms() -> the host's monotonic clock in milliseconds, the clock of a received frame's t_ms
fn l_clock_ms(l lua.State) i32 {
	l.push_num(clock_ms(i64(time.sys_mono_now())))
	return 1
}

// clock_ms is a host monotonic time in nanoseconds as the milliseconds a script sees
fn clock_ms(ns i64) f64 {
	return f64(ns) / 1_000_000.0
}

// push_received pushes what a received frame carries after its id, ext and data: fd, brs, esi,
// rtr and t_ms, when it was received (`t_ns`, its transport.received_now)
fn push_received(l lua.State, f transport.CanFrame, t_ns i64) {
	l.push_bool(f.fd)
	l.push_bool(f.brs)
	l.push_bool(f.esi)
	l.push_bool(f.rtr)
	l.push_num(clock_ms(t_ns))
}

fn l_bus_send(l lua.State) i32 {
	mut env := env_of(l)
	name := l.arg_str(1)
	mut bus := env.bus_for(name) or { return l.fail(err.msg()) }
	// `format =` states the frame's format (#203); absent, the wire's declaration decides.
	ff := transport.parse_frame_format(l.arg_str(5)) or { return l.fail(err.msg()) }
	frame := ff.stamp(transport.CanFrame{
		id:       can_id_arg(l, 2) or { return l.fail('bus.send: ${err}') }
		extended: l.arg_bool(3)
		data:     l.arg_bytes(4)
	}) or { return l.fail('${name}: ${err}') }
	bus.send(frame) or { return l.fail('send failed on ${name}: ${err}') }
	return 0
}

// __bus_send_message(channel, message, data, format, timeout_ms): message's encoded `data` sent as
// bus.send sends a frame — or, a J1939 message past eight bytes going out classic, as its BAM or
// to one node its RTS/CTS connection, each answer waited for timeout_ms (0: T3)
// (j1939.send_message_within), the call returning once its last frame is out or the node has
// acknowledged it, or at the run's deadline.
fn l_bus_send_message(l lua.State) i32 {
	mut env := env_of(l)
	name := l.arg_str(1)
	ci := env.find_chan(name) or { return l.fail(err.msg()) }
	msg := env.chans[ci].db.message_named(l.arg_str(2)) or {
		return l.fail('unknown message "${l.arg_str(2)}"')
	}
	bus := env.bus_for(name) or { return l.fail(err.msg()) }
	ff := transport.parse_frame_format(l.arg_str(4)) or { return l.fail(err.msg()) }
	frame := j1939.stated(ff, transport.CanFrame{
		id:       msg.id
		extended: msg.ext
		data:     l.arg_bytes(3)
	}, msg.j1939) or { return l.fail('${name}: ${err}') }
	mut b := transport.Bus(bus)
	answer_ms := int(l.arg_int(5))
	j1939.send_message_within(mut b, frame, msg.j1939, answer_ms, env.at_deadline) or {
		if err is j1939.ConnError && env.expired() {
			return timeout_at(l)
		}
		return l.fail('send failed on ${name}: ${err}')
	}
	return 0
}

fn l_bus_recv(l lua.State) i32 {
	mut env := env_of(l)
	name := l.arg_str(1)
	mut bus := env.bus_for(name) or { return l.fail(err.msg()) }
	frame := bus.recv(int(env.bounded(ms_up(l, 2)))) or {
		if env.expired() {
			return timeout_at(l) // the wait was cut
		}
		if err.msg() == 'timeout' {
			env.read_idle(name)
		}
		l.push_nil()
		return 1
	}
	t_ns := transport.received_now(frame)
	env.frame_read(name, frame, t_ns)
	l.push_int(frame.id)
	l.push_bool(frame.extended)
	l.push_bytes(frame.data)
	push_received(l, frame, t_ns)
	push_e2e(l, env.e2e_verdict(name, frame))
	return 10
}

fn l_msg_template(l lua.State) i32 {
	mut env := env_of(l)
	ci := env.find_chan(l.arg_str(1)) or { return l.fail(err.msg()) }
	msg := env.chans[ci].db.message_named(l.arg_str(2)) or {
		return l.fail('unknown message "${l.arg_str(2)}"')
	}
	l.push_int(msg.id)
	l.push_bool(msg.ext)
	l.push_bytes(msg.template())
	// the format its database states, which a send takes unless it states its own (#607)
	l.push_str(transport.frame_format_names[int(project.declared_format(msg))])
	return 4
}

// l_msg_fill is __msg_fill(channel, name, data): the payload with the bits no signal covers at the
// fill the message is sent with on the channel (candb.Message.fill_unused)
fn l_msg_fill(l lua.State) i32 {
	mut env := env_of(l)
	ci := env.find_chan(l.arg_str(1)) or { return l.fail(err.msg()) }
	db := env.chans[ci].db
	msg := db.message_named(l.arg_str(2)) or { return l.fail('unknown message "${l.arg_str(2)}"') }
	mut data := l.arg_bytes(3)
	db.filled(msg).fill_unused(mut data)
	l.push_bytes(data)
	return 1
}

fn l_encode_signal(l lua.State) i32 {
	mut env := env_of(l)
	ci := env.find_chan(l.arg_str(1)) or { return l.fail(err.msg()) }
	msg := env.chans[ci].db.message_named(l.arg_str(2)) or {
		return l.fail('unknown message "${l.arg_str(2)}"')
	}
	sig := msg.signal_named(l.arg_str(3)) or {
		return l.fail('unknown signal "${l.arg_str(3)}" in ${l.arg_str(2)}')
	}
	mut data := l.arg_bytes(5)
	if l.arg_is_string(4) && !sig.is_scalar() {
		// a string is a byte signal's bytes in payload order; a number's signal reads one as before
		sig.set_bytes(mut data, l.arg_bytes(4)) or { return l.fail(err.msg()) }
		l.push_bytes(data)
		return 1
	}
	why := sig.scalar_refusal()
	if why != '' {
		return l.fail(why)
	}
	sig.encode(mut data, l.arg_num(4))
	l.push_bytes(data)
	return 1
}

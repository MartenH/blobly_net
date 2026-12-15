// cmd/libblobly — the engine as a SHARED LIBRARY with a C ABI, for a host that is not V: a
// Python package through ctypes is the one it exists for (65 µs reactions measured in-process,
// against 950 µs over loopback TCP). The ABI is bb.h, the ONE statement of it, compiled in here
// and read by every host; this file is the thin V side of each call and holds no rule of its own.
//
//   v -enable-globals -cflags -O2 -shared -o build/libblobly.so cmd/libblobly
//   (scripts/build_libblobly.sh)
//
// Over the merged blobly.headless (load / start / stop), blobly.transport (a bus handle of the
// host's own), blobly.candb (the run's row databases: encode and decode through the functions
// the Lua prelude's bus.send_message and decode use) and blobly.uds (a UDS client on a CAN row,
// opened by blobly.udsconn as the Lua uds.open is: uds.v).
//
// EVERY INTEGER AT THE BOUNDARY IS i32. V3's `int` is 64 bits and C's is 32: an export taking
// `int` reads a C caller's -1 as 4294967295 (local codex review, measured), so bb.h's `int` is
// spelled `i32` here and nowhere else.
//
// Strings handed to the host are V strings' bytes: kept in globals so the collector keeps them,
// and valid until the next call that replaces them (bb.h says so) — except the error text, which
// is a per-thread C buffer (host.h), so a worker's call cannot overwrite the driver thread's.
module main

#flag -DBB_FROM_V
#include "@VMODROOT/cmd/libblobly/bb.h"
#include "@VMODROOT/cmd/libblobly/host.h"

import sync
import sync.stdatomic
import time
import v.vmod
import blobly.candb
import blobly.headless
import blobly.player
import blobly.project
import blobly.transport

// per-thread error text and attached flag (host.h)
fn C.bb_err_set(&char)
fn C.bb_err_get() &char
fn C.bb_attached() i32
fn C.bb_set_attached(i32)
fn C.bb_nrc_set(i32)
fn C.bb_nrc_get() i32
fn C.bb_routing_set(i32, i32)
fn C.bb_routing_get() i32
fn C.bb_routing_tester_get() i32

// a generator and a value source, for the generator calls (gen.v)
pub struct C.bb_generator {
pub mut:
	id       u32
	ext      u8
	running  u8
	sendable u8
	applied  u8
	cycle_ms i32
	skipped  i32
	sent     i64
}

pub struct C.bb_wave {
pub mut:
	kind      &char
	value     f64
	offset    f64
	amplitude f64
	freq      f64
	phase     f64
	min       f64
	max       f64
	period    f64
	start     f64
	step      f64
	modulo    f64
	count     f64
	base      f64
}

pub struct C.bb_gen_signal {
pub mut:
	value   f64
	sourced u8
	reads   u16
	source  C.bb_wave
}

pub struct C.bb_frame {
pub mut:
	id   u32
	len  u8
	ext  u8
	fd   u8
	brs  u8
	rtr  u8
	esi  u8
	data   [64]u8
	e2e    u8
	format u8
	t_ns   i64
}

pub struct C.bb_message {
pub mut:
	id      u32
	ext     u8
	j1939   u8
	format         u8
	dlc            i32
	signals        i32
	cycle_ms       i32
	cycle_fast_ms  i32
	repetitions    i32
	delay_ms       i32
	start_delay_ms i32
	send_type      u8
}

pub struct C.bb_signal {
pub mut:
	start_bit   i32
	length      i32
	big_endian  u8
	is_signed   u8
	multiplexor u8
	multiplexed u8
	mux_value   i32
	labels      i32
	kind        u8
	factor      f64
	offset      f64
	minimum     f64
	maximum     f64
	start_raw   u64
	start       f64
	has_start   u8
	send_type   u8
	send_repeats  u8
	sends_message u8
}

// bb.h's interface and Vector rows (ifaces.v)
pub struct C.bb_iface {
pub mut:
	fd         i32
	bitrate    i32
	is_virtual u8
}

pub struct C.bb_vector_hw {
pub mut:
	hw_type     i32
	hw_index    i32
	hw_channel  i32
	serial      u32
	bitrate     u32
	app         i32
	owner_known u8
	can         u8
	fd_iso      u8
	fd_bosch    u8
	on_bus      u8
}

// bb.h's UDS structs, used by uds.v but declared here: in a file without the #include, V emits a
// definition of its own, which the header's then redefines
pub struct C.bb_uds_target {
pub mut:
	tx  u32
	rx  u32
	ext u8
}

pub struct C.bb_uds_exchange {
pub mut:
	sent        u8
	negative    u8
	nrc         u8
	pending     i32
	rtt_us      i64
	pending_us  i64
	request_len i32
	answer_len  i32
}

pub struct C.bb_dtc {
pub mut:
	code         u32
	status       u8
	availability u8
}

pub struct C.bb_counters {
pub mut:
	occurrences   u64
	aging         u64
	failed_cycles u64
	has           u8
}

pub struct C.bb_functional_reply {
pub mut:
	outcome    i32
	nrc        u8
	pended     u8
	answer_len i32
}

pub struct C.bb_doip_announcement {
pub mut:
	vin             [18]u8
	logical_address u16
	eid             [6]u8
	gid             [6]u8
	source          [96]u8
}

pub struct C.bb_someip_out {
pub mut:
	service     u16
	method      u16
	msg_type    i32
	iface       i32
	client      i32
	session     i32
	payload     &u8
	payload_len i32
}

pub struct C.bb_someip_msg {
pub mut:
	service     u16
	method      u16
	client      u16
	session     u16
	iface       u8
	msg_type    u8
	return_code u8
	protocol    u8
	payload_len i32
	at_ms       i64
	from        [64]u8
}

pub struct C.bb_flash_opts {
pub mut:
	base       u32
	sw_version u32
	auth       i32
	seed       &char
	seed_file  &char
	quiet      i32
	note       voidptr
	progress   voidptr
	ctx        voidptr
}

pub struct C.bb_flash_report {
pub mut:
	bytes              i32
	blocks             i32
	wrapped            u8
	reset_acknowledged u8
	auth               i32
}

pub struct C.bb_boot_report {
pub mut:
	authenticated u8
	verified      u8
	erases        i32
	blocks        i32
	bytes         i32
	checks        i32
	resets        i32
}

// bus metrics (metrics.v)
pub struct C.bb_busload {
pub mut:
	percent f64
	average f64
	bits    f64
	frames  u64
	nominal i32
}

pub struct C.bb_diagnostics {
pub mut:
	dropped       u64
	bus_errors    u64
	decode_errors u64
}

// the system model's (nodes.v)
pub struct C.bb_node {
pub mut:
	dids          i32
	faults        i32
	targets       i32
	described     u8
	server        u8
	reference_key u8
	authenticates u8
}

pub struct C.bb_reach {
pub mut:
	row  i32
	doip u8
	ext  u8
	tx   u32
	rx   u32
}

pub struct C.bb_did {
pub mut:
	id             u16
	kind           i32
	size           i32
	parts          i32
	by_label       u8
	read_gated     u8
	read_sessions  i32
	read_level     i32
	writable       u8
	write_sessions i32
	write_level    i32
}

pub struct C.bb_write_needs {
pub mut:
	session u8
	level   u8
}

pub struct C.bb_routine {
pub mut:
	id           u16
	control      u8
	gated        u8
	sessions     i32
	level        i32
	option_size  i32
	option_parts i32
	answer_size  i32
	answer_parts i32
}

// a UDS handle's timing (udstiming.v)
pub struct C.bb_uds_timing {
pub mut:
	timeout_ms        i32
	p2_star_ms        i32
	margin_ms         i32
	pending_budget_ms i32
}

// bb.h's replay and recording structs (replay.v)
pub struct C.bb_replay_opts {
pub mut:
	source  &char
	speed   f64
	loop    i32
	paused  i32
	exclude &char
	bus     &char
}

pub struct C.bb_replay_info {
pub mut:
	state      i32
	loop       u8
	ended      u8
	passes     i32
	position_s f64
	duration_s f64
	speed      f64
	sent       i64
	failed     i64
}

pub struct C.bb_record_report {
pub mut:
	frames  i64
	ours    i64
	theirs  i64
	missed  i64
	dropped i64
}

// background senders and the keep-alive (cyclic.v, keepalive.v)
pub struct C.bb_cyclic_info {
pub mut:
	sent      u64
	failed    u64
	period_ms i32
	running   u8
}

pub struct C.bb_keep_alive {
pub mut:
	period_ms i32
	sent      u64
	failures  u64
	running   u8
}

// J1939 on a row's frames (j1939.v)
pub struct C.bb_j1939_message {
pub mut:
	pgn        u32
	sa         u8
	da         u8
	priority   u8
	bam        u8
	len        i32
	message    i32
	t_start_ns i64
	t_end_ns   i64
	data       [1785]u8
	note       [256]char
}

// a message's payload of any length up to a J1939 transport-protocol message (message.v)
pub struct C.bb_payload {
pub mut:
	id     u32
	ext    u8
	format u8
	len    u16
	data   [1785]u8
}

pub struct C.bb_j1939_fault {
pub mut:
	kind      i32
	sa        u8
	da        u8
	announced u8
	pgn       u32
	detail    [256]char
	text      [256]char
}

pub struct C.bb_j1939_address {
pub mut:
	sa                        u8
	name                      u64
	identity                  u32
	manufacturer              u16
	ecu_instance              u8
	function_instance         u8
	function                  u8
	vehicle_system            u8
	vehicle_system_instance   u8
	industry_group            u8
	arbitrary_address_capable u8
	t_ns                      i64
}

// Network management on a row's frames (nm.v)
pub struct C.bb_nm_view {
pub mut:
	state           i32
	nodes           i32
	keepers         i32
	woke            i32
	woke_active     u8
	heard           u8
	timeout_default u8
	timeout_ms      i32
	source          i32
	t_ns            i64
	woke_ns         i64
	last_ns         i64
	frames          u64
	malformed       u64
	dropped         u64
	origin          [256]char
	frames_text     [256]char
	last_error      [256]char
}

pub struct C.bb_nm_node {
pub mut:
	name             [256]char
	id               u32
	ext              u8
	has_id           u8
	nid              i32
	missing          u8
	unknown          u8
	live             u8
	keeper           i32
	repeater         u8
	cbv              u8
	has_pn           u8
	has_cbv          u8
	pn               u64
	count            u64
	last_ns          i64
	cadence_ms       f64
	last_interval_ms f64
}

// LIN (lin.v)
pub struct C.bb_lin_bus {
pub mut:
	role i32
	baud i32
}

pub struct C.bb_lin_frame {
pub mut:
	id       u8
	pid      u8
	len      u8
	checksum u8
	data     [8]u8
	model    i32
	errs     u32
	event    i32
	origin   i32
	t_ns     i64
}

pub struct C.bb_lin_signal {
pub mut:
	raw          u64
	physical     f64
	has_physical u8
	is_array     u8
	bytes        i32
}

pub struct C.bb_lin_status {
pub mut:
	role          i32
	state         i32
	frames        i32
	notes         i32
	load          f64
	dropped       u64
	sched_sent    u64
	sched_failed  u64
	sched_late    u64
	sched_running u8
}

pub struct C.bb_lin_id {
pub mut:
	id         u8
	count      u64
	errors     u64
	cadence_ms f64
}

// the library calls itself what v.mod says, as the app does (cmd/blobly_net/version.v)
const lib_version = (vmod.decode(@VMOD_FILE) or { panic('v.mod unparsable: ${err}') }).version

// the codes as bb.h defines them: read from the header, never restated, so the two cannot drift
const bb_ok = i32(0)
const bb_err = i32(C.BB_ERR)
const bb_err_handle = i32(C.BB_ERR_HANDLE)
const bb_err_state = i32(C.BB_ERR_STATE)
const bb_none = i32(C.BB_NONE)
const bb_spent = i32(C.BB_SPENT)
const bb_releasing = i32(C.BB_RELEASING)

// how long one bus call inside bb_bus_recv waits before it looks at the handle's `closing` again:
// bounds how long a close waits for a receive on another thread
const recv_slice_ms = 20

// Halt is what the closures a handle keeps ask: whether its close (`closing`) or a cancel of the
// call in progress (`cancel`) has begun. Apart from the handle, because V keeps what a closure
// captures for as long as the process runs: a closure capturing the handle, or a pointer into it,
// keeps every closed handle and all it holds (an inproc queue backed up to 8192 frames is ~1.5 MB).
@[heap]
struct Halt {
mut:
	closing i64
	cancel  i64
}

// BusHandle is one bus the host opened. The table is keyed by an index that is never reused
// (`bb_next`), and a closed handle is DELETED from it and reachable from nothing else (its
// closures capture its `halt` alone), so its bus — an inproc queue grows to 8192 frames — is the
// collector's again; held, 3000 open/close churns peaked at 2.4 GB and 73 s, let go 35 MB and 1.6 s.
// The table is under `bb_mu`, since a handle's thread may be an attached one of its own while the
// driver thread opens and closes others (bb.h: one thread per handle, and a close from another);
// the bus is used outside the lock, COUNTED (`users`), and closed only once nobody is inside it: a
// SocketCAN read blocked in recvmsg is not woken by a close from another thread, and a closed
// fd's number may be the next socket's (the served-connection double close on #477).
@[heap]
struct BusHandle {
mut:
	bus &transport.MeteredBus // counts its load (metrics.v)
	// `bus` as a transport.Bus, for transport.recv_sliced: converted once at open, since the
	// conversion allocates and a receive is made per frame
	rd    transport.Bus
	users i64 // calls inside `bus` now
	// `closing`: bb_bus_close has begun, a receive in progress ends at its next slice; `cancel`:
	// bb_message_cancel, the bb_message_send in progress ends between its frames
	halt &Halt = &Halt{}
	// asks `halt.closing`, for transport.recv_sliced: built once at open, not per receive
	stop fn () bool = unsafe { nil }
	// asks `halt`'s both, for bb_message_send's BAM: built once at open, not per send
	send_stop fn () bool = unsafe { nil }
	// the row bb_e2e_attach bound its frames' E2E verdicts to (e2e.v)
	judge E2eJudge
	// the J1939 listener bb_j1939_attach bound to the handle's frames (j1939.v)
	j1939 J1939Tap
	// the NM listener bb_nm_attach bound to the handle's frames (nm.v)
	nm NmTap
	// the address it was opened on, and the row bb_framing_attach bound its sends to ('' none):
	// a frame stating no format goes out in that row's (framing.v)
	iface string
	row   string
}

__global (
	bb_mu       sync.Mutex
	bb_proj     project.Project
	bb_path     string
	bb_loaded   bool
	bb_run      &headless.Run = unsafe { nil }
	bb_names    []string // the C strings bb_channel_* handed out, kept alive here
	bb_notes    []string // the last load's notes, or a strict load's refusals, for bb_note
	bb_rows     []project.Channel // the enabled rows they name, for bb_channel_kind / _health_source
	bb_handles  map[int]&BusHandle
	bb_next     int
	// the run's row databases, aligned with bb_rows, under bb_mu: a database call may come from
	// any thread, so a stop on the driver's replaces the array rather than writing into it
	bb_dbs      []candb.Database
	bb_dbs_live bool
	// the run's rows as it has them (a hosted DoIP row on its moved port), under bb_mu beside
	// bb_dbs, for the calls that may come from any thread (doip.v)
	bb_run_rows []project.Channel
	// which run is started, under bb_mu: a UDS handle names the run it was opened in (uds.v), so
	// a functional request cannot take a handle of an earlier run for one of this run's rows
	bb_run_gen u64
)

fn fail(code i32, msg string) i32 {
	C.bb_err_set(&char(msg.str))
	return code
}

fn ok() i32 {
	C.bb_err_set(c'')
	return bb_ok
}

fn cstr(s string) &char {
	return &char(s.str)
}

@[export: 'bb_version']
pub fn bb_version() &char {
	ok()
	return cstr(lib_version)
}

// bb_now_ns is the host's monotonic clock (time.sys_mono_now), the clock of a received frame's t_ns
@[export: 'bb_now_ns']
pub fn bb_now_ns() i64 {
	ok()
	return i64(time.sys_mono_now())
}

// bb_init: the V runtime (collector, globals) came up in the library's constructor when it was
// loaded, before any call; measured from a C host and a ctypes host (cmd/libblobly/smoke.*).
// Here so a host-side requirement has a place without changing the ABI.
@[export: 'bb_init']
pub fn bb_init() i32 {
	// a replay paces itself by sleeps below a millisecond: on Windows they need the 1 ms period
	player.raise_timer_resolution()
	// a CAN bridge on the LAN dials in to the listener BLOBLY_BRIDGE_LISTEN asks for (#587)
	transport.bridge_listen_configured() or { return fail(bb_err, err.msg()) }
	return ok()
}

// Boehm's registration of a thread it did not create (host.h). The stack base is a one-field
// struct of our own because V declares C.GC_stack_base only where the Boehm collector is compiled
// in (vlib/builtin/builtin_d_gcboehm.c.v), and check_cmds.sh's cross `-os windows -check` is not
// such a build.
struct C.bb_stack_base {
mut:
	mem_base voidptr
}

fn C.GC_get_stack_base(voidptr) i32
fn C.GC_register_my_thread(voidptr) i32
fn C.GC_unregister_my_thread() i32

// bb_thread_attach: a thread the HOST created tells the collector about itself before its first
// call. Every V thread is born registered; a host's is not, and the first collection an
// allocation on it triggers is Boehm's `Collecting from unknown thread` abort — measured, from a
// C pthread and from a Python thread (cmd/libblobly/smoke.*). Registering a registered thread
// (the loading one, or twice) is GC_DUPLICATE: harmless, ok here, and NOT this call's to detach.
// The messages are literals: this thread is not registered yet, so nothing may allocate on it.
@[export: 'bb_thread_attach']
pub fn bb_thread_attach() i32 {
	mut sb := C.bb_stack_base{}
	if C.GC_get_stack_base(&sb) != 0 {
		return fail(bb_err, 'thread_attach: the collector cannot find this stack')
	}
	rc := C.GC_register_my_thread(&sb)
	if rc == 0 {
		C.bb_set_attached(1)
	} else if rc != 1 {
		return fail(bb_err, 'thread_attach: the collector refused this thread')
	}
	return ok()
}

// bb_thread_detach: the attached thread is about to end; the collector stops scanning its stack.
// Only a thread THIS library attached: GC_unregister_my_thread would delete the loading thread's
// record as readily (measured: a core dump on the next call).
@[export: 'bb_thread_detach']
pub fn bb_thread_detach() i32 {
	if C.bb_attached() == 0 {
		return fail(bb_err, 'thread_detach: this thread was not attached by bb_thread_attach')
	}
	C.GC_unregister_my_thread()
	C.bb_set_attached(0)
	return ok()
}

@[export: 'bb_last_error']
pub fn bb_last_error() &char {
	return C.bb_err_get()
}

@[export: 'bb_load']
pub fn bb_load(path &char) i32 {
	return bb_load_with(path, unsafe { nil })
}

// bb_load_with is bb_load with interface overrides, one NAME=IFACE a line (headless.Options.interfaces).
@[export: 'bb_load_with']
pub fn bb_load_with(path &char, interfaces &char) i32 {
	return bb_load_flags(path, interfaces, 0)
}

// bb_load_flags is bb_load_with with BB_LOAD_* flags: BB_LOAD_STRICT refuses what this build does
// not read (headless.Options.strict).
@[export: 'bb_load_flags']
pub fn bb_load_flags(path &char, interfaces &char, flags i32) i32 {
	bb_notes = []string{} // this load's, whether or not it is refused
	if flags & ~i32(C.BB_LOAD_STRICT) != 0 {
		return fail(bb_err, 'load: unknown flags 0x${flags:X}')
	}
	if isnil(path) {
		return fail(bb_err, 'load: no path')
	}
	overrides := if isnil(interfaces) {
		[]project.IfaceOverride{}
	} else {
		project.parse_iface_overrides(unsafe { cstring_to_vstring(interfaces) }) or {
			return fail(bb_err, 'load: ${err}')
		}
	}
	if !isnil(bb_run) {
		return fail(bb_err_state, 'a run is active; stop it before loading another project')
	}
	// a stopped run's loop still out sends under that run's policy, which the load would replace
	if !released() {
		return fail(bb_err_state, 'a previous run is still releasing its wires, under its own wire policy; wait until it has (bb_wait_released)')
	}
	p := unsafe { cstring_to_vstring(path) }
	proj := headless.load(p, headless.Options{
		interfaces: overrides
		strict:     flags & i32(C.BB_LOAD_STRICT) != 0
	}) or {
		if err is headless.StrictRefused {
			bb_notes = err.lines.clone()
		}
		return fail(bb_err, err.msg())
	}
	// a name, an interface or a SOME/IP group or its interface the host would receive cut at its
	// first NUL names another row, another bus (an inproc name is free text) or another interface
	for ch in proj.channels {
		if ch.enabled && (ch.name.contains_u8(0) || ch.iface_with_bitrate().contains_u8(0)
			|| ch.group.contains_u8(0) || ch.group_iface.contains_u8(0)) {
			return fail(bb_err, 'load: channel "${ch.name.replace('\0', '\\0')}" has a NUL in its name, interface, group or group interface, which a C string cannot carry')
		}
	}
	gens_nul_refusal(proj) or { return fail(bb_err, err.msg()) }
	// every send is checked against the published wire policy (listen-only, CAN-FD framing), so
	// it is the loaded project's from here: a handle opened before the load, before bb_start or
	// across a stop is policed by it
	project.apply_listen_only(proj.channels)
	bb_proj = proj
	bb_path = p
	bb_loaded = true
	bb_notes = proj.notes.clone()
	name_rows(proj.channels.filter(it.enabled))
	return ok()
}

// name_rows is the enabled rows and their names and interfaces, as C strings that outlive the
// call.
fn name_rows(rows []project.Channel) {
	bb_names = []string{}
	for ch in rows {
		bb_names << ch.name
		bb_names << ch.iface_with_bitrate()
	}
	bb_rows = rows.clone()
}

@[export: 'bb_start']
pub fn bb_start() i32 {
	if !bb_loaded {
		return fail(bb_err_state, 'no project loaded')
	}
	if !isnil(bb_run) {
		return fail(bb_err_state, 'already started; stop first')
	}
	if !replays_released() {
		return fail(bb_err_state, 'a previous run is still releasing its wires; wait until it has (bb_wait_released), then start')
	}
	r := headless.start(bb_proj, bb_path, headless.Options{}) or {
		// headless's own state refusal: with no run of ours, a previous run's loop is still out
		// past its stop's bound
		if err.msg() == headless.active_note {
			return fail(bb_err_state, 'a previous run is still releasing its wires; wait until it has (bb_wait_released), then start')
		}
		return fail(bb_err, err.msg())
	}
	bb_someip_sessions.reset() // a session goes out once per run
	// as the RUN has them: start moves a hosted DoIP row onto a port this process could bind, and
	// the address a host dials must be that one (self-review: the smoke printed 13400 while the
	// entity listened on 30342). The rows and their databases from one array, so a row's index
	// is its databases' by construction.
	name_rows(r.chans.map(it.cfg))
	bb_mu.lock()
	bb_run = r // written under bb_mu, which bb_wait_ready reads it under from any thread
	bb_dbs = r.chans.map(it.db)
	bb_run_rows = r.chans.map(it.cfg)
	fault_rows_publish(r.chans)
	gens_publish(r)
	sys_publish(r)
	j1939_publish(r)
	nm_publish(r)
	bb_dbs_live = true
	bb_run_gen++
	cyclic_retire(bb_run_gen)
	bb_mu.unlock()
	return ok()
}

@[export: 'bb_stop']
pub fn bb_stop() i32 {
	if isnil(bb_run) {
		return fail(bb_err_state, 'not started')
	}
	mut r := bb_run
	bb_mu.lock()
	bb_run = unsafe { nil }
	bb_dbs = []candb.Database{}
	bb_run_rows = []project.Channel{}
	fault_rows_retire()
	gens_retire()
	sys_retire()
	j1939_retire()
	nm_retire()
	bb_dbs_live = false
	bb_mu.unlock()
	replays_stop()
	r.stop()
	boot_sims_stop()
	// the rows as the project says again: a moved DoIP port was the stopped run's
	name_rows(bb_proj.channels.filter(it.enabled))
	if !released() {
		ok()
		return bb_releasing
	}
	return ok()
}

// released is whether the process is free for the next run: no run's loop, replay or recording
// still letting go of its wires.
fn released() bool {
	return headless.released() && replays_released()
}

@[export: 'bb_wait_released']
pub fn bb_wait_released(timeout_ms i32) i32 {
	until := time.sys_mono_now() + u64(if timeout_ms > 0 { timeout_ms } else { 0 }) * 1_000_000
	for !released() {
		now := time.sys_mono_now()
		if timeout_ms >= 0 && now >= until {
			ok()
			return bb_releasing
		}
		time.sleep(if timeout_ms >= 0 && until - now < 10_000_000 {
			i64(until - now) * time.nanosecond
		} else {
			10 * time.millisecond
		})
	}
	return ok()
}

// bb_wait_ready waits at most timeout_ms (< 0: until it happens) for none of the run's loops to be
// opening its bus: 0 when every one is up, BB_ERR when none is opening and some failed,
// BB_ERR_TIMEOUT when some are still opening, BB_ERR_STATE when the run stopped; bb_last_error
// names each loop not up and why.
@[export: 'bb_wait_ready']
pub fn bb_wait_ready(timeout_ms i32) i32 {
	bb_mu.lock()
	mut r := bb_run
	bb_mu.unlock()
	if isnil(r) {
		return fail(bb_err_state, 'not started')
	}
	ls := r.wait_ready(int(timeout_ms))
	if r.is_stopping() {
		return fail(bb_err_state, 'the run stopped')
	}
	note := headless.ready_note(ls)
	if note == '' {
		return ok()
	}
	return fail(if ls.any(it.state == .opening) { bb_err_timeout } else { bb_err }, note)
}

// bb_note_count is how many notes the last bb_load said (project.Project.notes and the DBC records
// not read), or after a strict load's refusal, how many lines it refused.
@[export: 'bb_note_count']
pub fn bb_note_count() i32 {
	ok()
	return i32(bb_notes.len)
}

@[export: 'bb_note']
pub fn bb_note(i i32) &char {
	if i < 0 || int(i) >= bb_notes.len {
		fail(bb_err, 'no note ${i}')
		return c''
	}
	ok()
	return cstr(bb_notes[i])
}

@[export: 'bb_channel_count']
pub fn bb_channel_count() i32 {
	if !bb_loaded {
		return fail(bb_err_state, 'no project loaded')
	}
	ok()
	return i32(bb_names.len / 2)
}

fn channel_str(i int, which int) &char {
	if !bb_loaded || i < 0 || i * 2 + which >= bb_names.len {
		fail(bb_err, 'no channel ${i}')
		return c''
	}
	ok()
	return cstr(bb_names[i * 2 + which])
}

@[export: 'bb_channel_name']
pub fn bb_channel_name(i i32) &char {
	return channel_str(int(i), 0)
}

@[export: 'bb_channel_iface']
pub fn bb_channel_iface(i i32) &char {
	return channel_str(int(i), 1)
}

fn row(i i32) ?project.Channel {
	if !bb_loaded || i < 0 || int(i) >= bb_rows.len {
		return none
	}
	return bb_rows[int(i)]
}

@[export: 'bb_channel_kind']
pub fn bb_channel_kind(i i32) i32 {
	ch := row(i) or { return fail(bb_err, 'no channel ${i}') }
	ok()
	return match ch.kind() {
		.can { i32(C.BB_KIND_CAN) }
		.doip { i32(C.BB_KIND_DOIP) }
		.someip { i32(C.BB_KIND_SOMEIP) }
		.lin { i32(C.BB_KIND_LIN) }
	}
}

@[export: 'bb_channel_health_source']
pub fn bb_channel_health_source(i i32) i32 {
	ch := row(i) or { return fail(bb_err, 'no channel ${i}') }
	ok()
	if ch.kind() != .can {
		return i32(C.BB_HEALTH_SOURCE_NONE)
	}
	return match transport.health_source(ch.iface_with_bitrate()) {
		.no_controller { i32(C.BB_HEALTH_SOURCE_NONE) }
		.polled { i32(C.BB_HEALTH_SOURCE_POLLED) }
		.needs_reader { i32(C.BB_HEALTH_SOURCE_NEEDS_READER) }
	}
}

@[export: 'bb_bus_open']
pub fn bb_bus_open(iface &char) i32 {
	if isnil(iface) {
		return fail(bb_err, 'open: no interface')
	}
	name := unsafe { cstring_to_vstring(iface) }
	// the rules the model uses — the interface's scheme, and a row's own type: on Linux a DoIP,
	// SOME/IP or LIN endpoint would fall through to SocketCAN and fail as a missing device
	mut not_can := project.kind_of_iface(name)
	if not_can == .can && bb_loaded {
		for r in bb_rows {
			if r.kind() != .can && r.iface_with_bitrate() == name {
				not_can = r.kind()
				break
			}
		}
	}
	if not_can != .can {
		return fail(bb_err, 'open: ${name} is a ${not_can.name()} endpoint, which carries no CAN frames')
	}
	nominal, data := project.wire_rates(if bb_loaded { bb_rows } else { [] }, name) or {
		project.address_rates(name)
	}
	m := transport.metered(transport.open(name) or { return fail(bb_err, '${name}: ${err.msg()}') },
		name, nominal, data)
	mut hd := &BusHandle{
		bus:   m
		rd:    m
		iface: name
	}
	halt := hd.halt
	hd.stop = fn [halt] () bool {
		return stdatomic.load_i64(&halt.closing) != 0
	}
	hd.send_stop = fn [halt] () bool {
		return stdatomic.load_i64(&halt.closing) != 0 || stdatomic.load_i64(&halt.cancel) != 0
	}
	bb_mu.lock()
	h := bb_next
	bb_next++
	bb_handles[h] = hd
	bb_mu.unlock()
	ok()
	return i32(h)
}

// enter is the open handle `h`, counted as in use until its `leave`; none for a closed or
// unknown one, or one being closed.
fn enter(h i32) ?&BusHandle {
	bb_mu.lock()
	defer {
		bb_mu.unlock()
	}
	if mut hd := bb_handles[int(h)] {
		stdatomic.add_i64(&hd.users, 1)
		return hd
	}
	return none
}

fn (mut hd BusHandle) leave() {
	stdatomic.add_i64(&hd.users, -1)
}

// frame_format is the format `f` states (bb.h's enum bb_format, transport.FrameFormat — the
// Lua bus.send's `format =`), refusing a value bb.h does not name and a flag the statement
// contradicts, so nothing goes out in a format other than the one the host set.
fn frame_format(f &C.bb_frame) !transport.FrameFormat {
	ff := format_of(int(f.format))!
	if ff == .classic && (f.fd != 0 || f.brs != 0) {
		return error('a frame stated classic sets neither fd nor brs')
	}
	if ff == .fd && f.brs != 0 {
		return error('a frame stated BB_FORMAT_FD has no bit-rate switch: brs is BB_FORMAT_FD_BRS')
	}
	return ff
}

// format_code is a format as an enum bb_format.
fn format_code(ff transport.FrameFormat) u8 {
	return match ff {
		.wire { u8(C.BB_FORMAT_WIRE) }
		.classic { u8(C.BB_FORMAT_CLASSIC) }
		.fd { u8(C.BB_FORMAT_FD) }
		.fd_brs { u8(C.BB_FORMAT_FD_BRS) }
	}
}

// format_of is the format an enum bb_format names, refusing a value bb.h does not name.
fn format_of(v int) !transport.FrameFormat {
	return if v == int(C.BB_FORMAT_WIRE) {
		transport.FrameFormat.wire
	} else if v == int(C.BB_FORMAT_CLASSIC) {
		transport.FrameFormat.classic
	} else if v == int(C.BB_FORMAT_FD) {
		transport.FrameFormat.fd
	} else if v == int(C.BB_FORMAT_FD_BRS) {
		transport.FrameFormat.fd_brs
	} else {
		error('format ${v} is not an enum bb_format')
	}
}

@[export: 'bb_bus_send']
pub fn bb_bus_send(h i32, f &C.bb_frame) i32 {
	if isnil(f) {
		return fail(bb_err, 'send: no frame')
	}
	n := int(f.len)
	if n > 64 {
		return fail(bb_err, 'send: a payload is at most 64 bytes, not ${n}')
	}
	mut data := []u8{len: n}
	for i in 0 .. n {
		data[i] = f.data[i]
	}
	ff := frame_format(f) or { return fail(bb_err, 'send: ${err.msg()}') }
	// the flags as stated; which frames a controller could send is the transport's to refuse
	frame := ff.stamp(transport.CanFrame{
		id:       f.id
		extended: f.ext != 0
		fd:       f.fd != 0
		brs:      f.brs != 0
		rtr:      f.rtr != 0
		esi:      f.esi != 0
		data:     data
	}) or { return fail(bb_err, 'send: ${err.msg()}') }
	mut hd := enter(h) or { return fail(bb_err_handle, 'no open bus handle ${h}') }
	defer {
		hd.leave()
	}
	// as the row it is attached to, framed for that row and the wire in one policy read (framing.v)
	hd.bus.send(transport.CanFrame{ ...frame, row: hd.row }) or {
		return fail(bb_err, 'send: ${err.msg()}')
	}
	return ok()
}

// bb_bus_recv waits in slices of recv_slice_ms (transport.recv_sliced, the rule isotp's stoppable
// receive uses), so a close on another thread ends it at the next one; a negative timeout waits
// until a frame, or that close; zero is one look (Bus.recv's recv(0) contract).
@[export: 'bb_bus_recv']
pub fn bb_bus_recv(h i32, timeout_ms i32, out &C.bb_frame) i32 {
	if isnil(out) {
		return fail(bb_err, 'recv: nowhere to put the frame')
	}
	mut hd := enter(h) or { return fail(bb_err_handle, 'no open bus handle ${h}') }
	defer {
		hd.leave()
	}
	if stdatomic.load_i64(&hd.halt.closing) != 0 {
		return fail(bb_err_handle, 'recv: the handle was closed')
	}
	fr := transport.recv_sliced(mut hd.rd, int(timeout_ms), recv_slice_ms, hd.stop) or {
		code := recv_nothing(err)
		if code == bb_none {
			hd.j1939_idle()
			hd.nm_idle(i64(time.sys_mono_now()))
		}
		return code
	}
	// a frame bb_frame cannot carry is refused whole: a truncated payload published with its
	// real length is one a C host reads past the end of
	if fr.data.len > 64 {
		return fail(bb_err, 'recv: a frame of ${fr.data.len} bytes does not fit bb_frame (64 at most)')
	}
	put_frame(out, fr, transport.received_now(fr))
	unsafe {
		out.e2e = hd.e2e_verdict(fr)
	}
	hd.j1939_feed(fr)
	hd.nm_feed(fr, out.t_ns)
	return ok()
}

// put_frame copies a received frame of at most 64 bytes, placed at `t_ns`, into `out`, judged by no
// E2E (BB_E2E_NONE) and stating no format.
fn put_frame(out &C.bb_frame, fr transport.CanFrame, t_ns i64) {
	unsafe {
		out.id = fr.id
		out.len = u8(fr.data.len)
		out.ext = u8(fr.extended)
		out.fd = u8(fr.fd)
		out.brs = u8(fr.brs)
		out.rtr = u8(fr.rtr)
		out.esi = u8(fr.esi)
		for i in 0 .. 64 {
			out.data[i] = if i < fr.data.len { fr.data[i] } else { u8(0) }
		}
		out.format = 0
		out.t_ns = t_ns
		out.e2e = 0
	}
}

// recv_nothing is what bb_bus_recv answers for a receive that brought no frame.
fn recv_nothing(err IError) i32 {
	if err.code() == transport.sliced_stop_code {
		return fail(bb_err_handle, 'recv: the handle was closed')
	}
	if transport.look_was_spent(err) {
		ok()
		return bb_spent
	}
	if err.msg() == 'timeout' {
		ok() // nothing in time is not an error
		return bb_none
	}
	return fail(bb_err, 'recv: ${err.msg()}')
}

@[export: 'bb_bus_health']
pub fn bb_bus_health(h i32) i32 {
	mut hd := enter(h) or { return fail(bb_err_handle, 'no open bus handle ${h}') }
	defer {
		hd.leave()
	}
	ok()
	return health_code(hd.bus.health())
}

// health_code is bb.h's enum bb_health for a rung, by NAME: a variant added to transport.BusHealth
// fails this match, and one reordered there cannot shift what a host reads.
fn health_code(h transport.BusHealth) i32 {
	return match h {
		.unknown { i32(C.BB_HEALTH_UNKNOWN) }
		.ok { i32(C.BB_HEALTH_OK) }
		.warning { i32(C.BB_HEALTH_WARNING) }
		.error_passive { i32(C.BB_HEALTH_ERROR_PASSIVE) }
		.bus_off { i32(C.BB_HEALTH_BUS_OFF) }
	}
}

// bb_bus_close: out of the table at once, so no new call reaches it; closed once the calls
// already inside it have left — a receive within one slice.
@[export: 'bb_bus_close']
pub fn bb_bus_close(h i32) i32 {
	bb_mu.lock()
	mut hd := bb_handles[int(h)] or {
		bb_mu.unlock()
		return fail(bb_err_handle, 'no open bus handle ${h}')
	}
	bb_handles.delete(int(h))
	bb_mu.unlock()
	stdatomic.store_i64(&hd.halt.closing, 1)
	for stdatomic.load_i64(&hd.users) > 0 {
		time.sleep(time.millisecond)
	}
	if !isnil(hd.bus.view) {
		hd.bus.view.close()
	}
	hd.bus.close()
	return ok()
}

// refused is a lookup's error as a bb.h answer: its own code where it carries one of bb.h's.
fn refused(err IError) i32 {
	return fail(if err.code() < 0 { i32(err.code()) } else { bb_err }, err.msg())
}

// run_db is row `row`'s databases as the run loaded them.
fn run_db(row i32) !candb.Database {
	bb_mu.lock()
	live := bb_dbs_live
	dbs := bb_dbs
	bb_mu.unlock()
	if !live {
		return error_with_code("not started: a row's databases are the run's, from bb_start until bb_stop",
			int(bb_err_state))
	}
	if row < 0 || int(row) >= dbs.len {
		return error('no channel ${row}')
	}
	return dbs[int(row)]
}

fn message(row i32, m i32) !candb.Message {
	db := run_db(row)!
	if m < 0 || int(m) >= db.messages.len {
		return error('channel ${row} has no message ${m} (it has ${db.messages.len})')
	}
	// with the row's fill, which its frames are built with (candb.Database.filled)
	return db.filled(db.messages[int(m)])
}

fn signal(row i32, m i32, s i32) !candb.Signal {
	msg := message(row, m)!
	if s < 0 || int(s) >= msg.signals.len {
		return error('${msg.name} has no signal ${s} (it has ${msg.signals.len})')
	}
	return msg.signals[int(s)]
}

// put copies `s` into the host's buffer of `cap` bytes, its NUL included, and answers the whole
// length: one at or past cap was cut.
fn put(s string, buf &char, cap i32) i32 {
	if cap < 0 {
		return fail(bb_err, 'a buffer of ${cap} bytes')
	}
	if cap > 0 {
		if isnil(buf) {
			return fail(bb_err, 'no buffer for its ${cap} bytes')
		}
		n := if s.len < int(cap) { s.len } else { int(cap) - 1 }
		unsafe {
			vmemcpy(buf, s.str, n)
			buf[n] = 0
		}
	}
	ok()
	return i32(s.len)
}

@[export: 'bb_message_count']
pub fn bb_message_count(row i32) i32 {
	db := run_db(row) or { return refused(err) }
	ok()
	return i32(db.messages.len)
}

@[export: 'bb_message_info']
pub fn bb_message_info(row i32, m i32, out &C.bb_message) i32 {
	if isnil(out) {
		return fail(bb_err, 'message_info: nowhere to put it')
	}
	msg := message(row, m) or { return refused(err) }
	unsafe {
		out.id = msg.id
		out.ext = u8(msg.ext)
		out.j1939 = u8(msg.j1939)
		out.format = format_code(project.declared_format(msg))
		out.dlc = i32(msg.payload_len())
		out.signals = i32(msg.signals.len)
		out.cycle_ms = i32(msg.cycle_ms)
		out.cycle_fast_ms = i32(msg.cycle_fast_ms)
		out.repetitions = i32(msg.repetitions)
		out.delay_ms = i32(msg.delay_ms)
		out.start_delay_ms = i32(msg.start_delay_ms)
		out.send_type = send_type_code(msg.send_type)
	}
	return ok()
}

// send_type_code is bb.h's enum bb_send_type for a message's send type, by variant.
fn send_type_code(t candb.SendType) u8 {
	return u8(match t {
		.unstated { C.BB_SEND_UNSTATED }
		.cyclic { C.BB_SEND_CYCLIC }
		.event { C.BB_SEND_EVENT }
		.mixed { C.BB_SEND_MIXED }
		.not_sent { C.BB_SEND_NONE }
		.other { C.BB_SEND_OTHER }
	})
}

@[export: 'bb_message_name']
pub fn bb_message_name(row i32, m i32, buf &char, cap i32) i32 {
	msg := message(row, m) or { return refused(err) }
	return put(msg.name, buf, cap)
}

@[export: 'bb_signal_info']
pub fn bb_signal_info(row i32, m i32, s i32, out &C.bb_signal) i32 {
	if isnil(out) {
		return fail(bb_err, 'signal_info: nowhere to put it')
	}
	sig := signal(row, m, s) or { return refused(err) }
	msg := message(row, m) or { return refused(err) }
	unsafe {
		out.start_bit = i32(sig.start_bit)
		out.length = i32(sig.length)
		out.big_endian = u8(sig.byte_order == .big_endian)
		out.is_signed = u8(sig.is_signed)
		out.multiplexor = u8(sig.is_multiplexor)
		out.multiplexed = u8(sig.is_multiplexed)
		out.mux_value = i32(sig.multiplexor_value)
		out.labels = i32(sig.values.len)
		out.kind = signal_kind(sig)
		out.factor = sig.factor
		out.offset = sig.offset
		out.minimum = sig.minimum
		out.maximum = sig.maximum
		out.start_raw = sig.start_raw
		out.start = sig.start() or { 0 }
		out.has_start = u8(sig.has_start)
		out.send_type = sig_send_code(sig.send_type)
		out.send_repeats = u8(sig.send_repeats)
		out.sends_message = u8(msg.sent_on(sig))
	}
	return ok()
}

// sig_send_code is bb.h's enum bb_sig_send for a signal's send type, by variant.
fn sig_send_code(t candb.SigSend) u8 {
	return u8(match t {
		.unstated { C.BB_SIG_SEND_UNSTATED }
		.cyclic { C.BB_SIG_SEND_CYCLIC }
		.on_write { C.BB_SIG_SEND_ON_WRITE }
		.on_change { C.BB_SIG_SEND_ON_CHANGE }
		.if_active { C.BB_SIG_SEND_IF_ACTIVE }
		.not_sent { C.BB_SIG_SEND_NONE }
		.other { C.BB_SIG_SEND_OTHER }
	})
}

// signal_kind is a signal's enum bb_signal_kind.
fn signal_kind(sig candb.Signal) u8 {
	return match sig.kind() {
		.number { u8(C.BB_SIGNAL_NUMBER) }
		.bytes { u8(C.BB_SIGNAL_BYTES) }
		.nothing { u8(C.BB_SIGNAL_NONE) }
	}
}

@[export: 'bb_signal_name']
pub fn bb_signal_name(row i32, m i32, s i32, buf &char, cap i32) i32 {
	sig := signal(row, m, s) or { return refused(err) }
	return put(sig.name, buf, cap)
}

@[export: 'bb_signal_unit']
pub fn bb_signal_unit(row i32, m i32, s i32, buf &char, cap i32) i32 {
	sig := signal(row, m, s) or { return refused(err) }
	return put(sig.unit, buf, cap)
}

// bb_signal_label: the value table in the database's order, each entry its raw key (lossless)
// and the physical value it names (phys_from_raw, as decode reads that raw value).
@[export: 'bb_signal_label']
pub fn bb_signal_label(row i32, m i32, s i32, k i32, raw_out &u64, value &f64, buf &char, cap i32) i32 {
	sig := signal(row, m, s) or { return refused(err) }
	keys := sig.values.keys()
	if k < 0 || int(k) >= keys.len {
		return fail(bb_err, '${sig.name} has no label ${k} (it has ${keys.len})')
	}
	raw := keys[int(k)]
	if !isnil(raw_out) {
		unsafe {
			*raw_out = raw
		}
	}
	if !isnil(value) {
		unsafe {
			*value = sig.phys_from_raw(raw)
		}
	}
	return put(sig.values[raw], buf, cap)
}

// bb_encode is bus.send_message's encoding (the Lua prelude): the message's template, then each
// named signal through Signal.encode.
@[export: 'bb_encode']
pub fn bb_encode(row i32, m i32, n i32, signals &&char, values &f64, out &C.bb_frame) i32 {
	if isnil(out) {
		return fail(bb_err, 'encode: nowhere to put the frame')
	}
	if n < 0 || (n > 0 && (isnil(signals) || isnil(values))) {
		return fail(bb_err, 'encode: ${n} signals, and no arrays of them')
	}
	msg := message(row, m) or { return refused(err) }
	if msg.dlc > 64 {
		return fail(bb_err, 'encode: ${msg.name} has a DLC of ${msg.dlc}, past what bb_frame carries (64): bb_encode_payload carries it')
	}
	data := encode_values(msg, n, signals, values) or { return fail(bb_err, err.msg()) }
	unsafe {
		out.id = msg.id
		out.len = u8(data.len)
		out.ext = u8(msg.ext)
		out.fd = 0
		out.brs = 0
		out.rtr = 0
		out.esi = 0
		for i in 0 .. 64 {
			out.data[i] = if i < data.len { data[i] } else { u8(0) }
		}
		out.e2e = 0
		out.format = format_code(project.declared_format(msg)) // what bb_bus_send sends it in
		out.t_ns = 0
	}
	return ok()
}

// bb_encode_bytes writes a byte signal's bytes into a frame bb_encode made, by Signal.set_bytes.
@[export: 'bb_encode_bytes']
pub fn bb_encode_bytes(row i32, m i32, signal &char, b &u8, n i32, f &C.bb_frame) i32 {
	if isnil(f) || isnil(signal) {
		return fail(bb_err, 'encode_bytes: no frame, or no signal name')
	}
	if n < 0 || (n > 0 && isnil(b)) {
		return fail(bb_err, 'encode_bytes: ${n} bytes, and no array of them')
	}
	msg := message(row, m) or { return refused(err) }
	name := unsafe { cstring_to_vstring(signal) }
	sig := msg.signal_named(name) or { return fail(bb_err, 'unknown signal "${name}" in ${msg.name}') }
	len := int(f.len)
	if len > 64 {
		return fail(bb_err, 'encode_bytes: a payload is at most 64 bytes, not ${len}')
	}
	mut data := []u8{len: len}
	for k in 0 .. len {
		data[k] = f.data[k]
	}
	given := if n > 0 { unsafe { b.vbytes(int(n)) } } else { []u8{} }
	sig.set_bytes(mut data, given) or { return fail(bb_err, err.msg()) }
	unsafe {
		for k in 0 .. len {
			f.data[k] = data[k]
		}
	}
	return ok()
}

// bb_decode_bytes is a byte signal of the message bb_decode answered, by Signal.bytes_value, where
// Message.carried_bytes says the frame carries it.
@[export: 'bb_decode_bytes']
pub fn bb_decode_bytes(row i32, f &C.bb_frame, m i32, s i32, buf &u8, cap i32) i32 {
	if isnil(f) {
		return fail(bb_err, 'decode_bytes: no frame')
	}
	msg := message(row, m) or { return refused(err) }
	if s < 0 || int(s) >= msg.signals.len {
		return fail(bb_err, '${msg.name} has no signal ${s} (it has ${msg.signals.len})')
	}
	sig := msg.signals[int(s)]
	why := sig.bytes_refusal()
	if why != '' {
		return fail(bb_err, why)
	}
	n := int(f.len)
	if n > 64 || f.rtr != 0 {
		return fail(bb_err, 'decode_bytes: a frame of ${n} bytes${if f.rtr != 0 { ', remote' } else { '' }} carries no ${sig.name}')
	}
	mut data := []u8{len: n}
	for k in 0 .. n {
		data[k] = f.data[k]
	}
	if !msg.carried_bytes(data)[int(s)] {
		return fail(bb_err, 'this ${msg.name} frame does not carry ${sig.name}')
	}
	got := sig.bytes_value(data) or { return fail(bb_err, err.msg()) }
	return put_bytes(got, buf, cap)
}

// encode_values is message msg's template with the host's n signals encoded onto it, by name.
fn encode_values(msg candb.Message, n i32, signals &&char, values &f64) ![]u8 {
	mut data := msg.template()
	for i in 0 .. int(n) {
		p := unsafe { signals[i] }
		if isnil(p) {
			return error('encode: signal name ${i} is NULL')
		}
		name := unsafe { cstring_to_vstring(p) }
		sig := msg.signal_named(name) or { return error('unknown signal "${name}" in ${msg.name}') }
		why := sig.scalar_refusal()
		if why != '' {
			return error(why)
		}
		sig.encode(mut data, unsafe { values[i] })
	}
	msg.fill_unused(mut data)
	return data
}

// bb_decode is the Lua prelude's decode: the message by Database.frame_index (lookup_frame's
// rule), each signal through Signal.physical, the ones the frame carries by Message.carried (and
// a byte signal's by Message.carried_bytes, its bytes bb_decode_bytes').
@[export: 'bb_decode']
pub fn bb_decode(row i32, f &C.bb_frame, message &i32, values &f64, active &u8, cap i32) i32 {
	if isnil(f) || isnil(message) {
		return fail(bb_err, 'decode: no frame, or nowhere to put its message')
	}
	if cap < 0 || (cap > 0 && (isnil(values) || isnil(active))) {
		return fail(bb_err, 'decode: arrays of ${cap}, and no arrays')
	}
	db := run_db(row) or { return refused(err) }
	if f.rtr != 0 {
		ok() // a remote frame carries no data to decode
		return bb_none
	}
	n := int(f.len)
	if n > 64 {
		return fail(bb_err, 'decode: a payload is at most 64 bytes, not ${n}')
	}
	i := db.frame_index(f.id, f.ext != 0) or {
		ok()
		return bb_none
	}
	msg := db.messages[i]
	unsafe {
		*message = i32(i)
	}
	if msg.signals.len > int(cap) {
		return fail(bb_err, 'decode: ${msg.name} has ${msg.signals.len} signals, and the arrays hold ${cap}')
	}
	mut data := []u8{len: n}
	for k in 0 .. n {
		data[k] = f.data[k]
	}
	on := msg.carried(data)
	bytes_on := msg.carried_bytes(data)
	for k, sig in msg.signals {
		unsafe {
			active[k] = u8(on[k] || bytes_on[k])
			values[k] = if on[k] { sig.physical(data) } else { 0.0 }
		}
	}
	return ok()
}

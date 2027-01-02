// headless — a project brought up WITHOUT the GUI: the per-channel databases, the simulated
// ECUs and their UDS servers, the cyclic generators and the DoIP entities a `.blobnet` describes,
// running until stopped. `cmd/script` is one caller (argv, then Lua over it); a Python binding is
// the next. It is the headless twin of the GUI's Start (`cmd/blobly_net/run.v`), which keeps its
// own bring-up because it owns rows, readers and a trace; what the two share is in `project` and
// `sim` and must stay there — the rules are called through the same functions on both sides.
//
// Every refusal is an error from `start`, never an exit, and a refusal reached after some loops
// were spawned stops them first: a library caller gets a Run or nothing.
module headless

import os
import time
import blobly.candb
import blobly.cyclic
import blobly.project
import blobly.transport
import blobly.isotp
import blobly.uds
import blobly.sim
import blobly.sysview
import blobly.nm
import blobly.doip
import blobly.testports
import blobly.lin
import blobly.udsconn
import sync
import sync.stdatomic

// ONE RUN PER PROCESS. The wire policy (listen-only marks, FD framing — `project.apply_listen_only`),
// the injected faults and the live-value table are process-wide, as the GUI's one run owns them:
// a second start would replace the first run's marks under its handles, and a listen-only wire
// with simulated nodes would begin transmitting. Refused instead, until the first is stopped.
// The slot is held by a GENERATION, released only by the run that took it and only once every
// loop of that run is out — a second stop of an older run cannot free a newer run's slot, and a
// loop past stop's bound (an open stalled in a driver) keeps the slot until it returns.
__global (
	headless_mu    sync.Mutex
	headless_owner u64 // the generation holding the process; 0 is free
	headless_next  u64
)

// Options is what a caller decides about a run.
pub struct Options {
pub:
	// host the DoIP entities on the ports the project states, rather than moving them onto ports
	// this process can bind (#411) — the headless runner's --project-ports
	project_ports bool
	// rows attached elsewhere than their file says, by row name, applied by `load` before anything
	// is checked or opened (project.Project.override_interfaces) — the runner's --interface
	interfaces []project.IfaceOverride
	// refuse the load when the file carries a key no section lists, or a DBC a record the reader
	// does not take (strict_refusals) — the runner's --strict
	strict bool
	// progress and warnings: what the runner printed on stdout and stderr. Called from the run's
	// worker threads as well as from `start` — a sink must take that — and never after `stop`
	// has returned, which waits for a report in flight. So a sink MUST NOT call `stop`: the
	// wait would be for itself.
	out fn (string) = fn (s string) {
		println(s)
	}
	err fn (string) = fn (s string) {
		eprintln(s)
	}
}

// Channel is one enabled row of the project with its databases loaded — what a script OPENS with
// is `cfg.iface_with_bitrate()`, what faults are KEYED on `cfg.iface`, the nodes a fault may
// name `cfg.live_nodes()`: answered by the row, not copied beside it.
pub struct Channel {
pub:
	cfg project.Channel
	db  candb.Database
	// each of the row's databases as it was opened, the files `db` merges: what a lookup judging
	// definitions per file asks (candb.pgn_message_in_catalog)
	sources []candb.Database
	// the row's wire's NM cluster in this run (Run.nm_config): who of its nodes announces
	nm ?nm.Config
	// the row's index in the project, which a simulated node's NM request is keyed on
	row int
	// the nodes simulated on the row's wire (Project.live_on_wire), which its replay reports on
	live []string
}

// fault_target is this row as sim.FaultTarget.arm judges a fault on it.
pub fn (c Channel) fault_target() sim.FaultTarget {
	return sim.FaultTarget{
		channel:  c.cfg.name
		not_can: udsconn.carrier_of(c.cfg).not_can() or { '' }
		iface:    c.cfg.iface
		db:       c.db
		nodes:    c.cfg.live_nodes()
		off:      c.cfg.switched_off
		nm:       c.nm
		row:      c.row
	}
}

// replay_cfg is this row's `replay:` block with its source resolved against the project's
// directory, as the GUI's Start resolves it; none for a row without one.
pub fn (c Channel) replay_cfg(proj_dir string) ?project.Replay {
	r := c.cfg.replay?
	return project.Replay{
		...r
		source: project.resolve_asset(proj_dir, r.source)
		live:   c.live.clone()
	}
}

// Ctl is the shared run flag the simulation threads poll; set false to stop them.
struct Ctl {
mut:
	running bool = true
}

// Run is a project brought up; `stop` ends it.
@[heap]
pub struct Run {
mut:
	ctl &Ctl
	gen u64
	// stop began / stop returned: a second stop, concurrent or later, waits for the first and
	// returns when it has (the entities closed once, the slot released once)
	stopping  bool
	stop_done bool
	// the sink is not called once stop has returned (Options): `say` counts itself in flight
	// under `mu` and calls the sink OUTSIDE it (host code under our lock would deadlock a sink
	// that reports by stopping), and stop silences then waits for the count to reach zero
	silenced bool
	inflight int
	// stop returned with loops still out (an open stalled in a driver): the last of them to
	// return releases the process slot, since no later stop will
	abandoned bool
	// the loops spawned and the loops that have exited — every one counted on its way out, so
	// stop's bounded wait knows whether every wire has said its piece (#213); the serve loop
	// spawns the UDP loop from its own thread, so both counts are atomic
	spawned    i64
	loops_done i64
	// the DoIP entities bound, closed by stop: a connected tester keeps `accept_and_serve`
	// inside the connection, where only the entity's own `stopping` ends it
	entities []&doip.DoipServer
	mu       sync.Mutex
	err      fn (string) @[required]
	// the run's generators, every CAN row's in project order (generators.v); filled by start
	gens   []&Gen
	run_t0 u64 // the ONE epoch every generator's time-based source runs from
	// one sending loop and send-only handle per target wire (by transport.destination_key), for
	// every generator and background sender on it; under `mu`
	wires map[string]&cyclic.Wire
	// how a wire's loop opens its handle, which it only sends on: transport.open_sending; a test
	// stalls it
	gen_opener fn (string) !transport.Bus = transport.open_sending
	// the LIN rows, each held by a counted loop (lin.v)
	lins []&lin.Row
	// each loop that opens a bus, where its open stands (ready.v); under mu
	ready []LoopReady
	// the wires whose controller is held against their row's listen-only mark (silence.v)
	silence &SilenceWatch = &SilenceWatch{}
pub:
	path string
pub mut:
	// the project as the run uses it: the DoIP rows moved onto this process's ports, and each
	// row's rest bus (the project's `under_test:`) derived from its databases; set by start
	proj project.Project
	// the enabled rows, in project order; filled by start, read after
	chans []Channel
	// the wires that read as J1939, by destination key: a row on it, enabled or not, ticked
	// `j1939:` or with a database declaring it (the GUI's per-wire census); filled by start
	j1939_wires map[string]bool
	// each CAN wire's NM configuration, by destination key, by nm.configure over the run's system
	// model and every project row on the wire with its databases (the GUI's rule); filled by start
	nm_wires map[string]nm.Config
	// the system model the run's simulated diagnostic servers are described by (described_system),
	// with the nodes the rows describe by ODX (sysview.System.with_odx_nodes): what a script names
	// a node by (sysview.System.node_named); empty when none describes it
	sys sysview.System
}

// load reads the project a run starts from, its notes said — the pre-v4 `bus:` migration says
// what it converted, as the database reader's notes are (#97). Apart from `start` so a caller
// can tell a project that cannot be read from a run that was refused. `o.interfaces` are applied
// here, so every check and open after it sees the rows where they were attached.
pub fn load(proj_path string, o Options) !project.Project {
	mut proj := project.load(proj_path) or {
		return error('cannot load project ${proj_path}: ${err}')
	}
	proj.override_interfaces(o.interfaces) or { return error('${proj_path}: ${err}') }
	unread := databases_unread(proj, os.dir(proj_path))
	proj.notes << unread
	refused := if o.strict { strict_refusals(proj, unread) } else { []string{} }
	o.out('project: ${proj.name}  (${proj_path})')
	for ov in o.interfaces {
		o.out('  ${ov.name}: ${ov.iface} (overridden)')
	}
	for n in proj.notes {
		if n !in refused {
			o.err('${proj_path}: ${n}')
		}
	}
	if refused.len > 0 {
		return StrictRefused{
			path:  proj_path
			lines: refused
		}
	}
	return proj
}

// StrictRefused is a strict load's refusal: every line it refused, whole.
pub struct StrictRefused {
	Error
pub:
	path  string
	lines []string
}

pub fn (e StrictRefused) msg() string {
	return '${e.path}: a strict load refuses what this build does not read:\n  ${e.lines.join('\n  ')}'
}

// strict_refusals is what a strict load of `proj` refuses: the file's unknown keys (none in a
// file of a newer schema) and the database records not read (`unread`, databases_unread's).
fn strict_refusals(proj project.Project, unread []string) []string {
	mut out := proj.strict_refusals()
	out << unread
	return out
}

// databases_unread is, for every DBC a CAN row of the project names, the line naming the records
// the reader did not take (candb.Loaded.unread), each file once. Said at the load, so the run's
// own open of the same file leaves it out (load_channel_db); a file that cannot be opened is the
// run's to say. An ARXML says what it ignored in its own report, at the run.
fn databases_unread(proj project.Project, dir string) []string {
	mut out := []string{}
	mut seen := map[string]bool{}
	for ch in proj.channels {
		if ch.kind() != .can {
			continue
		}
		for ref in ch.databases {
			path := project.resolve_asset(dir, ref)
			if candb.is_arxml_ref(path) {
				continue
			}
			key := candb.canonical_database_ref(path)
			if key in seen {
				continue
			}
			seen[key] = true
			l := candb.open_database(path) or { continue }
			out << l.unread
		}
	}
	return out
}

// start brings a loaded project up: refused with the first problem, and nothing is left running
// on a refusal.
pub fn start(loaded project.Project, proj_path string, o Options) !&Run {
	headless_mu.lock()
	if headless_owner != 0 {
		headless_mu.unlock()
		return error(active_note)
	}
	headless_next++
	gen := headless_next
	headless_owner = gen
	headless_mu.unlock()
	mut proj := loaded
	proj.channels = entities_off(proj.channels, o)
	// What the previous run published and what a script armed against it: a fault keyed by
	// interface, node and message would apply to a new project reusing the names, and a
	// described node moved between wires would read as two sources (the GUI clears both at a
	// project load / Start).
	sim.clear_all()
	sim.clear_live()
	sim.clear_nm_requests()
	transport.reset_receive_clock() // a new run opens every clock again, as the GUI's Start does
	// The run's simulated loopback DoIP entities move off the project's ports (13400 in every
	// demo) onto ports this process can bind, and every row dialing them moves with them, so two
	// runs on one machine do not collide (#411). Held until each entity binds, below.
	// Each host is resolved ONCE, here, and that address is what is probed, matched, written into
	// the moved rows and bound (#416). Kept as the project writes them, entities bind their own
	// spelling, which the listen resolves once.
	mut probes := &testports.Holder{}
	if !o.project_ports {
		hosts := project.resolve_doip_hosts(proj.channels, transport.bind_address)
		band := testports.doip_entities
		moves := project.choose_doip_ports(project.doip_hosting(proj.channels, hosts),
			project.reserved_ports(proj.channels), band.candidates(), mut probes) or {
			// the candidates an earlier entity of this project already took, held until bind
			probes.release_all()
			release_process(gen)
			return error("cannot host the DoIP entities: ${err} in ${band.base}..${band.last()}; Options.project_ports keeps the project's")
		}
		chs, notes := project.with_doip_ports(proj.channels, moves, hosts)
		proj.channels = chs
		for n in notes {
			o.out(n)
		}
	}

	mut r := &Run{
		ctl:  &Ctl{}
		gen:  gen
		err:  o.err
		path: proj_path
		proj: proj
	}
	r.bring_up(o, mut probes) or {
		// what was spawned before the refusal, and the candidate ports still held for entities
		// that never bound — the runner's exit closed those; a library caller's next start
		// would find them taken
		probes.release_all()
		r.stop()
		return err
	}
	return r
}

// entities_off is the rows as this run brings them up: a DoIP row whose simulated ECU the project
// switches off (`switched_off:`) hosts no entity and is a tester's row, so what answers there is
// whatever is on its endpoint.
fn entities_off(rows []project.Channel, o Options) []project.Channel {
	mut out := rows.clone()
	for i, ch in rows {
		served := if ch.kind() == .doip { sim.doip_served(ch.all_nodes()) } else { '' }
		if served != '' && !ch.switched_off.answers(served) {
			out[i].nodes = []
			out[i].simulate = []
			if ch.enabled {
				o.out('channel ${ch.name}: ${served} is switched off in the project (switched_off:), so its entity is not hosted')
			}
		}
	}
	return out
}

// active_note is start's refusal while a run holds the process — a constant, so a caller that
// tells a state refusal from a project's can compare rather than parse.
pub const active_note = 'a run is already active in this process; stop it before starting another'

// released says the process is free for the next start: no run holds it — neither one running
// nor a stopped one whose loops outlived stop's bound and are still letting go of their wires.
pub fn released() bool {
	headless_mu.lock()
	free := headless_owner == 0
	headless_mu.unlock()
	return free
}

// wait_released waits at most timeout_ms (negative: until it happens) for released(), on the
// monotonic clock, never sleeping past what is left.
pub fn wait_released(timeout_ms int) bool {
	until := time.sys_mono_now() + u64(if timeout_ms > 0 { timeout_ms } else { 0 }) * 1_000_000
	for !released() {
		now := time.sys_mono_now()
		if timeout_ms >= 0 && now >= until {
			return false
		}
		mut step := i64(10) * time.millisecond
		if timeout_ms >= 0 && i64(until - now) < step {
			step = i64(until - now)
		}
		time.sleep(step)
	}
	return true
}

// release_process lets the next start in, if `gen` is the run holding the process.
fn release_process(gen u64) {
	headless_mu.lock()
	if headless_owner == gen {
		headless_owner = 0
	}
	headless_mu.unlock()
}

// bring_up spawns the run's loops; what it spawned before a refusal is the caller's to stop.
fn (mut r Run) bring_up(o Options, mut probes testports.Holder) ! {
	mut proj := r.proj
	proj_path := r.path
	mut seeded_ifaces := []string{} // one set of diagnostic servers per physical bus
	// Entities to announce once the environment is ready — see below.
	mut announcers := []Announcer{}
	// THE WHOLE PROJECT, before anything is spawned. Per row, this missed the case that matters:
	// a normal row hosting simulated nodes beside a listen-only alias of the SAME wire, where
	// the silenced row never opens a bus here and the simulation therefore drove a channel the
	// project had asked to keep quiet. And the runner had no rate check at all, so two aliases
	// disagreeing about the bitrate configured the hardware from whichever spawned first.
	dest := project.check_destinations(proj.channels)
	// SAID BEFORE THE REFUSALS, so it is not lost when one of them exits. A row the driver would
	// not describe is a gap in the alias check rather than a fault, and the headless runner had no
	// way to mention it at all (codex #199 r1).
	for w in dest.warnings {
		o.err('${w}')
	}
	for problem in dest.problems {
		// The summary used to name the two kinds this check had ("one wire, one mode and one
		// rate"). #167 added a third — two application channels assigned to one physical
		// channel — which that phrase does not cover, and each problem already says what it is.
		return error('${problem} — not starting')
	}
	// Through the same call the GUI makes, for the reason the block above exists: one policy, and
	// the two front ends must not each keep their own reading of it. A WARNING, not a refusal —
	// see project.fd_capability_warnings.
	for w in project.fd_capability_warnings(proj.channels) {
		o.err('warning: ${w}')
	}
	// one opener for the whole run: the check and the row databases share it
	mut db_files := &DbFiles{
		err:  o.err
		said: proj.notes
	}
	for w in project.arxml_rate_warnings(proj.channels, os.dir(proj_path), mut db_files) {
		o.err('warning: ${w}')
	}
	// NOT someip_endpoint_warnings HERE. That warning is about rows this front end BINDS, and
	// the headless runner binds none: a SOME/IP row is a declaration a suite may listen on by
	// name, one window at a time, and the claim registry refuses a second. Emitting it here told
	// a suite that uses one row — or neither — to go and change a configuration that is correct
	// for the way it runs. The GUI, which does start every row, still warns.
	// Which wires may transmit, through the same call the GUI makes. The runner honoured
	// listen-only nowhere before #117: `bus.send` from a script reached the wire whatever the
	// project said, and a simulated node on a silenced row transmitted at its own cadence.
	project.apply_listen_only(proj.channels)
	r.silence = silence_watch_of(proj.channels)
	if r.silence.wires.len > 0 {
		r.counted()
		spawn r.silence_loop()
	}
	r.bring_up_lin(o)!
	// every row's databases loaded once, by ROW: the channel loop and the generators below both
	// ask, and a row a generator targets need not be one the loop loaded
	mut row_dbs := map[int]candb.Database{}
	// the rest bus the project's `under_test:` gives each row, from the row's databases, before
	// anything asks a row for its nodes; a row that takes none has none
	mut derived := []candb.Database{}
	for ci in 0 .. proj.channels.len {
		if proj.derives_rest(ci) {
			db := row_db(mut row_dbs, proj.channels, ci, os.dir(proj_path), mut db_files)
			proj.derive_rest(ci, db)
			derived << db
		} else {
			proj.derive_rest(ci, candb.Database{})
		}
	}
	r.proj = proj
	for w in project.under_test_notes(proj.under_test, derived) {
		o.err('warning: ${w}')
	}
	run_t0 := time.sys_mono_now() // the ONE epoch every generator's time-based source runs from
	// the description the simulated diagnostic servers answer by (sim.describe): the system.toml
	// the GUI's Diagnostics panel would read for this project
	desc_sys := described_system(proj_path, proj, o)
	// what a script names nodes by: the system.toml's, and those the rows describe by ODX
	run_sys, odx_notes := desc_sys.with_odx_nodes(os.dir(proj_path), proj.channels)
	for note in odx_notes {
		o.err(note)
	}
	r.sys = run_sys
	for ch in proj.channels {
		if ch.kind() != .can {
			continue
		}
		// each FILE asked, as the GUI asks: the merge keeps an id's first definition, which may be
		// an undeclared copy of the one a later file declares
		if ch.j1939 || row_sources(ch, os.dir(proj_path), mut db_files).any(it.j1939_declared()) {
			r.j1939_wires[j1939_wire_key(ch)] = true
		}
	}
	r.nm_wires = nm_wires(&desc_sys, proj.channels, os.dir(proj_path), mut db_files)
	// every row before the first is brought up: a described server is held to the frames its node
	// sends on any of them
	for ci, ch in proj.channels {
		if ch.enabled {
			r.chans << Channel{
				cfg:     ch
				db:      row_db(mut row_dbs, proj.channels, ci, os.dir(proj_path), mut db_files)
				sources: row_sources(ch, os.dir(proj_path), mut db_files)
				nm:      r.nm_config(ch)
				row:     ci
				live:    proj.live_on_wire(ci)
			}
		}
	}
	can_rows := r.chans.filter(it.cfg.kind() == .can).map(it.fault_target())
	for ci, ch in proj.channels {
		if !ch.enabled {
			continue
		}
		db := row_db(mut row_dbs, proj.channels, ci, os.dir(proj_path), mut db_files)
		all_nodes := ch.all_nodes()
		nodes := ch.live_nodes()
		for w in project.frame_format_warnings(ch, [db]) {
			o.err('warning: ${w}')
		}
		if ch.kind() == .can && !ch.switched_off.is_empty() {
			for w in ch.switched_off_notes(db) {
				o.err('warning: ${w}')
			}
			o.out('channel ${ch.name}: switched off in the project: ${ch.switched_off.summary()}')
		}
		// DoIP is a different carrier, not a CAN bus: no frames, no ISO-TP, and the entity is
		// reached by logical address over TCP. Nothing outside blobly/doip ever started one,
		// so a `type: doip` channel printed "+ UDS server" while spawning a CAN responder on an
		// interface no CAN transport can open — the project documented an entity that was never
		// listening. Start the real thing here.
		match ch.kind() {
			.can {}
			.lin {
				continue // brought up by bring_up_lin
			}
			.someip {
				// A listener endpoint: no bus to open, no entity to host. Scripts reach it through
				// someip.listen({ from = name }), which binds it for the window it asks for.
				host, port := ch.someip_endpoint()
				grp := if ch.group == '' {
					''
				} else if ch.group_iface != '' {
					', group ${ch.group} on ${ch.group_iface}'
				} else {
					', group ${ch.group}'
				}
				o.out('channel ${ch.name} (someip:${host}:${port}${grp}): SOME/IP listener — someip.listen(1500, { from = "${ch.name}" })')
				continue
			}
			.doip {
				if !ch.hosts_doip_entity() {
					o.out('channel ${ch.name} (${ch.iface}): DoIP tester only (no simulated entity)')
					continue
				}
				host, port := ch.doip_endpoint()
				// Validate before serving, exactly as the CAN branch does. Without this a
				// malformed `uds:` block was dropped by uds_nodes() in silence and the built-in
				// default served in its place, so a suite could pass against the stock VIN while
				// believing it had read the configured ECU.
				for w in sim.validate_uds_doip(nodes) {
					o.err('${ch.name}: ${w}')
				}
				// One decision, shared with the GUI (sim.doip_entity): which node is served, and
				// the single VIN both identity surfaces use. An entity that came up differently
				// depending on which side started it would make a bench result depend on how the
				// tool was launched.
				ent := sim.doip_entity_described(ch, nodes, &desc_sys, can_rows) or {
					// REFUSE, not continue. Leaving the channel in place let scripts dial the
					// endpoint anyway, and if another DoIP process holds it the suite passes
					// against that one — the wrong-ECU failure the bind check below prevents,
					// reached by skipping the bind entirely.
					return error('${ch.name}: ${err}\nrefusing to run: scripts would dial ${ch.name} and reach whatever else is there')
				}
				for n in ent.notes {
					o.err('${ch.name}: ${n}')
				}
				if ent.extra > 0 {
					// One channel is one entity at one logical address, so extra UDS nodes have no
					// address to answer on. Say which one won rather than silently serving it.
					o.err('${ch.name}: ${ent.extra + 1} UDS nodes on one DoIP entity; serving "${ent.node}" (0x${ch.ecu_addr:04X})')
				}
				mut srv := ent.server
				probes.release(port)
				// Bind HERE, not inside the spawned worker. Reported only to stderr, a failed bind
				// left the run announcing an entity and carrying on — and if the port was held by
				// another DoIP process serving the same built-in defaults, uds.open would connect
				// to THAT and the suite would pass against the wrong ECU.
				mut entity := doip_listen(host, port, ent.cfg, srv) or {
					return error('${ch.name}: ${err}\nrefusing to run: a suite would connect to whatever else is on ${host}:${port}')
				}
				r.mu.lock()
				r.entities << entity
				r.mu.unlock()
				r.counted()
				spawn r.doip_serve_loop(mut entity)
				// NOT announced here. The default sequence is 3 × 500ms and would be finished
				// before the script environment exists, so a suite could never observe it — the
				// documented "listen before they announce" was unachievable with the defaults, and
				// the announce fixture was only passing because it announces for four seconds.
				// Collected and fired once the environment is ready, below.
				announcers << Announcer{
					srv:  entity
					name: ch.name
				}
				o.out('channel ${ch.name} (doip:${host}:${port}): DoIP entity, logical address 0x${ch.ecu_addr:04X}')
				continue
			}
		}
		// a row with every node switched off is still one that simulates: what is not there is said
		if all_nodes.len > 0 {
			// the nodes that announce on the wire's NM cluster (nm.announcements), said once here
			anns, nm_notes := nm.announcements(r.nm_config(ch), nodes)
			for n in nm_notes {
				o.err('${ch.name}: ${n}')
			}
			for a in anns {
				o.out('channel ${ch.name}: ${a.node} announces NM on 0x${a.id:X} (NID 0x${a.nid:02X}) every ${a.cycle_ms} ms')
			}
			// BOTH: the suffixed string opens the transport, the logical one keys faults.
			// Passing only the suffixed form meant sim.apply_injected looked up
			// `pcan:…@250000` while sim.fault() had stored under `pcan:…`, so a scripted
			// fault on vendor hardware reported success and never reached the wire.
			r.counted()
			track, _ := ch.track.rejoined(db) // a transfer in it as its message
			spawn r.sim_loop(ch.iface_with_bitrate(), ch.iface, ci, ch.name, db, nodes, anns,
				track, ch.switched_off, r.opening('${ch.name}: simulated nodes'))
			// Diagnostics are per BUS and decided ONCE. Skipping outright after the first
			// entry on an interface — rather than emptying the server list — is the difference
			// that matters: the emptied list fell through to the default branch and spawned a
			// SECOND 0x7E0 responder on a wire that already had one.
			// BY DESTINATION, as the GUI does. Two spellings of one wire each seeded their own
			// diagnostics, so a headless run got two built-in responders answering 0x7E0/0x7E8
			// at once — a bus with two ECUs claiming one identity, in the runner that is
			// supposed to be the reproducible one.
			ch_dest := transport.destination_key_for(ch.adapter, ch.iface)
			if ch_dest in seeded_ifaces {
				o.out('channel ${ch.name} (${ch.iface}): simulating ${nodes.len} node(s)')
			} else {
				seeded_ifaces << ch_dest
				// ENABLED channels only: a disabled entry sharing this interface must not
				// contribute servers, or a test observes an ECU it explicitly switched off.
				mut peers := []project.NodeCfg{}
				mut owners := []string{} // each peer's channel, by position
				mut owner_rows := []int{} // and the row itself
				mut silent := false // a server of the wire is switched off, with its ECU or by itself
				for oi, other in proj.channels {
					if other.enabled
						&& transport.destination_key_for(other.adapter, other.iface) == ch_dest {
						for n in other.all_nodes() {
							if n.uds != none && !other.switched_off.answers(n.name) {
								silent = true
								continue
							}
							peers << n
							owners << other.name
							owner_rows << oi
						}
					}
				}
				for w in sim.validate_uds(peers) {
					o.err('${ch.name}: ${w}')
				}
				mut servers := sim.uds_nodes(peers)
				for n in sim.describe_uds_nodes(&desc_sys, mut servers, peers, owners, ch.iface,
					can_rows) {
					o.err('${ch.name}: ${n}')
				}
				// nor does the built-in server answer where the wire's own are switched off
				if silent && !peers.any(it.uds != none) {
					o.out('channel ${ch.name} (${ch.iface}): simulating ${nodes.len} node(s), UDS switched off')
					continue
				}
				// Same hazard as the DoIP branch: falling back to the built-in server when
				// every CONFIGURED one was rejected makes a broken project look like a working
				// ECU. Only an absence of `uds:` blocks earns the default.
				decision := sim.diag_servers(servers, peers, proj.channels, ch)
				if decision == .rejected {
					declared := peers.filter(it.uds != none).len
					o.err('${ch.name}: all ${declared} configured UDS node(s) rejected — not starting the default server in their place')
					o.out('channel ${ch.name} (${ch.iface}): simulating ${nodes.len} node(s), NO UDS server (bad uds config)')
					continue
				}
				if decision == .off {
					o.out('channel ${ch.name} (${ch.iface}): simulating ${nodes.len} node(s), no UDS server')
					continue
				}
				if decision == .builtin {
					dflt := sim.describe_default(&desc_sys, ch.name, ch.iface, 0x7E0, 0x7E8,
						can_rows)
					for n in dflt.notes {
						o.err(n)
					}
					r.counted()
					spawn r.diag_server_loop(ch.iface_with_bitrate(), ch.name, dflt.server,
						r.opening('${ch.name}: UDS server'))
					o.out('channel ${ch.name} (${ch.iface}): simulating ${nodes.len} node(s) + UDS server')
				} else {
					for mut u in servers {
						oi := if u.src >= 0 && u.src < owner_rows.len { owner_rows[u.src] } else { ci }
						own_row := proj.channels[oi]
						own_db := row_db(mut row_dbs, proj.channels, oi, os.dir(proj_path), mut
							db_files)
						settings, why := u.isotp_settings(own_row, own_db)
						if why != '' {
							o.err('${own_row.name}: ${why}')
						}
						r.counted()
						own := own_row.name
						spawn r.uds_node_loop(ch.iface_with_bitrate(), own, u.rx, u.tx, u.ext,
							u.functional, u.fext, u.server, settings, r.opening('${own}: uds node 0x${u.rx:X}'))
					}
					o.out('channel ${ch.name} (${ch.iface}): simulating ${nodes.len} node(s) + ${servers.len} UDS target(s)')
				}
			}
		} else {
			o.out('channel ${ch.name} (${ch.iface}): monitor only')
		}
	}
	probes.release_all()
	// Generators (`senders:`), by the GUI's rules: every row's generators (a disabled row's too —
	// its generator may target an enabled channel), sendable only where a target row is still in
	// the run or the target is a wire no row configures, with the target rows' databases. A cyclic
	// one is sent while the run lasts as the GUI sends it during a measurement; any of them on a
	// script's fire or start (generators.v). Without it a project behaved differently headless.
	for w in project.sender_bus_warnings(proj.channels) {
		o.err(w)
	}
	for w in project.generator_source_warnings(proj.channels) {
		o.err(w)
	}
	r.run_t0 = run_t0
	for ci, ch in proj.channels {
		if ch.kind() != .can {
			continue
		}
		for s in ch.senders {
			r.add_gen(ci, s, mut row_dbs, os.dir(proj_path), mut db_files)
		}
	}
	for mut g in r.gens {
		for w in g.signal_notes {
			o.err('${g.channel}: ${w}')
		}
		if g.cycle_note != '' {
			o.err('${g.channel}: generator "${g.s.name}": ${g.cycle_note} — it has none in this run')
			continue
		}
		if g.s.trigger != 'cyclic' {
			continue
		}
		if g.s.cycle_ms <= 0 {
			continue
		}
		if g.note != '' {
			if !g.left {
				o.err('${g.channel}: generator "${g.s.name}": ${g.note} — not sent')
			}
		} else {
			g.cyclic = true
			g.ready = r.opening('${g.channel}: generator "${g.s.name}"')
			r.spawn_gen(mut g)
			o.out('channel ${g.channel}: cyclic generator "${g.s.name}" every ${g.s.cycle_ms} ms on ${g.open}')
		}
	}
	// Let the sims start emitting / the UDS server start polling before scripts run.
	time.sleep(150 * time.millisecond)
	// NOW announce, once the loops are up: the entities have been listening since bind, and a
	// suite that starts a doip.listen() in its first lines can actually catch the sequence. A
	// real ECU announces when it comes up; from outside this process that is still what this
	// looks like.
	for mut a in announcers {
		r.counted()
		spawn r.doip_announce(mut a.srv, a.name)
	}
}

// stop ends the run: every loop told, and waited for — BOUNDED, because a loop stuck in a
// stalled CANsub write cannot re-check the flag until the write returns, and the transport
// started: no stop has begun, so the run's loops are sending.
pub fn (mut r Run) started() bool {
	r.mu.lock()
	s := !r.stopping
	r.mu.unlock()
	return s
}

// confines a stalled write to its sender on purpose: the run must not inherit its timeout (codex
// round 6 on #231). Loops still running when the bound expires are left to the exit; what they
// would have booked is not reported. Returns once the wires have said their piece, so what a
// responder counted is booked before the caller asks its own handles (#213).
pub fn (mut r Run) stop() {
	r.mu.lock()
	if r.stopping {
		// another stop is at it: return when it has, so what it promises holds for this caller
		for !r.stop_done {
			r.mu.unlock()
			time.sleep(10 * time.millisecond)
			r.mu.lock()
		}
		r.mu.unlock()
		return
	}
	r.stopping = true
	r.ctl.running = false
	// THE ONE CLOSER of the entities: a close sets `stopping`, which ends the serve loop's
	// connection and the announce; the serve loop closes nothing itself, so two threads never
	// close one socket
	for mut e in r.entities {
		e.close()
	}
	for _, mut w in r.wires {
		w.ask_stop()
	}
	r.mu.unlock()
	wait_until := time.ticks() + 2000
	for stdatomic.load_i64(&r.loops_done) < stdatomic.load_i64(&r.spawned)
		&& time.ticks() < wait_until {
		time.sleep(10 * time.millisecond)
	}
	// the last look, once the loops are out: one still opening its bus when the stop began records
	// its fault on the way out, after silence_loop has gone
	r.say_silence()
	left := stdatomic.load_i64(&r.spawned) - stdatomic.load_i64(&r.loops_done)
	if left > 0 {
		r.say('${left} bus loop(s) still busy at exit; their wires are not reported')
	}
	r.mu.lock()
	r.silenced = true
	for r.inflight > 0 {
		r.mu.unlock()
		time.sleep(time.millisecond)
		r.mu.lock()
	}
	// decided under the lock `done` takes, so a loop returning now either sees `abandoned` or
	// is counted here
	if stdatomic.load_i64(&r.loops_done) < stdatomic.load_i64(&r.spawned) {
		r.abandoned = true // still holding wires and the process: the last loop out lets go
	} else {
		release_process(r.gen)
	}
	r.stop_done = true
	r.mu.unlock()
}

// say reports from a worker, unless stop has returned.
fn (mut r Run) say(s string) {
	r.mu.lock()
	if r.silenced {
		r.mu.unlock()
		return
	}
	r.inflight++
	r.mu.unlock()
	r.err(s)
	r.mu.lock()
	r.inflight--
	r.mu.unlock()
}

// counted is one more loop spawned; done counts it out.
fn (mut r Run) counted() {
	stdatomic.add_i64(&r.spawned, 1)
}

// done counts one bus-holding loop out, on EVERY way out, an open that fails included -- a loop
// that returned before counting itself left the bounded wait waiting for it (codex round 7 on
// #231).
fn (mut r Run) done() {
	stdatomic.add_i64(&r.loops_done, 1)
	r.mu.lock()
	if r.abandoned && stdatomic.load_i64(&r.loops_done) == stdatomic.load_i64(&r.spawned) {
		r.abandoned = false
		release_process(r.gen)
	}
	r.mu.unlock()
}

// sim_loop runs the channel's simulated ECUs on a dedicated bus handle, sending as the row's own
// emitter (transport.row_framed), their tracked messages at the occurrences `track` holds.
fn (mut r Run) sim_loop(open_iface string, fault_iface string, row int, chan_name string, db candb.Database, nodes []project.NodeCfg, anns []nm.Announce, track project.Track, off project.SwitchedOff, ready int) {
	defer {
		r.done()
	}
	opened := transport.open(open_iface) or {
		r.open_failed(ready, 'cannot open ${open_iface}: ${err}')
		return
	}
	r.loop_is(ready, '')
	mut bus := transport.row_framed(opened, open_iface, chan_name)
	mut engine := sim.Engine{}
	for n in nodes {
		engine.ecus << r.build_node(db, n)
	}
	engine.attach_announcements(anns)
	engine.attach_track(track)
	engine.switch_off(off)
	send, mut held := sim.sends_on(mut bus)
	t0 := time.sys_mono_now()
	for r.ctl.running {
		sim.serve_pass(mut engine, mut bus, send, t0, fault_iface, row, chan_name)
		for note in engine.take_notes() {
			r.say('${chan_name}: simulation: ${note}')
		}
	}
	engine.end_connections(send)
	held.let_go()
	// CLOSED FIRST: a shared handle's close books the last gap its cursor lost, and a closed
	// handle still answers with the wire's totals (codex round 12 on #231).
	bus.close()
	r.report_diag('${open_iface} (sim)', bus.diagnostics())
}

// uds_node_loop answers one simulated ECU's diagnostic requests on its own addresses.
fn (mut r Run) uds_node_loop(iface string, row string, rx u32, tx u32, ext bool, fid u32, fext bool, srv uds.Server, settings isotp.Settings, ready int) {
	defer {
		r.done()
	}
	ctl := r.ctl
	mut ch := isotp.open_software_as(iface, row, tx, rx, ext) or {
		r.open_failed(ready, 'cannot open ${iface}: ${err}')
		return
	}
	ch.settings = settings // sim.UdsNode.isotp_settings, checked against the row
	// a run worker: Stop abandons an answer still being segmented (#347)
	ch.stop_requested = fn [ctl] () bool {
		return !ctl.running
	}
	mut link := uds.NodeLink{
		phys: ch
	}
	if fid != 0 {
		// one functional listener per wire, shared by every node answering on it. Failing to
		// open it costs the broadcasts, not the ECU: physical requests are still served.
		if f := uds.functional_join(iface, fid, fext, fn [iface] () !transport.Bus {
			return transport.open(iface)!
		})
		{
			link.func << f
		} else {
			r.say('${iface}: uds node 0x${rx:X} cannot listen on functional id 0x${fid:X}: ${err} — physical requests only')
		}
	}
	r.loop_is(ready, '') // up once it hears its functional id too, or knows it cannot
	mut s := srv
	for r.ctl.running {
		s.serve_step(mut link, 50) or { time.sleep(50 * time.millisecond) }
	}
	fdiags := link.close()
	r.report_diag('${iface} (uds node)', ch.diagnostics()) // after the close: see sim_loop
	for d in fdiags {
		r.report_diag('${iface} (uds node 0x${rx:X}, functional 0x${fid:X} queue)', transport.BusDiagnostics{
			dropped: d.queue_dropped
		})
		if wd := d.wire {
			r.report_diag('${iface} (functional listener)', wd)
		}
	}
}

// diag_server_loop answers UDS requests (rx 0x7E0 / tx 0x7E8) over software ISO-TP on the
// channel's bus, until stopped.
fn (mut r Run) diag_server_loop(iface string, row string, server uds.Server, ready int) {
	defer {
		r.done()
	}
	ctl := r.ctl
	// Server side: transmit responses on 0x7E8, receive requests on 0x7E0
	// (the mirror of the tester's tx 0x7E0 / rx 0x7E8).
	mut ch := isotp.open_software_as(iface, row, 0x7E8, 0x7E0, false) or {
		r.open_failed(ready, 'cannot open ${iface}: ${err}')
		return
	}
	r.loop_is(ready, '')
	ch.stop_requested = fn [ctl] () bool {
		return !ctl.running
	}
	mut srv := server
	for r.ctl.running {
		req := ch.recv(50) or {
			srv.idle()
			continue
		}
		resp := srv.handle(req)
		if resp.len > 0 {
			ch.send(resp) or {}
		}
	}
	ch.close()
	r.report_diag('${iface} (uds server)', ch.diagnostics()) // after the close: see sim_loop
}

// doip_listen binds one simulated DoIP entity: the same uds.Server the CAN path serves,
// behind a real TCP listener plus the UDP socket that answers discovery. Synchronous, so the
// caller learns about a bind failure before any test runs.
fn doip_listen(host string, port int, cfg doip.ServerCfg, srv uds.Server) !&doip.DoipServer {
	// sim.DoipHost owns the wire policy, so the GUI cannot drift from it.
	mut hst := &sim.DoipHost{
		server: srv
	}
	mut s := hst.entity_for(cfg)
	s.listen(host, port) or { return error('DoIP listen ${host}:${port} failed: ${err}') }
	return s
}

// Announcer is one bound entity waiting to announce, held until the script environment exists.
struct Announcer {
mut:
	srv  &doip.DoipServer
	name string
}

// doip_announce sends the power-on announcements, reporting a failure rather than dropping it,
// once no loop of the run is opening (5 s at most, as cmd/script waits before its scripts): a
// host that waits for the run and then listens hears the sequence. Counted like a bus loop: the
// wait ends at a stop, and the sequence is sliced on the entity's `stopping`, which its close
// sets, so a stop ends it within ~50 ms and no sink is called after stop has returned.
fn (mut r Run) doip_announce(mut s doip.DoipServer, name string) {
	defer {
		r.done()
	}
	r.wait_ready(5000)
	if !r.ctl.running {
		return
	}
	s.announce() or { r.say('${name}: announce failed: ${err}') }
}

// doip_serve_loop runs an already-bound entity until stop closes it — counted, so a stop has
// the port free when it returns and the next start on the same endpoint can bind it.
fn (mut r Run) doip_serve_loop(mut s doip.DoipServer) {
	defer {
		r.done()
	}
	r.counted()
	spawn r.doip_udp_loop(mut s)
	for r.ctl.running {
		// A timeout is the normal case (no tester connected), not a failure.
		s.accept_and_serve(200) or { continue }
	}
}

// doip_udp_loop answers vehicle-identification requests, so Discover finds the entity.
fn (mut r Run) doip_udp_loop(mut s doip.DoipServer) {
	defer {
		r.done()
	}
	for r.ctl.running {
		s.serve_udp_once(200) or { continue }
	}
}

// build_node delegates to sim.from_project. This used to be a copy of the GUI's builder
// ("mirror src/main.v"), which is how end-to-end protection reached the GUI and not this
// runner — the one CI and runtests.sh use, so a protected project would have been scored
// against unprotected traffic.
fn (mut r Run) build_node(db candb.Database, cfg project.NodeCfg) sim.SimEcu {
	// A protect: entry naming a message or signal that is not there applies nothing, and the
	// run would otherwise score a protected project against unprotected traffic without a word.
	for w in sim.validate_cfg(db, cfg) {
		r.say('${cfg.name}: ${w}')
	}
	return sim.from_project(db, cfg)
}

// described_system is the system.toml sysview.find_system finds for the project, loaded; an empty
// model, which describes nothing, when there is none.
fn described_system(proj_path string, proj project.Project, o Options) sysview.System {
	mut refs := []string{}
	for c in proj.channels {
		refs << c.databases
	}
	path := sysview.find_system(proj_path, refs) or { return sysview.System{} }
	sys := sysview.load(path) or {
		o.err('${path} could not be read (${err}); simulated servers answer from the project')
		return sysview.System{}
	}
	o.out('described: ${path}')
	return sys
}

// report_diag prints what one handle counted that no frame carried, if anything (#213).
fn (mut r Run) report_diag(what string, d transport.BusDiagnostics) {
	if !d.is_empty() {
		r.say('${what}: ${d.str()}')
	}
}

// row_db is row `i`'s databases, loaded (and its reader notes printed) once.
fn row_db(mut cache map[int]candb.Database, chs []project.Channel, i int, proj_dir string, mut files DbFiles) candb.Database {
	if db := cache[i] {
		return db
	}
	db := load_channel_db(chs[i], proj_dir, mut files)
	cache[i] = db
	return db
}

// row_sources is each of a row's databases as the run opened it (DbFiles opens a file once).
fn row_sources(ch project.Channel, proj_dir string, mut files DbFiles) []candb.Database {
	refs := ch.databases.map(project.resolve_asset(proj_dir, it))
	_, sources, _ := candb.merge_through(refs, mut files)
	return sources
}

// j1939_wire_key is the wire a row's J1939 reading is decided for: its destination.
fn j1939_wire_key(ch project.Channel) string {
	return transport.destination_key_for(ch.adapter, ch.iface)
}

// reads_j1939 is whether row `ch`'s wire reads as J1939 in this run (j1939_wires).
pub fn (r &Run) reads_j1939(ch project.Channel) bool {
	return r.j1939_wires[j1939_wire_key(ch)] or { false }
}

// nm_wires is every CAN wire's NM configuration (nm.configure): the rows on it, enabled or not,
// and each one's database files.
fn nm_wires(sys &sysview.System, chans []project.Channel, proj_dir string, mut files DbFiles) map[string]nm.Config {
	mut rows := map[string][]project.Channel{}
	mut order := []string{}
	for ch in chans {
		if ch.kind() != .can {
			continue
		}
		k := j1939_wire_key(ch)
		if k !in rows {
			order << k
		}
		rows[k] << ch
	}
	mut out := map[string]nm.Config{}
	for k in order {
		rs := rows[k] or { continue }
		mut dbs := []candb.Database{}
		for ch in rs {
			dbs << row_sources(ch, proj_dir, mut files)
		}
		if cfg := nm.configure(sys, rs, dbs) {
			out[k] = cfg
		}
	}
	return out
}

// nm_config is row `ch`'s wire's NM configuration in this run (nm_wires); none where it has none.
pub fn (r &Run) nm_config(ch project.Channel) ?nm.Config {
	return r.nm_wires[j1939_wire_key(ch)] or { return none }
}

// load_channel_db merges every DBC attached to a channel into one catalog (first definition of
// an id wins) through candb.merge_through — see the GUI's merge_dbs. Having one merge each is how
// the same project came to mean two different databases.
fn load_channel_db(ch project.Channel, proj_dir string, mut files DbFiles) candb.Database {
	// Resolved against the PROJECT's directory, exactly as the GUI does. runtests.sh changes to
	// the repository root before running, so a project kept anywhere else had its relative
	// `databases:` entries opened as written — the load failed, the database came back empty,
	// and the simulation transmitted nothing with no error anywhere.
	refs := ch.databases.map(project.resolve_asset(proj_dir, it))
	db, _, notes := candb.merge_through(refs, mut files)
	// what could not be opened, and what the ARXML reader had to skip: on stderr, because a
	// refused database otherwise surfaces as failing tests with no line saying why
	for n in notes {
		files.err('${ch.name}: ${n}')
	}
	// what the row's profile names that these databases lack: asked of them as loaded, since the
	// row's own database no longer declares a window the profile says is not populated
	for w in ch.learned_notes(db) {
		files.err('warning: ${w}')
	}
	// as the row builds its frames from it: with what its profile learned, and its fill
	return ch.row_db(db)
}

// DbFiles opens the run's databases: each reference once and each ARXML FILE once, however
// many of its clusters rows name (a system description is hundreds of MB to read and hash), and
// the SAME parse for every question asked of it — the rate check before the run and the row
// databases the run uses, so a file replaced between the two cannot make them disagree.
struct DbFiles {
	err  fn (string) @[required]
	said []string // what the load said, which the run does not say again
mut:
	refs         map[string]candb.Loaded // by canonical reference
	failed       map[string]string
	arxml        map[string]candb.Arxml // by real path
	arxml_failed map[string]string      // by real path: a broken file is read once, not per cluster
}

// database_at is the database a resolved reference loads, none where it does not
// (project.DatabaseLookup: the rate check).
fn (mut f DbFiles) database_at(ref string) ?candb.Database {
	l := f.opened(ref) or { return none }
	return l.db
}

// open is `ref` for a merge (candb.DatabaseSource): as this run opened it, its notes but the
// records a DBC does not read where the load said them (databases_unread).
fn (mut f DbFiles) open(ref string) !candb.Loaded {
	l := f.opened(ref)!
	return candb.Loaded{
		...l
		notes: l.notes.filter(it !in l.unread || it !in f.said)
	}
}

// opened is `ref` as this run opened it: once, its failure kept as its outcome.
fn (mut f DbFiles) opened(ref string) !candb.Loaded {
	key := candb.canonical_database_ref(ref)
	if why := f.failed[key] {
		return error(why)
	}
	if l := f.refs[key] {
		return l
	}
	l := f.open_new(ref) or {
		f.failed[key] = err.msg()
		return err
	}
	f.refs[key] = l
	return l
}

fn (mut f DbFiles) open_new(ref string) !candb.Loaded {
	file, cluster := candb.split_database_ref(ref)
	if !candb.is_arxml_path(file) {
		return candb.open_database(ref)
	}
	k := os.real_path(file)
	if why := f.arxml_failed[k] {
		return error(why)
	}
	if k !in f.arxml {
		f.arxml[k] = candb.load_arxml_file(file) or {
			f.arxml_failed[k] = err.msg()
			return err
		}
	}
	return f.arxml[k].loaded(cluster, os.base(file))
}

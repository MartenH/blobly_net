module main

import os
import time
import rowrule
import blobly.project
import blobly.candb
import blobly.transport
import loadrule
import blobly.telem
import blobly.isotp
import blobly.uds
import blobly.sysview
import blobly.flash
import blobly.sim
import blobly.script
import blobly.canlog
import blobly.doip
import blobly.someip
import blobly.j1939
import blobly.nm
import blobly.lin
import vgui

// doip_watch owns one entity's socket for the life of a run: it binds while the channel and
// its ECU are ticked, and closes when either is not.
//
// It never blocks on accept. accept_and_serve() applies its timeout to ACCEPTING and then
// serves the connection until the peer disconnects or the 60-second idle timeout, so a
// supervisor that also served could not observe a toggle while a tester held the session open —
// the "offline" ECU went on answering. Serving happens in doip_serve(); close() from here
// interrupts it, which is what makes switching an ECU off actually take effect.
// `pi` is the project row the entity is hosted for: every question the watcher asks is of that
// row (hostrule), never of a row found by its name and interface. `who` is how its Log lines name
// the row (rowrule.label): of two rows sharing a name, which one failed to bind.
fn doip_watch(app &App, pi int, who string, pch project.Channel, ent sim.DoipEntity, key string, gen u64) {
	// A RUN WORKER, though it takes longer to see than the others: it reads app.chans through
	// doip_should_host -> hostrule rather than touching the array by name, which is why it
	// survived a grep for `.chans` in this function and was the last one counted.
	defer {
		release_run_worker(app)
	}
	mut a := unsafe { app }
	host, port := pch.doip_endpoint()
	cfg := ent.cfg // built by sim.doip_entity, so the GUI announces exactly as headless does
	mut hst := &sim.DoipHost{
		server: ent.server
	}
	mut srv := &doip.DoipServer(unsafe { nil })
	mut bound := false
	mut warned := false
	// This RUN only. Checked with running, so a supervisor that slept through a Stop/Start pair
	// exits instead of acting on a run that is not its own.
	for a.running && a.run_gen == gen {
		want := a.doip_should_host(pi, key)
		if bound && !want {
			srv.close() // interrupts an in-progress session, not just the accept
			bound = false
			// Let a later failure speak again: cleared only on a successful bind, toggling off
			// and on to retry a held port produced no Log line at all, leaving the channel idle
			// and silent — which is what this PR set out to stop.
			warned = false
			// Generation-checked here TOO. Guarding only the bind-failure path left this one:
			// an old watcher between its close() and this call, while a Stop/Start/re-enable
			// published a replacement, would deregister the NEW run's live listener.
			a.doip_forget_if_current(pi, pch, gen)
			a.notify('${who}: DoIP entity stopped — ${host}:${port} released')
		} else if !want || !bound {
			if want && !bound {
				// Rebuild the announcement from what the server SERVES now: a tester may have
				// written 0xF190 since the last bind, and the startup cfg would advertise the
				// original while the server returned the new one.
				mut cur := cfg
				if v := hst.server.dids[u16(0xF190)] {
					// Rebuild only the VIN. server_cfg() carries identity alone, so using it
					// here silently reset announce_count/interval/to to their defaults — an
					// ECU configured silent would start announcing after a toggle.
					cur = doip.ServerCfg{
						...cfg
						vin: v.bytestr()
					}
				}
				if s := a.doip_bind(cur, host, port, mut hst) {
					srv = s
					bound = true
					warned = false
					// Decide and publish ATOMICALLY. Checking first and publishing after leaves a
					// window: Stop can run between them, snapshot an empty host map, and this
					// socket is then inserted behind it — leaking past Stop and failing the
					// next Start against itself. doip_publish_if_current does both under the
					// same mutex Stop takes.
					if !a.doip_publish_if_current(pi, pch, ent, srv, gen, key) {
						srv.close()
						bound = false
					} else {
						spawn doip_serve(app, mut srv)
						spawn doip_udp_worker(app, mut srv)
						// Power-on announcements, in the background: count × interval is 1.5s
						// by default and Start must not block on it.
						spawn doip_announce_worker(app, mut srv, who)
						// cur.vin, not ent.announce: a tester may have written 0xF190 since
						// Start, and naming the startup VIN here would report an identity the
						// entity neither announces nor serves — the split this PR exists to
						// prevent, in the surface an operator actually reads.
						a.notify('${who}: DoIP entity on ${host}:${port}, logical address 0x${pch.ecu_addr:04X}, VIN ${cur.vin}')
					}
				} else {
					// The generation again — an old supervisor that lost the bind race to a
					// new run would otherwise run this path and deregister the NEW run's live
					// listener, target and channel state. Checked inside the bare `else` so
					// `err` stays in scope.
					if a.running && a.run_gen == gen && !warned {
						// Once, not every tick. And DROP the target: whatever the cause, we are
						// not listening — leaving it selectable would point the panel at
						// whatever else owns that endpoint and report the wrong ECU's answers.
						a.notify('${who}: cannot bind ${host}:${port} — ${err}')
						a.doip_forget_if_current(pi, pch, gen)
						warned = true
					}
				}
			}
			time.sleep(200 * time.millisecond)
			continue
		}
		time.sleep(200 * time.millisecond)
	}
	if bound {
		srv.close()
	}
}

// doip_announce_worker sends the power-on announcements, reporting a failure to the Log rather
// than dropping it — a silent ECU that was supposed to announce is exactly the thing a bench
// would waste an hour on.
fn doip_announce_worker(app &App, mut s doip.DoipServer, name string) {
	mut a := unsafe { app }
	s.announce() or { a.notify('${name}: announce failed: ${err}') }
}

// doip_serve runs one bound entity's TCP side until it is closed.
fn doip_serve(app &App, mut s doip.DoipServer) {
	mut a := unsafe { app }
	for a.running && !s.is_stopping() {
		s.accept_and_serve(200) or { continue } // a timeout is the normal case
	}
}

// doip_udp_worker answers vehicle-identification requests, so Discover finds the entity.
// Exits on is_stopping() as well as app.running, which the next Start REUSES: a worker that had
// not yet observed the brief false would otherwise hot-spin against its own closed sockets.
fn doip_udp_worker(app &App, mut s doip.DoipServer) {
	mut a := unsafe { app }
	for a.running && !s.is_stopping() {
		s.serve_udp_once(200) or { continue }
	}
}

// notify_gen logs `msg` iff `gen` is still the LIVE, RUNNING measurement — the gate every
// WORKER-side failure notify must pass, with the check and the append in ONE take of app.mu:
// a check that unlocks before the append can straddle a Stop/Start and log a stale worker's
// failure into the replacement run, and after a plain Stop run_gen is unchanged, so `running`
// matters too — an obsolete worker must not narrate a run that is over (codex #141 r2).
fn notify_gen(app &App, gen u64, msg string) {
	mut a := unsafe { app }
	a.mu.lock()
	live := a.running && a.run_gen == gen
	if live {
		a.log_append_locked(msg)
	}
	a.mu.unlock()
	if live {
		vgui.wake()
	}
}

// sim_loop runs a channel's simulated ECUs on its bus: emit cyclic frames + answer
// request/response rules. Driver-free on inproc:, real on vcan0/can0.
fn sim_loop(app &App, sc SimCfg, gen u64, anns []nm.Announce) {
	// This loop resolves its tap through open_tap_on, whose bitrate_iface walks app.chans
	// UNLOCKED — the thing open_tap_phys's comment (bus.v) forbids a worker from doing — so it
	// holds a census slot like every rx_loop does. (The still-on check further down is under
	// a.mu and is not the reason.) It held none, and a rebuild could replace the array under it.
	defer {
		release_run_worker(app)
	}
	a := unsafe { app }
	tap := app.open_tap_on(sc.iface, org_tx_sim, sc.pch.name) or {
		mut al := unsafe { app }
		al.elog('sim ${sc.iface}: ${err}')
		// consumer_failed only counts, and the count is read only by the replay gate — on a
		// non-replay run a dead sim was discoverable only by the absence of its traffic.
		// Gen-gated like every worker notify: a stale sim's late failure is not this run's.
		notify_gen(app, gen, '${sc.pch.name}: simulation could not open ${sc.iface} — ${err}')
		consumer_failed(a, sc.iface, gen)
		return
	}
	// its frames in the row's own format, which on a wire two rows dispute the wire has not (#384)
	mut bus := transport.row_framed(tap, sc.iface, sc.pch.name)
	consumer_attached(a, sc.iface, gen)
	mut engine := sim.Engine{}
	// Alive counters for the whole run, not just across one rebuild: an ECU switched OFF leaves
	// the engine, so state kept only in the previous engine is lost and switching it back on
	// restarts its counter at zero — a backward jump a checking receiver rejects. A change send's
	// burst and delay boundary are carried too, so toggling one ECU does not cut another's.
	mut carry := sim.Carry{}
	mut local_gen := u64(0) // rebuild when a.sim_gen changes (ECU enable/disable)
	mut local_msg_gen := u64(0) // and the messages switched off when a.sim_msg_gen does
	mut built := false
	send, mut held := sim.sends_on(mut bus)
	t0 := time.sys_mono_now()
	for a.running {
		// A CHANNEL THAT HAS LEFT THE RUN takes its simulation with it. rx_loop disables a
		// channel whose adapter failed, and this loop only watched `a.running` — so a simulated
		// ECU went on transmitting into a port that had gone, discarding every failure.
		a.mu.lock()
		// BY ROW. A hand-edited project can carry the same channel name on two buses — or on one
		// (#575) — and matching on the name let an unrelated enabled row keep this simulation
		// alive after its own channel was switched off, transmitting onto a bus nobody had asked
		// for. app.chans is built 1:1 from the project rows, so the row is at its own index.
		still_on := sc.proj_idx >= 0 && sc.proj_idx < a.chans.len
			&& a.chans[sc.proj_idx].proj_idx == sc.proj_idx && a.chans[sc.proj_idx].enabled
		a.mu.unlock()
		if !still_on {
			// PARKED, not finished. Leaving outright stopped the transmission — which was the
			// point, since rx_loop takes a dead destination's rows out of the run — but nothing
			// respawns a simulation: start() is its only spawner, so a channel disabled and
			// re-enabled during a run came back with a reader, taps and no simulated ECUs at all
			// until the whole run was restarted.
			//
			// Parking has to keep READING, though. The tap stays subscribed, so a loop that only
			// slept would move the traffic into the socket and the 8192-frame inproc queue rather
			// than drop it: on re-enable the ECU would answer requests put to it while it was
			// switched off, seconds late, and a queue allowed to fill drops frames for everyone
			// sharing the wire. Read and discard. recv's own 5 ms timeout paces an idle bus, so
			// the drain ends on the first empty read and the sleep only bounds the retry rate.
			engine.end_connections(send)
			for _ in 0 .. 1024 {
				bus.recv(5) or { break }
			}
			time.sleep(20 * time.millisecond)
			continue
		}
		if !built || a.sim_gen != local_gen {
			built = true
			local_gen = a.sim_gen
			a.mu.lock()
			off := a.switched_off_locked(sc.proj_idx)
			local_msg_gen = a.sim_msg_gen
			a.mu.unlock()
			engine.save_state(mut carry) // fold the outgoing engine's state in first
			// a transfer in progress goes on (a BAM, a connection sent or answered), so a rebuild
			// does not cut it short on the wire
			engine = engine.carried()
			for n in sc.nodes {
				if !off.node(n.name) {
					engine.ecus << build_node(sc.db, n)
				}
			}
			engine.attach_announcements(anns)
			// before the carried state: where each tracked message stood in its occurrences
			track, _ := sc.pch.track.rejoined(sc.db) // a transfer in it as its message
			engine.attach_track(track)
			engine.restore_state(carry)
			engine.switch_off(off)
		} else if a.sim_msg_gen != local_msg_gen {
			a.mu.lock()
			off := a.switched_off_locked(sc.proj_idx)
			local_msg_gen = a.sim_msg_gen
			a.mu.unlock()
			engine.switch_off(off)
		}
		// serve_pass applies ONE fault source, the module's table — Lua's sim.fault() writes it too.
		// The panel used to write a map on App that only the panel read, so a script launched
		// from the Script panel reported success and changed nothing on the bus.
		sim.serve_pass(mut engine, mut bus, send, t0, sc.iface, sc.proj_idx, sc.pch.name)
		for note in engine.take_notes() {
			notify_gen(app, gen, '${sc.pch.name}: simulation: ${note}')
		}
	}
	engine.end_connections(send)
	held.let_go()
	bus.close()
}

// expire_every_ms is how often a run resolves the emissions whose echo never came: well inside the
// echo window (wiretap.default_window_ms), so a bus that fell silent still marks its last rows.
const expire_every_ms = 50

// pending_expiry_loop resolves the emissions whose echo never came while run `gen` is on. Expiry
// otherwise rides on the next emission or the next received frame, so on a bus that falls silent
// — a disconnected bench, the very case the mark is for — the last rows would stay unresolved. A
// run worker, its slot reserved by start().
fn pending_expiry_loop(app &App, gen u64) {
	defer {
		release_run_worker(app)
	}
	mut a := unsafe { app }
	for {
		a.mu.lock()
		live := a.running && a.run_gen == gen
		if live {
			a.expire_pending_locked(a.since_ms())
		}
		a.mu.unlock()
		if !live {
			return
		}
		time.sleep(expire_every_ms * time.millisecond)
	}
}

// diag_server_loop runs the native UDS server (mirror of the tester: rx 0x7E0, tx 0x7E8)
// so the Diagnostics panel + Lua scripts work driver-free against simulated channels.
// uds_node_loop answers one simulated ECU's diagnostic requests on its own addresses.
// consumer_attached reports one in-process consumer as attached to its bus -- or as having
// given up, which counts the same here: the gate exists so replay does not transmit into a bus
// nobody is subscribed to yet, and a consumer that will never attach must not hold it shut.
// Exactly once per spawned consumer, or the gate waits for an arrival that cannot come.
fn consumer_attached(app &App, iface string, gen u64) {
	mut a := unsafe { app }
	k := transport.destination_key(iface)
	a.mu.lock()
	if a.run_gen == gen {
		a.consumers_ready[k]++ // a LEFTOVER from the previous run counts towards nothing
	}
	a.mu.unlock()
}

// consumer_failed records one in-process consumer that could not attach at all. Separate from
// consumer_attached because the gate must not open on it: a simulated ECU that never subscribed
// is missing from the experiment, and a replay that starts anyway produces a recording of the
// wrong bench while looking like an ordinary run.
fn consumer_failed(app &App, iface string, gen u64) {
	mut a := unsafe { app }
	k := transport.destination_key(iface)
	a.mu.lock()
	if a.run_gen == gen {
		a.consumers_failed[k]++
	}
	a.mu.unlock()
}

// consumer_expected records one consumer about to be spawned. Under the lock, because a
// consumer of the PREVIOUS run can still be attaching while this one starts: V's maps are not
// safe against concurrent mutation, and locking only the reader's side protects nothing.
fn consumer_expected(mut app App, iface string, gen u64) {
	k := transport.destination_key(iface)
	app.mu.lock()
	if app.run_gen == gen {
		app.consumers_want[k]++
	}
	app.mu.unlock()
}

fn uds_node_loop(app &App, pi int, pch project.Channel, iface string, name string, rx u32, tx u32, ext bool, fid u32, fext bool, srv uds.Server, settings isotp.Settings, gen u64) {
	// A RUN WORKER LIKE ANY OTHER. It resolves its tap with open_tap_on, whose bitrate_iface
	// walks app.chans unlocked — the exact thing open_tap_phys's comment (bus.v) forbids a
	// worker from doing — so a rebuild after Stop could replace that array under it.
	defer {
		release_run_worker(app)
	}
	a := unsafe { app }
	mut s := srv
	mut ch := &isotp.SoftChannel(unsafe { nil })
	// the node's physical channel and, when it answers one, its functional listener: opened,
	// closed and answered TOGETHER, so a node switched off answers neither
	mut link := uds.NodeLink{}
	mut open := false
	mut reported := false
	mut open_err_said := false
	// made once for the loop and given to every channel and functional join it opens
	// a run worker: a Stop abandons an answer still being segmented (#347)
	stop := fn [a, gen] () bool {
		return !a.running || a.run_gen != gen
	}
	mut join_iface := ''
	mut join_open := fn () !transport.Bus {
		return error('no functional id')
	}
	defer {
		if open {
			report_func_leaves(app, gen, pch.name, link.close())
		}
	}
	for a.running {
		s.idle() // S3 runs while the node is switched off or its bus will not open, too
		a.mu.lock()
		on := a.switched_off_locked(pi).answers(name) // the ECU's tick and its UDS tick
		a.mu.unlock()
		if !on {
			if !reported {
				reported = true
				consumer_attached(a, iface, gen) // switched off: nothing will subscribe, do not wait for it
			}
			// CLOSE it, do not merely stop answering. Two things go wrong otherwise, and the
			// previous two attempts each fixed one: leaving recv running answers a First Frame
			// with Flow Control, so the "offline" ECU is still visible on the wire; and merely
			// skipping recv leaves requests queued on the open channel, which are answered
			// late once the ECU comes back. A closed channel does neither.
			if open {
				report_func_leaves(app, gen, pch.name, link.close())
				open = false
			}
			time.sleep(50 * time.millisecond)
			continue
		}
		if !open {
			// on a TAPPED bus: an ISO-TP response is several CAN frames, and a simulated ECU
			// answering diagnostics must be attributed like any other thing we transmit.
			// pch: this node's OWN channel — two entries can share one interface, and the
			// simulated ECUs of the second must not be attributed to the first.
			tapped := a.open_tap_on(iface, org_tx_sim, pch.name) or {
				if !open_err_said {
					open_err_said = true
					// once PER FAILURE EPISODE, not per 200ms retry: the retry is the
					// recovery, the silence was the bug — a UDS node that never came up
					// said nothing, forever. The flag resets on success below, so a later
					// outage of this long-lived worker speaks again.
					notify_gen(app, gen,
						'${pch.name}: UDS node could not open ${iface} — ${err} (retrying)')
				}
				time.sleep(200 * time.millisecond)
				continue
			}
			ch = isotp.on_bus(transport.row_framed(tapped, iface, pch.name), a.bitrate_iface(iface),
				tx, rx, ext) or {
				if !open_err_said {
					open_err_said = true
					notify_gen(app, gen,
						'${pch.name}: UDS node could not bind ISO-TP on ${iface} — ${err} (retrying)')
				}
				time.sleep(200 * time.millisecond)
				continue
			}
			ch.settings = settings // sim.UdsNode.isotp_settings, checked against the row
			ch.stop_requested = stop
			if fid != 0 {
				// receive-only, one per wire whatever the number of nodes: the answers go out on
				// the physical channel's tap, attributed there; this only hears the broadcasts
				// the opener is made again only when the row's interface reads otherwise
				biface := a.bitrate_iface(iface)
				if biface != join_iface {
					join_iface = biface
					join_open = fn [join_iface] () !transport.Bus {
						return transport.open(join_iface)!
					}
				}
				fsub := uds.functional_join(join_iface, fid, fext, join_open) or {
					if !open_err_said {
						open_err_said = true
						notify_gen(app, gen,
							'${pch.name}: UDS node could not listen on functional id 0x${fid:X} on ${iface} — ${err} (retrying)')
					}
					ch.close()
					time.sleep(200 * time.millisecond)
					continue
				}
				link.func << fsub
			}
			link.phys = ch
			open = true
			open_err_said = false // this episode ended in recovery; the next one may speak
			if !reported {
				reported = true
				consumer_attached(a, iface, gen)
			}
		}
		s.serve_step(mut link, 50) or {
			time.sleep(50 * time.millisecond) // a failed bus: back off rather than spin
		}
	}
}

// report_func_leaves puts in the Log what a node's functional listener lost: requests dropped
// from its full queue, and — from the last node off the wire — the listener's own diagnostics.
// Gated on the run generation only, so the close at the end of a run still reports it.
fn report_func_leaves(app &App, gen u64, who string, leaves []uds.FuncLeave) {
	mut a := unsafe { app }
	for l in leaves {
		mut parts := []string{}
		if l.queue_dropped > 0 {
			parts << '${l.queue_dropped} functional request(s) to 0x${l.fid:X} dropped from a full queue'
		}
		if wd := l.wire {
			if !wd.is_empty() {
				parts << 'functional listener ${wd.str()}'
			}
		}
		if parts.len == 0 {
			continue
		}
		a.mu.lock()
		if a.run_gen == gen {
			a.log_append_locked('${who}: ${parts.join('; ')}')
		}
		a.mu.unlock()
		vgui.wake()
	}
}

fn diag_server_loop(app &App, iface string, chan_name string, server uds.Server, gen u64) {
	// Same as uds_node_loop above: open_tap_on resolves through bitrate_iface, which walks
	// app.chans, so this loop holds a census slot for as long as it is in the run.
	defer {
		release_run_worker(app)
	}
	a := unsafe { app }
	// its OWN channel: two channels can share a wire, and resolving the name from the interface
	// picks whichever is listed first — so a default server created for the second one had every
	// response attributed to its neighbour
	tapped := a.open_tap_on(iface, org_tx_sim, chan_name) or {
		notify_gen(app, gen, '${chan_name}: UDS server could not open ${iface} — ${err}')
		consumer_failed(a, iface, gen)
		return
	}
	mut ch := isotp.on_bus(transport.row_framed(tapped, iface, chan_name), a.bitrate_iface(iface), diag_rx_id,
		diag_tx_id, false) or {
		notify_gen(app, gen,
			'${chan_name}: UDS server could not bind ISO-TP on ${iface} — ${err}')
		consumer_failed(a, iface, gen)
		return
	}
	// a run worker: a Stop abandons an answer still being segmented (#347)
	ch.stop_requested = fn [a, gen] () bool {
		return !a.running || a.run_gen != gen
	}
	consumer_attached(a, iface, gen)
	mut srv := server
	for a.running {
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
}

// health_msg words a fault-ladder transition for the Log. BUS-OFF carries the diagnosis
// hints: it is the state a bench actually hits, and the naked word helps nobody at 2am.
fn health_msg(iface string, from transport.BusHealth, to transport.BusHealth) string {
	base := '${iface}: bus ${transport.health_name(to)}'
	return match to {
		.bus_off {
			'${base} — the controller LEFT the bus; nothing transmits until it recovers (shorted/unterminated wire, or a bitrate every other node rejects?)'
		}
		.error_passive {
			'${base} — error counters over 128: this node no longer signals errors actively'
		}
		.warning {
			'${base} — error counters climbing (over the warning limit)'
		}
		.ok {
			if from != .unknown {
				'${base} — recovered'
			} else {
				base
			}
		}
		.unknown {
			// reachable only if a future caller drops the != .unknown gate — say something
			// legible rather than a trailing-space fragment
			'${iface}: bus state changed'
		}
	}
}

// diag_msg words a change in a wire's diagnostics for the Log: what is new since the last line
// and the total since open, so a reader can tell a burst from a steady leak — or, when a count
// FELL, that the backend was reopened under the row (a reader handoff on a wire that is not
// shared) and the totals start again.
fn diag_msg(iface string, from transport.BusDiagnostics, to transport.BusDiagnostics) string {
	if to.fell(from) {
		if to.is_empty() {
			return '${iface}: reopened — nothing counted yet'
		}
		return '${iface}: reopened — counts since: ${to.str()}'
	}
	return '${iface}: +${to.minus(from).short().replace(' · ', ', +')} — since open: ${to.str()}'
}

// current_db_paths_locked is a row's database references, resolved: the row's CURRENT
// references, read with the project path they resolve against — `ch` is a copy a worker took,
// unlocked, before a Save As may have rebased both together (#440). _locked: the caller holds
// app.mu, which is what makes the pair one reading. script_db and replay_db both ask it.
fn (a &App) current_db_paths_locked(ch Chan) []string {
	mut at := -1
	for i, c in a.chans {
		if c.proj_idx == ch.proj_idx && c.name == ch.name {
			at = i
			break
		}
	}
	dbs := if at >= 0 { a.chans[at].databases } else { ch.databases }
	return dbs.map(a.resolve_asset(it))
}

// script_db is one channel's merged database for a script: the channel's files, RESOLVED against
// the project (round 13 — the raw project-relative strings opened against the process working
// directory), read through candb's loader. From the FILES, not from app.dbs — so unlike the
// simulation, which is built from app.dbs (#445), a script does not see the DBC editor's unsaved
// copy: a script launched while stopped runs beside an editable Configuration panel whose
// structural edits rebuild app.dbs, and rebuild_from_proj repopulates that array outside app.mu,
// so no reader-side lock can make a snapshot of it whole (codex on #273 rounds 22–23). A loader
// that needs no shared array needs no lock; the script sees the saved file, as the headless
// runner does. Only the project path is read under the lock.
fn (a &App) script_db(ch Chan) (candb.Database, []candb.Database) {
	mut al := unsafe { a }
	al.mu.lock()
	paths := a.current_db_paths_locked(ch)
	mut fill := ch.fill
	mut profile := ch.profile
	for c in a.chans {
		if c.proj_idx == ch.proj_idx && c.name == ch.name {
			fill = c.fill
			profile = c.profile
			break
		}
	}
	al.mu.unlock()
	// WITH THE REPORT: a file deleted or broken since the project was loaded, or a reader note,
	// would otherwise hand the script an empty or partial database and let it fail on "unknown
	// message" with nothing in the Log to say the reload was the cause (round 24)
	db, sources, notes := candb.merge_with_sources(paths, candb.open_database)
	for n in notes {
		al.notify('script: ${ch.name}: ${n}')
	}
	return project.built_from(db, profile, fill), sources
}

// row_is_mine_locked: may a worker spawned for run `gen` into row `ci` of `iface` write to
// a.chans[ci]? Under app.mu. The generation says the RUN is the one it was spawned into; the
// bounds and the interface say the ROW is. Both are needed, because Stop leaves the generation
// where it was and so does a project load — so a vendor open that blocked for seconds, outlived
// Stop AND a File ▸ Open, and then failed, passed the generation check alone and wrote into the
// NEW project's array: out of bounds, or onto whatever row now sat at that index (#140). One
// spelling for every row write in rx_loop; the Log lines beside them are the RUN's and need only
// the generation — a wire that failed to open is news whether or not its row still exists.
fn (a &App) row_is_mine_locked(ci int, iface string, gen u64) bool {
	return a.run_gen == gen && ci < a.chans.len && a.chans[ci].iface == iface
}

// RxOpening is rx_loop's open of its wire (transport.Opening): stopped once the run `gen` is over.
struct RxOpening {
	app   &App
	iface string
	gen   u64
}

fn (o &RxOpening) open() !transport.Bus {
	return o.app.open_transport(o.iface)
}

fn (o &RxOpening) stopped() bool {
	return !o.app.running || o.app.run_gen != o.gen
}

fn rx_loop(app &App, ci int, iface string, gen u64) {
	// THE CENSUS SLOT WAS RESERVED BY THE SPAWNING THREAD; this side only releases it, and from
	// the first line, so the open-failure return below is covered like every other exit. It used
	// to be taken here, after a successful open — which left an rx_loop inside `open_transport`
	// counted by nobody, and a CANsub open is seconds (#125). See App.run_workers.
	defer {
		release_run_worker(app)
	}
	// STOPPABLE: an open can wait seconds — a CANsub's, or a CAN bridge's for the bridge it started
	// to dial in — and it belongs to this run, so the run's Stop ends the wait. A late open closes
	// its bus when it lands.
	mut bus := transport.open_stoppable(&RxOpening{
		app:   unsafe { app }
		iface: iface
		gen:   gen
	}) or {
		if err.msg() == transport.open_stopped_note {
			return // the run ended while this wire was opening: nothing to report about the wire
		}
		mut al := unsafe { app }
		al.elog('rx ${iface}: ${err}')
		mut a := unsafe { app }
		a.mu.lock()
		// Same generation guard as the teardown below: opening can fail slowly, so a PREVIOUS
		// run's failure can land after the new loop has opened and published readiness. Clearing
		// the flag then would leave the current run with a monitor nobody counts — every emission
		// after it recorded as having no watcher, and its echo read as the ECU's.
		mut say := false
		if a.run_gen == gen {
			if a.row_is_mine_locked(ci, iface, gen) {
				a.chans[ci].running = false
				a.chans[ci].spawning = false // release the guard, or it can never be re-enabled
			}
			// Append UNDER THE SAME take of the lock as the flags: a check that unlocks
			// first can straddle a Stop/Start and narrate the replacement run (codex #141
			// r2 — the exact gap the guard exists for, one layer up). And say it at all,
			// not only eprintln: on the Windows GUI-subsystem exe stderr goes nowhere, and
			// two PCAN channels failing to open looked exactly like a healthy silent bus,
			// with the replay's "never came up" as the only audible symptom (maintainer's
			// bench, 2026-08-21). Worded for the WIRE: this loop is the destination's one
			// reader, so an aliased row shows no failure of its own yet is equally
			// unwatched. `running` is not required here: this failure belongs to the run
			// that spawned this loop, which run_gen just proved is still current.
			// NO READER IS COMING FOR THIS WIRE, recorded PER WIRE and not on this row. The row
			// stays ENABLED here — unlike the mid-run retire below, which disables every alias —
			// so nothing else records that the wire will never be narrated, and the transmit
			// tap's health rule read it as owned for the rest of the run and went quiet on a bus
			// with nobody watching it (codex round 3 on #349). Per wire because `start()` gives a
			// wire ONE reader however many rows alias it: written to this row alone, every
			// sibling alias stayed monitored-and-not-failed and the wire was owned anyway (round
			// 4). Under `run_gen == gen` like the line below rather than under the row guard: the
			// fact is about the WIRE this loop was opening, and it holds whether or not the row
			// is still this loop's.
			a.rx_open_failed[transport.wire_key(iface)] = true
			// A CANsub says how its name fared — the "not resolved" note is for exactly this line
			// (codex round 1 on #262).
			how := if n := transport.cansub_lookup_note(iface) { ' (${n})' } else { '' }
			a.log_append_locked('${iface}: open failed — ${err}${how} — nothing is monitoring this wire')
			say = true
		}
		a.mu.unlock()
		if say {
			vgui.wake()
		}
		return
	}
	mut a := unsafe { app }
	a.mu.lock()
	// Only for the run we belong to. Opening a bus takes time, so a loop from the PREVIOUS run
	// can arrive here after a restart — and since the teardown below is generation-guarded, the
	// flag it set would stay true with nobody reading: note_emit would then count a watcher that
	// does not exist and mark healthy traffic as never having reached the wire. And only for the
	// ROW we belong to (#140): a slow open that succeeds after a Stop and a project load would
	// otherwise index the new project's array here, before any of the guarded sites below.
	if !a.row_is_mine_locked(ci, iface, gen) {
		a.mu.unlock()
		bus.close()
		return
	}
	// The bus is open: from here a frame we emit can actually come back to us, which is what
	// `running` promises to note_emit's "is anyone watching?" check.
	a.chans[ci].running = true
	a.chans[ci].spawning = false
	// SAID FOR EVERY ROW, under the same take of the lock as `running`. The failure two
	// screens up has narrated itself since 2026-08-21; success never did, so a DoIP row
	// announced its entity while a CAN row came up in silence and "started" — the button's
	// one line — was the only word for all of them (2026-08-29). The same shape for every
	// backend: the row's name, the wire it opened. EVERY row on the wire, because aliases
	// share this one reader and would otherwise come up unannounced; and only while the run
	// is still on — a slow hardware open that completes after Stop leaves `run_gen` where it
	// was and `running` false, and a line then would record an open that ended before it
	// was written (codex round 2 on #256).
	// And the rows named are the ones start() would give a reader — monitorable(), which is
	// enabled AND a CAN row: a DoIP row without an `interface` keeps the default string and
	// would otherwise read as an alias of a real wire. Nothing at all if THIS row was unticked
	// while its open was pending: the loop below leaves at once and a successor announces
	// after its own open (codex round 4 on #256).
	if a.running && a.chans[ci].monitorable() {
		dest := transport.destination_key(iface)
		for c in a.chans {
			if c.monitorable() && transport.destination_key(c.iface) == dest {
				// A CANsub row says how its name was found — the lookup is the part of its
				// open that has been slow, and a line here beats a probe (2026-08-29).
				how := if n := transport.cansub_lookup_note(c.iface) { ' (${n})' } else { '' }
				a.log_append_locked('${c.name}: open on ${c.iface}${how}')
				// A Vector port that got the fallback receive queue says so here.
				if n := transport.vector_open_note(c.iface) {
					a.log_append_locked('${c.name}: ${n}')
				}
			}
		}
	}
	a.mu.unlock()
	chname := a.chans[ci].name
	// Built from the SAME `protect:` entries the simulation stamps with, so a project describes
	// each protected message once and both directions follow it. A separate "check this on
	// receive" declaration would let the two drift, and the drift would read as an ECU fault.
	// EVERY SimCfg on this interface, not the first. Two channel entries may share a bus — the
	// diagnostics setup already handles that — and stopping at the first meant later entries'
	// protected messages were never checked, or were checked against the wrong layout.
	mut verifiers := sim.VerifySet{}
	// BY DESTINATION. Two rows spelling one wire differently (`vector:1`, `vector:ch1`) each
	// observe the same traffic, and comparing the strings meant each port checked only its own
	// row's protected messages — so a frame arriving on the wire was verified against half the
	// project, and the missing half read as an ECU that had stopped stamping.
	want_dest := transport.destination_key(iface)
	for sc in a.sims {
		if transport.destination_key(sc.iface) != want_dest {
			continue
		}
		for w in verifiers.merge_into(sim.verifiers_for(sc.db, sc.nodes, sc.verify)) {
			a.notify('${iface}: ${w}')
		}
	}
	// the controller's fault ladder, polled ~1/s and reported on TRANSITIONS only — the
	// local last-state means no unlocked read of shared state, and the write is generation
	// -guarded like every other flag this loop owns
	mut last_health := transport.BusHealth.unknown
	// Seeded from the row, which a handoff has filled with the retiring reader's last reading:
	// a successor on a shared wire sees the same driver counters and must not narrate them
	// again as new. At Start the row was reset, so this is empty there (#213).
	a.mu.lock()
	mut last_diag := if ci < a.chans.len { a.chans[ci].diag } else { transport.BusDiagnostics{} }
	a.mu.unlock()
	mut next_health := i64(0)
	// What the wire's controller last disagreed with its row about (silence.v): narrated on change,
	// so a declared fault — a SocketCAN controller set otherwise on its host — is said in the Log
	// at the first poll of the run, beside the Buses row that shows it.
	mut last_sf := ?transport.SilenceFault(none)
	// ASK OFTEN UNTIL THE WIRE HAS ANSWERED ONCE, and only briefly. A driver's first health
	// sample lands a few hundred ms after open (CANsub: its own first poll, ~260 ms after Start,
	// measured 2026-08-30), and a first look here that came back `unknown` waited a full second
	// for the next — so "bus ok" was narrated ~1 s after the wire had been carrying frames.
	// Bounded by a WINDOW, not by the answer: inproc:, udp: and a healthy SocketCAN wire never
	// report anything but `unknown`, and a cadence tied to the answer would keep them — and the
	// diagnostics narration below, which shares this look — at 100 ms for the whole run
	// (codex on #265). Two seconds covers any driver's first sample; after that, once a second.
	fast_until := time.ticks() + 2000
	for a.running && a.run_gen == gen && a.chans[ci].enabled {
		if time.ticks() >= next_health {
			h := bus.health()
			next_health = time.ticks() + 1000
			if h == .unknown && last_health == .unknown && time.ticks() < fast_until {
				next_health = time.ticks() + 100
			}
			if h != .unknown && h != last_health {
				a.mu.lock()
				// running AND generation, notify_gen's own rule: a health event landing in
				// the teardown after Stop must neither narrate a finished run nor seed a
				// stale verdict for the next one (self-review)
				if a.running && a.row_is_mine_locked(ci, iface, gen) {
					a.chans[ci].health = h
					a.log_append_locked(health_msg(iface, last_health, h))
				}
				a.mu.unlock()
				vgui.wake()
				last_health = h
			}
			// The same poll, the same rule, for what is neither a frame nor a rung (#213):
			// narrated when the counts CHANGE — once a second at most, so a wire dropping
			// steadily is one line a second, not one per record — and shown on the row.
			d := bus.diagnostics()
			if d != last_diag {
				a.mu.lock()
				if a.running && a.row_is_mine_locked(ci, iface, gen) {
					a.chans[ci].diag = d
					a.chans[ci].diag_at = time.ticks()
					a.log_append_locked(diag_msg(iface, last_diag, d))
				}
				a.mu.unlock()
				vgui.wake()
				last_diag = d
			}
			sf := transport.wire_silence_fault(iface)
			if line := transport.silence_fault_change(iface, last_sf, sf) {
				a.mu.lock()
				if a.running && a.row_is_mine_locked(ci, iface, gen) {
					a.log_append_locked(line)
				}
				a.mu.unlock()
				vgui.wake()
			}
			last_sf = sf
		}
		// track the real link state so a bound-but-DOWN iface shows "down" (red), not "run",
		// and flips to green the moment the user brings it up (ip link set … up).
		down := !iface_link_up(a.chans[ci].adapter, a.chans[ci].address)
		if down != a.chans[ci].link_down {
			a.mu.lock()
			a.chans[ci].link_down = down
			a.mu.unlock()
			vgui.wake()
		}
		pr := probe_alloc_mark()
		f := bus.recv(200) or {
			// A TIMEOUT IS THE NORMAL ANSWER; anything else is the adapter in trouble, and
			// continuing repeated the failing call as fast as it could return — a core spun on
			// an unplugged VN while the panel still showed the channel running.
			if err.msg().contains('timeout') {
				// A quiet bus is where a stalled transport-protocol session is noticed: the
				// reassembler expires sessions when it is fed, and nothing feeds it while nothing
				// arrives, so a sender that stopped mid-BAM on an otherwise silent wire was never
				// timed out (codex on #329). `open()` is asked unlocked — the listener is this
				// loop's own — and the narration takes the lock it needs.
				a.mu.lock()
				if a.run_gen == gen {
					mut obs := a.j1939_obs_locked(want_dest)
					if obs.tp.open() > 0 {
						a.j1939_expire_locked(mut obs, chname, want_dest, a.since_ms())
					}
				}
				a.mu.unlock()
				continue
			}
			// ONE LAST SAMPLE. The counts are polled before the receive, and a receive that
			// fails can have counted first -- PCAN books an overrun verdict and then meets a
			// failed one in the same call -- so what the wire knew at its death was the sample
			// nobody read (codex round 1 on #231).
			final := bus.diagnostics()
			if final != last_diag {
				a.mu.lock()
				if a.running && a.row_is_mine_locked(ci, iface, gen) {
					a.chans[ci].diag = final
					a.chans[ci].diag_at = time.ticks()
					a.log_append_locked(diag_msg(iface, last_diag, final))
				}
				a.mu.unlock()
				last_diag = final
			}
			a.notify('${iface}: receive failed — ${err}')
			// DISABLED, not merely broken out of. The teardown below respawns rx_loop whenever
			// the channel is still enabled, so breaking alone reopened the failed adapter and
			// repeated the failure — the same spin, one open slower. A channel whose adapter has
			// gone stops being part of the run until somebody says otherwise.
			a.mu.lock()
			if a.row_is_mine_locked(ci, iface, gen) {
				// EVERY ALIAS ON THIS WIRE. Disabling only the reader-owning row let the
				// teardown hand the reader to a sibling, which opens the same failed adapter and
				// fails the same way — a relay race around a port that has gone.
				dead := transport.destination_key(a.chans[ci].iface)
				for cj, other in a.chans {
					if transport.destination_key(other.iface) == dead {
						a.chans[cj].enabled = false
						a.chans[cj].retired = true
					}
				}
				// Same rule as every other writer of chans[].enabled: republish the wire list
				// before releasing the lock, or a row retired here keeps silencing a wire that
				// something else is enabled onto later.
				a.push_listen_only_locked()
				// a generator's cycle sends nothing more onto a wire that left the run
				a.gen_bump_locked()
			}
			a.mu.unlock()
			break
		}
		probe_alloc_note(.rx_recv, pr)
		ph := probe_alloc_mark()
		// A blocked recv can be woken by the previous run's echo after Start has already reset
		// the ring: this loop would then find no record and file that frame as the CURRENT
		// run's bus traffic — into the trace, the recording and the verifier.
		if a.run_gen != gen {
			break
		}
		// HOST time for everything but the trace row: echo matching compares against our own emit
		// time, the J1939 timeouts and `last RX` are this process's bookkeeping, so all of them stay
		// on the clock they were written for. Only the row is placed by the frame's own stamp (#149).
		host_ns := time.sys_mono_now()
		t_ms := f64(host_ns - a.t0_ns) / 1_000_000.0
		// Is this the echo of something WE just put on the wire? Every backend delivers our own
		// sends to the monitor's separate bus instance (transport.test_inproc_cross_delivery
		// pins it), so without this the tester and our simulated ECUs arrive here looking
		// exactly like the device under test. Claiming the echo CONFIRMS the row written at
		// emit instead of adding a second one, and keeps our own frames out of both the
		// recording and the E2E verifier — whose per-message counter would otherwise see one
		// message twice and report a jump the ECU never made.
		a.mu.lock()
		// AGAIN under the lock. The check after recv can pass and then this thread be
		// descheduled while Start resets the ring and advances the generation — the stale loop
		// would resume here and claim or record its old frame against the new run. And the ROW
		// (#140): a frame that wakes this recv after a Stop and a project load would otherwise
		// be filed against the rebuilt array's row `ci`, or past its end.
		if !a.row_is_mine_locked(ci, iface, gen) {
			a.mu.unlock()
			break
		}
		claimed := a.claim_echo_locked(ci, transport.canonical_iface(iface), f, t_ms)
		ours := claimed != none
		// CAN TP on this wire: whether the frame is the transport's (cantp.v)
		mut ctp := a.ctp_obs_locked(want_dest)
		ctp_part := ctp.rx.part(f)
		// THE ROW'S TIME: the frame's own receive stamp (#149), except for our own echo — its row was
		// written at emit on host time, and a transfer it completes follows that row. Placed for EVERY
		// frame, echoes and paused ones included, so a foreign clock's estimate keeps learning.
		placed := transport.received_at(f, i64(host_ns))
		row_t_ms := if ours { t_ms } else { f64(placed - i64(a.t0_ns)) / 1_000_000.0 }
		// The recording follows the WIRE, so its order is observation order — the only order
		// that is actually true. Our own frame is written HERE, when it comes back, under the
		// channel of the row it confirmed: recording at emit instead let a fast responder's
		// answer reach the file before the request, because the simulation and the monitor are
		// different threads on different sockets and neither waits for the other.
		mut echo_rec := rec_none
		if a.recording {
			if c := claimed {
				// FIRST claim only. Two channels may share a wire, and each monitor claims its
				// own copy of the same emission — writing on every claim put the frame in the
				// file twice, so a replay would transmit it twice.
				//
				// The channel comes from the emission itself (the tag it was noted with), not
				// from the interface: an emission made while the trace was paused has no row to
				// read it from, and deriving it from the interface picks whichever channel is
				// listed first.
				if c.first && !c.done {
					ch_own := if c.tag != '' { c.tag } else { a.chan_name_for(iface) }
					echo_rec = a.rec_append_locked(canlog.LogEntry{
						t_s:   a.since_s()
						iface: ch_own
						frame: f
						dir:   .tx
					})
				}
			}
		}
		// a send still in its driver may yet be refused, and give this echo back: what was done
		// with it now is what that undoes (settle_echo_locked)
		if c := claimed {
			if c.open {
				a.taps.attach(c.seq, ci, a.keep_echo_obs(EchoObs{
					rec_id: echo_rec
					epoch:  a.tx_epoch
					paused: a.paused
				}))
			}
		}
		a.mu.unlock()
		name := a.lookup_name_on(want_dest, f.id, f.extended)
		// Verify protection on the way in. Done here, on the RX thread that already owns the
		// frame, because the check is stateful — it needs the previous counter for this id —
		// and a stateful check spread across draw calls would depend on what the user scrolled.
		mut viol := ''
		// Not our own echo (see above), and not remote frames: an RTR request carries NO payload, so the missing bytes read as
		// zero and a request on a protected id was labelled !CRC — or, repeated, !CNT stalled.
		// A verdict about bytes that were never sent says nothing about the sender. Nor a CAN TP
		// transport frame: the message it is a piece of is verified whole, below.
		mut ctp_ver := ''
		if !f.rtr && !ours {
			if k := verifiers.resolve(a.dbs_for_dest(iface), f.id, f.extended) {
				if ctp_part {
					ctp_ver = k
				} else if mut ver := verifiers.by_key[k] {
					v := ver.check(f.data)
					verifiers.by_key[k] = ver
					viol = v.str()
				}
			}
		}
		a.mu.lock()
		// The run again: this iteration released the lock after claiming, and a Stop→Start in
		// that gap resets the ring and moves the generation — publishing here would put the old
		// run's frame into the new run's trace, recording and verifier. The row too (#140).
		if !a.row_is_mine_locked(ci, iface, gen) {
			a.mu.unlock()
			break
		}
		// J1939 FIRST, of what the bus brought us: an Address Claimed frame names its sender from
		// this frame on, so its own row — and a takeover's — is stamped from the directory AFTER
		// it. Our own transport-protocol sends are ours to know about; this side listens. Fed
		// while paused too: pausing freezes the table, not the sessions or the directory.
		// AND OF WHAT WE PUT THERE, once, off its first echo: a replayed BAM or an address
		// claim of our own is on the wire like anyone's, and a listener that skipped it showed
		// the packets and never the message (codex on #329). PCAN echoes nothing, so
		// there this stays what the bus brought us — said in docs/j1939.md.
		mut tp_done := []j1939.Assembled{}
		mut tp_origin := org_rx
		mut tp_ch := chname
		if !ours {
			mut obs := a.j1939_obs_locked(want_dest)
			tp_done = a.j1939_note_locked(mut obs, chname, want_dest, want_dest, f, t_ms)
		} else if c := claimed {
			if c.first {
				mut obs := a.j1939_obs_locked(want_dest)
				tp_done = a.j1939_note_locked(mut obs, chname, want_dest, want_dest, f, t_ms)
				// Ours — and WHICH of ours the emit row says: the claim carries the row's
				// identity, so a replayed or simulated transfer's message is TX-S like its
				// packets, not the tester's (codex on #329). A row already trimmed, or an
				// emission made while paused (no row), reads as the tester's.
				tp_origin = org_tx
				ri := a.row_index_locked(c.seq)
				if ri >= 0 {
					// and its CHANNEL: two rows share this wire, and a transfer emitted through
					// the one that is not the reader belongs with its own packets, not in the
					// reader row's groups (codex on #329)
					tp_origin = a.trace[ri].origin
					tp_ch = a.trace[ri].ch
				}
			}
		}
		// Network management, of the same frames J1939 listens to: the bus's, and ours once. At
		// the frame's placed time (its own stamp where it has one, ours included), so a batching
		// adapter's delivery does not read as the nodes' cadence.
		mut nm_fed := !ours
		if c := claimed {
			nm_fed = nm_fed || c.first
		}
		if nm_fed {
			a.nm_note_locked(want_dest, f, f64(placed - i64(a.t0_ns)) / 1_000_000.0)
		}
		// CAN TP, of the same frames: the message this one completes, verified whole where it
		// is somebody else's.
		mut ctp_done := []u8{}
		mut ctp_whole := false
		mut ctp_viol := ''
		if ctp_part && nm_fed {
			if p := ctp_take(mut ctp, f, t_ms) {
				ctp_done = p.clone()
				ctp_whole = true
				if mut ver := verifiers.by_key[ctp_ver] {
					v := ver.check(ctp_done)
					verifiers.by_key[ctp_ver] = ver
					ctp_viol = v.str()
				}
			}
		}
		if !a.paused && !ours {
			rx_key := gkey_frame(org_rx, chname, want_dest, f)
			jdisp, jreading := a.j1939_frame_locked(want_dest, want_dest, f, name)
			disp, reading, ctp_kind := ctp_frame(ctp, f, name, jdisp, jreading)
			a.push_row_locked(TraceRow{
				t_ms:    row_t_ms
				ch:      chname
				origin:  org_rx
				id:      f.id
				ext:     f.extended
				fd:      f.fd
				brs:     f.brs
				esi:     f.esi
				rtr:     f.rtr
				name:    disp
				reading: reading
				ctp:     ctp_kind
				data:    f.data.clone()
				e2e:     viol
				key:     rx_key
				wire:    want_dest
			})
			a.gcount[rx_key]++
			// The capture dump now arrives as an ISO-TP block on 0x7E5 (not raw per-record
			// frames): trace_dump_worker reassembles + decodes it on demand. The raw ISO-TP
			// frames still show in the trace table above.
		}
		// A message this frame completed gets its row AFTER the frame's own, and is counted
		// like a frame: not while paused.
		if tp_done.len > 0 {
			// at the completing frame's own time, so the message never lands after its last packet
			a.j1939_push_tp_locked(tp_done, tp_ch, want_dest, want_dest, row_t_ms, tp_origin, false,
				!a.paused, !a.paused, 0)
		}
		// and a message carried by CAN TP that it completed, the same way
		if ctp_whole {
			a.ctp_push_locked(f, ctp_done, tp_ch, want_dest, row_t_ms, tp_origin, ctp_viol, false,
				!a.paused, !a.paused, 0)
		}
		// A TraceRsp (per core) reports the capture state + freeze CAUSE — the only way to tell a
		// trigger-frozen dump from a manual stop. Update it even while the table is paused: the
		// freeze status is independent of the row capture, and it's what you watch during a pause.
		// Only the Trace Chart's target, on the wire its commands go out on: another node on another
		// bus may answer on the same default ids. The id is compared first, so the hot path pays
		// one compare.
		if !ours && f.data.len >= 8 && a.is_trace_reply_locked(f.id, f.extended, want_dest) {
			if telem.is_ident_rsp(f.data) {
				// the op_ident answer (asked by trace_dump_worker) says which manifest the image
				// was generated with — node-wide, not a ring's state
				a.trace_ident = telem.decode_ident_rsp(f.data)
				a.trace_ident_have = true
			} else {
				a.trace_freeze = trace_rsp_status(telem.decode_trace_rsp(f.data))
			}
		}
		if a.recording && !ours {
			a.rec_append_locked(canlog.LogEntry{
				t_s:   a.since_s()
				iface: chname
				frame: f
				dir:   .rx
			})
		}
		// Our own echo is not received traffic. The trace has not called it RX since the origin
		// column landed — it is the TX/TX-S row that was already written at emit — so counting it
		// here left the header claiming hundreds of RX frames above a table with no RX row in it
		// (#105). What this counts now is what the bus brought us: everything nobody here sent.
		// Every frame on the wire is load, ours included (ours counted once the driver took them,
		// note_sent), so the echo must not count twice.
		if !ours {
			nominal, data := a.wire_rates_locked(ci)
			a.chans[ci].load_bits += transport.frame_bits(f, nominal, data)
		}
		if !ours {
			a.chans[ci].rx++
			a.rx++
			// Cadence of the WIRE, for the quiet-bus verdict (stale.v). Stamped from the same
			// `ours` branch as the counter, and for the same reason: our own echo is not the
			// bus talking, and counting it would keep a silent wire looking alive for as long
			// as anything on this host kept transmitting into it.
			a.chans[ci].rx_last = t_ms
			a.chans[ci].rx_seen++
			// and the node the model names for it (System panel)
			a.heard_frame_locked(want_dest, f, t_ms)
		}
		a.mu.unlock()
		now := time.ticks()
		if now - a.last_wake >= a.wake_ms {
			a.last_wake = now
			vgui.wake()
		}
		probe_alloc_note(.rx_handle, ph)
	}
	// ONE LAST SAMPLE ON THE WAY OUT, whatever ended the loop: a Stop inside the poll interval
	// left up to a second of counts unread, and the retained chip is the operator's post-run
	// view. Written AND narrated if the GENERATION still matches -- Stop has cleared `running`
	// by now, but what this sample holds happened in this run, and the Log is the only record
	// that survives the next Start (codex round 3 on #231, and again on the rebased head).
	// Taken AFTER the close: a subscriber's close is where its last ring gap is booked, and a
	// closed hub handle still answers with the wire's totals (codex round 5).
	bus.close()
	final := bus.diagnostics()
	if final != last_diag {
		a.mu.lock()
		if a.run_gen == gen {
			if a.row_is_mine_locked(ci, iface, gen) {
				a.chans[ci].diag = final
				a.chans[ci].diag_at = time.ticks()
			}
			a.log_append_locked(diag_msg(iface, last_diag, final))
		}
		a.mu.unlock()
		last_diag = final
	}
	a.mu.lock()
	// Only if this run is still the current one. A loop that exited because the generation moved
	// on would otherwise clear a flag the NEW loop just set, and every emission after that would
	// see no watcher: its echo classified as the device under test's, recorded twice and fed to
	// the verifier, while the monitor was in fact running the whole time. And only if the ROW is
	// still this loop's (#140): after a Stop and a project load the index may be out of range or
	// somebody else's.
	if a.row_is_mine_locked(ci, iface, gen) {
		a.chans[ci].running = false
		a.chans[ci].spawning = false
		// Re-enabled while we were on our way out? The toggle saw `running` still true and
		// skipped spawning a replacement, so without this the channel is left with no reader at
		// all. We are the ones who know this loop is finished, so we start the next one.
		// HANDED ON. This loop held the only reader for its wire, so when its own row is
		// switched off the siblings still enabled on that wire are left with nothing watching
		// them — silent, and looking healthy. Whoever is still here takes it.
		if !a.chans[ci].monitorable() && a.running {
			want := transport.destination_key(iface)
			for cj, other in a.chans {
				if cj == ci || !other.monitorable() || other.running || other.spawning {
					continue
				}
				if transport.destination_key(other.iface) == want {
					// the WIRE's verdict survives the handoff: a socket opened after the
					// controller entered bus-off sees only future transitions, so a
					// successor starting at .unknown painted the still-dead wire green
					// (codex #143 r1). The outgoing reader is the one that knows.
					a.chans[cj].health = a.chans[ci].health
					// The wire's CADENCE survives the handoff for the same reason its health
					// does, and it matters more: only the reader-owning row records these, so
					// a successor starting empty has to re-learn a cadence from frames that,
					// on the unplugged wire this exists to report, will never come — and the
					// quiet verdict would disappear permanently at the moment it is true
					// (codex #159).
					a.chans[cj].rx_last = a.chans[ci].rx_last
					a.chans[cj].rx_seen = a.chans[ci].rx_seen
					// And the counts (#213): the successor seeds its narration from these,
					// so a shared wire's totals are not logged twice as new.
					a.chans[cj].diag = a.chans[ci].diag
					a.chans[cj].diag_at = a.chans[ci].diag_at
					// And the LOAD: the sixty seconds behind are the wire's, and the panel
					// reads them from the running row (codex #263 r2); the interval in
					// progress is CARRIED into the successor's first sample, bits and time
					// alike (r7, r9, r11 — loadrule.handoff).
					a.carry_load_locked(ci)
					a.chans[cj].load_bits = 0
					a.chans[cj].load_at = a.chans[ci].load_at
					a.chans[cj].load_pct = a.chans[ci].load_pct
					a.chans[cj].load_hist = a.chans[ci].load_hist
					a.chans[cj].load_carry_bits = a.chans[ci].load_carry_bits
					a.chans[cj].load_carry_ms = a.chans[ci].load_carry_ms
					a.chans[cj].load_nominal = a.chans[ci].load_nominal
					a.chans[cj].load_data = a.chans[ci].load_data
					a.chans[ci].load_bits = 0
					a.chans[ci].load_hist = []f32{}
					a.chans[ci].load_carry_bits = 0
					a.chans[ci].load_carry_ms = 0
					a.chans[cj].spawning = true
					a.reserve_run_worker_locked() // released by the loop's own defer
					spawn rx_loop(app, cj, other.iface, gen)
					break
				}
			}
		}
		if a.chans[ci].monitorable() && a.running {
			// The SAME row restarts its reader: the interval it measured carries into the
			// new reader's first sample exactly as it would to a sibling's — this path
			// bypassed loadrule.handoff and the old bits were divided by the first second
			// after the reopen (codex #263 r13).
			a.carry_load_locked(ci)
			a.chans[ci].spawning = true
			a.reserve_run_worker_locked() // released by the loop's own defer
			spawn rx_loop(app, ci, iface, gen)
		}
		// Whatever we emitted while this loop was the observer can no longer be answered by it.
		// Its records stay claimable (an echo may already be queued in the socket) but earn no
		// verdict: the watcher was removed, so silence proves nothing.
		//
		// Inside the generation guard: a stale loop exiting after a restart would otherwise
		// strip the CURRENT run's records for the same channel index — whose monitor is alive
		// and watching — and a genuinely missing frame would then retire without a mark.
		a.taps.drop_monitor(ci)
	}
	a.mu.unlock()
}

// trace_ident_wait_ms bounds the wait for the op_ident answer before a dump goes on without it:
// the module answers on its next pass, well inside this on every traced target.
const trace_ident_wait_ms = 300

// trace_dump_worker performs one capture read-out: it freezes the target's ring(s) and dumps
// the selected cores, reassembling each per-core ISO-TP block on 0x7E5 (sending flow control
// on 0x7E6) and decoding the records into app.trecs for the swimlane: a
// single-flight busy flag, a short-lived spawn, a blocking transfer, results under mu + wake.
fn trace_dump_worker(app &App, t ToolTarget, core_mask u16) {
	// A TOOL READER: reads app.chans for the channel's rate, unlocked. Not ended by Stop, so the
	// wait must not include it — see App.tool_readers.
	defer {
		release_tool_reader(app)
	}
	mut a := unsafe { app }
	a.mu.lock()
	if a.trace_busy {
		a.mu.unlock()
		return
	}
	a.trace_busy = true
	a.mu.unlock()
	iface := t.iface
	// the trace frame ids are config-driven on the target — its manifest's, or the defaults
	f := t.frames
	// the host is the ISO-TP receiver: it sends flow control on dump_fc and receives the dump
	// data on record (open before commanding, so the socket buffers the target's first frame).
	// ISO-TP addressing must match the frame width — a 29-bit trace id would otherwise be masked
	// to 11 bits by SocketCAN and the target would never answer.
	tapped := a.open_tap(iface, org_tx) or {
		a.set_trace_status('dump: open ${iface}: ${err}')
		a.trace_done()
		return
	}
	mut ch := isotp.on_bus(tapped, a.bitrate_iface(iface), f.dump_fc, f.record, trace_ext(f.record)) or {
		a.set_trace_status('dump: open ${iface}: ${err}')
		a.trace_done()
		return
	}
	defer {
		ch.close()
	}
	cmd_ext := trace_ext(f.cmd)
	// Ask which manifest the image was generated with (op_ident) and wait for the answer BEFORE
	// freezing: the target's module holds one response, and a ThreadX comm thread drains its
	// whole Rx FIFO before it produces, so a stop sent right behind would replace the answer.
	// rx_loop stores it (it reads the rsp id). An image without op_ident answers bad_opcode; a
	// node without trace not at all, and the dump below then times out as it always did.
	a.mu.lock()
	a.trace_ident_have = false
	a.trace_ident_asked = true
	a.trace_ident_of = t
	a.trace_freeze = '' // what the target reports about this dump, not an earlier command's answer
	a.mu.unlock()
	// To every core whichever is dumped: op_ident is the node's, and an image from before it
	// answers bad_opcode only where the command reaches the core that owns the module — addressed
	// to a satellite alone it answers nothing, or with that core's ring status under opcode 8.
	a.tx_on(iface, transport.CanFrame{
		id:       f.cmd
		extended: cmd_ext
		data:     telem.encode_trace_cmd(telem.op_ident, telem.filter_all, t.core_mask(-1))
	})
	ident_by := time.sys_mono_now() + u64(trace_ident_wait_ms) * u64(time.millisecond)
	for time.sys_mono_now() < ident_by {
		a.mu.lock()
		have := a.trace_ident_have
		a.mu.unlock()
		if have {
			break
		}
		time.sleep(5 * time.millisecond)
	}
	// Freeze each selected core's capture RING (op_stop) so it can be read out — the target
	// refuses to dump a buffer that's still being written. This stops recording, NOT the
	// core: handlers keep running. Then dump (op_dump).
	a.tx_on(iface, transport.CanFrame{
		id:       f.cmd
		extended: cmd_ext
		data:     telem.encode_trace_cmd(telem.op_stop, telem.filter_all, core_mask)
	})
	a.tx_on(iface, transport.CanFrame{
		id:       f.cmd
		extended: cmd_ext
		data:     telem.encode_trace_cmd(telem.op_dump, telem.filter_all, core_mask)
	})
	// a dump streams SELF-DESCRIBING blocks: one or more per selected core (multi-block:
	// deep rings ride many ~payload-sized blocks; the header's more-flag marks continuation,
	// so end-of-stream lives in the format, not in transport heuristics).
	ncores := mask_popcount(core_mask)
	mut recs := []TRec{}
	mut got := 0
	mut last_seen := 0 // cores whose final block has arrived
	mut recv_err := ''
	// Cross-core correlation (emb REQ-TRACE-011), keyed by core: how tight the measured clock
	// offset was. A core absent here is drawn on its OWN clock — the status has to say so,
	// because an uncorrelated lane looks exactly like a correlated one.
	mut skew_bounds := map[int]u16{}
	for _ in 0 .. 256 {
		if last_seen >= ncores {
			break
		}
		// Reassembly can fail transiently (a lost/reordered frame -> the SN check errors out
		// cleanly). The target's ring stays FROZEN after a dump, so re-issuing op_dump simply
		// re-streams the same block — retry a couple of times and SURFACE the error text
		// (it names the cause: SN gap vs wrong PCI vs timeout) instead of swallowing it.
		mut block := []u8{}
		mut have := false
		for attempt in 0 .. 3 {
			block = ch.recv(1000) or {
				recv_err = err.msg()
				if attempt < 2 {
					// a stale stream (a previous timed-out dump still trickling CFs) makes the
					// next recv join mid-stream ('unexpected PCI 0x2x') — drain until the bus is
					// quiet on the record id, then re-issue the dump (the frozen ring re-streams).
					ch.drain_quiet(150)
					a.tx_on(iface, transport.CanFrame{
						id:       f.cmd
						extended: cmd_ext
						data:     telem.encode_trace_cmd(telem.op_dump, telem.filter_all, core_mask)
					})
				}
				continue
			}
			have = true
			break
		}
		if !have {
			break // no more blocks (or the transfer kept failing — recv_err says why)
		}
		got++
		// Decoding lives in the engine (telem.decode_block), not here: the epoch re-anchor and the
		// cross-core clock offset decide what a dump MEANS, so the Trace Chart and the headless
		// cmd/trace_dump must not each interpret them. It is also where those rules are tested.
		b := telem.decode_block(block)
		if !b.more {
			last_seen++ // this core's final block
		}
		if b.skew_known {
			skew_bounds[b.core] = b.skew_bound_us
		}
		for br in b.records {
			recs << TRec{
				ch:     0
				core:   b.core
				abs_us: br.abs_us
				rec:    br.rec
			}
		}
	}
	a.mu.lock()
	a.trecs = synthesize_idle(recs)
	a.trace_dump_gen++
	a.trace_dumped = t // the lanes are named from the manifest of the node they were read from
	a.trace_check_due = true
	a.rev++
	a.trace_recording = false // the dump froze the buffer; Record re-arms for a new window
	// Say plainly whether the cores share a timeline. With >1 core and no measured offset the
	// lanes are each on their own clock, and reading across them is meaningless — never let that
	// pass silently, it renders identically to a correlated dump.
	sync_note := if ncores < 2 {
		''
	} else if skew_bounds.len == 0 {
		' · (!) cores NOT time-correlated (each on its own clock)'
	} else {
		mut worst := u16(0)
		for _, b in skew_bounds {
			if b > worst {
				worst = b
			}
		}
		' · ${skew_bounds.len}/${ncores - 1} satellite core(s) time-corrected (±${worst} µs)'
	}
	a.trace_status = if last_seen < ncores && recv_err != '' {
		'dumped ${got} block(s), ${last_seen}/${ncores} cores complete · ${recs.len} records${sync_note} · last error: ${recv_err}'
	} else {
		'dumped ${got} block(s) from ${ncores} core(s) · ${recs.len} records${sync_note}'
	}
	a.mu.unlock()
	a.trace_done()
}

// shell_worker sends one command line and collects the response. Mirrors the trace worker:
// a single-flight busy flag, a short-lived spawn, a blocking ISO-TP recv, results under mu +
// wake. The shell ids come from the manifest's `# shell frames` section (or loom2v defaults).
fn shell_worker(app &App, line string, t ToolTarget) {
	// A TOOL READER: reads app.chans through bitrate_iface for the target bus, unlocked. Not ended by Stop, so the
	// wait must not include it — see App.tool_readers.
	defer {
		release_tool_reader(app)
	}
	mut a := unsafe { app }
	a.mu.lock()
	if a.shell_busy {
		a.mu.unlock()
		return
	}
	a.shell_busy = true
	a.mu.unlock()
	defer {
		a.mu.lock()
		a.shell_busy = false
		a.mu.unlock()
		vgui.wake()
	}
	a.shell_append('> ' + line)
	iface := t.iface
	if line.len > 8 {
		a.shell_append('(line too long — the target takes one 8-byte frame per command)')
		return
	}
	sh := t.shell
	// the host is the ISO-TP receiver: flow control out on `fc`, the response in on `out`
	// (opened before the command is sent, so the socket buffers the target's first frame).
	tapped := a.open_tap(iface, org_tx) or {
		a.shell_append('(open ${iface}: ${err})')
		return
	}
	mut ch := isotp.on_bus(tapped, a.bitrate_iface(iface), sh.fc, sh.out, trace_ext(sh.out)) or {
		a.shell_append('(open ${iface}: ${err})')
		return
	}
	defer {
		ch.close()
	}
	if !a.tx_on(iface, transport.CanFrame{
		id:       sh.input
		extended: trace_ext(sh.input)
		data:     line.bytes()
	}) {
		a.shell_append('(send failed on ${iface})')
		return
	}
	rsp := ch.recv(1500) or {
		a.shell_append('(no response: ${err})')
		return
	}
	a.shell_append(rsp.bytestr().trim_right('\n'))
}

// flash_worker runs the whole download session off-thread (the trace-dump
// pattern): open a dedicated ISO-TP channel to the BOOT ids and drive
// flash.program. The target must already be in its boot manager — the
// panel's "enter boot" button gets it there (the app's shell `boot` command;
// no reply, the reset is the ack).
fn flash_worker(app &App, iface string, path string, base u32, req_id u32, rsp_id u32, ver u32) {
	// A TOOL READER: reads app.chans through bitrate_iface for the bus it flashes over, unlocked. Not ended by Stop, so the
	// wait must not include it — see App.tool_readers.
	defer {
		release_tool_reader(app)
	}
	mut a := unsafe { app }
	a.mu.lock()
	if a.flash_busy {
		a.mu.unlock()
		return
	}
	a.flash_busy = true
	a.flash_done = 0
	a.flash_total = 0
	a.mu.unlock()
	defer {
		a.mu.lock()
		a.flash_busy = false
		a.mu.unlock()
		vgui.wake()
	}
	// the Diagnostics panel holds nothing while a flash runs: its presses and keep-alives would
	// otherwise land inside the transfer, on the wire or on the entity's one connection (diaghold)
	held_note := a.diag_tool_begin()
	if held_note != '' {
		a.flash_append('(${held_note})')
	}
	defer {
		a.diag_tool_end()
	}
	image := os.read_bytes(path) or {
		a.flash_append('(read ${path}: ${err})')
		return
	}
	a.flash_append('> ${os.file_name(path)} -> ${iface} @0x${base.hex()}')
	tapped := a.open_tap(iface, org_tx) or {
		a.flash_append('(open ${iface}: ${err})')
		return
	}
	mut ch := isotp.on_bus(tapped, a.bitrate_iface(iface), req_id, rsp_id, trace_ext(rsp_id)) or {
		a.flash_append('(open ${iface}: ${err})')
		return
	}
	defer {
		ch.close()
	}
	mut sink := GuiFlashSink{
		app: a
	}
	// 0x29 tester seed: $BLOBLY_FLASH_SEED or the dev seed — same as cmd/flash, so
	// the panel authenticates against a secured boot instead of skipping 0x29.
	seed := flash.auth_seed(true, none, none) or {
		a.flash_append('(${err})')
		return
	}
	flash.program(mut ch, image, flash.Opts{ base: base, sw_version: ver, auth_seed: seed }, mut
		sink) or {
		a.flash_append('FAILED: ${err}')
		a.flash_append('(a cut transfer is safe: the boot refuses the torn image — fix and re-run)')
		return
	}
}

// ScriptHooks is what a script started from the app reaches it through. Each captures only the
// app, which lives as long as the process, so they are made once (script_hooks, from main) and
// given to every script's Env.
struct ScriptHooks {
	on_output   fn (string)        = unsafe { nil }
	run_active  fn () bool         = unsafe { nil }
	run_started fn () bool         = unsafe { nil }
	lin_rows    fn () []&lin.Row   = unsafe { nil }
	opener      script.BusOpener   = unsafe { nil }
	reproducer  script.BusOpener   = unsafe { nil }
}

fn script_hooks(app &App) ScriptHooks {
	return ScriptHooks{
		// EVERY line the script emits — log(), print(), each test's ok/FAIL — into the panel
		// (#270); the engine's default sink is stdout
		on_output:   fn [app] (s string) {
			mut a := unsafe { app }
			a.script_push(s)
		}
		run_active:  fn [app] () bool {
			mut a := unsafe { app }
			return a.run_holds_wires()
		}
		run_started: fn [app] () bool {
			mut a := unsafe { app }
			a.mu.lock()
			r := a.running
			a.mu.unlock()
			return r
		}
		// the run's LIN buses, by name; a script started while stopped reaches addresses only
		lin_rows:    fn [app] () []&lin.Row {
			mut a := unsafe { app }
			return a.lin_rows_now()
		}
		// A script IS the tester: on the default opener its frames would come back labelled as
		// the device under test's. open_tap_on, not open_tap: the script picked a CHANNEL, and
		// two channels can share one interface.
		opener:      fn [app] (iface string, chan_name string) !transport.Bus {
			mut a := unsafe { app }
			return a.open_tap_on(iface, org_tx, chan_name)
		}
		// a script's replay reproduces a recording, as Start's does: framed as recorded, filed TX-S
		reproducer:  fn [app] (iface string, chan_name string) !transport.Bus {
			mut a := unsafe { app }
			return a.open_tap_full(iface, org_tx_sim, chan_name, 0, true, true)
		}
	}
}

// script_worker runs the script at `path`; `ss` is the system model its uds.node reaches nodes by
// (App.script_system, read on the GUI thread): the run's, else a file loaded here.
fn script_worker(app &App, path string, ss ScriptSys) {
	mut a := unsafe { app }
	a.mu.lock()
	if a.script_busy {
		// _locked: this branch is inside the take of app.mu above, and app.mu is not reentrant.
		release_tool_reader_locked(mut a) // release the spawn-side reservation: we never read
		a.mu.unlock()
		return
	}
	a.script_busy = true
	a.script_log = []
	a.script_gen++ // clearing invalidates the panel's joined text, same as an append
	a.mu.unlock()
	// the reader slot was reserved by the SPAWNING thread (TOCTOU: this
	// worker may not schedule before an edit) — this side only releases it
	defer {
		release_tool_reader(app)
	}
	// A script may open any DoIP entity, and one serves a single tester: the Diagnostics panel
	// lets go of its connection first, and holds none while the script runs (diaghold).
	held_note := a.diag_tool_begin()
	if held_note != '' {
		a.script_push(held_note)
	}
	defer {
		a.diag_tool_end()
	}
	mut chans := []script.ChanInfo{}
	for ci, ch in a.chans {
		// Disabled channels are NOT scriptable. The headless runner skips them when building
		// its channel list, so leaving them here meant the same script could reach an ECU the
		// project had explicitly switched off from the GUI, and report "unknown channel" for
		// it headlessly. For a DoIP channel that means dialing a TCP endpoint the user turned
		// off — and connecting to whatever else is listening there.
		if !ch.enabled {
			continue
		}
		// A DoIP channel we are SUPPOSED to host but could not is not scriptable either. The
		// bind failed because something else owns that endpoint, so uds.open() would dial that
		// process and a GUI script would pass against the wrong ECU — the failure the
		// synchronous bind exists to prevent, reached through the scripting side instead.
		if ch.kind == .doip && a.doip_host_failed(ch.proj_idx) {
			continue
		}
		mut sim_nodes := []project.NodeCfg{}
		mut row_nodes := []project.NodeCfg{}
		for sc in a.sims {
			if sc.iface == ch.iface {
				sim_nodes << sc.nodes
			}
			if sc.proj_idx == ch.proj_idx {
				row_nodes << sc.nodes
			}
		}
		// The carrier comes from the PROJECT channel: the runtime Chan above carries a `someip`
		// flag but not the endpoint, and a `doip` flag but not the logical addresses. Taken BY
		// INDEX (Chan.proj_idx), because this loop skips rows — disabled ones, a DoIP row whose
		// host failed — and a by-name lookup over the unfiltered project then handed the
		// survivor the FIRST same-named row's carrier. With a disabled `ETH` before an enabled
		// one, nothing downstream looks ambiguous (the script env holds a single `ETH`) and the
		// listener would have bound the disabled row's endpoint.
		mut pch := project.Channel{}
		if ch.proj_idx >= 0 && ch.proj_idx < a.proj.channels.len {
			pch = a.proj.channels[ch.proj_idx]
		}
		a.mu.lock()
		// the nodes a run simulates on the row's wire; none while stopped, when nothing is
		live := if a.running { a.proj.live_on_wire(ch.proj_idx) } else { []string{} }
		// the run's price while one runs, else the rows as they are now (a run's is kept until
		// the next Start)
		nominal, data_rate := if a.running {
			a.wire_rates_now_locked(ci)
		} else {
			a.wire_rates_rule_locked(ci)
		}
		// the wire's J1939 reading as the trace's census has it (every row, a disabled one too)
		wire_j1939 := a.j1939_dbs[transport.destination_key_for(ch.adapter, ch.iface)] or { false }
		// the wire's NM configuration as the Network Management panel has it (published at Start)
		mut wire_nm := ?nm.Config(none)
		if c := a.nm_cfg[transport.destination_key_for(ch.adapter, ch.iface)] {
			wire_nm = c
		}
		a.mu.unlock()
		db, sources := a.script_db(ch)
		chans << script.ChanInfo{
			name:      ch.name
			iface:     a.bitrate_iface(ch.iface) // pcan/kvaser: @<bitrate> so scripts open right
			key_iface: ch.iface // faults key on the LOGICAL interface, not the opened string
			// This channel's OWN merged database. Handing every channel the first one meant a
			// real message on any other DBC was rejected as unknown, or a coincidentally named
			// message was accepted with the wrong signal metadata. The LOADED copies, by the
			// same resolved key replay_db uses: the raw project-relative strings opened the file
			// against the process working directory, so a project outside the launch directory
			// gave the script an empty database while the trace and the simulator had loaded
			// the same file resolved (codex on #273 round 13). The reader slot reserved above
			// is what makes app.dbs safe to read here without app.mu.
			db:      db
			sources: sources
			nodes:   sim_nodes // so a fault that cannot take effect can be refused
			row_nodes: row_nodes // what nm.release / nm.request act on
			row:       ch.proj_idx // what their requests are keyed on
			hosts:   pch.hosts_doip_entity()
			verify:  pch.verify // what a received frame's E2E is judged by first
			carrier: script.carrier_of(pch)
			j1939:   wire_j1939
			nm:      wire_nm
			// priced as the Buses row prices the wire
			nominal:   nominal
			data_rate: data_rate
			replay:  if r := pch.replay {
				?project.Replay(project.Replay{
					...r
					source: a.resolve_asset(r.source)
					live:   live
				})
			} else {
				none
			}
		}
	}
	mut env := script.new_env(chans) or {
		a.script_push('env init: ${err}')
		a.script_done()
		return
	}
	hooks := a.script_hooks
	env.on_output = hooks.on_output
	env.run_active = hooks.run_active
	env.run_started = hooks.run_started
	env.lin_rows = hooks.lin_rows
	env.sys = ss.sys
	if ss.path != '' {
		if loaded := sysview.load(ss.path) {
			env.sys = loaded
		} else {
			a.script_push('${ss.path} could not be read (${err}); uds.node names no nodes')
		}
	}
	with_odx, odx_notes := env.sys.with_odx_nodes(ss.proj_dir, ss.rows)
	env.sys = with_odx
	for note in odx_notes {
		a.script_push(note)
	}
	env.opener = hooks.opener
	env.reproducer = hooks.reproducer
	env.run_file(path) or { a.script_push('error: ${err}') }
	a.script_push('${env.passed()}/${env.total()} passed, ${env.failed()} failed')
	// What the script's own wires counted (#213): a suite run from here while the measurement
	// is stopped has no RX loop polling on its behalf, so this is its only outlet (codex
	// round 5 on #231).
	for name, d in env.close_reporting() {
		a.script_push('${name}: ${d.str()}')
	}
	// this worker's reservation covers the script's replays: one a driver call held past its
	// stop still sends through an App tap, so it is waited for before the reservation goes
	for !env.replays_ended() {
		time.sleep(20 * time.millisecond)
	}
	a.script_done()
}

// shell_worker_eth sends one command line as a SOME/IP REQUEST and renders
// the correlated response — the client half of the emb P3 RPC design
// (blobly/someip RpcClient: one in flight, deadline, drain). The local
// socket binds the manifest peer\'s PORT: the board\'s static source filter
// accepts only its configured peer endpoint, and the WSL->LAN NAT path
// preserves a bound source port (the emb#158 bench recipe). Single-flight
// via the same shell_busy latch as the CAN worker. A SOME/IP row of the run listening on that
// port carries the call: its socket sends, its stream answers (someip.call).
fn shell_worker_eth(app &App, line string, target string, sip telem.SomeipIdent, method u16) {
	mut a := unsafe { app }
	a.mu.lock()
	if a.shell_busy {
		a.mu.unlock()
		return
	}
	a.shell_busy = true
	a.mu.unlock()
	defer {
		a.mu.lock()
		a.shell_busy = false
		a.mu.unlock()
		vgui.wake()
	}
	a.shell_append('> ' + line)
	if target == '' {
		a.shell_append('(enter the board ip first)')
		return
	}
	peer_port := sip.peer.all_after_last(':').int()
	bind_port := if peer_port > 0 { peer_port } else { 30491 }
	a.mu.lock()
	last_session := a.eth_shell_session
	a.mu.unlock()
	mut cli := someip.RpcClient{
		service:    sip.service
		method:     method
		iface:      sip.version
		client_id:  0x0E01
		timeout_us: 1_500_000
		session:    last_session
	}
	// the call (claim, bind, send, the dialed board's answer only) is someip.call's
	someip.call(bind_port, '${target}:${sip.port}', mut cli, line.bytes(), 'the eth shell') or {
		a.mu.lock()
		a.eth_shell_session = cli.session // burned even when it never went out
		a.mu.unlock()
		a.shell_append('(${err})')
		return
	}
	a.mu.lock()
	a.eth_shell_session = cli.session // burned: even a timeout never reuses it
	a.mu.unlock()
	if cli.state == .done {
		a.shell_append(cli.result.payload.bytestr())
		return
	}
	if cli.result.timed_out {
		a.shell_append('(no response — board off, wrong ip, or the peer port is not ours after NAT)')
	} else {
		match cli.result.rc {
			0x03 { a.shell_append('(error: unknown method on the target)') }
			0x20 { a.shell_append("(denied — this build's mutate gate is closed)") }
			else { a.shell_append('(error rc 0x${cli.result.rc.hex()})') }
		}
	}
}

// carry_load_locked moves row `ci`'s load interval in progress into its carry
// (loadrule.handoff), for a reader that is about to be replaced — by a sibling's or by its
// own restart. app.mu held.
fn (mut a App) carry_load_locked(ci int) {
	mut w := loadrule.Wire{
		bits:       a.chans[ci].load_bits
		at:         a.chans[ci].load_at
		pct:        a.chans[ci].load_pct
		hist:       a.chans[ci].load_hist
		carry_bits: a.chans[ci].load_carry_bits
		carry_ms:   a.chans[ci].load_carry_ms
	}
	loadrule.handoff(mut w, a.since_ms())
	a.chans[ci].load_bits = w.bits
	a.chans[ci].load_at = w.at
	a.chans[ci].load_carry_bits = w.carry_bits
	a.chans[ci].load_carry_ms = w.carry_ms
}

// someip_name is the trace's NAME column for a SOME/IP message: the event the system model declares
// for its id and the node that sent it, where the model has them. An event as declared is its name
// and its sender alone; a message that is not decoded as one keeps its header's reading beside it.
fn someip_name(h someip.Header, from string, node string, event string, as_declared bool) string {
	src := if node != '' { '${node} (${from})' } else { from }
	if as_declared {
		return event + someip_from_suffix(src)
	}
	base := someip_row_name(h, src)
	return if event != '' { '${event}  ${base}' } else { base }
}

// someip_row_name is a SOME/IP message's header as the trace reads it: the type, and for anything
// but a notification the request id (client:session) that correlates it, plus a nonzero return
// code. The id column carries the 32-bit message id; the payload is the data column, raw, its
// values under an open group (event_lines).
fn someip_row_name(h someip.Header, from string) string {
	kind := someip.msg_type_name(h.msg_type)
	// The PROTOCOL version, when it is not the one the standard defines. `Capture.ingest` parses
	// structurally and applies no envelope gate, so a message with a wrong protocol version
	// reaches the trace looking exactly like a valid one — and the row keeps no header bytes, so
	// this is the only place it could ever be seen. Prefixed rather than appended: it says the
	// message should not be read as SOME/IP at all, which belongs before what it claims to be.
	bad_proto := if h.protocol_version != someip.protocol_version {
		'PROTO ${h.protocol_version:02X}! '
	} else {
		''
	}
	if h.msg_type == someip.mt_notification {
		// A notification's request id is always zero, so there is no correlation to show — but a
		// NONZERO RETURN CODE is, because the wire contract says a notification carries none
		// (someip.check_fixed_fields) and this row is the only place it could ever appear. The
		// listener parses structurally and does not apply the envelope gate, so a row that
		// dropped this rendered an invalid header as a perfectly ordinary one.
		// The WHOLE anomaly, not half of it: check_fixed_fields requires a notification's request
		// id to be zero as well as its return code, and the trace keeps only the payload — so
		// anything this line omits is gone for good. Appending the rc alone hid the other half.
		mut extra := ''
		if h.request_id() != 0 {
			extra += ' req=${h.client:04X}:${h.session:04X}'
		}
		if h.return_code != 0 {
			extra += ' rc=${h.return_code:02X}'
		}
		return '${bad_proto}${kind} v${h.interface_version}${extra}${someip_from_suffix(from)}'
	}
	mut s := '${bad_proto}${kind} v${h.interface_version} ${h.client:04X}:${h.session:04X}'
	if h.return_code != 0 {
		s += ' rc=${h.return_code:02X}'
	}
	return s + someip_from_suffix(from)
}

// someip_from_suffix names the producer on the row. Shown because the identity now separates
// two instances of one service into two rows, and a reader looking at them needs to be told
// which is which rather than left to infer it from the order they appeared in.
fn someip_from_suffix(from string) string {
	return if from == '' { '' } else { ' from ${from}' }
}

// someip_rx_loop is a SOME/IP row's reader for one run: bind the row's endpoint, join its group,
// and turn every message heard into a trace row until the run ends or the row is unticked.
// Nothing is sent and nothing is subscribed to (the design line: docs/ethernet_architecture.md).
//
// A cousin of rx_loop, not a copy, and the socket half is not written here at all: the bind, the
// join rule and the read ladder are transport.udp_bind/udp_read_into, shared with DoIP's
// announcement collector, and the malformed rule is someip.Capture.ingest, shared with the Lua
// listener. What is left is the row: ownership (row_is_mine_locked, the run generation, the
// census slot) and the push. There is no bus to share between rows, no echo to claim, no DBC to
// verify against and no link to poll.
fn someip_rx_loop(app &App, ci int, iface string, gen u64) {
	defer {
		release_run_worker(app)
	}
	mut a := unsafe { app }
	a.mu.lock()
	if !a.row_is_mine_locked(ci, iface, gen) {
		// NOTHING TOUCHED. `row_is_mine_locked` is false when `ci` is out of RANGE as well as
		// when the row moved — a Stop that replaced app.chans with a shorter list while this
		// worker was still resolving or binding — so clearing the row's flag here (which an
		// earlier round of this change did) indexes exactly the array the predicate just refused
		// to vouch for, and panics the app. Stop clears `spawning` for every row itself, which
		// is what makes this safe to leave alone; rx_loop leaves it alone for the same reason.
		a.mu.unlock()
		return
	}
	chname := a.chans[ci].name
	group := a.chans[ci].group
	group_iface := a.chans[ci].group_iface
	a.mu.unlock()
	cfg_host, port := project.Channel{
		iface: iface
	}.someip_endpoint()
	// The wildcard's family follows the group (someip.bind_host_for): a channel's endpoint has
	// already materialised an absent host as `0.0.0.0`, so without this an IPv6 group asked for
	// on a default row created an IPv4 socket and the join could never succeed.
	host := someip.bind_host_for(cfg_host, group)
	addr := someip.bind_addr(host, port)
	// A group on a unicast bind hears nothing: the kernel drops group-addressed datagrams on a
	// socket bound to one address, however well the join succeeded. Refused by name rather than
	// left to show a green row beside a silent trace.
	someip.check_group_bind(host, group) or {
		someip_row_failed(mut a, ci, iface, gen, '${chname}: ${err}')
		return
	}
	// Claimed before the bind, released when this reader closes. Within this process that is the
	// only thing that CAN refuse a second listener: the bind itself always succeeds (transport/udpclaims.v).
	// Symmetric with the Lua window, so the refusal lands on whichever of the two started second.
	owner := 'channel ${chname}'
	// WHO holds it decides whether waiting is honest. A previous run's row claim is about to be
	// released — its worker notices the generation change only when its 200 ms read returns — so
	// a Start inside that window is a hand-off, and refusing it left the whole run with no
	// listener and nothing to retry. A SCRIPT's claim is the opposite: its window is a
	// measurement already under way, and waiting it out would start the row mid-measurement with
	// the messages received during the wait existing only in the script's result and missing
	// from the trace, silently. So one is waited for and the other is refused at once.
	//
	// The wait is bounded by the same budget a runtime rebuild waits for its workers with, so
	// the two agree on how long a departing worker may take, and is abandoned the moment this
	// run stops being current.
	mut canon := ''
	for t0 := time.ticks(); true; {
		if !a.running || a.run_gen != gen {
			return
		}
		canon = transport.claim_endpoint(host, port, owner, .row, '') or {
			if err is transport.ClaimHeld {
				// ONLY `.row` IS A HAND-OFF. A previous run's row is about to release; everything
				// else — a script window, the eth shell, a DoIP entity, a software bus — is a
				// live holder with no reason to go, so waiting it out either delays the refusal
				// by the whole drain budget or, worse, starts this row midway through the other
				// listener's window with the traffic of that gap present only in ITS results.
				if err.kind != .row || time.ticks() - t0 > drain_budget_ms {
					someip_row_failed(mut a, ci, iface, gen, '${chname}: ${err.msg()}')
					return
				}
			} else {
				someip_row_failed(mut a, ci, iface, gen, '${chname}: ${err}')
				return
			}
			time.sleep(25 * time.millisecond)
			continue
		}
		break
	}
	// released once: a successor's claim on this endpoint carries the same owner
	mut released := false
	defer {
		if !released {
			transport.release_endpoint(canon, port, owner)
		}
	}
	// The bind and the join, with the row told about either failure: a listener that could not
	// bind must show idle and say why. NOTE a successful bind does not mean sole ownership —
	// this V forces SO_REUSEADDR, so another holder of the port splits the stream with us
	// (transport.udp_bind says so in full); that is why nothing here claims exclusivity.
	mut sock := transport.udp_bind(someip.bind_addr(canon, port), group, group_iface) or {
		someip_row_failed(mut a, ci, iface, gen, '${chname}: ${err}')
		return
	}
	// the socket lent to an exchange that must leave from this port (the eth shell, a script's
	// someip.call / someip.send): it sends from here and hears its answer in this stream
	mut lend := transport.new_udp_lend(owner, canon, sock)
	transport.lend_endpoint(canon, port, owner, lend)
	a.mu.lock()
	// `a.running` TOO, not only the row and the generation. Stop does not advance `run_gen`, so
	// a worker that bound just as Stop ran would still pass the ownership check and set
	// `running = true` after Stop had cleared it — and an immediate Start then SKIPPED this row
	// (its double-click guard sees a running row), while this worker, once it noticed the new
	// generation, exited without clearing the flag because that path is ownership-gated too.
	// The result is a green row with no listener behind it, for the life of the run.
	if !a.running || !a.row_is_mine_locked(ci, iface, gen) {
		a.mu.unlock() // see above: the predicate also guards the INDEX
		lend.close()
		sock.close() or {}
		return
	}
	a.chans[ci].running = true
	a.chans[ci].spawning = false
	if a.running {
		grp := if group == '' {
			''
		} else if group_iface != '' {
			', group ${group} on ${group_iface}'
		} else {
			', group ${group}'
		}
		a.log_append_locked('${chname}: SOME/IP listening on ${addr}${grp}')
	}
	a.mu.unlock()
	vgui.wake()
	// Datagrams that were not SOME/IP to the end — empty, truncated, a bad Length — counted and
	// narrated when the count changes, once a second at most: a fact about the wire the operator
	// should see, not a row per fault.
	mut bad := 0
	mut bad_said := 0
	mut next_say := i64(0)
	// Said ONCE per run, at the first message that is actually dropped from a recording rather
	// than at bind: Record can be ticked after Start, and a note that fired only for the
	// already-recording case would leave exactly the operator who turns it on mid-run — and then
	// stops, saves, and finds the traffic they watched scroll by simply absent — unwarned. A
	// recording is CAN frames (canlog.LogEntry); these rows are not.
	mut said_rec := false
	mut buf := []u8{len: 65535} // hoisted: one buffer for the run, not one per read
	mut checks := sim.EventChecks{} // this reader's E2E state (events.v)
	for a.running && a.run_gen == gen && a.chans[ci].enabled {
		if bad != bad_said && time.ticks() >= next_say {
			a.mu.lock()
			if a.running && a.row_is_mine_locked(ci, iface, gen) {
				a.log_append_locked('${chname}: ${bad} datagram(s) not SOME/IP (empty, truncated or a bad Length)')
			}
			a.mu.unlock()
			bad_said = bad
			next_say = time.ticks() + 1000
		}
		d := transport.udp_read_into(mut sock, 200, mut buf) or { continue }
		if a.run_gen != gen {
			break
		}
		lend.deliver(d)
		t_ms := a.since_ms()
		mut cap := someip.Capture{}
		cap.ingest(d)
		bad += cap.malformed
		a.mu.lock()
		if !a.row_is_mine_locked(ci, iface, gen) {
			a.mu.unlock()
			break
		}
		if a.recording && !said_rec && cap.messages.len > 0 {
			a.log_append_locked('${chname}: SOME/IP messages are shown in the trace but NOT recorded — a recording holds CAN frames')
			said_rec = true
		}
		// the node it came from, by its source address
		node := if cap.messages.len > 0 {
			a.ear.datagram(cap.messages[0].from) or { '' }
		} else {
			''
		}
		for m in cap.messages {
			// what the node and its events were last heard to say (System panel); paused or not,
			// as on CAN
			read := a.event_read(m, mut checks)
			mut event := unsafe { &sysview.SysEvent(nil) }
			mut ename := ''
			mut refused := ''
			mut verdict := ''
			if h := read {
				event = h.event
				ename = h.event.name
				refused = h.refused
				if v := h.e2e {
					verdict = v.str()
				}
				a.event_seen_locked(h, chname, if node != '' { node } else { m.from }, m.payload,
					t_ms)
			}
			if node != '' {
				a.heard_datagram_locked(node, ename, chname, t_ms)
			}
			if !a.paused {
				id := m.header.message_id()
				bad_fixed := if _ := someip.check_fixed_fields(m.header) { false } else { true }
				key := gkey_someip(chname, id, m.header.msg_type, m.header.interface_version,
					m.header.protocol_version, m.from, bad_fixed)
				// BOUNDED HERE, where the row is made, and only here: the capture above still
				// holds the whole payload for anything that wants it. See TraceRow.data_len.
				head := if m.payload.len > trace_payload_max {
					m.payload[..trace_payload_max].clone()
				} else {
					m.payload
				}
				a.push_row_locked(TraceRow{
					t_ms:     t_ms
					ch:       chname
					origin:   org_rx
					id:          id
					someip:       true
					someip_type:  m.header.msg_type
					someip_iface:     m.header.interface_version
					someip_proto:     m.header.protocol_version
					someip_from:      m.from
					someip_bad_fixed: bad_fixed
					name:     someip_name(m.header, m.from, node, ename, ename != '' && refused == '')
					event:         event
					event_refused: refused
					e2e:           verdict
					data:     head
					data_len: m.payload.len
					key:      key
				})
				a.gcount[key]++
			}
		}
		a.chans[ci].rx += u64(cap.messages.len)
		a.rx += u64(cap.messages.len)
		a.chans[ci].rx_seen += u64(cap.messages.len)
		// ONLY A PARSED MESSAGE IS TRAFFIC. `rx_last` feeds the Buses panel's "last RX" and the
		// staleness verdict, and advancing it for a malformed or empty datagram let a stream of
		// garbage keep a dead endpoint looking current indefinitely — while the RX count beside
		// it, which only counts messages, stood still.
		if cap.messages.len > 0 {
			a.chans[ci].rx_last = t_ms
		}
		now := time.ticks()
		mut wake := false
		// UNDER THE LOCK, unlike rx_loop's older unlocked pair: the lock is already held here,
		// so testing the throttle costs nothing extra and there is no unlocked write to race.
		if now - a.last_wake >= a.wake_ms {
			a.last_wake = now
			wake = true
		}
		a.mu.unlock()
		if wake {
			vgui.wake()
		}
	}
	lend.close()
	sock.close() or {}
	// the port free at once for an exchange that would otherwise find the loan ended
	transport.release_endpoint(canon, port, owner)
	released = true
	a.mu.lock()
	// THE LAST COUNT, before anything else. Malformed datagrams make no trace row and are held
	// nowhere else, so any that arrived inside the one-second throttle before the run stopped
	// were never reported at all — the session log under-reported the wire faults of exactly the
	// moment a measurement was cut short.
	if bad != bad_said && a.row_is_mine_locked(ci, iface, gen) {
		a.log_append_locked('${chname}: ${bad} datagram(s) not SOME/IP (empty, truncated or a bad Length)')
	}
	if a.row_is_mine_locked(ci, iface, gen) {
		a.chans[ci].running = false
		a.chans[ci].spawning = false
	}
	a.mu.unlock()
	vgui.wake()
}

// someip_row_failed records a listener that never came up: flags cleared so the row shows idle
// and can be re-enabled, the reason in the Log — under one take of the lock, for the run that
// spawned it only (a slow failure from a previous run must not narrate the current one).
fn someip_row_failed(mut a App, ci int, iface string, gen u64, msg string) {
	a.mu.lock()
	if a.row_is_mine_locked(ci, iface, gen) {
		a.chans[ci].running = false
		a.chans[ci].spawning = false
		a.log_append_locked(msg)
	}
	a.mu.unlock()
	vgui.wake()
}

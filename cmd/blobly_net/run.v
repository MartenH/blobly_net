module main

import os
import drainrule
import taprule
import sync
import time
import blobly.project
import blobly.transport
import txhealth
import hostrule
import rowrule
import blobly.wiretap
import blobly.candb
import blobly.sim
import blobly.script
import blobly.doip
import blobly.j1939
import blobly.nm
import blobly.sysview

// open_transport opens `iface`, appending the vendor bitrate (`@<rate>`) for pcan/kvaser
// buses so the driver uses the configured rate. The logical KEY stays the raw iface —
// tx_buses, sender targets and channels all key on it consistently — and only the physical
// open carries the suffix. Non-vendor buses (socketcan/vcan configure bitrate via `ip link`;
// inproc/udp have none) open unchanged.
// Untapped: the only caller is the monitor loop, which never emits. Everything that DOES emit
// goes through open_tap so the trace can say whose frame it is.
fn (app &App) open_transport(iface string) !transport.Bus {
	return transport.open(app.bitrate_iface(iface))
}

// bitrate_iface returns `iface` with the vendor bitrate suffix (`@<rate>`) for a pcan/kvaser
// channel configured at a non-default rate, else `iface` unchanged. Used wherever a channel's
// physical bus is opened — transport.open (via open_transport) AND isotp.open_software (the
// diagnostics ISO-TP paths) — so UDS reaches the vendor driver at the configured bitrate too.
// bitrate_iface finds the channel owning this interface and applies its configured rate.
// The per-channel rule lives in project.Channel.iface_with_bitrate, shared with the runner.
// for_open is this channel as the project model sees it, for the questions about HOW A BUS IS
// OPENED that project.Channel answers — today the bitrate suffix and the listen-only mode.
//
// In ONE place, because the fields are copied by hand: Chan mirrors project.Channel rather than
// containing one, so a call site that rebuilds it inline silently drops whatever it forgets.
// This one forgot listen_only, and every Vector channel a project had marked listen-only opened
// able to acknowledge — the promise that backend exists to keep, lost between two structs with
// the same field names. Anything added here is added once.
// EVERY FIELD iface_with_bitrate READS, which is the contract this projection has to keep and
// the one it silently broke. It exists to hand that function a Channel; a field it composes the
// address from and this does not copy becomes a DEFAULT — and `fd` defaults to false, so a
// CAN-FD row was projected into a classic one and opened `vector:<n>@<rate>` with no data phase.
// Every FD frame was then refused by VectorBus.send, on the GUI path only, because the headless
// runner passes real project rows and never comes through here (codex #181 r1).
// rejected_edit reports why the channel at this ROW INDEX would not commit, or none.
//
// BY INDEX, NOT BY NAME. The first version matched on the name, which is a label rather than an
// identity: names are user-editable and need not be unique — config.v says exactly that where the
// index-bound picker targets are invalidated — so a rejected edit on one row refused the enable of
// a different row that happened to share its text (codex #183 r4). `app.chans` is rebuilt one
// entry per project channel in order, so the index means the same row on both sides, and it is
// the identity every other index-bound piece of this app already uses.
fn (app &App) rejected_edit(idx int) ?string {
	for bad in app.cfg_invalid {
		if bad.idx == idx {
			return bad.why
		}
	}
	return none
}

fn (c Chan) for_open() project.Channel {
	return project.Channel{
		iface:        c.iface
		adapter:      c.adapter
		bitrate:      c.bitrate
		fd:           c.fd
		data_bitrate: c.data_bitrate
		listen_only:  c.listen_only
		sample_point: c.sample_point
		data_sample_point: c.data_sample_point
	}
}

// dbs_for_dest merges the databases of EVERY channel row on this wire. The verifier sets are
// grouped by destination, so resolving one against a single row's DBCs left a verifier that came
// from the sibling alias unable to adopt a name or a layout from its own database.
fn (app &App) dbs_for_dest(iface string) []candb.Database {
	want := transport.destination_key(iface)
	mut out := []candb.Database{}
	mut seen := map[string]bool{}
	for c in app.chans {
		if transport.destination_key(c.iface) != want || c.iface in seen {
			continue
		}
		seen[c.iface] = true
		out << app.dbs_for(c.iface)
	}
	if out.len == 0 {
		return app.dbs_for(iface)
	}
	return out
}

// dest_is_read_locked reports whether ANY enabled row on this wire has its monitor open. Caller
// holds app.mu.
//
// The distinction exists because one reader serves a destination: `running` is a property of the
// row that opened the port, while "is this bus being watched" is a property of the wire, and
// every caller that was asking the first meant the second.
fn (app &App) dest_is_read_locked(iface string) bool {
	want := transport.destination_key(iface)
	for c in app.chans {
		if c.enabled && c.running && transport.destination_key(c.iface) == want {
			return true
		}
	}
	return false
}

// runtime_rows is app.chans in the shape blobly/project's shared policies take. Extracted
// because there are two of them now -- the destination conflicts below and the listen-only wire
// list -- and both must see the SAME rows: the runtime set, which a live enable/disable moves
// without touching the file.
fn (app &App) runtime_rows() []project.Channel {
	mut rows := []project.Channel{}
	for c in app.chans {
		// THE LIVE GENERATORS TOO, for the same reason `fd` is copied below: these rows are what
		// the warning checks are asked about, and a row with no senders made
		// generator_source_warnings inspect nothing at all — the promised warning about an
		// unusable value source could never fire (codex #269).
		mut snd := []project.Sender{}
		for sr in app.senders {
			// BY NAME, or by the wire it targets. rebuild_from_proj leaves SenderRT.chan empty
			// when a saved sender names an interface several channels share (the file cannot say
			// which one owns it), and such a generator still transmits through the shared tap —
			// filtering on the name alone left it in no row, so its warnings went unsaid.
			// …AND ONE THAT RESOLVED TO NOTHING AT ALL belongs to the row it is nested under.
			// Such a generator has chan == '' and target() == '' — a `bus:` two rows answer to on
			// different wires (#97) — so neither test above can place it, and it landed in no row:
			// the warning announcing that it has nowhere to send could never be reached, which is
			// the one case the warning exists for.
			if sr.chan == c.name || (sr.chan == '' && sr.target() == c.iface)
				|| (sr.chan == '' && sr.target() == '' && sr.own == c.name && sr.iface == c.iface) {
				snd << sr.sender
			}
		}
		rows << project.Channel{
			senders: snd
			name:    c.name
			adapter: c.adapter
			iface:   c.iface
			typ:     c.typ
			bitrate: c.bitrate
			// THE SAME OMISSION AS for_open's, with a different consequence: these rows are what
			// destination_conflicts and fd_capability_warnings are asked about, so a dropped `fd`
			// does not merely open the wrong thing — it makes both checks answer as though no row
			// in the run were CAN-FD at all. A wire asked to be classic AND FD passed, and the
			// warning about an FD row on a backend that refuses FD could never fire in the GUI.
			fd:           c.fd
			data_bitrate: c.data_bitrate
			listen_only:  c.listen_only
			enabled:      c.enabled
			// and where it samples, which a Vector wire's rows must agree on
			sample_point:      c.sample_point
			data_sample_point: c.data_sample_point
			// and the databases, which arxml_rate_warnings compares the rates with (#439)
			databases: c.databases
		}
	}
	return rows
}

// push_listen_only_locked republishes which wires refuse to transmit. Called wherever the runtime
// channel set changes -- a rebuild, and every live enable/disable -- because the marks are
// consulted per send, so a stale list is a wire transmitting that was ticked silent.
//
// _locked: it reads app.chans, so the caller holds app.mu -- and must, or a republish could
// interleave with the mutation it is meant to describe. EVERY path that writes chans[].enabled
// calls it: the Buses panel toggle, the stopped Replay tick (config.v), rx_loop retiring a dead
// destination (workers.v), and BOTH of start()'s restores of `enabled` from the project (#125 --
// one before the destination checks, which read the enabled rows, and one after run_gen has moved
// so a straggler cannot undo it). It was three of four once, and the one it missed could leave a
// script that outlived Stop transmitting on a wire the operator had ticked silent (codex #164 r2)
// -- which is why this list is worth keeping exact rather than saying "every writer" and hoping.
fn (app &App) push_listen_only_locked() {
	project.apply_listen_only(app.runtime_rows())
}

// reserve_run_worker_locked takes a census slot for a worker that is ABOUT to be spawned;
// the worker releases it in a defer on its own first line. Every run worker that reads the
// runtime view lock-free is paired this way, and the pairing is named rather than written as a
// bare ++ so that a spawn without a release is one grep away — a slot that leaks does not crash,
// it makes stop() wait out its whole budget on every Stop for the rest of the session.
// See App.run_workers for why the SPAWNER takes it and not the worker.
fn (mut app App) reserve_run_worker_locked() {
	app.run_workers++
}

// reserve_run_worker is the same, for the spawn sites that do not already hold app.mu.
fn (mut app App) reserve_run_worker() {
	app.mu.lock()
	app.run_workers++
	app.mu.unlock()
}

// release_run_worker is what every one of those workers defers. It is a function rather than
// four copies of the same three lines so the pair reads as a pair.
fn release_run_worker(app &App) {
	mut a := unsafe { app }
	a.mu.lock()
	a.run_workers--
	a.mu.unlock()
}

// reserve_tool_reader / release_tool_reader are the same pairing for the operator's own
// workers — a script, a flash, a shell command, a trace dump. Reserved by the
// spawning thread for the same reason (a worker not yet scheduled has registered nothing), and
// counted apart because the wait must never include them. See App.tool_readers.
fn (mut app App) reserve_tool_reader() {
	app.mu.lock()
	app.tool_readers++
	app.mu.unlock()
}

fn release_tool_reader(app &App) {
	mut a := unsafe { app }
	a.mu.lock()
	a.tool_readers--
	a.mu.unlock()
}

// release_tool_reader_locked is for the one caller that is already inside app.mu — script_worker's
// "another script is running" return, which checks that flag under the lock it took to read it.
// app.mu is not reentrant, so calling the locking form there deadlocks the worker on its own
// first statement; that is the #259 shape, and it is why the two forms are named apart rather
// than left to whoever edits the site next to notice.
fn release_tool_reader_locked(mut app App) {
	app.tool_readers--
}

// drain_budget_ms bounds the wait. Measured on sim-demo the drain is ~200 ms, almost all of it
// rx_loop's own `bus.recv(200)`, so this is seven times the observed cost — enough for a driver
// close on real hardware, and short enough that the worst case is a pause rather than a freeze.
//
// THE WORST CASE IS REAL AND IS WHY THIS IS NOT LARGER. The wait is reached from a project
// switch, from Save, and — when an edit is pending — from Start, which is a button people press
// twice in a row. An rx_loop wedged in `open_transport` against a CANsub that has gone is
// seconds, and it holds its slot the whole time, by design: the spawner reserves it precisely so
// a worker inside a slow open is not invisible (#125). So the budget is what separates "a pause
// you barely notice" from "the window stopped responding", and when it expires the rebuild says
// so and goes ahead rather than waiting on a device that is not coming back.
const drain_budget_ms = 1500

// wait_for_run_workers is the fix: a rebuild does not proceed until the run's workers have gone.
// `running` goes false while every one of them is still inside a recv, a close or a last batch —
// and since that is the flag every caller reads before replacing app.chans / app.dbs, "stopped"
// meant "still being read" for ~200 ms after every Stop, which is #107 and the second half of
// #125. CALLED FROM rebuild_from_proj AND NOWHERE ELSE, in particular not from stop(): see the
// note there for why the wait belongs to the operation that needs it rather than to every Stop.
//
// NOT under app.mu, and it must not be: the workers take that lock to release their slots.
// Bounded, and it says so if the budget runs out rather than waiting for ever — a driver wedged
// in a close is a real possibility on a bench, and a Stop button that never returns is worse
// than a rebuild that races.
fn (mut app App) wait_for_run_workers() {
	// NOTHING TO WAIT FOR WHILE THE RUN IS ON. These workers exit when their run ends, so waiting
	// here would spin the whole budget on the GUI thread and then report the CURRENT run's
	// healthy workers as stragglers from a previous one — a 1.5 s freeze explained by a sentence
	// about hardware that is fine. A rebuild reached while running is a caller bug, and
	// rebuild_from_proj says so on the line after this returns.
	app.mu.lock()
	live := app.running
	app.mu.unlock()
	if live {
		return
	}
	t0 := time.ticks()
	for {
		app.mu.lock()
		n := app.run_workers
		app.mu.unlock()
		// `<= 0` like drainrule's own verdict: every reservation is paired, so a negative count
		// means a bug elsewhere — and the way it would present here is every later project
		// switch and Save burning the whole budget and then logging absent hardware as the
		// cause, which is a false trail rather than a symptom.
		if n <= 0 {
			return
		}
		if time.ticks() - t0 > drain_budget_ms {
			// The count is all this knows — not which workers, and so not why. An adapter that
			// has gone and a replay still decoding a large recording both land here, and naming
			// either as "the usual cause" sends somebody to check hardware that is fine.
			app.elog('runtime rebuild: ${n} worker(s) from the previous run were still going after ${drain_budget_ms} ms, so this rebuild did not wait for them. Anything slow to finish does it — an adapter that has stopped answering, or a replay still reading a large recording.')
			return
		}
		time.sleep(2 * time.millisecond)
	}
}

// runtime_census reads the two counters and the run flag under ONE take of app.mu, so a caller
// that wants both the verdict and the words for it asks the same Census for both. Two reads
// could straddle a worker exiting, and the shape that produces is a refusal printed with an
// empty reason after it — a message that says nothing was in the way, as the explanation for
// why something was.
fn (mut app App) runtime_census() drainrule.Census {
	app.mu.lock()
	c := drainrule.Census{
		running: app.running
		readers: app.run_workers + app.tool_readers
	}
	app.mu.unlock()
	return c
}

// run_holds_wires is whether a run has its wires: started, or stopped with its workers still
// letting go of them (the drain) — what a Vector assignment is refused during
// (transport.assign_run_refusal).
fn (mut app App) run_holds_wires() bool {
	app.mu.lock()
	held := app.running || app.run_workers > 0
	app.mu.unlock()
	return held
}

// runtime_busy answers drainrule for this app: '' when the runtime view may be replaced,
// otherwise the reason, worded for the operator.
//
// AFTER stop() THE RUN'S OWN WORKERS ARE GONE — that is what the drain is for — so in practice
// this is answering about a Lua script, which reads the same arrays, is not part of a run and is
// allowed to outlive Stop. That is the case the DBC editor and the System panel have gated on
// since long before #107, under the name dbc_readers; it is asked in one place now instead of in
// two private copies that were each short by two worker kinds.
fn (mut app App) runtime_busy() string {
	return app.runtime_census().why()
}

// ONE POLICY, and the GUI no longer keeps a wrapper around it. destination_check() and
// destination_conflict() lived here so the live-enable path could ask the whole-project question
// PROSPECTIVELY — with the row it was about to tick switched on — and that path is gone (#120):
// the only arrangement a run has is the one Start opens. start() asks project.check_destinations
// directly, which is where the rule itself has always lived, so the wrappers went with their
// caller. (destination_conflict had already lost its own last caller before this; the two are
// removed together because the second existed only to serve the first.)

fn (app &App) bitrate_iface(iface string) string {
	// SILENCE WINS across every channel on this wire, not just the first one listed. Two channel
	// entries can share one interface, and this returned whichever came first — so a bus with
	// one listen-only entry and one ordinary entry opened according to list order, and a bench
	// that had asked to stay quiet could acknowledge because a sibling row did not. The
	// transceiver has one mode; of the two answers only one is safe on a live bus.
	// BY DESTINATION, not by spelling. `vector:1` and `vector:ch1` are one wire and one
	// transceiver; comparing the strings let a listen-only row and an ordinary row spelled
	// differently miss each other entirely, which is the same substitution of a lookup for an
	// identity this file has made before.
	want := transport.destination_key(iface)
	// ENABLED ROWS DECIDE. A disabled alias — `vector:ch1` at 250k, switched off, beside an
	// enabled `vector:1` at 500k — used to win this scan and set the rate for a channel it is
	// not part of, while the conflict check at Start skips disabled rows and never noticed the
	// disagreement. A row that is not in the run has no say in how the run opens its wire; one
	// is consulted only if nothing enabled matches at all.
	mut found := false
	mut chosen := Chan{}
	for want_enabled in [true, false] {
		if found {
			break
		}
		for c in app.chans {
			if c.enabled != want_enabled {
				continue
			}
			if transport.destination_key(c.iface) != want {
				continue
			}
			if !found {
				found = true
				chosen = c
			} else if c.listen_only && !chosen.listen_only {
				chosen = c
			}
		}
	}
	if !found {
		return iface
	}
	return chosen.for_open().iface_with_bitrate()
}

// start opens every enabled, monitorable channel on its own RX thread.
// open_taps_for_run opens every transmit tap a run needs — one named and one shared per
// enabled CAN row, and the generators' — OFF the GUI thread. See start() for why. Each tap is
// filed under a brief take of app.mu, and only into the run it was opened for: a Stop during a
// slow open leaves `run_gen` behind, and the tap is closed instead of leaking into the next
// run's map (rx_loop's rule, one layer over).
fn open_taps_for_run(app &App, plan []TapWant, gen u64) {
	// ONE WORKER PER WIRE. A single worker opening every tap in row order would hold every
	// later wire behind the first slow one — a CANsub that is not there costs its whole
	// timeout — while the generators, which start at once, dropped frames on healthy wires as
	// "no open bus" for the duration (codex round 1 on #257). Grouped by destination, a
	// stalled device delays its own wire and nobody else's.
	mut by_wire := map[string][]TapWant{}
	for w in plan {
		by_wire[transport.destination_key(w.iface)] << w
	}
	for _, wants in by_wire {
		spawn open_taps_for_wire(app, wants, gen)
	}
}

// TapWant is one transmit tap a run needs: the project row it is filed for (-1 for none, which
// opens the shared tap alone) and that row's name, the logical interface the keys are made of,
// and the physical one to open — resolved by the caller under app.mu, because bitrate_iface
// walks app.chans (codex round 6 on #257).
struct TapWant {
	row       int
	chan_name string
	iface     string
	phys      string
}

fn open_taps_for_wire(app &App, wants []TapWant, gen u64) {
	mut a := unsafe { app }
	mut anon_tap_failed := map[string]bool{}
	mut named_tap_failed := map[string]bool{}
	for w in wants {
		// A worker for a run that has ended stops here, before another open: each one it
		// went on to make paid a device timeout for nothing and contended with the next
		// Start for a single-client channel (codex round 3 on #257).
		if !a.run_live(gen) {
			return
		}
		a.install_tap(w.row, w.chan_name, w.iface, w.phys, gen, mut named_tap_failed, mut
			anon_tap_failed)
	}
}

// spawn_tap_for opens the taps one generator needs — the shared one for its wire and its own
// named one — on a worker, for the run on now. The one path for a tap wanted after Start:
// Add generator and a retargeted generator both used to open inline on the GUI thread (codex
// round 4 on #257), which is the freeze Start was cured of.
fn (mut app App) spawn_tap_for(row int, chan_name string, iface string) {
	if iface == '' {
		return
	}
	app.mu.lock()
	gen := app.run_gen
	live := app.running
	phys := app.phys_for_locked(iface)
	// A RETRY IS NOT A FAILURE: with the marker left standing, every send during the retry
	// took the shared tap and was filed under the wrong channel (codex round 9 on #257). The
	// marker comes back only if this attempt fails too (install_tap).
	app.tap_failed.delete(tx_bus_key(row, iface))
	app.gen_bump_locked()
	app.mu.unlock()
	if !live {
		return
	}
	spawn fn (app &App, w TapWant, gen u64) {
		mut a := unsafe { app }
		if !a.run_live(gen) {
			return
		}
		mut nf := map[string]bool{}
		mut af := map[string]bool{}
		a.install_tap(w.row, w.chan_name, w.iface, w.phys, gen, mut nf, mut af)
		// AND ONLY IF STILL WANTED: retargeted again, or removed, while this open ran, the
		// generator no longer points here, and a tap filed anyway holds the wire until Stop —
		// on a CANsub that is the channel's one WebSocket client (codex round 8 on #257).
		a.drop_unwanted_taps(w.row, w.iface)
	}(app, TapWant{row, chan_name, iface, phys}, gen)
}

// drop_unwanted_taps closes the named tap of (row, iface) if no generator fires on it any more
// and it is not the row's own, and the wire's shared tap too if no enabled row and no generator uses the wire —
// otherwise it holds the device (a CANsub's one WebSocket client) until Stop. Decided and
// done under ONE take of app.mu: decided in one and done in another, a generator retargeted
// back in between found its fresh tap deleted (codex round 9 on #257). The closes happen
// after the unlock, because a close can wait on a driver.
fn (mut app App) drop_unwanted_taps(row int, iface string) {
	mut doomed := []transport.Bus{}
	app.mu.lock()
	named := tx_bus_key(row, iface)
	wire_tap := tx_bus_key(-1, iface)
	d := taprule.drop_decision(app.taprule_wants_locked(), named, transport.destination_key(iface))
	if d.named && row >= 0 {
		if mut b := app.tx_buses[named] {
			doomed << b
			app.tx_buses.delete(named)
		}
	}
	if d.wire {
		if mut b := app.tx_buses[wire_tap] {
			doomed << b
			app.tx_buses.delete(wire_tap)
		}
	}
	if doomed.len > 0 {
		app.gen_bump_locked()
	}
	app.mu.unlock()
	for mut b in doomed {
		b.close()
	}
}

// phys_for_locked is the physical interface to open for `iface`, decided under app.mu. A target
// that already carries a rate keeps it — a generator's `bus: pcan:…@250000` opens at 250 k, as
// open_tap_full has always read it — and only a bare one is resolved from the rows, which is
// the walk of app.chans that wants the lock (codex rounds 6 and 7 on #257).
fn (app &App) phys_for_locked(iface string) string {
	if iface.contains('@') {
		return iface
	}
	return app.bitrate_iface(iface)
}

// tap_plan_locked is WHICH TRANSMIT TAPS A RUN OPENS: one per enabled non-DoIP row — an
// `off`-mode row too, which is why this is not monitorable() — plus one per generator target,
// which may be a wire no row mentions. ONE statement of it, because two callers ask: the pin
// check at the top of start(), which must be about the ports that will actually be opened, and
// the plan handed to open_taps_for_run. Written out twice, the check would have gone stale the
// first time a tap was added for a new reason. Caller holds app.mu (phys_for_locked walks
// app.chans).
fn (app &App) tap_plan_locked() []TapWant {
	mut plan := []TapWant{}
	for ch in app.chans {
		if ch.has_named_tap() {
			plan << TapWant{ch.proj_idx, ch.name, ch.iface, app.phys_for_locked(ch.iface)}
		}
	}
	for sr in app.senders {
		tgt := sr.target()
		// AND NOT AN ETHERNET TARGET. The row filter above excludes those rows, but a generator
		// names its own bus, so one pointed at a SOME/IP or DoIP row (by nesting, or by a `bus:`
		// that resolves there — an adapter change carries generators across) still planned a CAN
		// transmit tap on `someip:0.0.0.0:30490`. Start then opens that string as a device name
		// and reports a driver failure for a row the UI calls passive.
		if tgt != '' && project.kind_of_iface(tgt) == .can {
			plan << TapWant{sr.chan_idx, sr.chan, tgt, app.phys_for_locked(tgt)}
		}
	}
	return plan
}

// THE ADAPTERS TO taprule: what the GUI holds, in the plain shape the rules read. Each is
// called with app.mu held, because the answer is only as good as the snapshot it is taken
// from (#257 round 9: a decision from one snapshot acted on under another).
fn (app &App) taprule_run_locked() taprule.Run {
	return taprule.Run{
		running: app.running
		gen:     app.run_gen
	}
}

fn (app &App) taprule_wants_locked() taprule.Wants {
	mut pairs := []string{}
	mut wires := []string{}
	for sr in app.senders {
		tgt := sr.target()
		if tgt == '' {
			continue
		}
		pairs << tx_bus_key(sr.chan_idx, tgt)
		wires << transport.destination_key(tgt)
	}
	for ch in app.chans {
		if ch.enabled && ch.kind == .can {
			wires << transport.destination_key(ch.iface)
		}
		// a row's own tap is the row's, whichever generator stops firing on it
		if ch.has_named_tap() {
			pairs << tx_bus_key(ch.proj_idx, ch.iface)
		}
	}
	return taprule.Wants{
		pairs: pairs
		wires: wires
	}
}

// run_live is whether the run `gen` is the one on now.
fn (mut app App) run_live(gen u64) bool {
	app.mu.lock()
	defer {
		app.mu.unlock()
	}
	return app.running && app.run_gen == gen
}

// install_tap opens the shared tap for iface and the named one for (row, iface), and
// files each into tx_buses if the run is still the one it was opened for. The shared tap
// FIRST: tx_on falls back to it for the paths with no owning channel — Quick Send,
// diagnostics, shell. Failures are remembered per key so one dead wire is reported once, not
// once per row or per generator (codex #141 r3).
fn (mut app App) install_tap(row int, chan_name string, iface string, phys string, gen u64, mut named_failed map[string]bool, mut anon_failed map[string]bool) {
	anon := tx_bus_key(-1, iface)
	dest := transport.destination_key(iface)
	if dest !in anon_failed && !app.has_tap(anon) {
		if mut b := app.open_tap_phys(iface, phys, org_tx, '', 0, false, true) {
			app.file_tap(anon, mut b, gen)
		} else {
			anon_failed[dest] = true
			// Through the run's gate: a slow device that fails after Stop or a restart must
			// not narrate the old run into the new Log (codex round 1 on #257).
			notify_gen(app, gen, '${iface}: shared transmit tap failed to open — ${err}')
		}
	}
	named := tx_bus_key(row, iface)
	if row >= 0 && named !in named_failed && !app.has_tap(named) && app.run_live(gen) {
		if mut b := app.open_tap_phys(iface, phys, org_tx, chan_name, gen, false, true) {
			app.file_tap(named, mut b, gen)
		} else {
			named_failed[named] = true
			// TERMINAL, and said so where a generator's entry reads it: a sender waiting for this tap
			// would otherwise wait for the rest of the run (codex round 6 on #257).
			app.mu.lock()
			if app.run_gen == gen {
				app.tap_failed[named] = true
				app.gen_bump_locked() // the shared tap may stand in now
			}
			app.mu.unlock()
			notify_gen(app, gen, '${chan_name}: transmit tap failed to open — ${err}')
		}
	}
}

fn (mut app App) has_tap(key string) bool {
	app.mu.lock()
	defer {
		app.mu.unlock()
	}
	return key in app.tx_buses
}

// file_tap inserts an opened tap under the lock, into the run it belongs to — or closes it.
fn (mut app App) file_tap(key string, mut b transport.Bus, gen u64) {
	app.mu.lock()
	// `running` AND the generation: Stop clears tx_buses and drops `running` but leaves
	// run_gen where it was, so a tap that completed after Stop would otherwise land in the
	// emptied map, sit there through the next Start (has_tap sees it and opens no
	// replacement) and refuse every send with "run ended" (codex round 1 on #257).
	keep := taprule.file_decision(app.taprule_run_locked(), gen, key in app.tx_buses)
	if keep {
		app.tx_buses[key] = b
		// A tap that lands is not failed, whatever an earlier attempt said: a later worker —
		// a generator added or retargeted — can succeed where Start's did not, and the sender
		// must go back to its own tap (codex round 7 on #257).
		app.tap_failed.delete(key)
		// a generator's cycle waiting for this tap sends now
		app.gen_bump_locked()
	}
	app.mu.unlock()
	if !keep {
		b.close() // the run ended, or somebody inserted first — the loser must not leak
	}
}

fn (mut app App) start() {
	if app.running {
		return
	}
	// flush any unsaved editor edits into the model + runtime view first, so the measurement
	// attaches to exactly what the Configuration editor shows (not stale buffered values).
	if app.dirty {
		app.apply_edits()
	}
	// AN EDITOR FIELD THAT WOULD NOT COMMIT STOPS THE RUN. apply_edits has just folded the buffers
	// into the model, and a field it could not parse left its PREVIOUS value standing — which is
	// the right thing to do with a typo mid-edit and the wrong thing to run on, because the value
	// the channel would open with is then one the editor no longer shows anywhere. Refusing here
	// is what makes keeping the old value safe (codex #181 r5).
	// EVERY ROW, and the exemption that used to be here is gone rather than widened.
	//
	// r2 asked for "enabled rows only", on the reasoning that a disabled channel is never opened
	// and so cannot be a reason to refuse the run. The reasoning is wrong: `rebuild_from_proj`
	// builds a row's SENDERS without consulting `enabled`, and Start opens every sender target —
	// so a disabled Vector row with a rejected data-rate edit still got a generator tap opened at
	// the model's previous rate, which is exactly the editor/model mismatch this guard exists to
	// prevent (#183 r5). The mid-run enable path was the same hole from another side (#183 r3).
	//
	// Two rounds of patching an approximation of "will this row be opened" is the signal to stop
	// approximating. The honest predicate is simpler and needs no enumeration: a rejected edit
	// means the editor and the model disagree about that row, and a project in that state should
	// not start. The cost is that an untidy row blocks Start — but the message names the row and
	// the field, and clearing the field is one keystroke, so it is a visible cost with an obvious
	// remedy rather than a silent open at a rate nobody chose.
	// THE FILE CHANGED UNDER THE MODEL: an external editor's save (Open in editor, a checkout)
	// is not in app.proj, and running it would run the old configuration while the File tab
	// shows the new one. Refused until the file is taken or overwritten (codex #307 r26).
	if app.project_stale_on_disk() {
		app.notify('not starting — ${app.proj_path} changed on disk since it was loaded. Configuration ▸ File ▸ Reload, or File ▸ Revert, takes the file; a Save overwrites it.')
		app.show_config = true
		app.cfg_tab = 1
		return
	}
	blocking := app.cfg_invalid.map('${it.name}: ${it.why}')
	if blocking.len > 0 {
		app.notify('not starting — ${blocking.join('; ')} (correct it in Configuration ▸ Buses, or clear the field)')
		app.show_config = true
		return
	}
	// THE PROJECT SAYS WHICH BUSES EXIST; A RUN ONLY BORROWS THE ANSWER. rx_loop retires every
	// alias on a wire whose adapter stopped answering (workers.v) so the rest of the measurement
	// does not hammer a port that has gone -- deliberately writing app.chans and NOT app.proj,
	// because that retirement belongs to its run. Nothing then put it back: Start does not rebuild
	// unless an edit is pending, so the next run silently skipped a bus the project enables and
	// reported a measurement without it, recoverable only by reloading the project (#125).
	//
	// Restored from the model rather than remembered, because the model is the one authority: the
	// Buses tick is itself a project edit (panel_buses.v writes proj.channels[i].enabled beside
	// chans[i]), so a row unticked by the operator reads false here and stays off. The only writer
	// this undoes is the run-scoped one, which is exactly what "until somebody says otherwise"
	// meant. Indices are aligned by construction -- rebuild_from_proj appends one Chan per
	// proj.channels entry, in order -- and buses cannot be added or removed mid-run.
	//
	// UNDER app.mu AND REPUBLISHED, the rule every writer of chans[].enabled follows: the
	// listen-only/framing table is derived from the enabled rows and consulted per send, so a wire
	// coming back into the run without a republish is one whose policy still describes the run
	// that retired it.
	app.mu.lock()
	for ci in 0 .. app.chans.len {
		if ci < app.proj.channels.len {
			app.chans[ci].enabled = app.proj.channels[ci].enabled
			app.chans[ci].retired = false
		}
	}
	app.push_listen_only_locked()
	app.mu.unlock()
	// ONE WIRE, ONE RATE. Two enabled rows on the same destination that disagree about the
	// bitrate are a contradiction the backend cannot see: bitrate_iface picks one of them and
	// hands every monitor and transmit open the same string, so the Vector layer's own
	// "already open at a different bitrate" refusal never fires and the bus quietly runs at
	// whichever row was listed first. Caught here, before anything is opened.
	// A WIRE FORCED SILENT CANNOT CARRY A REPLAY. bitrate_iface opens every port on a
	// destination in listen-only mode as soon as ONE row asks for it — the transceiver has a
	// single mode and silence is the safe reading — but a replay row with its own flag clear
	// still starts, opens that silent bus, and has every frame refused. The operator gets a
	// failed run where the honest answer is that they asked for two different things on one
	// wire. Said before anything opens.
	// One wire, one mode and one rate — the same verdict the headless runner reaches.
	// ONE SWEEP FOR BOTH HALVES. The refusals and the "could not read this row" warning are two
	// readings of the SAME driver answers, and asking twice lets them disagree about one row: a
	// lookup that fails for the comparison and succeeds for the warning leaves a row neither
	// checked nor reported, which is the gap the warning exists to close (codex #199 r1).
	// WHAT THE OPEN PORTS ALREADY FIXED, asked here because this is now where topology is
	// decided (#120). A Vector channel's mode, bitrate and protocol belong to the PORTS open on
	// it, so an address that contradicts them is refused by the driver (-1004/-1005/-1011/-1012)
	// — and the case it exists for is a DISABLED row, whose transmit taps stay open on purpose
	// and so hold a channel no enabled row mentions (#165).
	//
	// This ask used to live in the Buses tick, which was the only caller. Removing the mid-run
	// half of that tick would have removed the ask with it and left the clash to surface as a
	// driver refusal at open time — a check silently deleted by a change that had no business
	// touching it. It moved rather than went.
	// ASKED ABOUT THE PORTS THIS START WILL ACTUALLY OPEN, which is not the same set as the
	// monitorable rows. Start opens a MONITOR for each of those (rx_loop, at bitrate_iface), and a
	// TRANSMIT TAP for every enabled non-DoIP row — an `off`-mode row included, which is
	// monitorable() == false — and for every generator target, which may be a wire no row
	// mentions at all and which keeps its own `@rate` verbatim (phys_for_locked). Checking the
	// monitorable rows alone left exactly the ports #165 is about unasked: a generator on
	// `vector:1@250000` beside an enabled `vector:1@500000` passed, and the clash then surfaced as
	// a driver refusal whose only symptom is `no open bus`. tap_plan_locked() is the one statement
	// of what gets a tap, so this cannot drift from what open_taps_for_run is handed.
	//
	// Deduped by the STRING that will be opened — that is what the driver compares — keeping the
	// first row to ask for it, since the monitor rows go in first and name the channel an operator
	// would look for. Collected under the lock and asked outside it: wire_pin_clash is a driver
	// sweep, and notify() takes app.mu and is not reentrant.
	app.mu.lock()
	mut pin_wants := map[string]string{}
	for ch in app.chans {
		if ch.monitorable() {
			want := app.bitrate_iface(ch.iface)
			if want !in pin_wants {
				pin_wants[want] = ch.name
			}
		}
	}
	for w in app.tap_plan_locked() {
		if w.phys !in pin_wants {
			pin_wants[w.phys] = if w.chan_name != '' { w.chan_name } else { w.iface }
		}
	}
	app.mu.unlock()
	for want, who in pin_wants {
		pin := transport.wire_pin_clash(want)
		if pin != '' {
			app.notify('${who} ${pin} — the configuration belongs to the ports open on this channel, not to the rows; close what holds them, or change this row to match')
			return
		}
	}
	dest := project.check_destinations(app.runtime_rows())
	if dest.problems.len > 0 {
		// Not "one wire, one mode and one rate" any more: #167 added a third kind this check
		// reports — two application channels on one physical channel — and each problem states
		// itself. A summary that lists two of three is the kind of claim that goes stale.
		app.notify('${dest.problems[0]} — not starting')
		return
	}
	// SAID ONCE, HERE, before anything opens — issue #170. An FD row on a backend that refuses FD
	// otherwise announces itself only as a rising `failed` count while traffic flows, which on a
	// part-classic recording reads as a successful measurement with some of its traffic missing.
	// A warning rather than a refusal: the classic half of that run is real.
	for w in project.fd_capability_warnings(app.runtime_rows()) {
		app.notify(w)
	}
	// A row whose rate or format no longer matches the ARXML cluster it reads — an import copied
	// the rates, and a reissued extract can change them (#439). Before anything opens, for the
	// same reason: on hardware the symptom is a silent bus, not an error. Computed by the rebuild
	// against what it loaded (rebuild_from_proj), which is what this run uses.
	for w in app.arxml_rates_said {
		if w.row < app.chans.len && app.chans[w.row].enabled {
			app.notify(w.text)
		}
	}
	// A message whose database states a frame format its row contradicts (#607) — CAN-FD on a
	// classic row — read from what the rebuild loaded, under the lock that replaces it.
	app.mu.lock()
	mut fmt_said := []string{}
	for row in app.runtime_rows() {
		fmt_said << project.frame_format_warnings(row, app.loaded_dbs_for(row.databases.map(app.db_ref(it))))
	}
	app.mu.unlock()
	for w in fmt_said {
		app.notify(w)
	}
	// Two listeners on one endpoint, same place and same reason: said before anything binds,
	// because afterwards both rows are green and the symptom is only missing messages.
	for w in project.someip_endpoint_warnings(app.runtime_rows()) {
		app.notify(w)
	}
	// A generator whose value source cannot be evaluated (unknown type, zero divisor) sends its
	// static value instead — said at Start rather than silently transmitting the wrong thing.
	for w in project.generator_source_warnings(app.runtime_rows()) {
		app.notify(w)
	}
	// A generator listing a signal that carries no number (wider than the scalar model): said at
	// Start, the signal not sent.
	for sr in app.senders {
		for w in sim.sender_signal_refusals(sr.sender, app.gen_dbs(sr)) {
			app.notify(if sr.chan != '' { '${sr.chan}: ${w}' } else { w })
		}
	}
	// A generator whose `bus:` names something the project cannot settle — two channels sharing
	// the interface it gives, or two channels answering to the name (#97). It still transmits
	// where the wire is not in doubt, so this is a warning and not a refusal, but the trace cannot
	// say whose the frames are and a Save cannot restore the choice. Said here for the same reason
	// the two above are: a run that quietly attributes frames to the wrong channel is a misleading
	// experiment, not a failed one.
	for w in project.sender_bus_warnings(app.runtime_rows()) {
		app.notify(w)
	}
	// AND WHICH ROWS THE ALIAS CHECK COULD NOT COVER (#194). Same reasoning as the line above and
	// the same shape: the refusals above already caught anything provable, so what is left is a
	// gap the check could not see into. A driver that would not answer is not a reason to refuse a
	// project, but it is a reason to say the two-rows-one-transceiver check ran short.
	for w in dest.warnings {
		app.notify(w)
	}
	if app.cfg_file.dirty {
		// Text edits are NOT folded in automatically: the file is the authority for everything
		// the structured editor cannot express, and guessing that a half-typed YAML buffer
		// should become the running configuration is the wrong default. Say so instead.
		app.notify('note: the Configuration ▸ File tab has unsaved text — it is not part of this run')
	}
	// unsaved DBC-editor edits live in app.dbs; the simulation's and the generators'
	// databases are built from app.dbs at a rebuild (#445) and share its signal arrays,
	// so an edit made since reaches them only in part (a signal edited in place, not a
	// message's own fields) and a run would encode with a mixture of two schemas.
	// (Ghost entries for paths a project swap detached are pruned first —
	// the panel may be closed, and a ghost would wedge Start forever.)
	for pth, _ in app.dbc_ed.dirty.clone() {
		if app.dbs_paths.index(pth) < 0 {
			app.dbc_ed.dirty.delete(pth)
			app.notify('unsaved DBC edits for detached ${os.file_name(pth)} were discarded')
		}
	}
	// An edit still in the field is not in the dirty map yet, so it would slip past the check
	// below AND miss the measurement's schema. The click that starts the run is also the click
	// that ends the edit, and the toolbar is drawn first — so resolve it here.
	app.resolve_pending_bit_edit()
	for _, d in app.dbc_ed.dirty {
		if d {
			app.notify('DBC editor has unsaved edits — Save or Revert them before starting')
			return
		}
	}
	// the description the simulated diagnostic servers answer by (sim.describe), and each
	// wire's NM configuration read with it — before the locks, since both read files
	desc_sys := app.described_system()
	nm_cfgs := app.nm_configs(&desc_sys)
	ear_wires, ear_someip := app.ear_wires()
	ear := desc_sys.ear(ear_wires, ear_someip)
	events := desc_sys.event_table()
	// Pending echoes belong to the run that is ending: an emission from just before the last
	// Stop would otherwise sit at the front of this run's ring, where an identical healthy frame
	// claims it and the new run's own record then expires as never sent. Done HERE, not in
	// stop(), because stop() runs while the emitters are still winding down — a worker mid
	// -iteration can append after the reset and put the stale record back. Nothing of ours is
	// emitting yet at this point. (A trace Clear is different: same run, so those records stay.)
	//
	// Every SEND LOCK first, then app.mu. A worker from the previous run can be between its
	// note_emit and its physical send — it holds the interface's send lock across exactly that
	// interval — and resetting in the gap removes its record moments before the frame goes out,
	// so the echo comes back with nothing to match and is filed as the device under test's.
	// Taking each send lock waits for those to finish; taking them BEFORE app.mu keeps the same
	// order the emitters use (send lock, then app.mu), so the two cannot deadlock.
	// tx_map_mu is held ACROSS the whole reset, not just the snapshot. A script from the previous
	// run is not cancelled by Stop, and its BusOpener can lazily open a tap for an interface
	// nobody used before — creating a send lock this drain never took, so that emitter could
	// note, be descheduled, and physically send after the ring was cleared. Holding the map lock
	// makes a new tap wait instead. Order is map lock, send locks, app.mu, the same order an
	// emitter acquires them in (open, then send, then note), so the two cannot deadlock.
	app.tx_map_mu.lock()
	mut held := []&sync.Mutex{}
	for _, m in app.tx_mutexes {
		held << m
	}
	for m in held {
		m.lock()
	}
	app.mu.lock()
	app.taps = wiretap.Ring{
		sends_settle: true
	}
	// The consumer counters belong to ONE run. Cleared here, with the generation, under the same
	// lock: carried across a restart they would count a previous run's arrivals towards this
	// run's gate, which is the readiness check passing before anything is actually listening.
	app.consumers_want = map[string]int{}
	app.consumers_ready = map[string]int{}
	app.consumers_failed = map[string]int{}
	// The generation moves WITH the ring, under one lock. Advancing it afterwards left a window
	// where a stale rx_loop returning from recv passed both of its checks and processed the
	// previous run's frame against the newly empty ring — as this run's bus traffic.
	app.run_gen++
	start_gen := app.run_gen // the run every consumer spawned below belongs to
	// The view transition rides the SAME lock, AFTER the generation bump. A fresh measurement
	// supersedes any recording view (the chip comes down; the pause load_recording set is
	// lifted) — but unpausing before the bump left a window where a stale rx_loop waking from
	// recv passed the old-generation checks and dropped its frame into the freshly unpaused
	// trace. After every validation return, too: a refused Start must leave the imported REP
	// rows wearing the label that explains them (codex #128 r1, r4).
	app.viewing_rec = ''
	app.paused = false
	// And the idx base: a fresh measurement numbers from 0. Without this, Start after a trimmed
	// 600k-frame import numbered the first live frame ~600000 — the documented phantom-loss
	// symptom trace_run_base exists to prevent, reintroduced through the import's seq advance
	// (codex #130 pre-review). Rows already in the ring keep their frozen idx.
	app.trace_run_base = app.trace_seq
	// And the J1939 address directory: a live run must not wear names learned from a FILE (a
	// candump log of another vehicle's `can0`, loaded before Start on a channel called `can0`,
	// filed its claims under the very key the live wire reads). The rows keep their frozen
	// names; from here the wire's own claims name it, and a bench that wants them back asks
	// the bus (Request for Address Claimed).
	app.j1939_nodes = map[string]j1939.Directory{}
	app.j1939_obs = map[string]&J1939Obs{}
	app.ctp = map[string]&CtpObs{}
	app.j1939_labels = map[string]&LabelCache{}
	app.j1939_undecoded = map[string]bool{}
	// And network management: this run's configuration, every tracker from nothing, and no
	// recording's reading in view.
	app.nm_publish_locked(nm_cfgs, true)
	// and which node a frame or datagram is and which event, from the same model, none heard yet
	app.heard_publish_locked(ear, events)
	app.nm_rec = map[string]&nm.Tracker{}
	app.nm_rec_end = 0
	// The load starts over HERE, under app.mu and before the transmit locks below are
	// released: a guardless tap a script kept from the previous run may send the instant
	// they are, and note_sent writes these fields under the lock this reset would
	// otherwise race unlocked (codex #263 r4). The first interval opens now, not at the GUI
	// loop's next roll, so bits emitted before it are not divided by an interval that began
	// later (r2).
	for ci in 0 .. app.chans.len {
		app.chans[ci].load_bits = 0
		app.chans[ci].load_at = app.since_ms()
		app.chans[ci].load_pct = 0
		app.chans[ci].load_hist = []f32{}
		app.chans[ci].load_nominal = 0
		app.chans[ci].load_data = 0
		app.chans[ci].load_carry_bits = 0
		app.chans[ci].load_carry_ms = 0
	}
	// WHAT EACH WIRE'S `verify:` DESCRIBES, published HERE — under app.mu and, more to the
	// point, while the transmit mutexes below are STILL HELD (#95). Two earlier placements were
	// both too late: rx_loop published it once it had opened, which tied it to the MONITOR, and
	// then a later take of app.mu still sat after these locks were released. A guardless tap
	// kept by a Lua tool — explicitly allowed to outlive Stop — can complete a one-shot send in
	// either window, and note_self_sent_locked would read the previous run's coverage and latch, or an
	// empty one, and the notice would be lost for good (codex on #289).
	//
	// Only the PROVENANCE half of each set: which keys `verify:` describes, and under what name.
	// Not the verifiers — those carry per-message counter state rx_loop mutates on its own
	// thread, and V's maps are references, so publishing whole sets would hand the send path a
	// live view of another thread's state.
	//
	// Indexed, not stored raw: it is asked on every successful send.
	app.verify_said = map[string]bool{} // a new run may be of a corrected project; say it again
	mut names_by_dest := map[string]map[string]sim.VerifyOrigin{}
	// One real interface per destination, kept because dbs_for_dest derives the key from an
	// INTERFACE — handing it a key already derived would rely on that derivation being
	// idempotent, which is not something this needs to depend on.
	mut iface_of_dest := map[string]string{}
	for sc in app.sims {
		d := transport.destination_key(sc.iface)
		if d !in names_by_dest {
			names_by_dest[d] = map[string]sim.VerifyOrigin{}
			iface_of_dest[d] = sc.iface
		}
		// NO NODES. Only the `verify:` loop fills from_verify, so passing sc.nodes builds every
		// simulated node's `protect:` verifiers — messages_from copies whole Messages and
		// allocates a senders() array per message — for a map they cannot contribute to. This
		// runs under app.mu with every transmit mutex held, so on a large database it stalls the
		// GUI and every emitter at Start. replay.v has passed `[]` here all along.
		for k, n in sim.verifiers_for(sc.db, [], sc.verify).from_verify {
			// FIRST WINS, like by_key does. Last-wins here made the notice's name depend on the
			// order of app.sims while the verifier that actually runs is the first one.
			if k !in names_by_dest[d] {
				names_by_dest[d][k] = n
			}
		}
	}
	mut cover := map[string]sim.Coverage{}
	for d, names in names_by_dest {
		if names.len == 0 {
			continue // nothing on this wire is somebody else's to check
		}
		cover[d] = sim.build_coverage(app.dbs_for_dest(iface_of_dest[d] or { '' }), names)
	}
	app.verify_cover = cover.move()
	app.mu.unlock()
	for m in held {
		m.unlock()
	}
	app.tx_map_mu.unlock()
	// The file picker is a stopped-world affordance: every project-mutating target (dbc,
	// manifest, replaysrc) is offered from surfaces that gate on running at DRAW time, so a
	// picker left floating across Start is the one path where a confirm lands mid-run and
	// rebuilds the runtime arrays live workers are reading (codex #133 r3, on replaysrc — but
	// the class is every target). Closed at the state change, once, instead of teaching each
	// confirm about app.running.
	app.fb_open = false
	app.arxml_pick.open = false // the same: its confirm rebuilds the runtime view
	app.arxml_import.open = false // and so does Import's
	// NOT the Discover dialog: it stays open across Start, because looking is a run-time job (a
	// simulated DoIP entity exists only while a run hosts it). Its "+ vcan", "+ Sim net" and
	// "+ Add ticked" reach rebuild_from_proj, so they are gated on app.running at DRAW time —
	// the same frame the click lands in — rather than by closing the dialog here.
	// the epoch the time-based generator sources are evaluated from (sine/sawtooth/stepmod), so a
	// restarted measurement starts at the same phase — the simulator's worker-local t0 equivalent
	// UNDER app.mu: a generator's entry reads and writes gen_send_n/gen_state_epoch under it, and
	// one that survived the previous run can be in flight right here — replacing the map unlocked
	// is an unsafe concurrent map write and the epoch a plain data race (codex #269).
	app.mu.lock()
	// AND AGAIN, now that run_gen has moved. The restore above had to happen before
	// check_destinations, which reads the enabled rows — placed after it, a conflict involving a
	// row this brings back would go unexamined. But rx_loop's retirement (workers.v) is gated on
	// run_gen ALONE, and Stop does not move it, so between the restore above and this line a
	// straggler from the previous run can still retire the very rows just restored — and the new
	// run would skip the bus again, which is the whole of #125's first bug. From here the
	// generation has moved and no straggler can write these fields at all.
	for ci in 0 .. app.chans.len {
		if ci < app.proj.channels.len {
			app.chans[ci].enabled = app.proj.channels[ci].enabled
			app.chans[ci].retired = false
		}
	}
	app.push_listen_only_locked()
	app.wave_t0_ns = time.sys_mono_now()
	app.gen_send_n = map[u64]int{} // a new run starts the per-send sequences at 0
	app.gen_skipped = map[u64]u64{}
	app.gen_state_epoch++ // a send still in flight from the previous run must not write into it
	// A NEW RUN OPENS EVERYTHING AGAIN, so the last run's failed opens say nothing about this
	// one. HERE, under the lock that publishes the run, and not in the row loop below: that loop
	// runs AFTER `app.running = true`, and a Lua or tool tap that survives Stop can send in
	// between — reading a stale failure and treating an about-to-be-monitored wire as unowned
	// (#142, codex round 4). The same startup window round 2 closed from the other side.
	// ONE PLACE, for all three: a new run re-narrates its wires from `unknown`, so a bus that was
	// BUS-OFF when the last run ended says so again rather than staying silent because the
	// previous run had already mentioned it. Reset earlier in start() as well, they had two
	// owners and only one of them was inside the lock that publishes the run.
	app.rx_open_failed = map[string]bool{}
	transport.reset_receive_clock() // a new run opens every clock again
	app.tx_health = map[string]&txhealth.Gate{}
	app.tx_health_noted = map[string]bool{}
	// a run starts with every simulated node requesting the network: cleared before the run is
	// published, so a surviving script's release once it reads the run as started stands
	sim.clear_nm_requests()
	app.mu.unlock()
	app.running = true
	// the LIN buses, apart from the CAN rows: a worker each, shown in View ▸ LIN
	app.start_lin()
	// The quiet-bus verdict measures THIS run. Carrying a previous run's first/last across a
	// Stop would have every wire reading "quiet for 4 minutes" the instant Start is pressed —
	// an alarm about the interval the operator spent not measuring.
	for ci in 0 .. app.chans.len {
		app.chans[ci].rx_last = 0
		app.chans[ci].rx_seen = 0
	}
	// Which wires already have a reader, so aliases do not each open one.
	mut monitored := map[string]bool{}
	for ci, ch in app.chans {
		// EVERY row, before the monitorable gate: a disabled row keeping an earlier run's
		// BUS-OFF became the reader on a mid-run enable and showed it forever — a fresh
		// healthy backend reports .unknown and never overwrites (codex #143 r1)
		app.chans[ci].health = .unknown
		// and what the wire counted, for the same reason: counts since THIS run's open (#213)
		app.chans[ci].diag = transport.BusDiagnostics{}
		app.chans[ci].diag_at = 0
		if !ch.monitorable() {
			continue
		}
		// running is set by rx_loop once its bus is OPEN. Setting it here made it mean "about to
		// start": the simulation emits its first cyclic frames immediately, and with inproc —
		// which broadcasts only to already-attached subscribers — those frames genuinely had no
		// listener, yet were tracked as if one existed and later marked as never sent.
		app.chans[ci].link_down = !iface_link_up(ch.adapter, ch.address)
		// the same guard the mid-run toggle uses: disabling and re-enabling while this open is
		// still pending would otherwise start a SECOND loop for one channel, and both would
		// claim against the same monitor index — one gets the echo, the other files its copy
		// under the device under test
		// ONE READER PER WIRE. Two rows spelling one destination differently each opened their
		// own RX port, and every external frame was then delivered twice — two trace rows, two
		// verifier passes over the same message, and an E2E counter check seeing each frame
		// twice in a row. The second row still transmits and is still configured; it simply does
		// not need its own pair of eyes on a bus somebody is already watching.
		rx_key := transport.destination_key(ch.iface)
		if rx_key in monitored {
			app.chans[ci].spawning = false
		} else {
			monitored[rx_key] = true
			app.chans[ci].spawning = true
			// NOT the _locked variant: start() writes the chans[] flags around here as the run's
			// single writer, but app.mu is not held — and the census is NOT single-writer even
			// here, because an rx_loop spawned two iterations ago can already have failed its
			// open and be running its release defer while this loop is still spawning.
			app.reserve_run_worker() // released by the loop's own defer
			spawn rx_loop(app, ci, ch.iface, app.run_gen)
		}
		if app.send_iface == '' {
			app.send_iface = ch.iface // Send panel default = first monitor channel
		}
	}
	// SOME/IP listeners: one reader per row, no wire sharing to resolve — the endpoint is the
	// row's own socket. Reserved and spawned exactly as a CAN reader is, so Stop's census counts
	// it and a double-click cannot start two.
	for ci, ch in app.chans {
		if ch.enabled && ch.kind == .someip && !ch.running && !ch.spawning {
			app.chans[ci].spawning = true
			app.reserve_run_worker() // released by the loop's own defer
			spawn someip_rx_loop(app, ci, ch.iface, app.run_gen)
		}
	}
	for ch in app.chans {
		if ch.enabled && ch.mode == 'replay' && ch.kind == .can {
			if ch.replay_src == '' {
				app.notify('${ch.name}: mode is replay but no recording is configured — monitoring only')
			} else if ch.listen_only {
				app.notify('${ch.name}: replay is configured but the channel is listen-only — nothing will be transmitted')
			}
		}
	}
	// a generator may target a bus whose channel isn't itself monitored — open those too
	// THE TRANSMIT TAPS OPEN ON A WORKER, NOT HERE. This is the GUI thread, and a tap open is a
	// driver open: on a CANsub that is an identity read, a PHY write and a WebSocket dial —
	// two seconds cold, and as long as the name takes to resolve when the device has just
	// moved or is not there. Opened in this function, Start froze the whole window for that
	// long, on every Start, and looked like a hang (bench, 2026-08-29; measured 2.2 s on the
	// GUI thread with a frame-stage timer). The Buses toggle learned this in #143 and opens
	// after the unlock; Start now does the same, on a thread of its own: each tap is filed
	// under a brief take of the lock as it comes up, guarded by the run it belongs to, and a
	// send that arrives first gets "no open bus" — an answer, not a freeze.
	// The plan is snapshotted UNDER the lock: the readers spawned above write these rows under
	// it, and a fast backend's reader is already doing so (codex round 5 on #257).
	app.mu.lock()
	plan := app.tap_plan_locked()
	app.tap_failed = map[string]bool{}
	app.mu.unlock()
	spawn open_taps_for_run(app, plan, start_gen)
	// the signal values the simulated servers' live DIDs read, which this run publishes afresh
	sim.clear_live()
	// and the values a script held signals at, which a run starts without, as a headless one does
	sim.clear_signal_values()
	// spawn the in-process simulation workloads (driver-free sim ECUs + a UDS server)
	for sc in app.sims {
		// DoIP carries diagnostics, not frames. sim_loop would call transport.open('doip:…'),
		// which on Linux falls through to SocketCAN, logs a failure and exits the thread — the
		// no-hardware demo trying to open its Ethernet endpoint as a CAN interface.
		if sc.pch.kind() != .can {
			continue
		}
		if sc.nodes.len > 0 {
			// the nodes that announce on the wire's NM cluster, published for the run above
			anns, nm_notes := nm.announcements(app.nm_of(sc), sc.nodes)
			for n in nm_notes {
				app.notify('${sc.who}: ${n}')
			}
			for a in anns {
				app.notify('${sc.who}: ${a.node} announces NM on 0x${a.id:X} (NID 0x${a.nid:02X}) every ${a.cycle_ms} ms')
			}
			consumer_expected(mut app, sc.iface, start_gen)
			app.reserve_run_worker()
			spawn sim_loop(app, sc, start_gen, anns) // a verify-only channel has nothing to transmit
		}
	}
	// Diagnostics are per BUS, decided ONCE. Two channel entries may share an interface, and
	// resolving them per entry produced a duplicate default responder on the second pass while
	// the panel independently re-resolved and listed targets startup had rejected. The plan is
	// computed here, spawned from here, and stored for the panel to read — one answer to "what
	// is running on this wire".
	app.diag_plan = []
	mut seeded := []string{}
	for sc in app.sims {
		for w in sim.validate_verify(sc.db, sc.verify) {
			app.notify('${sc.iface}: ${w}')
		}
		// DoIP is hosted from the project, not from here — see start_doip_hosts(); a SOME/IP row
		// has no nodes to seed.
		if sc.pch.kind() != .can {
			continue
		}
		if sc.nodes.len == 0 {
			// A verify-only channel WATCHES a real bus. Starting the built-in 0x7E0/0x7E8
			// server on it would put our diagnostic responses on the wire beside the ECU under
			// test's — a collision on the bench this configuration exists to observe.
			continue
		}
		// ONCE PER WIRE, and a wire is a destination rather than a spelling. Keyed on the raw
		// interface, `vector:1` and `vector:ch1` seeded independently — two built-in responders
		// answering on 0x7E0/0x7E8 at once when neither row named its own addresses, which is a
		// bus with two ECUs claiming one identity. Fifth place this substitution has turned up.
		sc_key := transport.destination_key(sc.iface)
		if sc_key in seeded {
			continue
		}
		seeded << sc_key
		mut peers := []project.NodeCfg{}
		// Which CHANNEL each node came from, BY POSITION. Diagnostics are seeded once per bus,
		// but two entries can share that bus and sim_key() puts the channel in the key, so a
		// server keyed on the wrong entry's channel reads a key the panel never writes. Keyed
		// by node NAME this went wrong again: names are not unique across a bus, so two "SUT"s
		// collapsed onto one owner. UdsNode.src indexes back into `peers`, which is exact.
		mut owners := []project.Channel{}
		mut owner_rows := []int{} // each owner's project row, beside it
		mut owner_sims := []int{} // and its place in app.sims
		for si, other in app.sims {
			// A DoIP entry is here only so the Simulation panel can show its ECU. Its nodes are
			// not CAN peers: a disabled `type: doip` channel with no `interface:` inherits
			// vcan0, and copied rx/tx on its node would then start a CAN responder for a
			// channel that is switched off.
			if other.pch.kind() != .can {
				continue
			}
			if transport.destination_key(other.iface) == sc_key {
				peers << other.nodes
				for _ in other.nodes {
					owners << other.pch
					owner_rows << other.proj_idx
					owner_sims << si
				}
			}
		}
		for w in sim.validate_uds(peers) {
			app.notify(w)
		}
		mut diag_nodes := sim.uds_nodes(peers)
		for n in sim.describe_uds_nodes(&desc_sys, mut diag_nodes, peers, owners.map(it.name),
			sc.iface, app.can_rows()) {
			app.notify(n)
		}
		decision := sim.diag_servers(diag_nodes, peers, app.proj.channels, sc.pch)
		if decision == .rejected {
			// a broken `uds:` block must not look like a working ECU: no built-in server stands in
			app.notify('${sc.pch.name}: every configured UDS node was rejected — not starting the default server in their place')
			continue
		}
		if decision == .off {
			continue // `builtin_uds: false`: frames without diagnostics
		}
		if decision == .builtin {
			dflt := sim.describe_default(&desc_sys, sc.pch.name, sc.iface, diag_tx_id, diag_rx_id,
				app.can_rows())
			for n in dflt.notes {
				app.notify(n)
			}
			consumer_expected(mut app, sc.iface, start_gen)
			app.reserve_run_worker() // released by the loop's own defer
			spawn diag_server_loop(app, sc.iface, sc.pch.name, dflt.server, start_gen) // the built-in default for this bus
			app.diag_plan << DiagTarget{
				key:   diag_key_can(sc.iface, diag_tx_id, diag_rx_id, false)
				iface: sc.iface
				chan:  sc.pch.name
				rx:    diag_tx_id
				tx:    diag_rx_id
			}.named(if dflt.ok { '${dflt.node} (simulated, described)' } else { 'default (simulated)' },
				chan_where(sc.pch.name, sc.iface))
			continue
		}
		// Configure a per-ECU server and you own diagnostics on this bus: the default does NOT
		// also run, or the two would both answer whenever their ids overlapped.
		for mut u in diag_nodes {
			own := if u.src >= 0 && u.src < owners.len { owners[u.src] } else { sc.pch }
			own_row := if u.src >= 0 && u.src < owner_rows.len {
				owner_rows[u.src]
			} else {
				sc.proj_idx
			}
			own_db := if u.src >= 0 && u.src < owner_sims.len {
				app.sims[owner_sims[u.src]].db
			} else {
				sc.db
			}
			settings, why := u.isotp_settings(own, own_db)
			if why != '' {
				app.notify('${own.name}: ${why}')
			}
			consumer_expected(mut app, sc.iface, start_gen)
			app.reserve_run_worker() // released by the loop's own defer
			spawn uds_node_loop(app, own_row, own, sc.iface, u.name, u.rx, u.tx, u.ext, u.functional,
				u.fext, u.server, settings, start_gen)
			app.diag_plan << DiagTarget{
				key:   diag_key_can(sc.iface, u.rx, u.tx, u.ext)
				iface: sc.iface
				chan:  own.name // this node's OWN channel, not the first one on the wire
				rx:    u.rx
				tx:    u.tx
				ext:   u.ext
			}.named(if u.described != '' && u.described != u.name {
				'${u.name} (simulated, described as ${u.described})'
			} else {
				'${u.name} (simulated)'
			}, chan_where(own.name, sc.iface))
		}
	}
	// DoIP hosts start LAST. Their supervisors publish targets from their own threads as soon
	// as a bind succeeds — a localhost bind is fast enough to land mid-loop — and the CAN plan
	// above appends to the same array without the lock. Finishing that construction first is
	// what makes the unlocked appends safe, rather than adding a lock to every one of them.
	app.start_doip_hosts(desc_sys)
	// the generators, an entry each on a loop per destination (gen_wire.v); a generator's cycle
	// waits for its tap, which open_taps_for_run files as it comes up
	app.sync_gen_entries()
	app.reserve_run_worker() // released by the loop's own defer
	spawn pending_expiry_loop(app, start_gen)
	// The players go LAST -- after the monitors, and after every in-process consumer has been
	// spawned. Two separate reasons, and only the first was handled before:
	//
	// the opening frames must find a READER attached, or they go out with nothing able to claim
	// their echoes and come back filed as the device under test's traffic;
	//
	// and on a bus that also hosts simulated ECUs or a diagnostic responder, they must find
	// those SUBSCRIBED. The in-process bus broadcasts only to subscribers that already exist, so
	// a stimulus or an opening request sent before they attach is not delayed, it is gone. The
	// player waits for both -- see the consumer gate in replay_group.
	//
	// Grouped by RECORDING, one worker each. Channels reading the same file share a clock, which
	// is what keeps the buses in the relationship the car had; channels reading different files
	// cannot be synchronised at all, since timestamps from two recordings are not comparable.
	app.mu.lock()
	replay_spawns := app.spawn_replay_workers_locked()
	app.mu.unlock()
	app.run_replay_spawns(replay_spawns)
}

// start_doip_hosts supervises every DoIP channel that simulates an ECU — enabled or not.
//
// Driven from the PROJECT rather than app.sims, because a channel disabled when the project
// loaded is excluded from app.sims entirely: there would be no supervisor, and enabling it
// later would leave the entity permanently idle with no worker to notice.
fn (mut app App) start_doip_hosts(desc_sys sysview.System) {
	// a row is named in the Log by its name, and its row number where another row has the name
	names := app.proj.channels.map(it.name)
	for pi, c in app.proj.channels {
		if c.kind() != .doip {
			continue
		}
		who := rowrule.label(names, pi)
		nodes := c.all_nodes()
		for w in sim.validate_uds_doip(nodes) {
			app.notify('${who}: ${w}')
		}
		if !c.hosts_doip_entity() {
			// Tester-only, as the headless runner treats it: a channel that simulates no ECU
			// exists to address an EXTERNAL one. Hosting would bind the endpoint and answer
			// with stock data, so a bench would read results from an ECU nobody asked for.
			app.notify('${who}: DoIP tester only (no simulated entity)')
			continue
		}
		ent := sim.doip_entity_described(c, nodes, &desc_sys, app.can_rows()) or {
			app.notify('${who}: ${err}')
			app.notify('${who}: DoIP entity NOT started')
			continue
		}
		for n in ent.notes {
			app.notify('${who}: ${n}')
		}
		if ent.extra > 0 {
			app.notify('${who}: ${ent.extra + 1} UDS nodes on one DoIP entity; serving "${ent.node}" (0x${c.ecu_addr:04X})')
		}
		// Which node's tick in the Simulation panel switches this entity on and off. The
		// shorthand `simulate: [SUT]` configures no `uds:` block, so doip_entity() serves the
		// built-in server and returns an empty node name — keying enablement on that alone
		// meant unticking SUT in the shipped demos did nothing at all (sim.doip_served).
		key := sim.doip_served(nodes)
		app.reserve_run_worker() // released by the watcher's own defer
		spawn doip_watch(app, pi, who, c, ent, key, app.run_gen)
	}
}

// can_rows is every CAN row this run simulates on, whose frames a described server's live DIDs
// read and its 0x2F controls.
fn (app &App) can_rows() []sim.FaultTarget {
	mut out := []sim.FaultTarget{}
	for sc in app.sims {
		if sc.pch.kind() == .can {
			out << sim.FaultTarget{
				channel: sc.pch.name
				iface:   sc.iface
				db:      sc.db
				nodes:   sc.nodes
				nm:      app.nm_of(sc)
				row:     sc.proj_idx
			}
		}
	}
	return out
}

// nm_of is the NM configuration of a simulated row's wire as this run published it.
fn (app &App) nm_of(sc SimCfg) ?nm.Config {
	return app.nm_cfg[transport.destination_key_for(sc.pch.adapter, sc.iface)] or { return none }
}

// described_system is the system.toml the simulated diagnostic servers are described by — the
// one the Diagnostics panel reads (the System panel's when one is loaded there, else the one
// sysview.find_system finds for the project); an empty model, which describes nothing, without one.
fn (mut app App) described_system() sysview.System {
	path := app.described_path()
	if path == '' {
		app.adopt_diag_sys(sysview.System{}, false, 'none')
		return sysview.System{}
	}
	if app.diag_sys_ok && app.diag_sys.path == path && app.diag_sys.current() {
		return app.diag_sys // the Diagnostics panel's model, still what the files say
	}
	sy := sysview.load(path) or {
		app.notify('Simulation: ${path} could not be read (${err}); simulated servers answer from the project')
		app.adopt_diag_sys(sysview.System{}, false, 'load|${path}@${sysview.stamp(path).stamp}')
		return sysview.System{}
	}
	app.adopt_diag_sys(sy, true, sy.identity())
	return sy
}

// described_path is the system.toml described_system reads: the System panel's when one is loaded
// there, else the one sysview.find_system finds for the project; '' for none. GUI thread.
fn (app &App) described_path() string {
	if app.sys_loaded {
		return app.sys.path
	}
	return sysview.find_system(app.proj_path, app.proj_db_refs()) or { '' }
}

// ScriptSys is the system model a script's uds.node reaches nodes by: the running measurement's
// own (`sys`, what its simulated servers answer by), or with none running the file to load.
struct ScriptSys {
	sys  sysview.System
	path string
	// the project's rows and folder, whose `diagnostics:` entries name nodes by ODX
	proj_dir string
	rows     []project.Channel
}

// script_system is the model for a script started now. GUI thread: diag_sys is written there, and
// replaced rather than written into, so the worker's copy stays what it took.
fn (app &App) script_system() ScriptSys {
	if app.running {
		return ScriptSys{
			sys:      if app.diag_sys_ok { app.diag_sys } else { sysview.System{} }
			proj_dir: os.dir(app.proj_path)
			rows:     app.proj.channels.clone()
		}
	}
	return ScriptSys{
		path:     app.described_path()
		proj_dir: os.dir(app.proj_path)
		rows:     app.proj.channels.clone()
	}
}

// adopt_diag_sys hands the Diagnostics panel the model this run reads (or its absence), so the
// panel never names nodes from files the run did not use.
fn (mut app App) adopt_diag_sys(sy sysview.System, ok bool, key string) {
	app.diag_sys = sy
	app.diag_sys_ok = ok
	app.diag_sys_key = key
}

// doip_publish_if_current publishes a freshly bound entity, but ONLY if this run still wants
// it — the test and the publication happen under one lock, so Stop cannot interleave between
// them and leave a listener behind its own snapshot. Returns false when the caller should close
// what it just bound.
fn (mut app App) doip_publish_if_current(pi int, pch project.Channel, ent sim.DoipEntity, srv &doip.DoipServer, gen u64, key string) bool {
	app.mu.lock()
	defer {
		app.mu.unlock()
	}
	if !app.running || app.run_gen != gen {
		return false
	}
	if !app.doip_should_host_locked(pi, key) {
		return false
	}
	app.doip_hosts[hostrule.host_key(pi)] = srv
	if ci := hostrule.row_of(app.host_rows_locked(), pi) {
		app.chans[ci].running = true
	}
	car := script.carrier_of(pch)
	tgt := DiagTarget{
		key:     diag_key_doip(pch)
		iface:   pch.iface
		chan:    pch.name
		carrier: car
	}.named('${ent.node_label()} (simulated)', chan_where(pch.name, '${car.host}:${car.port}'))
	if !app.diag_plan.any(it.key == tgt.key) {
		app.diag_plan << tgt
	}
	return true
}

// doip_is_hosted reports whether THIS application currently has project row `pi`'s entity
// listening.
fn (app &App) doip_is_hosted(pi int) bool {
	a := unsafe { app }
	a.mu.lock()
	defer {
		a.mu.unlock()
	}
	return hostrule.host_key(pi) in a.doip_hosts
}

// doip_host_failed reports whether THIS channel is one we are meant to host and are not.
//
// By channel identity, not by interface: an interface-wide lookup answered "simulated" for a
// TESTER-ONLY channel that merely shares an endpoint with a hosted peer — an alias using a
// different tester_address to exercise another role — so scripts lost a perfectly good channel
// that the Diagnostics panel and the headless runner both expose. Sixth defect in this change
// from an interface string standing in for a channel; see hostrule. `pi` is the project row.
fn (app &App) doip_host_failed(pi int) bool {
	mut a := unsafe { app }
	chs := a.proj.channels // one array for the bound and the read: this is a script's thread
	simulated := pi >= 0 && pi < chs.len && chs[pi].kind() == .doip && chs[pi].hosts_doip_entity()
	if !simulated {
		return false // tester-only: nothing for us to host, so nothing can have failed
	}
	if !a.running {
		// Nothing is hosted when nothing is running. Calling that "failed" made a script run
		// before Start stall 750ms per DoIP channel and then drop every one of them, reporting
		// "unknown channel" with nothing in the Log to explain it.
		return false
	}
	// PENDING is not FAILED. A supervisor polls every 200ms, so a channel enabled live — or a
	// script started immediately after Start — can be legitimately mid-bind. Treating that as
	// failure removed the channel from the script environment PERMANENTLY, and uds.open()
	// reported it unknown while the listener appeared a moment later. Give the bind its window.
	for _ in 0 .. 15 {
		if a.doip_is_hosted(pi) {
			return false
		}
		time.sleep(50 * time.millisecond)
	}
	return true
}

// doip_forget deregisters an entity that is no longer listening, so nothing offers it.
// doip_forget_if_current deregisters ONLY if this run still owns the entry, checking and
// mutating under ONE lock. The previous version checked, unlocked, then called doip_forget
// which re-locked — so a Stop and Start landing in that gap let a stale supervisor delete the
// NEW run's host entry and target. A function named "_if_current" that releases the lock
// before acting is not atomic; it just looks it.
// diag_key_doip / diag_key_can name a target uniquely. Interface + address, never the label.
fn diag_key_doip(pch project.Channel) string {
	// Length-prefixed for the same reason as host_key: interface and name are free text, and a
	// key two different targets can produce sends a request to the wrong ECU.
	return 'doip|' + project.compose_key(pch.iface, pch.name, '0x${pch.ecu_addr:04X}')
}

fn diag_key_can(iface string, rx u32, tx u32, ext bool) string {
	// The ids cannot contain a separator, but the interface can. The format is part of the key:
	// an 11-bit and a 29-bit target of one number are two ECUs
	return 'can|' + project.compose_key(iface, '0x${rx:X}/0x${tx:X}', if ext { '29' } else { '11' })
}

fn (mut app App) doip_forget_if_current(pi int, pch project.Channel, gen u64) {
	app.mu.lock()
	if app.running && app.run_gen == gen {
		app.forget_locked(pi, pch)
	}
	app.mu.unlock()
}

// forget_locked is the mutation itself, for project row `pi`. Only a row that published an
// entity takes anything down: a row whose bind failed shares nothing with the one that holds
// the endpoint, though both may name it and its target key. Caller holds app.mu.
fn (mut app App) forget_locked(pi int, pch project.Channel) {
	hk := hostrule.host_key(pi)
	if hk !in app.doip_hosts {
		return
	}
	app.doip_hosts.delete(hk)
	if ci := hostrule.row_of(app.host_rows_locked(), pi) {
		app.chans[ci].running = false
	}
	// By the target's OWN label, not by endpoint. Two simulated channels can share an endpoint
	// and ECU address — two shorthand channels on the defaults — and exactly one of them binds.
	// An endpoint predicate then let the FAILING supervisor delete the successful channel's
	// target while its server stayed live: the panel loses an entity that is answering.
	mine := diag_key_doip(pch)
	app.diag_plan = app.diag_plan.filter(it.key != mine)
}

// doip_bind opens one entity serving behind `hst` (sim.DoipHost.entity_for).
fn (mut app App) doip_bind(cfg doip.ServerCfg, host string, port int, mut hst sim.DoipHost) !&doip.DoipServer {
	mut s := hst.entity_for(cfg)
	// The REAL error. Flattening it to "someone else owns it" sent people looking for a port
	// conflict when the host was not a local address, the family was unavailable, or the
	// address was malformed — none of which clear by waiting.
	s.listen(host, port)!
	return s
}

// host_rows_locked is what hostrule reads of the runtime rows. Caller holds app.mu.
fn (app &App) host_rows_locked() []hostrule.Row {
	return app.chans.map(hostrule.Row{
		proj_idx: it.proj_idx
		enabled:  it.enabled
	})
}

// doip_should_host reports whether project row `pi`'s entity should be listening right now: its
// row ticked in Buses AND its ECU ticked in Simulation.
fn (app &App) doip_should_host(pi int, key string) bool {
	a := unsafe { app }
	a.mu.lock()
	defer {
		a.mu.unlock()
	}
	return a.doip_should_host_locked(pi, key)
}

// doip_should_host_locked is doip_should_host for a caller holding app.mu.
fn (app &App) doip_should_host_locked(pi int, key string) bool {
	node_on := app.switched_off_locked(pi).answers(key)
	return hostrule.should_host(app.host_rows_locked(), pi, node_on)
}

// switched_off_locked is what project row `pi` switches off of its simulation, as the Simulation
// panel's ticks stand. By row: its name and interface are not an identity (#575). Caller holds app.mu.
fn (app &App) switched_off_locked(pi int) project.SwitchedOff {
	if pi < 0 || pi >= app.proj.channels.len {
		return project.SwitchedOff{}
	}
	return app.proj.channels[pi].switched_off
}

// switch_off is a tick of the Simulation panel: row `pi`'s `switched_off:` becomes `off`, which the
// run follows at once and the next Save writes. GUI thread.
fn (mut app App) switch_off(pi int, off project.SwitchedOff) {
	if pi < 0 || pi >= app.proj.channels.len {
		return
	}
	app.mu.lock()
	was := app.proj.channels[pi].switched_off
	app.proj.channels[pi].switched_off = off
	if was.nodes != off.nodes {
		app.sim_gen++
	}
	if was.messages != off.messages {
		app.sim_msg_gen++
	}
	app.mu.unlock()
	app.dirty = true
}

// sim_key names one simulated ECU for the panel's widgets: the node on project row `pi`
// (rowrule.sim_key), since two rows may share a name and an interface (#575).
fn sim_key(pi int, pch project.Channel, node string) string {
	return rowrule.sim_key(pi, pch.name, pch.iface, node)
}

// stop signals the RX threads to exit (they re-check on the recv timeout) and tears down the
// hosted DoIP entities, whose sockets must be released before another Start can bind them.
fn (mut app App) stop() {
	// The run flag FIRST. A supervisor that is unbound and has just decided to rebind would
	// otherwise insert a fresh listener AFTER the snapshot below, escape this close, and
	// survive into the next Start — whose own bind would then fail against it.
	// UNDER app.mu, because file_tap decides "is this run still on" under that lock: flipped
	// outside it, a tap that completed between file_tap's check and its insert landed in the
	// map this function empties below and outlived the run (codex round 2 on #257).
	app.mu.lock()
	app.running = false
	app.mu.unlock()
	// the generators' loops end: a send in progress ends with its tap below ("run ended")
	app.stop_gen_wires()
	// Then close: the serve loops block in accept for up to 200ms, and close() interrupts them
	// so the port is released now rather than whenever the last worker notices.
	// Snapshot under the lock the supervisor uses: it inserts and deletes entries as channels
	// are toggled, so iterating this map unlocked can race a concurrent write — and a listener
	// rebound between the read and the reset would escape the close entirely.
	app.mu.lock()
	mut hosted := []&doip.DoipServer{}
	for _, ds in app.doip_hosts {
		hosted << ds
	}
	app.doip_hosts = map[string]&doip.DoipServer{}
	app.mu.unlock()
	for mut ds in hosted {
		ds.close()
	}
	for ci in 0 .. app.chans.len {
		app.chans[ci].running = false
		// AND `spawning`, which this loop did not clear. A reader whose open is still in flight
		// leaves its flags alone once the generation has moved (row_is_mine_locked), so a Stop
		// during a slow bind used to leave `spawning = true` with no worker behind it — and
		// start()'s double-click guard then skipped that row on every later Start, silently,
		// until the project was reloaded. Only Stop can clear it, so Stop does.
		app.chans[ci].spawning = false
	}
	// The taps: SNAPSHOT AND RESET UNDER THE LOCK, close outside it. The reset under app.mu is
	// the other half of the file_tap contract above; the closes stay outside, because a close
	// can wait on a driver and nothing must hold app.mu while it does.
	app.mu.lock()
	mut taps := app.tx_buses.clone()
	app.tx_buses = map[string]transport.Bus{}
	app.mu.unlock()
	for _, mut b in taps {
		b.close()
	}
	app.send_iface = ''
	// NO WAIT HERE, deliberately. Everything above ends the workers; waiting for them to go is
	// rebuild_from_proj's job, because that is the operation the drain exists for. Waiting here
	// would put it on the GUI thread for EVERY Stop — and an rx_loop stuck in `open_transport`
	// against an absent CANsub is seconds, so Stop would freeze the way Start did before #257
	// moved the tap opens onto a worker.
	//
	// That does not make the wait unreachable from a button, and it is worth being exact rather
	// than claiming more than the move buys: a Stop is free, but the next project switch, Save,
	// or a Start with an edit pending will each rebuild and pay it. What the move buys is that a
	// plain Stop — the common case, and the one pressed reflexively — costs nothing, and that
	// what remains lands on operations already doing visible work.
}

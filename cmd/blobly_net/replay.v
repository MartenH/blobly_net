module main

import os
import time
import blobly.transport
import blobly.candb
import blobly.sim
import blobly.canlog
import blobly.j1939
import gaterule
import blobly.mf4
import blobly.player
import blobly.replay
import vgui

// ReplayState is one recording's lifecycle within a run.
// Who holds a destination. The token matters as much as the source: on an immediate Stop then
// Start, the replacement worker for the SAME recording can claim the wire before the outgoing
// one reaches its cleanup, and a release matched on the source alone would then delete the
// replacement's reservation and leave the wire looking free. Same reason replay_state carries
// one — a reservation belongs to a particular run of a particular recording, not to a filename.
// ReplayCtl is a replay group's face to the Replay panel: status the worker publishes each
// tick, and commands the panel leaves for the worker to apply on its next wake (<= 50ms).
// Everything under app.mu; the Player stays on the worker's stack, so the panel can never
// race the playback math — it talks to the worker, and only the worker talks to the player.
@[heap]
struct ReplayCtl {
mut:
	// status: worker -> panel
	src        string
	buses_lbl  string // the group's bus names, joined — the same label its notifications use
	loading    bool   // registered but still decoding the recording / waiting for its wires
	streamed   bool   // read from the file a chunk at a time while it plays (replay.streams)
	dur_s      f64
	state      player.State
	pos_s      f64
	speed      f64
	cfg_speed  f64 // the PROJECT's configured rate — panel changes are transport-transient
	repeat     bool
	cfg_repeat bool // the PROJECT's configured loop flag -- same transient rule as cfg_speed
	loops      int
	sent       u64
	failed     u64
	// commands: panel -> worker (applied and cleared by the worker).
	//
	// THE PROTOCOL ITSELF LIVES IN blobly/player (control.v), not here. It used to be four
	// fields with four different staleness rules -- a target rather than a toggle, a tri-state
	// sentinel, an apply-before-publish ordering, an acknowledgement latch -- each correct, none
	// checkable: `cmd/blobly_net` has no tests and CI runs `v test blobly/` only. Two of the
	// four codex findings on #160 landed in exactly this path and the second was a defect of the
	// first one's fix, which is the pattern CLAUDE.md says to answer with a test rather than
	// another repair (#161). The rules are now code a test holds; this is just where the panel
	// and the worker leave them for each other.
	cmds player.Commands
}

struct ReplayOwner {
	src   string
	token u64
}

struct ReplayState {
	gen  u64  // the run it belongs to; anything older is stale
	live bool // a worker is running
	done bool // it played to the end and should not restart on its own
	// Which worker owns this entry. An interrupted group writes live:false on its way out, and a
	// channel re-enabled in that instant starts a REPLACEMENT for the same source and the same
	// run — after which the old worker's cleanup would clear the newcomer's state and leave a
	// live worker that nothing knows about. Only the token holder may write.
	token u64
}

// load_recording replaces the trace with a candump .log or ASAM .mf4 file.
fn (mut app App) load_recording(path string) {
	// Whether these labels are the FILE's or this project's. An MF4 names its buses by the
	// recording's own BusChannel numbering; a candump line names an interface the user actually
	// configured. That distinction decides whether the alias table applies at all — see below.
	from_mf4 := path.to_lower().ends_with('.mf4')
	// Into the arena (canlog.Log): a million-frame import is a pointer-free block the
	// collector never walks, and each row below is read through a view, never copied.
	log := if from_mf4 {
		mf4.load_log(path) or {
			app.notify('mf4 ${path}: ${err}')
			return
		}
	} else {
		canlog.load_log(path) or {
			app.notify('log ${path}: ${err}')
			return
		}
	}
	t0 := if log.len() > 0 { log.t_s(0) } else { 0.0 }
	// Verify while building the rows. Entries arrive in time order and the project already
	// supplies the protection configuration, so a recording can be checked exactly as live
	// traffic is — otherwise a violation visible during a run vanished the moment it was saved
	// and reopened, and a capture taken elsewhere could not be checked at all.
	// A recording stores whatever label the writer used — the channel's display NAME for our
	// own live captures, and a bare 'can' from an MF4 import — never the project's interface
	// string. Keying the sets by iface alone therefore matched nothing and every imported frame
	// came back with an empty verdict, which is what the previous attempt at this did.
	mut verifiers := map[string]sim.VerifySet{}
	// J1939 over the file: sessions rejoined and claims followed on the recording's own clock.
	// ONE LISTENER PER RECORDED BUS — sessions are keyed by (source, destination), and two buses
	// can carry the same pair (a gateway forwarding a BAM does exactly that; the self-review of
	// #171 caught one shared listener filing the collision as faults on neither wire). Filed
	// under the recording's labels (they are the file's buses, not this project's wires); the
	// per-wire J1939 gate is asked through the label's resolution to a project wire (`ifc`).
	// POINTERS, like the live path's `app.j1939_obs`. A value map deep-copies the listener on
	// every read AND every write — V's copy semantics for a struct holding maps — so the
	// per-frame bookkeeping below allocated a listener per bus per frame, and the cross-bus
	// expiry sweep copied every OTHER bus's listener as well. On the 13-bus, 1.23 M-frame
	// recording that is tens of millions of allocations, on the import path #299/#300 took the
	// allocation rate out of (codex).
	mut j1939_obs := map[string]&J1939Obs{}
	// CAN TP over the file, a reading per recorded bus like the J1939 listeners (cantp.v)
	mut ctp_obs := map[string]&CtpObs{}
	// The FILE's directories and name caches live under a NUL-prefixed `rec:<label>`, never under
	// the label itself: a candump line is labelled with the interface it was recorded on, which can be the
	// live wire's own key (`vcan0`), and loading a recording pauses the run without stopping it —
	// so filed under the bare label, the file's claims named live frames the moment the operator
	// resumed (codex on #329). One key per label, built once.
	mut rec_keys := map[string]string{}
	mut rec_gates := map[string]string{} // each label's gate, for expiring its listener while another bus talks
	mut t_last := 0.0
	mut alias := map[string]string{} // recorded label -> destination key
	// destination key -> EVERY raw interface on it. Remembering only the first lost the later
	// alias's databases, so a verifier that came from `vector:ch1` was resolved against
	// `vector:1`'s DBCs alone and could not adopt a name or a J1939 PGN layout from its own.
	mut dbc_ifaces := map[string][]string{}
	for sc in app.sims {
		// A DoIP entry carries no frames and no `verify:`, so it must not create a verifier set
		// for its interface: an empty one made `verifiers.len == 1` false and an unlabelled MF4
		// import stopped resolving to the single simulated bus.
		if sc.pch.kind() != .can {
			continue
		}
		// Per ENTRY, from the CURRENTLY LOADED databases. Two things have to hold at once: an
		// entry must see only its own DBCs (an interface-wide merge let a same-named message on
		// a neighbour's database win, leaving this entry's id unchecked after reopening a
		// capture that was checked live), and unsaved editor changes must be reflected, since
		// app.dbs already drives naming and decoding everywhere else in the UI.
		live := candb.merge_dbs(app.loaded_dbs_for(sc.db_paths))
		// KEYED ON THE DESTINATION. Two rows spelling one wire differently kept separate
		// verifier sets, so an imported recording was checked against whichever row's rules
		// happened to be found — and rules split across the aliases silently stopped applying.
		sc_dest := transport.destination_key_for(sc.pch.adapter, sc.iface)
		mut vs := verifiers[sc_dest] or { sim.VerifySet{} }
		// `verify:` ONLY — the ECU under test's messages, never our own.
		//
		// A candump log carries no direction, so a recording made while we were transmitting
		// replays our TX frames as if received. Checking a message the simulation itself sends
		// then reports false failures — worse when loopback puts the same frame in twice and
		// one counter value is checked as though it arrived twice. What the bench is asking
		// about is the other side's protection, and that is exactly what `verify:` describes.
		vs.merge_into(sim.verifiers_for(live, [], sc.verify)) // conflicts already reported at start

		verifiers[sc_dest] = vs
		mut known := dbc_ifaces[sc_dest] or { []string{} }
		if sc.iface !in known {
			known << sc.iface
		}
		dbc_ifaces[sc_dest] = known
		alias[sc.iface] = sc_dest
		alias[sc_dest] = sc_dest
		for c in app.chans {
			if c.iface == sc.iface {
				alias[c.name] = sc_dest
			}
		}
	}
	// A single simulated bus is unambiguous, so an unrecognised label (an MF4's `mf4:bus0`)
	// resolves to it rather than going unchecked. With several, a label we cannot place is left
	// alone — guessing which bus a frame came from would attach verdicts to the wrong sender.
	// An imported label is deliberately namespaced (`mf4:`) so it can never match a project
	// interface by accident: BusChannel is the file's numbering, not this project's.
	only := if verifiers.len == 1 { verifiers.keys()[0] } else { '' }
	// For an MF4 the fallback needs a stronger question: `verifiers` counts buses that HAVE
	// simulation or verify: entries, not buses the project has. A project with three CAN buses
	// where only one is simulated would otherwise apply that one's rules to every `mf4:busN` —
	// and the distinct labels are the file telling us the recording spans several buses. So the
	// import may only fall back when the PROJECT itself has a single CAN bus to fall back to.
	// COUNTED BY DESTINATION, like the verifier map above it. Two spellings of one wire counted
	// as two buses, so a project with `vector:1` and `vector:ch1` looked multi-bus to the
	// single-bus fallback and an imported one-bus recording was verified against nothing.
	mut can_buses := map[string]bool{}
	for c in app.chans {
		if c.kind == .can {
			can_buses[transport.destination_key_for(c.adapter, c.iface)] = true
		}
	}
	// BOTH sides must be unambiguous. A one-bus project importing a TWO-bus recording is still a
	// guess: routing every mf4:busN through one stateful VerifySet interleaves counters from
	// different source buses, which is a fabricated verdict either way it lands. The recording's
	// own distinct labels are the file saying it spans several buses — believe it.
	mut rec_buses := map[string]bool{}
	for lbl in log.labels {
		rec_buses[lbl] = true
	}
	mf4_only := if can_buses.len == 1 && rec_buses.len == 1 { only } else { '' }
	// The J1939 gate for a recorded bus is asked of the project WIRE its label names — from
	// EVERY configured CAN channel, not the `alias` table above, which knows only the channels
	// with simulation or `verify:` entries; a plain DBC-backed diagnostic channel was not in it,
	// so a candump of that wire fell back to the project-wide answer and a 29-bit UDS bus
	// beside a truck bus was read as J1939 (codex on #329). A label no channel answers to falls
	// back to the single CAN wire when the project has exactly one, else to '' — the
	// project-wide default.
	// A label two channels on DIFFERENT wires answer to (the project model does not make names
	// unique, and a name may spell another row's interface) decides nothing — the project-wide
	// default, not whichever row came last (codex on #329).
	mut gate_of := map[string]string{}
	mut gate_clash := map[string]bool{}
	for c in app.chans {
		// NOT AN ETHERNET ROW, either kind. `doip` alone let a SOME/IP channel in, and its UDP
		// destination is no answer to a recorded CAN bus: sharing a candump label with a real
		// CAN row it forces `undecidable`, and as the only match it replaces the sole-CAN
		// fallback with a gate that declares nothing, so a J1939 recording imports unread
		// (codex). A recorded CAN bus resolves to a CAN wire or to nothing.
		if c.kind != .can {
			continue
		}
		dest := transport.destination_key_for(c.adapter, c.iface)
		for label in [c.name, c.iface, dest] {
			if prev := gate_of[label] {
				if prev != dest {
					gate_clash[label] = true
				}
			} else {
				gate_of[label] = dest
			}
		}
	}
	// The sole-wire fallback needs ONE recorded bus as well as one configured wire, for an MF4
	// and a candump alike: several unrecognised labels are the file saying it spans several
	// buses, and reading them all as the one wire would read a diagnostic bus beside a truck bus
	// as J1939 (codex on #329, twice — once per file kind). Otherwise a bus the project cannot
	// place is UNDECIDABLE — not J1939 in auto, on / off still override — rather than the
	// project-wide default, which for a one-wire J1939 project is the same guess by another
	// route (codex on #329, a third time). Force `on` to read such a file.
	// An MF4's labels are the file's own numbering and name no project wire, so its buses take
	// this same fallback — the verifiers' rule above; a multi-bus file against a one-wire
	// project does not read every bus as that wire (codex on #329). `gaterule` holds that and
	// the rest of the routes.
	sole := gaterule.Sole{
		dest: if can_buses.len == 1 { can_buses.keys()[0] } else { '' }
		ok: can_buses.len == 1 && rec_buses.len == 1
	}
	first_row := if log.len() > trace_cap { log.len() - trace_cap } else { 0 }
	// WHICH RECORDED BUSES THE FILE ITSELF PROVES J1939, in one pass before any row is built.
	// OUTSIDE app.mu, like the label walk above it: this reads the log and touches nothing
	// shared, and a 600k-frame capture should not hold the global mutex to decide it. A pass
	// FIRST rather than a mark that turns on partway through, or the frames before the first
	// transfer would read one way and the frames after it another, in one file, with nothing
	// to say why.
	mut j1939_evident := map[string]bool{}
	for i in 0 .. log.len() {
		e := log.at(i)
		if j1939.announces_session(e.frame) {
			j1939_evident[e.iface] = true
		}
	}
	// THE READING PER RECORDED BUS, decided once here rather than per frame. `gaterule` is the
	// one place that knows which of the four routes identified the bus and which merely placed
	// it, because evidence may overrule a placement and must not overrule an identification —
	// the distinction two review rounds of #344 each got wrong from a different side.
	bus_gate := fn [gate_of, gate_clash, j1939_evident, from_mf4, sole] (lbl string) string {
		return gaterule.gate_for(gaterule.Bus{
			from_mf4: from_mf4
			clash: lbl in gate_clash
			claim: gate_of[lbl] or { '' }
			claimed: lbl in gate_of
			evident: lbl in j1939_evident
		}, sole).gate
	}
	mut gate_by_bus := map[string]string{}
	mut wire_by_bus := map[string]string{} // each label's TraceRow.wire (#330)
	for lbl, _ in rec_buses {
		gate_by_bus[lbl] = bus_gate(lbl)
		wire_by_bus[lbl] = trace_wire(gate_by_bus[lbl], rec_wire(lbl))
	}
	app.nm_follow(true) // stopped, the NM configuration an import is read by is the current one
	app.mu.lock()
	app.reset_trace_locked()
	// Claim the view HERE, inside the same locked region that reset it, and PAUSE the capture:
	// a label alone let live frames keep filling the ring under the file's rows — trimming them
	// away within seconds on a busy bus while the chip still named the file — and let gcount sum
	// file and live counts into one meaningless total. Paused, the ring holds exactly the file;
	// 'resume live' (or Start) hands the view back.
	app.viewing_rec = os.base(path)
	app.viewing_rec_path = path // for the J1939 gate, which re-imports what it changes the reading of
	app.paused = true
	// A TRIMMED import keeps the FILE's frame numbers. Only the last trace_cap entries are
	// pushed (first_row below — one computation, used for both the skip and this), and without
	// this the idx column labelled source frame 598000 as 0 — a number that matches nothing in
	// the file the toast just named, and that changes if the same file is reopened after more
	// rows were captured. Advancing seq AND base together keeps the positional invariant
	// (trace[i].seq == trace_base + i) intact; run_base stays at the reset point, so
	// idx = seq - run_base = the entry's index in the file — until the first J1939
	// transport-protocol message is rejoined, whose row takes a number of its own and shifts the
	// frames after it by one each (the J1939 tick, off unless a database declares it).
	app.trace_seq += u64(first_row)
	app.trace_base += u64(first_row)
	// Only the LAST trace_cap rows can survive the ring, so only those are built. A 600k-frame
	// capture otherwise paid for 600k DBC name lookups — each a linear scan of every message in
	// every loaded database — and 600k payload clones, to display two thousand rows. Measured on
	// one: 376 s of CPU with the UI frozen throughout.
	//
	// Verification still runs over EVERY frame: an E2E counter/CRC verdict depends on the frames
	// before it, so skipping any would invent verdicts for the ones shown. Likewise the grouped
	// view's totals, which exist precisely to outlive trimming.
	for i in 0 .. log.len() {
		e := log.at(i)
		f := e.frame
		t_row := (e.t_s - t0) * 1000.0
		rk := rec_keys[e.iface] or {
			nk := rec_wire(e.iface) // a NUL: no live destination key can spell this (codex on #329)
			rec_keys[e.iface] = nk
			nk
		}
		// ONE lookup on the hot path: every route, and the file's own evidence, were folded
		// into this map above (gaterule). A label the table does not hold is answered by the
		// same function rather than by a second spelling of the rule.
		gate := gate_by_bus[e.iface] or { bus_gate(e.iface) }
		// the wire its rows are filed under, selected and plotted by (#330)
		row_wire := wire_by_bus[e.iface] or { trace_wire(gate, rk) }
		// CAN TP over every frame too: a frame of the transport is verified as nothing, and the
		// message it completes whole.
		mut cobs := ctp_obs[e.iface] or {
			n := app.ctp_new(row_wire)
			ctp_obs[e.iface] = n
			n
		}
		ctp_part := cobs.rx.part(f)
		mut ctp_done := []u8{}
		mut ctp_whole := false
		if ctp_part {
			if p := ctp_take(mut cobs, f, t_row) {
				ctp_done = p.clone()
				ctp_whole = true
			}
		}
		mut viol := ''
		// An imported MF4 label NEVER goes through the alias table. `mf4:` makes an accidental
		// match unlikely, but a project channel may be named anything at all — including
		// `mf4:bus1` — and a convention is not a guarantee. Structurally: these labels are
		// not in this project's namespace, so the only resolution they may take is the
		// single-bus fallback, where there is nothing to get wrong.
		ifc := if from_mf4 { mf4_only } else { alias[e.iface] or { only } }
		if !f.rtr && (!ctp_part || ctp_whole) {
			if mut vs := verifiers[ifc] {
				// THE RAW INTERFACE for the databases. dbs_by_iface is keyed by what the
				// channel is called, and `ifc` is now a destination key — so looking the DBCs
				// up by it found none, and a verifier could no longer adopt a name or a layout
				// from the database. The map remembers one raw spelling per destination.
				mut scope := []candb.Database{}
				for raw in dbc_ifaces[ifc] or { [ifc] } {
					scope << app.dbs_for(raw)
				}
				if k := vs.resolve(scope, f.id, f.extended) {
					if mut ver := vs.by_key[k] {
						viol = ver.check(if ctp_whole { ctp_done } else { f.data }).str()
						vs.by_key[k] = ver
					}
				}
				verifiers[ifc] = vs
			}
		}
		// J1939 over EVERY frame like verification, and BEFORE the row: a message rejoined in
		// the shown window began in the trimmed one, and a claim names its sender from its own
		// row on.
		// REP, not BUS: these frames were never on this bench's wire. A candump log carries no
		// origin at all, so we cannot say whether a given line was the recorder's tester, its
		// simulation or the ECU — and claiming one would be a guess dressed as a fact.
		rep_key := gkey_frame(org_rep, e.iface, row_wire, f)
		app.gcount[rep_key]++
		mut obs := j1939_obs[e.iface] or {
			n := &J1939Obs{}
			j1939_obs[e.iface] = n
			n
		}
		tp_done := app.j1939_note_locked(mut obs, e.iface, gate, rk, f, t_row)
		app.nm_import_note_locked(e.iface, gate, f, t_row)
		rec_gates[e.iface] = gate
		t_last = t_row
		// The OTHER buses' listeners see this frame's time too: a transfer on a bus that went
		// quiet while another kept talking would otherwise never reach its timeout, since
		// nothing of its own feeds it (codex on #329). Only listeners with a session open pay.
		if j1939_obs.len > 1 {
			for lbl, mut other in j1939_obs {
				if lbl == e.iface || other.tp.open() == 0 {
					continue
				}
				app.j1939_expire_locked(mut other, lbl, rec_gates[lbl] or { '' }, t_row)
			}
		}
		visible := i >= first_row // trimmed rows are never drawn, so they are not built
		if !visible {
			// its group keeps it as a held row, a view of the log's payload until the last, with
			// the J1939 reading of this moment in the file (own_held_locked adds its name)
			_, reading, ctp_kind := ctp_frame(cobs, f, '', '', app.j1939_reading_of_locked(gate,
				rk, f))
			app.retire_locked(TraceRow{
				t_ms:     t_row
				ch:       e.iface
				origin:   org_rep
				key:      rep_key
				wire:     row_wire
				id:       f.id
				ext:      f.extended
				fd:       f.fd
				brs:      f.brs
				esi:      f.esi
				rtr:      f.rtr
				reading:  reading
				ctp:      ctp_kind
				data:     f.data
				e2e:      if ctp_whole { '' } else { viol }
				imported: true
				seq:      app.trace_run_base + u64(i)
				idx:      u64(i)
				run:      app.trace_run_base
			})
		} else {
			if i == first_row && first_row > 0 {
				app.own_held_locked()
			}
			dbname := app.lookup_name_on(row_wire, f.id, f.extended)
			jname, jreading := app.j1939_frame_locked(gate, rk, f, dbname)
			name, reading, ctp_kind := ctp_frame(cobs, f, dbname, jname, jreading)
			app.push_row_locked(TraceRow{
				t_ms:     t_row
				ch:       e.iface
				origin:   org_rep
				key:      rep_key
				wire:     row_wire
				id:       f.id
				ext:      f.extended
				fd:       f.fd
				brs:      f.brs
				esi:      f.esi
				rtr:      f.rtr
				name:     name
				reading:  reading
				ctp:      ctp_kind
				data:     f.data.clone()
				e2e:      if ctp_whole { '' } else { viol }
				imported: true
			})
		}
		// Counted over the whole file like the frames' groups are; a row only in the window.
		app.j1939_push_tp_locked(tp_done, e.iface, gate, rk, t_row, org_rep, true, visible, true,
			u64(i))
		// and a message carried by CAN TP that this frame completed, the same way
		if ctp_whole {
			app.ctp_push_locked(f, ctp_done, e.iface, row_wire, t_row, org_rep, viol, true,
				visible, true, u64(i))
		}
	}
	// And once more at the file's end: a transfer still open then waited at least as long as
	// the recording went on after its last frame, and where that is past its limit it is said
	// as a timeout. What is still open after THAT was cut off by the end of the capture —
	// inside its wait, so no timeout will ever say it — and is said as such (#331).
	for lbl, mut other in j1939_obs {
		if other.tp.open() == 0 {
			continue
		}
		g := rec_gates[lbl] or { '' }
		app.j1939_expire_locked(mut other, lbl, g, t_last)
		app.j1939_finish_locked(mut other, lbl, g, 'the recording ends')
	}
	// What the ring actually holds, counted rather than assumed — frames and rejoined rows
	// alike: the rows share the ring, and past its cap the OLDEST go, so with enough rejoined
	// ones the last `trace_cap` frames the loop pushed are no longer all there, and a toast
	// claiming they were would be the file's frame count standing in for the table's.
	mut frames_kept := 0
	mut tp_kept := 0
	for r in app.trace {
		if r.tp || r.ctp == .whole {
			tp_kept++
		} else {
			frames_kept++
		}
	}
	app.mu.unlock()
	rejoined := if tp_kept > 0 { ' and ${tp_kept} rejoined message(s)' } else { '' }
	if frames_kept < log.len() {
		app.notify('loaded ${log.len()} frames from ${os.base(path)} — showing the last ${frames_kept}${rejoined}')
	} else {
		app.notify('loaded ${log.len()} frames from ${os.base(path)}${rejoined}')
	}
}

// `gen` is the measurement run this loop belongs to. Without it, a Stop→Start inside the 200 ms
// receive timeout leaves the OLD loop running beside the new one on the same channel index: both
// see every frame, the first claims our emission for that index, and the second's copy is then
// classified as the device under test's — logged, recorded and verified as external traffic.
// replay_group plays ONE recording onto every channel configured to replay from it — on one
// clock, which is the whole point.
//
// A worker per channel would give each its own stopwatch, started whenever its thread happened
// to run, and decoding a large `.mf4` takes seconds: the skew between buses would be seconds
// too. The ECU under test gateways between these buses and polices the timing across them, so
// that skew is not a detail — it is the measurement. blobly/player/multibus.v builds one
// time-sorted stream from all of them; this feeds it to one player and dispatches per channel.
//
// Channels replaying DIFFERENT files get their own group and their own clock, because timestamps
// from two recordings are not comparable — nothing would be synchronised by pretending they are.
fn replay_group(app &App, source string, cis []int, gen u64, token u64) {
	// A group that returns before it has dispatched a frame failed to run, whichever of its
	// refusals it took — the wires that never came up, a bus that would not resolve, a
	// conflict, an empty plan, a bus that would not open, rows disagreeing about speed —
	// and the probe counts that ONCE here rather than at each exit, because the exits kept
	// being found one at a time (codex on #299 rounds 10 and 11).
	mut dispatching := false
	defer {
		if !dispatching {
			probe_group_failed()
		}
	}
	// A replay is part of its run, and this loop opens its taps through open_tap_full, whose
	// bitrate_iface walks app.chans unlocked. So it holds a census slot, and the next REBUILD
	// waits for it — Stop itself does not wait, for anything. That matters here more than
	// anywhere else: a large .mf4 decodes for seconds and the decode is not interruptible, so a
	// project switch made straight after a Stop pressed during one waits out drain_budget_ms and
	// then says so, rather than replacing the arrays under a worker still walking them.
	defer {
		release_run_worker(app)
	}
	mut a := unsafe { app }
	a.mu.lock()
	mut chans := []Chan{}
	mut live := [][]string{} // per row: the nodes this run simulates on its wire
	for ci in cis {
		if ci < a.chans.len {
			chans << a.chans[ci]
			live << a.proj.live_on_wire(a.chans[ci].proj_idx)
		}
	}
	a.mu.unlock()
	label := chans.map(it.name).join(', ')
	// The panel's window into this group, registered AT ENTRY — a large .mf4 decodes for
	// seconds, and a panel that says "no replay running" while one is starting states a
	// falsehood at the exact moment the operator is watching for it. Keyed by the spawn token
	// (the identity ReplayState already uses); the defer directly below removes it on EVERY
	// exit, including the decode-failure and readiness-timeout returns.
	mut ctl := &ReplayCtl{
		src:       os.base(source)
		buses_lbl: label
		loading:   true
		// No clamp, unlike cfg_speed below -- a bool has no out-of-range spelling to coerce.
		cfg_repeat: chans.len > 0 && chans[0].replay_loop
		// already `player.usable_speed`'s reading (app.v), the rate Start restores
		cfg_speed: if chans.len > 0 { chans[0].replay_speed } else { 1.0 }
	}
	a.mu.lock()
	a.replay_ctls[token] = ctl
	a.mu.unlock()
	defer {
		a.mu.lock()
		a.replay_ctls.delete(token)
		a.mu.unlock()
		// the seek latch is NOT deleted here: replay_seek is GUI-thread state, read and
		// written by the panel without the lock, and a worker-side delete raced those
		// accesses (codex #135 r1, P1). The panel prunes entries whose group is gone.
	}

	// FIRST, before anything that can return. `live` was set by the caller before this worker
	// existed, so every exit has to clear it — and each round of review found another early
	// return that did not: a decode failure, then a readiness timeout. Installing the cleanup at
	// the top makes the question "did I remember?" impossible to get wrong, rather than one more
	// path to audit. Leaving it set meant the source could never restart within the run, even
	// once the operator fixed whatever was wrong.
	defer {
		a.mu.lock()
		// The WIRE goes back first, and outside the state check below. A replacement worker for
		// this same recording has already replaced replay_state's token by the time it is
		// waiting on us, so releasing the wire only when that token still matched meant the
		// predecessor never let go and the replacement waited out its whole timeout. What we
		// hold is decided by the claim we made, not by who owns the source now.
		for ch in chans {
			k := transport.destination_key(ch.iface)
			if o := a.replay_owner[k] {
				if o.token == token {
					a.replay_owner.delete(k)
				}
			}
		}
		st := a.replay_state[source] or { ReplayState{} }
		if st.gen == gen && st.live && st.token == token {
			a.replay_state[source] = ReplayState{
				gen:   gen
				live:  false
				token: token
			}
		}
		a.mu.unlock()
	}

	// WAIT for the in-process consumers. A simulated ECU or a diagnostic responder on a replay
	// bus subscribes to the software bus from its own thread; until it has, the broadcast reaches
	// nobody and a frame sent at timestamp zero is not delayed, it is gone.
	//
	// REFUSED on timeout, not carried on with. Treating the deadline as success is the same
	// mistake the reader gate used to make: the run then looks healthy while the opening
	// stimulus -- often the request the whole experiment is about -- was dropped before anything
	// could hear it. A consumer this slow is a bench that is not ready.
	mut subs_in := false
	mut subs_bad := false
	for waited_sub := 0; waited_sub < 2000; waited_sub += 20 {
		a.mu.lock()
		mut all_in := true
		for ch in chans {
			if a.consumers_failed[transport.destination_key(ch.iface)] > 0 {
				subs_bad = true
			}
		}
		for ch in chans {
			// The BUS, not the spelling. `inproc` and `inproc:CAN` are one software bus, so a
			// gate that compared the raw strings found nothing expected and nothing ready, let
			// itself through immediately, and put the opening frame on a bus whose simulated
			// ECU had not subscribed — the exact failure the gate was added to prevent, walked
			// past by the same substitution this file has now made twice.
			k := transport.destination_key(ch.iface)
			if a.consumers_ready[k] < a.consumers_want[k] {
				all_in = false
				break
			}
		}
		stopped_sub := !a.running || a.run_gen != gen
		a.mu.unlock()
		if stopped_sub {
			return
		}
		if subs_bad {
			a.notify('replay ${label}: a simulated node on this bus could not open it — not starting')
			return
		}
		if all_in {
			subs_in = true
			break
		}
		time.sleep(20 * time.millisecond)
	}
	if !subs_in {
		a.notify('replay ${label}: simulated nodes on this bus never attached — not starting')
		return
	}

	// WAIT for the readers. rx_loop sets `running` only once its transport is actually open, and
	// start() has merely SPAWNED them — so with a small recording, or a slow open, the first
	// frames could go out before any monitor was attached. Nothing would then claim their
	// echoes and they would come back filed as the device under test's traffic, which is the one
	// thing the origin column exists to get right. Bounded, because a bus that never opens must
	// not wedge the player forever; the send simply proceeds and its echo goes unclaimed.
	mut waited := 0
	for waited < 5000 {
		a.mu.lock()
		mut ready := true
		for ci in cis {
			if ci >= a.chans.len || !a.chans[ci].enabled {
				continue
			}
			// IS THIS WIRE BEING READ, by anybody. One reader serves a destination now, so a row
			// that shares a wire with the row holding the monitor never sets its own `running`
			// — and waiting for it would time out on a bus that is perfectly well watched.
			if !a.dest_is_read_locked(a.chans[ci].iface) {
				ready = false
				break
			}
		}
		stopped := !a.running || a.run_gen != gen
		a.mu.unlock()
		if stopped {
			return
		}
		if ready {
			break
		}
		time.sleep(20 * time.millisecond)
		waited += 20
	}
	// Falling through used to mean "transmit anyway", which is the wrong half of the trade: the
	// frames go out unheard, their echoes are unclaimed, and the trace files them as the device
	// under test's traffic. A bus that will not open is a bench that is not ready.
	mut not_up := []string{}
	a.mu.lock()
	for ci in cis {
		if ci < a.chans.len && a.chans[ci].enabled && !a.dest_is_read_locked(a.chans[ci].iface) {
			not_up << a.chans[ci].name
		}
	}
	a.mu.unlock()
	if not_up.len > 0 {
		a.notify('replay ${label}: ${not_up.join(', ')} never came up — not starting')
		return
	}

	// Opened ONCE for the whole group, however many channels read from it: loaded, or surveyed
	// and then streamed when it is large (replay.streams).
	// A large file is read twice before it plays; Stop gives either read up.
	ended_run := fn [app, gen] () bool {
		mut x := unsafe { app }
		x.mu.lock()
		gone := !x.running || x.run_gen != gen
		x.mu.unlock()
		return gone
	}
	src := replay.open_recording_until(source, ended_run) or {
		if !ended_run() {
			a.notify('replay ${label}: ${err}')
		}
		return
	}
	if src.note != '' {
		a.notify('replay ${label}: ${src.note}')
	}
	buses := src.buses
	mut specs := []player.BusSpec{}
	for k, ch in chans {
		src_label := resolve_replay_bus(buses, ch) or {
			// The WHOLE group, not just this channel: the others would otherwise transmit a
			// partial plan, which is the same incomplete cross-bus picture as a destination that
			// failed to open — convincing, and missing a wire.
			a.notify('replay ${label}: ${ch.name}: ${err} — not starting')
			return
		}
		db := replay_db(a, ch)
		// JUDGED ACROSS THE GROUP, below. Per channel, this refused the ordinary shape of a
		// gateway recording: the SUT transmits on one of the mapped buses and is absent from the
		// other databases, which is not a mistake. The CLI has always judged it that way, so the
		// two front ends disagreed about the same project.
		specs << player.BusSpec{
			src:                 src_label
			dst:                 ch.iface
			db:                  db
			exclude:             ch.replay_exclude.clone()
			replay_unattributed: true
			withhold:            ch.replay_withhold.clone()
			live:                live[k]
		}
	}
	if specs.len == 0 {
		return
	}
	// One verdict for the whole group, from the rule both front ends share.
	mut all_ex := []string{}
	mut all_dbs := []candb.Database{}
	for sp in specs {
		all_dbs << sp.db
		for n in sp.exclude {
			all_ex << n
		}
	}
	if all_ex.len > 0 {
		nowhere := player.unknown_everywhere(all_dbs, all_ex)
		if nowhere.len > 0 {
			a.notify('replay ${label}: no mapped database declares ${nowhere.join(', ')} — not starting')
			return
		}
	}
	// PER BUS as well, because the check above is deliberately group-wide and that hides
	// something worth knowing: an exclusion whose name this bus's own database does not declare
	// subtracts nothing HERE, however well it works on a sibling. Said, not refused — a node
	// that transmits on one bus of a gateway recording and not another is the ordinary shape,
	// and refusing it would reject exactly the configuration the group-wide rule exists to
	// allow. The operator gets the fact and decides; silence would let a bus nobody subtracted
	// anything from look identical to one that worked.
	for i, sp in specs {
		if sp.exclude.len == 0 {
			continue
		}
		silent := player.check_nodes(sp.db, sp.exclude)
		if silent.len > 0 {
			nm := if i < chans.len { chans[i].name } else { sp.dst }
			a.notify('replay ${nm}: ${silent.join(', ')} not declared by this channel\'s database — nothing is subtracted on ${sp.dst}')
		}
	}
	for c in player.conflicts(specs) {
		a.notify('replay: ${c}')
		return
	}
	mut prep := src.prepare(specs) or {
		if !ended_run() {
			a.notify('replay ${label}: ${err}')
		}
		return
	}
	defer {
		prep.close()
	}
	mut total := 0
	for i, b in prep.buses {
		total += b.report.kept
		// EVERY BUCKET THAT REMOVED A FRAME, not just the excluded node's. Reporting only
		// `withheld_excluded`, a remote-only recording announced "nothing to replay, 0 withheld"
		// — the one line an operator gets, saying nothing about where the traffic went — and a
		// mixed recording understated it. The CLI already named them; this did not (codex on
		// #216).
		mut why := '${b.report.withheld()} withheld'
		if b.report.remote > 0 {
			why += ' (${b.report.remote} remote request(s), never replayed)'
		}
		wnote := b.report.withheld_note()
		if wnote != '' {
			why += '; ${wnote}'
		}
		lnote := b.report.live_note()
		if lnote != '' {
			why += '; ${lnote}'
		}
		// AND WHAT WILL BE REFUSED ON THE WAY OUT (#184): the mirror of fd_capability_warnings at
		// Start. That one covers an FD ROW on a backend that refuses FD; this is a CLASSIC row —
		// on a backend where the row's mode is the controller's (project.refuses_fd_frames) —
		// whose kept frames include FD ones: each is refused, counted into `failed`, and the run
		// reads as a successful measurement quietly missing traffic. Said here, from the plan's
		// own post-subtraction count and after every refusal above, so it names frames that will
		// actually be sent by a run that will actually start. A warning, not a refusal: the
		// classic half is real. prep.buses is in specs order, which is chans order.
		if b.report.fd > 0 && i < chans.len && chans[i].for_open().refuses_fd_frames() {
			why += '; ${b.report.fd} CAN-FD frame(s) on a classic ${chans[i].adapter} channel — each will be refused and counted as failed'
		}
		// J1939, said where the CLI says it (#171): frames the DBC's placeholder source address
		// would have missed, decided by PGN; and the ones it COULD not decide, which are the
		// SUT's own frames going back at it if this is its bus and the database never declared
		// J1939 — the one number an operator on that bench must not have to find in a CLI.
		if b.report.pgn_matched > 0 {
			why += '; ${b.report.pgn_matched} matched by J1939 PGN'
		}
		if b.report.tp_attributed > 0 {
			why += '; ${b.report.tp_attributed} frame(s) of multi-packet transfers judged by their announcement'
		}
		if b.report.pgn_hint > 0 {
			why += '; ${b.report.pgn_hint} unknown frame(s) share a PGN the DBC defines but cannot decide by (not declared J1939, or several transmitters) — replayed'
		}
		inote := b.report.isotp.note()
		if inote != '' {
			why += '; ${inote}'
		}
		if b.report.kept == 0 {
			a.notify('replay ${b.dst}: nothing to replay, ${why}')
		} else {
			a.notify('replay ${b.dst}: ${b.report.kept} frames, ${why}')
		}
	}
	if total == 0 {
		return
	}

	// One tap per channel: the origin marks these as ours (a recording we are transmitting, not
	// traffic the ECU produced) and the name puts them on the right row.
	mut buses_out := map[string]transport.Bus{}
	mut unopened := []string{}
	for ch in chans {
		if ch.iface in buses_out {
			continue
		}
		// REPRODUCES, not originates. A recorded classic frame is classic because it was CAPTURED
		// that way, and `fd == false` cannot tell that apart from an emitter that simply did not
		// say — so on an FD-declared wire replay's classic traffic would be promoted, silently
		// rewriting the recording this exists to play back (#185, codex #202 r3/r4).
		if b := app.open_tap_full(ch.iface, org_tx_sim, ch.name, gen, true, true) {
			buses_out[ch.iface] = b
		} else {
			unopened << '${ch.name} (${ch.iface})'
		}
	}
	// REFUSED, not carried on with. The frames for a bus that never opened would be dropped by
	// the lookup in the send loop while every other bus transmitted — a rest bus missing one
	// wire entirely, at full speed, with one line in the log to say so. For a gateway under
	// test that is a worse answer than not starting.
	if unopened.len > 0 {
		for _, mut b in buses_out {
			b.close()
		}
		a.notify('replay ${label}: cannot open ${unopened.join(', ')} — not starting (the other buses would run without it)')
		return
	}
	// TAKE THE WIRE, now that everything else is ready and the next thing we do is drive it.
	//
	// LATE on purpose. Claimed at the top of the worker, the reservation covered the readiness
	// gates and the decode as well -- and decoding a million-frame capture takes seconds, so a
	// replacement for a group Stop/Started during its own startup waited on a wire held by a
	// predecessor that was not using it, gave up on a deadline, and left the run silent with
	// nothing to restart it. Held only while it is actually being driven, that window is the
	// send loop's own poll interval.
	//
	// WAITED FOR, not deadlined. The predecessor always releases -- its cleanup is deferred at
	// the top of the function, so every exit runs it -- and the only reasons never to start are
	// the two checked here: the run ended, or a later worker superseded us. A fixed timeout in
	// front of work of unbounded length is a guess about how long that work takes, and this one
	// was wrong for exactly the recordings the feature exists for.
	//
	// ALL destinations or none: two groups each holding what the other wants would wait forever.
	//
	// The list is FIXED, because the enabled set is: a channel cannot leave the group while we
	// wait for its wire. It was re-read every pass while it could, which is one more thing that
	// went away with mid-run toggling.
	mut dests := []string{}
	for ch in chans {
		k := transport.destination_key(ch.iface)
		if k !in dests {
			dests << k
		}
	}
	for {
		a.mu.lock()
		st_claim := a.replay_state[source] or { ReplayState{} }
		if !a.running || a.run_gen != gen || st_claim.token != token {
			a.mu.unlock()
			for _, b in buses_out {
				mut bb := b
				bb.close()
			}
			return
		}
		dests = []string{}
		for ci in cis {
			if ci < a.chans.len && a.chans[ci].enabled {
				k := transport.destination_key(a.chans[ci].iface)
				if k !in dests {
					dests << k
				}
			}
		}
		if dests.len == 0 {
			a.mu.unlock()
			for _, b in buses_out {
				mut bb := b
				bb.close()
			}
			return
		}
		mut is_free := true
		for k in dests {
			if _ := a.replay_owner[k] {
				is_free = false
				break
			}
		}
		if is_free {
			for k in dests {
				a.replay_owner[k] = ReplayOwner{
					src:   source
					token: token
				}
			}
			a.mu.unlock()
			break
		}
		a.mu.unlock()
		time.sleep(20 * time.millisecond)
	}

	defer {
		for _, mut b in buses_out {
			b.close()
		}
	}

	// ONE clock means ONE pacing. Channels sharing a recording cannot play it at different
	// speeds or with different looping — there is a single player — so silently applying the
	// first channel's settings would quietly ignore what the others asked for.
	speed := chans[0].replay_speed
	repeat := chans[0].replay_loop
	for ch in chans {
		if ch.replay_speed != speed || ch.replay_loop != repeat {
			a.notify('replay ${label}: channels sharing ${os.base(source)} disagree on speed/loop — they share one clock, so set them alike')
			return
		}
	}
	dispatching = true
	mut p := prep.player(speed, repeat)
	mut sw := time.new_stopwatch()
	mut batch := []canlog.LogEntry{cap: 256}
	mut dues := []f64{cap: 256}
	mut sent := u64(0)
	mut failed := u64(0)
	mut first_err := ''
	mut read_said := false
	mut announced_sent := u64(0)
	mut announced_failed := u64(0)
	mut announced := false
	p.play(0.0)
	a.mu.lock()
	ctl.loading = false
	ctl.streamed = prep.streamed
	ctl.dur_s = p.duration_s()
	ctl.state = p.state()
	ctl.speed = p.speed
	ctl.repeat = repeat
	a.mu.unlock()
	for {
		// Re-read per DESTINATION, not just "is any channel still on": disabling one channel of
		// a group left `any` true because a sibling was enabled, and the dispatch below then
		// kept transmitting to the disabled channel's bus. A box unticked in the Buses panel has
		// to silence that wire.
		// The group's destinations were fixed when Start was pressed and cannot change while it
		// runs, so there is nothing to re-read here: the run ends, or every wire it holds keeps
		// playing. Re-reading membership each pass -- and releasing, re-taking and re-silencing
		// wires as boxes moved -- is what mid-run toggling cost, and it is gone with it.
		// ONE lock per tick: the stop check, the panel's commands out, and the previous
		// tick's status in. A separate publish acquisition ran at the RECORDING's frame rate —
		// a dense capture at 4x meant ~20k extra takes of the app-wide mutex per second, each
		// a chance to queue behind the GUI's per-frame ring clone, to feed a panel that
		// repaints ~30 times a second.
		pt := probe_alloc_mark()
		mut now := f64(i64(sw.elapsed())) / 1e6
		a.mu.lock()
		stop := !a.running || a.run_gen != gen
		// Read and clear together, so a command cannot be applied twice or lost between the
		// two -- see player.Commands.take.
		cmd := ctl.cmds.take()
		// APPLY-BEFORE-PUBLISH, and the two lines must stay adjacent and in this order. Loop is
		// the only command applied inside the lock: it touches no clock, so it has nothing to
		// gain from waiting for the re-sampled `now` below and one thing to lose -- the status
		// published in this tick would predate the command consumed in it, which is a value the
		// panel cannot interpret. Its checkbox clears its pending latch when the published value
		// agrees, so a stale `false` matched a pending `false` the worker had not applied yet,
		// the box cleared early, and then visibly flipped back on when the next tick published
		// the intervening `true` (codex #160 r4, a defect of r2's fix). The ordering is now
		// asserted by a test rather than by this paragraph:
		// test_the_published_status_includes_a_loop_command_taken_in_the_same_tick.
		p.apply_latched(cmd)
		st := p.status(now)
		ctl.state = st.state
		ctl.pos_s = st.pos_s
		ctl.speed = st.speed
		ctl.loops = st.loops
		ctl.repeat = st.repeat
		ctl.sent = sent
		ctl.failed = failed
		a.mu.unlock()
		if stop {
			break
		}
		// Re-sampled: the publish above can queue behind the GUI's per-frame ring clone, and
		// transport math anchored to a pre-wait clock re-times every frame of this tick by
		// the wait — mutex jitter injected into the replayed cadence, which on a gateway SUT
		// is the measurement itself. The publish keeps the pre-lock sample; position display
		// off by a lock wait is invisible, an emission time is not.
		now = f64(i64(sw.elapsed())) / 1e6
		// The rest of the commands, out here where `now` has been re-sampled: a target state
		// rather than a toggle, a position-preserving rate change, a seek. What comes back is
		// what the counters THIS function owns have to do about it.
		applied := p.apply_timed(cmd, now)
		if applied.restarted {
			// play() from .finished rewinds the recording AND the pass count (player.v), so
			// every other number that describes a RUN has to rewind with them, at the one place
			// a run begins again. Left cumulative, a second play-through announced "2N frames,
			// 1 pass" -- a worker-lifetime total paired with a per-run count (codex #160 r1).
			// first_err goes too: it is sticky once set, so a stale one would name the PREVIOUS
			// run's wire in this run's failure line.
			announced = false
			sent = 0
			failed = 0
			first_err = ''
		}
		if applied.revived {
			// A seek revived a finished player, so the NEXT run-out is fresh news. Deliberately
			// NOT the counter reset above: a seek moves within the run it is already in, so its
			// frames belong to that run and keep counting. Restart begins a run; seek scrubs one.
			announced = false
		}
		// The schedule beside the batch only when a probe will score it: without one the plain
		// release builds no second array per batch (codex on #299 round 9).
		// Into buffers the worker keeps: a fresh batch per tick was an allocation on the
		// thread whose collections are the stutter, and a probe that allocated its own schedule
		// beside it was adding garbage to the very rate it measures (codex on #299 round 10).
		if probe_active {
			p.due_into_scheduled(now, mut batch, mut dues)
		} else {
			p.due_into(now, mut batch)
		}
		if !read_said && prep.read_error() != '' {
			read_said = true
			a.notify('replay ${label}: ${os.base(source)}: ${prep.read_error()} — each pass ends there')
		}
		for bi, e in batch {
			// BEFORE EVERY SEND. A batch is normally a few frames, but after a stall p.due()
			// returns everything owed at once, and stop was checked before the batch — so a
			// Stop/Start during a long one left the PREDECESSOR dispatching into the new run,
			// frames the trace then files as this measurement's. Reserving the wire holds the
			// replacement back; it does not cancel the worker already inside this loop.
			//
			// Checked per frame rather than per batch of 64: the sampling interval was a guess
			// at how much stale traffic is acceptable, and the answer is none. An uncontended
			// lock costs tens of nanoseconds against a send, and the batch is short whenever
			// the cost would matter.
			// Counted with the others: the GUI holding app.mu stalls every frame HERE first, and
			// a cadence figure that includes the stall while the wait figure omits it says the
			// mutex is not a factor with no evidence (codex on #299 round 4).
			pl := probe_lock_begin()
			a.mu.lock()
			probe_lock_end(pl)
			gone := !a.running || a.run_gen != gen
			a.mu.unlock()
			if gone {
				break
			}
			if probe_active {
				// cadence: dispatch time against the schedule this frame was RELEASED on,
				// which the player hands back beside the batch — re-sampled per frame, since
				// after a stall the batch is everything owed and its later frames really do go
				// out later; and per entry, since a batch can cross one or several loop wraps
				// and the player's base has moved on by the time it is read (codex on #299
				// rounds 5 and 7).
				probe_note_late(f64(i64(sw.elapsed())) / 1e6 - dues[bi])
			}
			mut bus := buses_out[e.iface] or { continue }
			bus.send(e.frame) or {
				// The tap refuses once the run is over, so a rejection here is usually Stop
				// arriving mid-batch rather than a bus problem. Ask, and leave quietly if so —
				// counting it would report a replay that FAILED when it was simply stopped.
				a.mu.lock()
				over := !a.running || a.run_gen != gen
				a.mu.unlock()
				if over {
					break
				}
				// The waiting for a full transmit queue happens in TapBus.send, beneath the
				// trace record — retrying here re-entered it and painted a failed row per
				// attempt. Anything that reaches this point has genuinely failed.
				failed++
				if first_err == '' {
					first_err = '${e.iface}: ${err.msg()}'
				}
				continue
			}
			sent++
		}
		// A paused OR FINISHED group idles instead of exiting. next_due_ms returns none in
		// both states, and breaking on it killed the worker the moment the panel paused it —
		// and, for a non-looping recording that ran out, deleted the row at the exact moment
		// the operator reaches for "scrub back and watch that again" (seek explicitly revives
		// a finished player to .paused; Resume from .finished restarts at 0). The row now
		// stays until the RUN ends; Stop still lands within the 50ms poll.
		if p.state() in [player.State.paused, .finished] {
			if p.state() == .finished && !announced {
				// The row staying alive must not silence the OUTCOME: it used to arrive when
				// the worker exited on finish, and deferring it to Stop turned a one-shot
				// stimulus whose every send failed into minutes of false quiet for anyone
				// watching the log rather than the panel (self-review of the idle rework).
				announced = true
				announced_sent = sent
				announced_failed = failed
				if failed > 0 {
					a.notify('replay ${label}: ${sent} sent, ${failed} FAILED — ${first_err}')
				} else {
					a.notify('replay ${label}: finished (${sent} frames, ${p.passes()} pass(es))')
				}
			}
			time.sleep(50 * time.millisecond)
			continue
		}
		probe_alloc_note(.tick, pt)
		nd := p.next_due_ms() or { break }
		sampled := f64(i64(sw.elapsed())) / 1e6
		mut wait := nd - sampled
		if wait > 50 {
			wait = 50 // so a stopped measurement is noticed promptly
		}
		if wait > 0 {
			// The CAPPED deadline, not nd: handed the frame's own due time, the wait would sit
			// out a long gap in the recording without ever checking whether the run had ended
			// (self-review of #300).
			// The ABSOLUTE deadline from the one sample the wait was computed from — re-sampling
			// the clock here would add any interruption between the two reads to the wait a
			// second time (codex on #300).
			player.wait_until_ms(mut sw, sampled + wait)
		}
	}
	// `sent`, not p.sent(): the player counts what it handed over. An FD capture on a classic
	// interface fails every send, and reporting attempts would announce a replay that put
	// nothing on the wire.
	// Two different endings, recorded as two different states. `done` is set only when the
	// recording actually ran out: a group STOPPED early (Stop pressed, or every destination
	// disabled) may legitimately be restarted, while one that finished must not spring back to
	// life because an unrelated channel was ticked on.
	ended := p.finished()
	a.mu.lock()
	st := a.replay_state[source] or { ReplayState{} }
	// Only the owner writes: a replacement worker may already have claimed this source.
	if st.gen == gen && st.token == token {
		a.replay_state[source] = ReplayState{
			gen:   gen
			live:  false
			done:  ended
			token: token
		}
	}
	for ch in chans {
		k := transport.destination_key(ch.iface)
		if o := a.replay_owner[k] {
			if o.token == token {
				a.replay_owner.delete(k)
			}
		}
	}
	a.mu.unlock()
	if announced && ended && sent == announced_sent && failed == announced_failed {
		// the run-out was already announced from the idle loop and nothing moved since —
		// repeating it at Stop would report one replay twice
	} else if failed > 0 {
		a.notify('replay ${label}: ${sent} sent, ${failed} FAILED — ${first_err}')
	} else if ended {
		a.notify('replay ${label}: finished (${sent} frames, ${p.passes()} pass(es))')
	} else {
		// NOT "finished": the recording did not run out, we were told to stop. Calling that
		// finished would let a partially transmitted capture read as a complete one.
		a.notify('replay ${label}: stopped after ${sent} frames (recording not complete)')
	}
}

// DstClaim is one channel's claim on a live destination for one recording, in the terms the
// cross-group rule needs: the canonical destination identity, the group's identity, and the
// two display names its refusal message quotes.
struct DstClaim {
	key   string // transport.destination_key of the live interface
	src   string // the recording (group identity)
	iface string // display: the interface as configured
	base  string // display: the recording's name
}

// dst_clashes reports destinations claimed by more than one recording — the cross-GROUP
// refusal (player.conflicts judges within one group). ONE implementation, fed by Start's
// spawner and by the Replay panel's stopped preview, so the rule cannot fork between what
// the panel shows and what Start refuses (codex #136 r3).
fn dst_clashes(claims []DstClaim) []string {
	mut owner := map[string]DstClaim{}
	mut out := []string{}
	for c in claims {
		if prev := owner[c.key] {
			if prev.src != c.src {
				out << '${c.iface} (${prev.base} and ${c.base})'
			}
		} else {
			owner[c.key] = c
		}
	}
	return out
}

// spawn_replay_workers starts ONE worker per distinct recording, covering every channel that
// replays from it. Already-running groups are not restarted: `replay_gen` records which run a
// source is playing for, so a second call (a channel enabled mid-run) starts only what is new.
// Caller HOLDS app.mu. It reads and writes the replay state, which a previous run's worker can
// still be touching from its own locked cleanup, so it must be under the lock — but the mutex is
// not reentrant and the mid-run enable path already holds it, so taking it here froze the GUI
// the moment a replay channel was ticked on. The spawns happen after the caller unlocks; the
// workers block on their first lock until then, which is harmless.
fn (mut app App) spawn_replay_workers_locked() []ReplaySpawn {
	// CANONICAL path as the key. Two channels naming one capture through different spellings —
	// an absolute path and a symlink, `./x.mf4` and `x.mf4` — would otherwise form two groups,
	// each decoding the file and running its own clock, which is exactly the skew this grouping
	// exists to remove.
	mut by_src := map[string][]int{}
	for i, c in app.chans {
		if c.replaying() {
			by_src[os.real_path(c.replay_src)] << i
		}
	}
	// ACROSS every group, before starting any of them. player.conflicts() is given one
	// recording's specs, so two channels replaying DIFFERENT files onto one interface never
	// meet inside it — and two recordings on one wire is the id collision that grouping exists
	// to prevent, arriving by another door.
	// SEEDED with the live owners, because a worker that was just disabled still holds its
	// destination: it may be dispatching a batch it already computed, or sitting up to 50 ms in
	// its poll before it notices the toggle. Rebuilding this table from the enabled channels
	// alone would call that wire free and start a second worker onto it. The owner table is the
	// single authority for who has a destination; this loop only adds the not-yet-started.
	mut claims := []DstClaim{}
	for src, cis in by_src {
		for ci in cis {
			if ci >= app.chans.len {
				continue
			}
			claims << DstClaim{
				key:   transport.destination_key(app.chans[ci].iface)
				src:   src
				iface: app.chans[ci].iface
				base:  os.base(src)
			}
		}
	}
	clash := dst_clashes(claims)
	mut to_start := map[string][]int{}
	if clash.len > 0 {
		return [
			ReplaySpawn{
				notes: [
					'two recordings are mapped onto one interface: ${clash.join(', ')} — not starting either',
				]
			},
		]
	}
	for src, cis in by_src {
		st := app.replay_state[src] or { ReplayState{} }
		if st.gen == app.run_gen && st.live {
			continue // already playing in this run; start() is the only caller, so this is belt
		}
		if st.gen == app.run_gen && st.done {
			continue // it finished this run; it does not restart because a sibling was enabled
		}
		app.replay_token++
		app.replay_state[src] = ReplayState{
			gen:   app.run_gen
			live:  true
			token: app.replay_token
		}
		to_start[src] = cis.clone()
	}
	gen := app.run_gen
	mut out := []ReplaySpawn{}
	for src, cis in to_start {
		out << ReplaySpawn{
			source: src
			cis:    cis
			gen:    gen
			token:  (app.replay_state[src] or { ReplayState{} }).token
		}
	}
	return out
}

// ReplaySpawn is one deferred action: a group to start, or names to report. Returned rather than
// performed so the caller can act after releasing app.mu.
struct ReplaySpawn {
	source string
	cis    []int
	gen    u64
	token  u64
	notes  []string // whole messages, emitted verbatim
}

// run_replay_spawns performs what spawn_replay_workers_locked decided. Caller must NOT hold app.mu.
fn (mut app App) run_replay_spawns(items []ReplaySpawn) {
	for it in items {
		for n in it.notes {
			app.notify(n)
		}
		if it.source != '' {
			app.reserve_run_worker() // released by the worker's own defer
			spawn replay_group(app, it.source, it.cis, it.gen, it.token)
		}
	}
}

// resolve_replay_bus asks blobly/player, which owns the rule, through replay.resolve_bus.
fn resolve_replay_bus(buses []mf4.BusInfo, ch Chan) !string {
	return replay.resolve_bus(buses, ch.replay_bus) or { error('${err} (${os.base(ch.replay_src)})') }
}

// replay_db merges the channel's databases. resolve_asset AND real_path: app.dbs_paths is keyed
// on the canonical absolute path, so anything less matches nothing and silently yields an empty
// database — which made every excluded node look undeclared.
fn replay_db(app &App, ch Chan) candb.Database {
	mut a := unsafe { app }
	a.mu.lock()
	db := candb.merge_dbs(app.loaded_dbs_for(app.current_db_paths_locked(ch).map(candb.canonical_database_ref(it))))
	a.mu.unlock()
	return db
}

// ReplayScan is what a Scan of a channel's recording found: its buses, and per bus who talks
// on it through the channel's databases. Display-only — Start does its own load and never
// requires a scan; this exists so `bus:` and the rest-bus exclusions are picked from what the
// file and the DBC actually say instead of typed from memory. `src` names the file the result
// describes: the panel renders it only while the row's source still resolves to that path.
@[heap]
struct ReplayScan {
	src string // resolved path this scan was started for
mut:
	loading bool
	err     string
	buses   []mf4.BusInfo
	census  map[string]player.NodeCensus // by bus label (BusInfo.iface)
}

// scan_replay_source reads a recording off the UI thread and files the result under mu.
// The census runs the SAME attribution the rest-bus subtraction applies (player.Census sits
// beside the Decider), so what the row previews is what Start will do; the bus list comes from
// the same opening Start uses (replay.scan: the survey for a streamed recording, else the loader),
// for the same reason.
//
// `mine` is the entry this worker was started for, and BOTH write-backs compare pointers
// before touching the map: a slow scan finishing after the row was rescanned — or after the
// map was cleared and repopulated for a different file at the same index — must not overwrite
// the newer result. Same ownership rule as ReplayState.token, same reason.
fn scan_replay_source(app &App, ci int, path string, db candb.Database, mine &ReplayScan) {
	mut a := unsafe { app }
	buses, cens := replay.scan(path, db) or {
		a.mu.lock()
		if sc := a.replay_scans[ci] {
			if voidptr(sc) == voidptr(mine) {
				mut m := unsafe { mine }
				m.loading = false
				m.err = err.msg()
			}
		}
		a.mu.unlock()
		// the GUI's event-driven wait knows nothing of this thread: without a wake the row
		// says "scanning…" until the next input event happens along (codex #135 r1)
		vgui.wake()
		return
	}
	a.mu.lock()
	if sc := a.replay_scans[ci] {
		if voidptr(sc) == voidptr(mine) {
			mut m := unsafe { mine }
			m.loading = false
			m.err = ''
			m.buses = buses.clone()
			m.census = cens.clone()
		}
	}
	a.mu.unlock()
	vgui.wake() // same reason as the error path above
}

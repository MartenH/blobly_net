module main

// Headless reproduction of the GUI's startup + sim build, with NO sokol/GUI.
// Loads a project, every channel's DBC, builds every simulated ECU, and pumps
// one round of due_frames per channel — to isolate logic crashes from GUI ones.

import os
import blobly.project
import blobly.candb
import blobly.sim

fn main() {
	path := os.args[1] or { 'projects/sim-demo.blobnet' }
	mut p := project.load(path) or {
		eprintln('project.load failed: ${err}')
		exit(2)
	}
	println('project: ${p.name}, channels=${p.channels.len}')
	// what reading the project had to say, a reference that resolves only from the working
	// directory among it
	for n in p.notes {
		eprintln('${path}: ${n}')
	}
	// os.dir(path), exactly as cmd/script/run.v and the GUI do — NOT real_path, which
	// dereferences a symlink and would resolve relative DBCs beside the target instead of
	// beside the link. A symlinked project could then pass this check while the runner it is
	// meant to predict loaded an empty database.
	proj_dir := os.dir(path)
	mut total_msgs := 0
	mut failed := 0
	mut rest_dbs := []candb.Database{} // the databases a rest bus was derived from (under_test:)
	for ci, row in p.channels {
		mut ch := row
		if !ch.enabled {
			// Neither real path starts a disabled channel — the runner skips it and the GUI
			// builds no SimCfg for it — so validating its assets could fail a project that
			// runs perfectly well. A deliberately parked channel is not a defect.
			println('  ${ch.name}: disabled, skipped')
			continue
		}
		// resolve_asset + merge_files, the same as the GUI and the runner. Reading only
		// databases[0] as written meant a project kept outside the repository loaded nothing,
		// and this check then reported OK on a simulation that transmitted nothing at all.
		mut db := candb.Database{}
		if ch.databases.len > 0 {
			paths := ch.databases.map(project.resolve_asset(proj_dir, it))
			// EACH file, not just the aggregate. merge_files skips one it cannot read, so a
			// channel listing a good DBC beside a missing or malformed one still returned
			// messages and passed — with part of the catalogue, and the frames it defines,
			// quietly absent. That is the shape of failure this tool exists to catch.
			mut lost := 0
			for pth in paths {
				loaded := candb.open_database(pth) or {
					eprintln('  ${ch.name}: cannot load ${pth}: ${err}')
					lost++
					continue
				}
				for n in loaded.notes {
					eprintln('  ${ch.name}: ${n}')
				}
			}
			db = candb.merge_files(paths)
			if lost > 0 || db.messages.len == 0 {
				if db.messages.len == 0 {
					eprintln('  ${ch.name}: no messages loaded from ${paths}')
				}
				failed++
				continue
			}
		}
		// the rest bus the project's `under_test:` gives the row, as the runner derives it
		if p.derives_rest(ci) {
			rest_dbs << db
		}
		p.derive_rest(ci, db)
		ch = p.channels[ci]
		// as a run builds the row's frames: with what its profile learned, and its fill
		for w in ch.learned_notes(db) {
			eprintln('  warning: ${w}')
		}
		db = ch.row_db(db)
		mut engine := sim.Engine{}
		for cfg in ch.all_nodes() {
			engine.ecus << build_node(db, cfg)
		}
		track, _ := ch.track.rejoined(db)
		engine.attach_track(track)
		// pump a few rounds of due_frames across a simulated 200ms, and on to the latest first
		// send a start delay puts past it
		mut count := 0
		mut times := [f64(0), 10, 20, 50, 100, 200]
		if engine.all_due_by_ms() > 200 {
			times << engine.all_due_by_ms()
		}
		for t in times {
			count += engine.due_frames(t).len
		}
		for note in engine.take_notes() {
			eprintln('  warning: ${ch.name}: ${note}')
		}
		total_msgs += count
		// Two distinct failures, and the earlier rounds each caught only one of them.
		//
		// A node whose behaviour is purely request/response emits nothing here and is VALID —
		// due_frames skips period-0 messages by design, so failing it would reject a working
		// project. But a node with no cyclic messages AND no response rules AND no diagnostic
		// server can do nothing at all, and reporting OK for that is the blind spot on the
		// other side: the configuration names an ECU that will never appear on the bus.
		mut cyclic := 0
		for ecu in engine.ecus {
			for m in ecu.messages {
				if m.period_ms > 0 {
					cyclic++
				}
			}
		}
		// Which UDS servers will ACTUALLY start on this bus. uds_nodes drops a later config
		// whose rx or tx is already claimed, so a node with only diagnostics and a colliding
		// address never transmits — while `cfg.uds != none` said it would. Fourth time in this
		// file that the config text disagreed with the engine.
		mut uds_running := map[string]bool{}
		for u in sim.uds_nodes(ch.all_nodes()) {
			uds_running[u.name] = true
		}
		for i, cfg in ch.all_nodes() {
			// Ask the BUILT ECU, not the config text. from_project gives an unconfigured node
			// named SUT the built-in reference model, which installs its own 0x101->0x102 rule
			// — so `simulate: [SUT]` has response behaviour that appears nowhere in
			// cfg.responses, and reading the config alone failed a project the real runs answer
			// requests on. Same lesson as the response-only round: check what will RUN.
			mut runnable := uds_running[cfg.name] or { false }
			if !runnable && i < engine.ecus.len {
				runnable = engine.ecus[i].rules.len > 0
				for m in engine.ecus[i].messages {
					// an NM message is the node's announcement (sim.unsent_note's rule), a
					// J1939 one is sent when a Request asks for it, and a CAN TP Flow Control
					// frame when a First Frame does
					if m.sends() || m.msg.nm || m.on_request() || m.msg.tp.flow_only() {
						runnable = true
						break
					}
				}
			}
			// a node only the project's `under_test:` simulates is there because the database
			// names it a sender, whether or not anything of it is sent on its own
			if !runnable && !ch.rest_only(cfg.name) {
				// Say WHICH of the two it is: "no uds" would be wrong for a node that
				// configures one and lost its address to an earlier node, and that is the
				// case the reader most needs pointed at.
				why := if cfg.uds != none {
					'its uds server did not start (its rx/tx is claimed by another node)'
				} else {
					'no message sent on a cycle or a generator change, no response rules and no uds'
				}
				eprintln('  ${ch.name}: node "${cfg.name}" will never transmit — ${why}')
				failed++
			}
		}
		if cyclic > 0 && count == 0 {
			eprintln('  ${ch.name}: ${cyclic} cyclic message(s) but NO frames by ${int(times.last())}ms')
			failed++
		}
		println('  ${ch.name}: nodes=${ch.all_nodes().len} db_msgs=${db.messages.len} frames_by_${int(times.last())}ms=${count}')
	}
	for w in project.under_test_notes(p.under_test, rest_dbs) {
		eprintln('  warning: ${w}')
	}
	if failed > 0 {
		eprintln('FAILED: ${failed} channel(s) loaded nothing or emitted nothing')
		exit(1)
	}
	println('OK total frames in first 200ms across all buses: ${total_msgs}')
}

// build_node delegates to sim.from_project — the single implementation shared with the GUI
// and the headless runner, so a startup check cannot pass on frames the real runs never send.
fn build_node(db candb.Database, cfg project.NodeCfg) sim.SimEcu {
	// A protect: entry naming a message or signal that is not there applies nothing, and the
	// run would otherwise score a protected project against unprotected traffic without a word.
	for w in sim.validate_cfg(db, cfg) {
		eprintln('${cfg.name}: ${w}')
	}
	return sim.from_project(db, cfg)
}

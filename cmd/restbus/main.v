// restbus — replay a recorded bus onto a live one, minus the ECU under test.
//
// The rest bus a SUT hears, sourced from a real capture instead of from generators somebody
// typed. The ECU under test is subtracted, so it remains the only transmitter of its own
// messages rather than arbitrating against a recording of itself.
//
//   v -enable-globals run cmd/restbus/main.v \
//       --source capture.mf4 --bus CAN1 --dbc CAN01.dbc --exclude SUT_ECU --iface inproc:rest
//
// SEVERAL buses at once — the shape a real bench needs, since the ECU under test sits on all of
// them and gateways between them. Repeat --map <recorded bus>,<interface>,<dbc>:
//
//   restbus --source capture.mf4 --exclude SUT_ECU \
//       --map CAN1,vcan0,com/CAN01.dbc \
//       --map CAN2,vcan1,com/CAN02.dbc
//
// All mapped buses replay from ONE time-sorted stream against ONE clock, so the recording's
// cross-bus ordering survives — the relationship a gateway polices.
//
// HOW MUCH OF THE REST BUS THE DATABASES ALREADY GIVE — what the nodes around the ECU under test
// sent in the recording, against what the simulation sends from the databases alone (the cycle,
// the protection), a recorded bus read through the database defining its ids:
//
//   restbus --coverage --source capture.mf4 --exclude SUT_ECU \
//       --dbc com/CAN01.dbc --dbc com/CAN02.dbc
//
// A --map <recorded bus>,<interface>,<dbc> there reads that bus through that database whatever
// its ids say (the interface is not used); --detail lists the messages one by one. Its last lines
// per bus are the signals of other nodes that follow the ECU under test's: candidates for a rule.
//
// A REST BUS FROM THE DATABASES — a project that simulates every node but the ECU under test, one
// bus per database (named after the file, on an in-process bus), or per --map <name>,<interface>,<dbc>
// for a bus with a name and an interface of its own; rates and CAN-FD as each database states:
//
//   restbus --create bench.blobnet --exclude SUT_ECU --dbc com/CAN01.dbc \
//       --map body,can0,com/CAN02.dbc
//
// --name names the project, --force overwrites an existing file; the buses are the project's
// rows in the order given. The rule is blobly/restbus's `create`, which Python calls too.
//
// AND WHAT A RECORDING TEACHES IT — with --source, each bus is read from the recorded bus its
// databases define the ids of (or the one --recorded <bus>=<recorded bus> names), and what the
// databases do not state — a cycle, a signal's usual value — is written beside the project, a
// file per bus the row names as `learned:`, with the frames of its messages that came on no
// cycle as a track beside it:
//
//   restbus --create bench.blobnet --exclude SUT_ECU --dbc com/CAN01.dbc --source capture.mf4
//
//   --list                 show the recording's buses and stop
//   --dry-run              do the subtraction and report it, transmit nothing
//   --withhold <id|lo-hi>,...  ids not replayed whoever sends them (diagnostics the DBC does not define)
//   --speed 1.0            playback rate; --loop to repeat
//   --drop-unattributed    withhold messages the DBC defines but does not attribute
//
// The decisions live in blobly/player (what to leave out) and blobly/mf4 (what a bus is);
// this file is argument parsing, a socket, and a sleep.
module main

import blobly.candb
import blobly.canlog
import blobly.mf4
import os
import blobly.player
import blobly.replay
import blobly.restbus
import time
import blobly.transport

struct Opts {
	source        string
	bus           string
	dbc           string
	iface         string
	exclude       []string
	withhold      []player.IdRange // --withhold: ids not replayed, whoever sends them
	speed         f64
	loop          bool
	list          bool
	dry_run       bool
	replay_unattr bool
	maps          []string // raw --map values: <recorded bus>,<interface>,<dbc>
	coverage      bool
	detail        bool
	dbcs          []string // every --dbc given: the databases a coverage reads the buses through
	create        string   // --create: the project file to write
	buses         []restbus.BusPlan // --create: a bus per --dbc and per --map, in the order given
	name          string   // --name: the created project's name
	force         bool     // --force: overwrite the file --create names
	recorded      []string // --create: raw --recorded values, <bus>=<recorded bus>
	no_diag       bool     // --create --no-diagnostics: no node answers the ECU under test's requests
}

fn main() {
	// Before anything paces itself: on Windows every sleep rounds up to the scheduler quantum
	// until the process asks for the 1 ms one (blobly/player/pace_windows.v).
	player.raise_timer_resolution()
	o := parse_args() or {
		eprintln('restbus: ${err}')
		eprintln('usage: restbus --source <file.mf4|.log> --bus <name|iface> --dbc <file.dbc> --exclude <NODE> [--withhold <id|lo-hi>,...] --iface <iface>')
		eprintln('       restbus --source <file.mf4|.log> --list')
		eprintln('       restbus --coverage --source <file.mf4> --exclude <NODE> --dbc <file.dbc> [--dbc ...] [--detail]')
		eprintln('       restbus --create <out.blobnet> --exclude <NODE> --dbc <file.dbc> [--dbc ...] [--map <name>,<iface>,<dbc>] [--name <project>] [--no-diagnostics] [--force]')
		exit(2)
	}
	if o.create != '' {
		run_create(o)
		return
	}
	if o.coverage {
		run_coverage(o)
		return
	}
	if o.list {
		// Through the SURVEY, not the loader: one pass over the stream, nothing of the recording
		// retained, so a file that does not fit in memory can still say what buses it has —
		// which is the question a bench asks first. The survey's buses are the loader's
		// (pinned by test); what it adds is what the stream had to do to read the file.
		if !replay.is_mdf(o.source) {
			lv := canlog.survey_file(o.source) or {
				eprintln('restbus: ${o.source}: ${err}')
				exit(1)
			}
			// a line too long for the stream may still be a frame the loader reads
			if lv.long_lines > 0 {
				eprintln('restbus: ${o.source}: ${lv.long_lines} lines longer than the stream reads were skipped; the listing may miss frames a replay plays')
			} else if lv.frames == 0 {
				eprintln('restbus: ${o.source}: holds no frames')
				exit(1)
			}
			println('${o.source}: ${lv.frames} frames, earliest ${lv.t0:.3f} s to latest ${lv.end:.3f} s')
			println('${'bus':-14} frames')
			for b in replay.survey_buses(lv) {
				println('${b.iface:-14} ${b.frames}')
			}
			println('stream: read-ahead high-water ${lv.max_queued} rows, writer disorder ${lv.max_disorder_s * 1000.0:.1f} ms, forced ${lv.forced}, out of order ${lv.out_of_order}, lines too long ${lv.long_lines}')
			return
		}
		sv := mf4.survey_file(o.source) or {
			eprintln('restbus: ${o.source}: ${err}')
			exit(1)
		}
		println('${o.source}: ${sv.frames} frames, earliest ${sv.t0:.3f} s to latest ${sv.end:.3f} s, ${sv.groups} data group(s) read')
		println('${'bus':-14} ${'label':-16} frames')
		for b in sv.buses {
			println('${b.name:-14} ${b.iface:-16} ${b.frames}')
		}
		println('stream: read-ahead high-water ${sv.max_queued} rows / ${sv.max_ahead_s * 1000.0:.1f} ms, writer disorder ${sv.max_disorder_s * 1000.0:.1f} ms, clock steps ${sv.clock_steps}, forced ${sv.forced}, evicted ${sv.evicted}, refused ${sv.refused}, unresolved ${sv.unresolved}, out of order ${sv.out_of_order}')
		return
	}
	// Loaded whole, or surveyed and then streamed a chunk at a time when it is large
	// (replay.streams; BLOBLY_MF4_STREAM_MB, BLOBLY_LOG_STREAM_MB).
	rec := replay.open_recording(o.source) or {
		eprintln('restbus: ${o.source}: ${err}')
		exit(1)
	}
	if rec.note != '' {
		eprintln('restbus: ${rec.note}')
	}
	if o.maps.len > 0 {
		run_multi(o, &rec)
		return
	}
	iface := resolve_bus(rec.buses, o.bus) or {
		eprintln('restbus: ${err}')
		for b in rec.buses {
			eprintln('  ${b.iface}${if b.name != '' { ' (${b.name})' } else { ' (unnamed)' }}: ${b.frames} frames')
		}
		exit(1)
	}
	db := candb.load_dbc_file(o.dbc) or {
		eprintln('restbus: ${o.dbc}: ${err}')
		exit(1)
	}
	// A misspelled node subtracts nothing, and the result looks exactly like a working rest bus.
	// Refuse rather than run a test whose premise is silently false.
	missing := player.check_nodes(db, o.exclude)
	if missing.len > 0 {
		eprintln('restbus: ${o.dbc} does not know the node(s): ${missing.join(', ')}')
		eprintln('  it declares: ${db.nodes.join(', ')}')
		exit(1)
	}

	// One bus is the multi-bus plan with one mapping: the same Planner, onto --iface.
	mut prep := rec.prepare([
		player.BusSpec{
			src:                 iface
			dst:                 o.iface
			db:                  db
			exclude:             o.exclude
			replay_unattributed: o.replay_unattr
			withhold:            o.withhold
		},
	]) or {
		eprintln('restbus: ${o.source}: ${err}')
		exit(1)
	}
	defer {
		prep.close()
	}
	plan := prep.buses[0]
	if plan.source == 0 {
		eprintln('restbus: no frames on ${iface}')
		exit(1)
	}
	rep := plan.report
	span := prep.end_s - prep.t0_s

	println('source   ${o.source}')
	println('bus      ${o.bus} -> ${iface}: ${plan.source} frames over ${span:.2f}s')
	println('database ${os.base(o.dbc)}: ${db.messages.len} messages, ${db.nodes.len} nodes')
	println('exclude  ${o.exclude.join(', ')}: ${rep.withheld_excluded} frames withheld')
	if o.withhold.len > 0 {
		println('withhold ${o.withhold.map(it.str()).join(', ')}: ${rep.withheld_by_id} frames withheld')
	}
	println('replay   ${rep.kept} frames')
	if rep.unattributed > 0 {
		verb := if o.replay_unattr {
			'replayed'
		} else {
			'withheld (${rep.withheld_unattributed} frames)'
		}
		println('  note: ${rep.unattributed} frames on ${rep.unattributed_ids.len} id(s) have no transmitter in the DBC — ${verb}')
		println('        ${hex_ids(rep.unattributed_ids)}')
	}
	if rep.unknown > 0 {
		println('  note: ${rep.unknown} frames on ${rep.unknown_ids.len} id(s) are not in the DBC at all — replayed')
		println('        ${hex_ids(rep.unknown_ids)}')
	}
	isotp_note := rep.isotp.note()
	if isotp_note != '' {
		println('  note: ${isotp_note}')
	}
	if rep.pgn_matched > 0 {
		println('  note: ${rep.pgn_matched} frames matched a J1939 message by PGN (the DBC spells another source address)')
	}
	if rep.tp_attributed > 0 {
		println('  note: ${rep.tp_attributed} frames of J1939 multi-packet transfers were judged by their announcement (TP.CM); the receiver side of a connection (CTS, acks) is replayed as unknown')
	}
	if rep.pgn_hint > 0 {
		println('  note: ${rep.pgn_hint} of the unknown frames, on ${rep.pgn_hint_ids.len} id(s), share a PGN with a message the DBC defines but')
		println('        cannot decide by it: not declared J1939 (BA_ "VFrameFormat" J1939PG), or declared by several messages')
		println('        with different transmitters — replayed as unknown')
		println('        ${hex_ids(rep.pgn_hint_ids)}')
	}
	// Reported apart from the other notes: a remote frame ASKS for an id rather than sending it,
	// so the DBC's transmitter says nothing about it either way. Never replayed, because this app
	// does not transmit remote frames at all.
	if rep.remote > 0 {
		println('  note: ${rep.remote} remote request(s) in the recording — not replayed; this app does not transmit them')
	}
	fd_n := rep.fd // the plan's own count, the one the GUI states too (#184)
	if fd_n > 0 {
		pct := 100.0 * f64(fd_n) / f64(rep.kept)
		println('  CAN-FD:  ${fd_n} frames (${pct:.1f}%), ${rep.fd_long} with payloads over 8 bytes')
		println('           the destination interface must be CAN-FD capable and up')
	}
	if o.dry_run {
		println('dry run: nothing transmitted')
		return
	}
	if rep.kept == 0 {
		eprintln('restbus: nothing left to replay after the subtraction')
		exit(1)
	}

	mut bus := transport.open(o.iface) or {
		eprintln('restbus: open ${o.iface}: ${err}')
		exit(1)
	}
	defer {
		bus.close()
	}
	println('transmitting on ${o.iface} at ${o.speed}x${if o.loop { ', looping' } else { '' }} — ctrl-C to stop')

	// Over the SOURCE bus's span, not the filtered subset's: removing the SUT's frames must not
	// shorten the loop or move its origin.
	mut p := prep.player(o.speed, o.loop)
	// The plan relabelled every entry to its destination, --iface, so `pump`'s one routing rule
	// ("send each frame to the bus its label names") lands it there.
	mut buses := map[string]transport.Bus{}
	buses[o.iface] = bus
	sent, failed, first_err := pump(mut p, mut buses, 500)
	report_pump(sent, failed, first_err, prep.read_error())
}

// pump is the transmit loop for both paths, and it is a FUNCTION rather than inline code for a
// reason that is not style: under `-prod` a frame holding a pointerful array BY VALUE pays an
// O(len) GC scope pin on EVERY call it makes (docs/known_issues.md, first entry;
// vlang/v#28418). Inline in `main`/`run_multi` this loop shared a frame with the recording and
// the plan — a million-element walk per frame sent, measured at ~9 ms against 1 ns. Here `p` and
// `buses` are `mut` params, so V passes them as pointers and nothing big is held by value.
//
// KEEP IT THAT WAY: do not add a `[]canlog.LogEntry`, an `mf4.Recording` or a `player.MultiPlan`
// local to this function, and do not inline it back into a caller that holds one.
//
// ONE routing rule: every frame goes to the bus its own `iface` label names. Both callers key
// `buses` by destination, the label the plan relabelled every entry to.
// `attempts` differs per path on purpose — see the call sites.
fn pump(mut p player.Player, mut buses map[string]transport.Bus, attempts int) (u64, u64, string) {
	// A StopWatch, NOT time.ticks(): ticks() is whole milliseconds (and GetTickCount, ~15.6 ms,
	// on Windows) off the wall clock. Quantising to 1 ms would defeat the sleep-until-due
	// scheduling entirely — these recordings repeat frames every 0.18 ms — and a wall clock can
	// step under us mid-run, which on a long --loop means a stall or a flood.
	mut sw := time.new_stopwatch()
	p.play(0.0)
	mut sent := u64(0)
	mut failed := u64(0)
	mut first_err := ''
	mut last_report := 0.0
	for {
		now := f64(i64(sw.elapsed())) / 1e6 // ns -> ms, fractional
		for e in p.due(now) {
			mut bus := buses[e.iface] or { continue }
			// The waiting for a full vendor queue is transport.send_waiting_for_room, which
			// also decides that only "still busy" is worth another go — this loop used to
			// catch every retry error and report a disconnected adapter as back-pressure.
			transport.send_waiting_for_room(mut bus, e.frame, attempts, transport.no_cancel) or {
				failed++
				if first_err == '' {
					// One example beats a bare count on a bench. Named by bus only when there
					// is more than one — with a single destination there is nothing to
					// disambiguate, and the label would be the RECORDING's, not the interface
					// the operator typed, which reads as the wrong bus entirely.
					first_err = if buses.len > 1 {
						'${e.iface}: ${err.msg()}'
					} else {
						err.msg()
					}
				}
				continue
			}
			sent++
		}
		if p.finished() {
			break
		}
		// Sleep until the next frame is actually due rather than polling on a chosen tick: a
		// tick quantises every message's recorded period, and these recordings go below 0.2 ms.
		nd := p.next_due_ms() or { break }
		wait := nd - f64(i64(sw.elapsed())) / 1e6
		if wait > 0 {
			// Through the player's own pacing: a plain sleep spins below a millisecond on Windows
			// and rounds up to the quantum above it (#300).
			player.wait_until_ms(mut sw, nd) // the absolute due time, not a re-sampled remainder
		}
		el := f64(i64(sw.elapsed())) / 1e6
		if el - last_report >= 1000.0 {
			last_report = el
			eprint('\r  ${sent} sent, ${p.progress(el) * 100:.0f}%  ')
		}
	}
	return sent, failed, first_err
}

// report_pump is the shared tail: both paths say the same thing and exit the same way. A
// streamed recording's read error ended each pass early, so it fails the run as a send does.
fn report_pump(sent u64, failed u64, first_err string, read_err string) {
	println('\ndone: ${sent} frames sent${if failed > 0 { ', ${failed} failed' } else { '' }}')
	if read_err != '' {
		eprintln('read error, each pass ended there: ${read_err}')
	}
	if failed > 0 {
		eprintln('first failure: ${first_err}')
	}
	if failed > 0 || read_err != '' {
		exit(1)
	}
}

// run_coverage prints how much of the rest bus the databases give (blobly/restbus): each --dbc a
// database a recorded bus may be read through, each --map a bus read through its database.
fn run_coverage(o Opts) {
	mut paths := o.dbcs.clone()
	mut pinned := [][]string{} // a recorded bus and its database's path
	for m in o.maps {
		parts := m.split(',').map(it.trim_space())
		pinned << [parts[0], parts[2]]
		paths << parts[2]
	}
	// each file once, whichever way it was given
	mut place := map[string]int{}
	mut sources := []restbus.Source{}
	for path in paths {
		real := candb.canonical_database_ref(path)
		if real in place {
			continue
		}
		loaded := candb.open_database(path) or {
			eprintln('restbus: ${path}: ${err}')
			exit(1)
		}
		for n in loaded.notes {
			eprintln('restbus: ${n}')
		}
		place[real] = sources.len
		sources << restbus.Source{
			name: path
			db:   loaded.db
		}
	}
	report := restbus.cover_file(o.source, restbus.Options{
		under_test: o.exclude
		sources:    sources
		pins:       pinned.map(restbus.Pin{
			bus:    it[0]
			source: place[candb.canonical_database_ref(it[1])]
		})
		answers:    true
	}) or {
		eprintln('restbus: ${o.source}: ${err}')
		exit(1)
	}
	println(report.lines(o.detail).join('\n'))
}

// run_multi replays several recorded buses at once: one stream, one clock, one open bus per
// destination. See blobly/player/multibus.v for why the buses must not each get their own
// player — a gateway ECU polices the timing BETWEEN them.
// `rec` by REFERENCE, not by value: it may carry the whole recording, and under `-prod` a
// by-value copy in this frame would make every call this function makes cost O(frames) — see
// `pump` and docs/known_issues.md.
fn run_multi(o Opts, rec &replay.Source) {
	mut specs := []player.BusSpec{}
	mut unknown_on := map[string][]string{}
	for m in o.maps {
		parts := m.split(',').map(it.trim_space())
		src := resolve_bus(rec.buses, parts[0]) or {
			eprintln('restbus: --map ${m}: ${err}')
			exit(1)
		}
		db := candb.load_dbc_file(parts[2]) or {
			eprintln('restbus: ${parts[2]}: ${err}')
			exit(1)
		}
		// NOT fatal per bus: the ECU under test need not transmit on every bus it sits on, and
		// vendor databases legitimately declare different node sets. Collected and judged after
		// every mapping is read — a name absent from ONE database says nothing, a name absent
		// from ALL of them is a typo that subtracts nothing anywhere.
		for n in player.check_nodes(db, o.exclude) {
			// The PATH is the identity, not the filename: two mappings may legitimately load
			// `a/CAN01.dbc` and `b/CAN01.dbc`, and collapsing them by basename made a node
			// declared in one but absent from the other look absent everywhere — rejecting a
			// perfectly good multi-bus config.
			unknown_on[n] << os.real_path(parts[2])
		}
		specs << player.BusSpec{
			src:                 src
			dst:                 parts[1]
			db:                  db
			exclude:             o.exclude
			replay_unattributed: o.replay_unattr
			withhold:            o.withhold
		}
	}
	// A node no mapped database has heard of subtracts nothing at all, and the run then replays
	// the ECU under test at itself while looking perfectly healthy.
	//
	// The rule is player.unknown_everywhere, not a copy of it here: the GUI reached a DIFFERENT
	// verdict on the same configuration for as long as each front end carried its own version.
	mut group_dbs := []candb.Database{}
	for sp in specs {
		group_dbs << sp.db
	}
	nowhere := player.unknown_everywhere(group_dbs, o.exclude)
	if nowhere.len > 0 {
		eprintln('restbus: no mapped database declares the node(s): ${nowhere.join(', ')}')
		exit(1)
	}
	for n, dbcs in unknown_on {
		if n !in nowhere {
			shown := dbcs.map(os.base(it))
			eprintln('restbus: note: ${n} is not declared by ${shown.join(', ')} — it transmits nothing there')
		}
	}
	if o.exclude.len == 0 && !o.dry_run {
		eprintln('restbus: warning: --exclude not given, so the ECU under test will be replayed at itself')
	}
	// Refused rather than warned about: either conflict produces a run that looks like it worked.
	clashes := player.conflicts(specs)
	if clashes.len > 0 {
		for c in clashes {
			eprintln('restbus: ${c}')
		}
		exit(1)
	}

	mut plan := rec.prepare(specs) or {
		eprintln('restbus: ${o.source}: ${err}')
		exit(1)
	}
	defer {
		plan.close()
	}
	mut name_of := map[string]string{}
	for b in rec.buses {
		name_of[b.iface] = if b.name != '' { b.name } else { b.iface }
	}
	println('source   ${o.source}')
	println('exclude  ${o.exclude.join(', ')}')
	if o.withhold.len > 0 {
		println('withhold ${o.withhold.map(it.str()).join(', ')}')
	}
	println('bus            interface        recorded  withheld    replay  notes')
	mut total := 0
	for b in plan.buses {
		r := b.report
		mut notes := []string{}
		withheld := r.withheld()
		if b.source == 0 {
			notes << 'NO FRAMES — check the mapping'
		} else if r.kept == 0 {
			// Name the actual cause. "belongs to the excluded node" is only true when the
			// exclusion is what emptied it; --drop-unattributed and an empty --exclude reach
			// the same zero by different routes, and a wrong diagnosis sends someone hunting
			// the wrong config.
			mut why := []string{}
			if r.withheld_excluded > 0 {
				why << 'excluded node(s)'
			}
			if r.withheld_unattributed > 0 {
				why << 'unattributed (--drop-unattributed)'
			}
			if r.remote > 0 {
				why << 'remote requests (never replayed)'
			}
			if r.withheld_by_id > 0 {
				why << '--withhold'
			}
			notes << if why.len > 0 {
				'silent: all frames withheld by ${why.join(' + ')}'
			} else {
				'silent'
			}
		}
		if r.withheld_unattributed > 0 {
			notes << '${r.withheld_unattributed} withheld as unattributed'
		}
		if r.remote > 0 {
			notes << '${r.remote} remote request(s) not replayed'
		}
		if r.withheld_by_id > 0 {
			notes << r.withheld_note()
		}
		if r.unknown > 0 {
			notes << '${r.unknown} frames on ${r.unknown_ids.len} id(s) not in the DBC'
		}
		if r.pgn_matched > 0 {
			notes << '${r.pgn_matched} matched by J1939 PGN'
		}
		if r.pgn_hint > 0 {
			notes << '${r.pgn_hint} unknown share a PGN the DBC defines but cannot decide by'
		}
		if r.tp_attributed > 0 {
			notes << '${r.tp_attributed} TP frames judged by their announcement'
		}
		if r.unattributed > 0 && r.withheld_unattributed == 0 {
			notes << '${r.unattributed} unattributed, replayed'
		}
		nm := name_of[b.src] or { b.src }
		println('${nm:-14} ${b.dst:-16} ${b.source:9} ${withheld:9} ${r.kept:9}  ${notes.join('; ')}')
		total += r.kept
	}
	for b in plan.buses {
		n := b.report.isotp.note()
		if n != '' {
			println('  note: ${name_of[b.src] or { b.src }}: ${n}')
		}
	}
	span := plan.end_s - plan.t0_s
	println('replay   ${total} frames over ${span:.2f}s across ${plan.buses.len} bus(es)')
	// PER DESTINATION, from the plan's own count: a total over every bus told the operator that
	// every destination must be FD-capable when only the FD bus's needs to be (#184).
	for b in plan.buses {
		if b.report.fd > 0 {
			println('  CAN-FD:  ${b.report.fd} frames onto ${b.dst} — that interface must be FD-capable and up')
		}
	}
	if o.dry_run {
		println('dry run: nothing transmitted')
		return
	}
	if total == 0 {
		eprintln('restbus: nothing left to replay after the subtraction')
		exit(1)
	}

	// One open bus per DESTINATION. Entries were relabelled to their destination by build_multi,
	// so this loop is a map lookup and knows nothing about the mapping.
	mut buses := map[string]transport.Bus{}
	for sp in specs {
		if sp.dst in buses {
			continue
		}
		buses[sp.dst] = transport.open(sp.dst) or {
			eprintln('restbus: open ${sp.dst}: ${err}')
			exit(1)
		}
	}
	defer {
		for _, mut b in buses {
			b.close()
		}
	}
	dsts := specs.map(it.dst).join(', ')
	println('transmitting on ${dsts} at ${o.speed}x${if o.loop { ', looping' } else { '' }} — ctrl-C to stop')

	mut p := plan.player(o.speed, o.loop)
	// `buses` is keyed by destination and build_multi relabelled every entry to its destination,
	// so `pump`'s one routing rule lands each frame on the right wire.
	//
	// The retry budget is SHORT here, where the single-bus path uses 500, because this loop
	// serves EVERY destination. A five-hundred millisecond wait for one full queue held back
	// the due frames of buses that had room — including, on a gateway capture, the other side
	// of the exchange being measured. A few milliseconds absorbs an ordinary burst; a
	// destination that stays full is a bus that cannot keep up, and saying so beats stalling
	// its neighbours. (Applying the wait to one path and not the other dropped a frame per full
	// queue on a saturated destination, which is why both paths share `pump` at all.)
	sent, failed, first_err := pump(mut p, mut buses, 5)
	report_pump(sent, failed, first_err, plan.read_error())
}

// resolve_bus asks blobly/player, which owns the rule — see the note there on why this is not
// a front-end concern.
fn resolve_bus(buses []mf4.BusInfo, want string) !string {
	mut names := []player.BusName{}
	mut labels := []string{}
	for b in buses {
		names << player.BusName{
			iface: b.iface
			name:  b.name
		}
		labels << b.iface
	}
	return player.resolve_bus(names, labels, want)
}

// The ids arrive already formatted, and the format carries the WIDTH — three hex digits standard,
// eight extended, as a trace prints them. This only decides how many to show (codex round 2 on
// #210 moved the formatting into the module, where the id's identity is still known).
fn hex_ids(ids []string) string {
	mut s := []string{}
	for i, id in ids {
		if i == 12 {
			s << '… (${ids.len - 12} more)'
			break
		}
		s << id
	}
	return s.join(' ')
}

// run_create writes the project of a rest bus: one bus per --dbc and per --map.
fn run_create(o Opts) {
	mut buses := o.buses.clone()
	for r in o.recorded {
		name, bus := r.split_once('=') or {
			eprintln('restbus: --recorded takes <bus>=<recorded bus> — got "${r}"')
			exit(2)
		}
		at := restbus.bus_named(buses, name.trim_space()) or {
			eprintln('restbus: --recorded ${r}: ${err.msg()}')
			exit(2)
		}
		buses[at].recorded = bus.trim_space()
	}
	plan := restbus.Plan{
		name:        o.name
		under_test:  o.exclude
		buses:       buses
		recording:   o.source
		diagnostics: !o.no_diag
	}
	c := restbus.create_file(o.create, plan, o.force) or {
		eprintln('restbus: ${err}')
		exit(1)
	}
	println('wrote ${o.create}')
	for n in c.notes {
		println('  ${n}')
	}
}

fn parse_args() !Opts {
	mut source := ''
	mut bus := ''
	mut dbc := ''
	mut iface := ''
	mut exclude := []string{}
	mut withhold := []player.IdRange{}
	mut speed := 1.0
	mut loop := false
	mut list := false
	mut dry := false
	mut replay_unattr := true
	mut maps := []string{}
	mut coverage := false
	mut detail := false
	mut dbcs := []string{}
	mut create := ''
	mut buses := []restbus.BusPlan{}
	mut name := ''
	mut force := false
	mut recorded := []string{}
	mut no_diag := false
	mut i := 1
	for i < os.args.len {
		a := os.args[i]
		match a {
			'--list' {
				list = true
			}
			'--dry-run' {
				dry = true
			}
			'--loop' {
				loop = true
			}
			'--drop-unattributed' {
				replay_unattr = false
			}
			'--coverage' {
				coverage = true
			}
			'--detail' {
				detail = true
			}
			'--force' {
				force = true
			}
			'--no-diagnostics' {
				no_diag = true
			}
			else {
				if i + 1 >= os.args.len {
					return error('${a} needs a value')
				}
				v := os.args[i + 1]
				match a {
					'--source' { source = v }
					'--bus' { bus = v }
					'--dbc' {
						dbc = v
						dbcs << v
						buses << restbus.BusPlan{
							databases: [v]
						}
					}
					'--iface' { iface = v }
					'--exclude' { exclude << v.split(',').map(it.trim_space()).filter(it != '') }
					'--withhold' {
						withhold << player.parse_id_ranges(v.split(',').filter(it.trim_space() != '')) or {
							return error('--withhold: ${err.msg()}')
						}
					}
					'--speed' { speed = v.f64() }
					'--map' {
						maps << v
						parts := v.split(',').map(it.trim_space())
						if parts.len == 3 {
							buses << restbus.BusPlan{
								name:      parts[0]
								iface:     parts[1]
								databases: [parts[2]]
							}
						}
					}
					'--create' { create = v }
					'--name' { name = v }
					'--recorded' { recorded << v }
					else { return error('unknown argument ${a}') }
				}

				i++
			}
		}

		i++
	}
	if create != '' {
		for m in maps {
			if m.split(',').len != 3 {
				return error('--map takes <name>,<interface>,<dbc> — got "${m}"')
			}
		}
		if list || dry || loop || !replay_unattr || bus != '' || iface != '' || speed != 1.0
			|| coverage || detail || withhold.len > 0 {
			return error('--create takes --exclude, --dbc, --map, --name, --force, --source, --recorded and --no-diagnostics only')
		}
		return Opts{
			create:   create
			name:     name
			force:    force
			exclude:  exclude
			buses:    buses
			source:   source
			recorded: recorded
			no_diag:  no_diag
		}
	}
	if withhold.len > 0 && (coverage || list) {
		return error('--withhold goes with a replay (--bus or --map, or --dry-run)')
	}
	if name != '' || force || recorded.len > 0 || no_diag {
		return error('--name, --force, --recorded and --no-diagnostics go with --create')
	}
	if source == '' {
		return error('--source is required')
	}
	if coverage {
		for m in maps {
			if m.split(',').len != 3 {
				return error('--map takes <recorded bus>,<interface>,<dbc> — got "${m}"')
			}
		}
		if exclude.len == 0 {
			return error('--coverage needs --exclude: the node that is the ECU under test')
		}
		if dbcs.len + maps.len == 0 {
			return error('--coverage needs a database: --dbc, once per bus')
		}
		if list || dry || loop || !replay_unattr || bus != '' || iface != '' || speed != 1.0 {
			return error('--coverage takes --source, --exclude, --dbc, --map and --detail only')
		}
		return Opts{
			source:   source
			exclude:  exclude
			maps:     maps
			coverage: true
			detail:   detail
			dbcs:     dbcs
		}
	}
	if !list && maps.len > 0 {
		if bus != '' || dbc != '' || iface != '' {
			return error('--map cannot be combined with --bus/--dbc/--iface; give one --map per bus')
		}
		for m in maps {
			if m.split(',').len != 3 {
				return error('--map takes <recorded bus>,<interface>,<dbc> — got "${m}"')
			}
		}
	}
	if !list && maps.len == 0 {
		if bus == '' {
			return error('--bus is required (or --list to see them)')
		}
		if dbc == '' {
			return error('--dbc is required: the subtraction needs a database to name senders')
		}
		if !dry && iface == '' {
			return error('--iface is required (or --dry-run)')
		}
		if exclude.len == 0 && !dry {
			eprintln('restbus: warning: --exclude not given, so the ECU under test will be replayed at itself')
		}
	}
	if speed <= 0 {
		return error('--speed must be > 0')
	}
	return Opts{
		source:        source
		bus:           bus
		dbc:           dbc
		iface:         iface
		exclude:       exclude
		withhold:      withhold
		speed:         speed
		loop:          loop
		list:          list
		dry_run:       dry
		replay_unattr: replay_unattr
		maps:          maps
	}
}

module main

import blobly.telem
import vgui

const lane_palette = [
	[u8(66), 135, 245],
	[u8(76), 175, 80],
	[u8(245), 166, 35],
	[u8(233), 80, 80],
	[u8(155), 100, 210],
	[u8(0), 172, 193],
	[u8(233), 110, 170],
	[u8(140), 160, 60],
]

fn draw_tchart(mut app App, trecs []TRec) {
	vis, op := vgui.begin_closable('Trace Chart', app.show_tchart)
	app.show_tchart = op
	if !vis {
		vgui.end()
		return
	}
	// One ECU's flight recorder: which (the selector every tool panel has), which cores, and the
	// controls on one line. Record arms the target's ring (op_arm), Stop freezes it (op_stop), Dump
	// reads the frozen buffer out over ISO-TP into the swimlane.
	app.mu.lock()
	dumping := app.trace_busy
	app.mu.unlock()
	targets := app.trace_targets()
	// held while a dump is in flight: its replies are routed by the target it addresses, which is
	// kept even should it leave the list (its row retired mid-dump)
	tgt, key := draw_tool_target('##trace_target', targets, app.trace_sel_key, none_described('a trace recorder'),
		if dumping { app.trace_tgt } else { ToolTarget{} })
	app.trace_sel_key = key
	// trace_tgt is written only on this thread: read without the lock
	moved := tgt.key != app.trace_tgt.key
	// Snapshot the worker-shared state under the mutex (trace_dump_worker and rx_loop write it),
	// and publish the target rx_loop routes replies by.
	app.mu.lock()
	if moved {
		// another node: its recorder's state is its own; the last one's is kept for its return
		if app.trace_tgt.key != '' {
			app.trace_kept[app.trace_tgt.key] = TraceKept{
				core:      app.trace_core
				recording: app.trace_recording
				status:    app.trace_status
				freeze:    app.trace_freeze
			}
		}
		k := app.trace_kept[tgt.key] or { TraceKept{} }
		app.trace_core = k.core
		app.trace_recording = k.recording
		app.trace_status = k.status
		app.trace_freeze = k.freeze
	}
	app.trace_tgt = tgt
	if app.trace_check_due {
		app.recheck_trace_locked()
	}
	busy := app.trace_busy
	recording := app.trace_recording
	status := app.trace_status
	freeze := app.trace_freeze
	ident := app.trace_ident
	ident_have := app.trace_ident_have
	ident_asked := app.trace_ident_asked
	ident_of := app.trace_ident_of
	check := app.trace_check
	app.mu.unlock()
	// the records drawn below and the target they were read from, snapshotted together this frame
	dumped := app.snap_dumped
	app.trace_man = dumped.man
	if tgt.iface != '' {
		if tgt.cores.len > 1 {
			mut names := ['all cores']
			names << tgt.cores.map('core ${it}')
			mut ci := tgt.cores.index(app.trace_core) + 1
			if recording || busy {
				// held while armed or dumping: Stop and the read-out go to the core(s) armed
				vgui.align_text_to_frame_padding()
				vgui.text_dim(names[ci])
			} else {
				vgui.set_next_item_width(vgui.text_w('all cores') + 40 * app.prefs.ui_scale)
				ci = vgui.combo('##trace_core', names, ci)
				app.trace_core = if ci <= 0 { -1 } else { tgt.cores[ci - 1] }
			}
			vgui.same_line()
		}
		if busy {
			vgui.text_dim('dumping…')
		} else {
			// dimmed while stopped, as the Diagnostics panel's: the commands go out on a channel
			// of the run, and a press says so rather than doing nothing
			if app.diag_button(if recording { 'Stop##trace' } else { 'Record##trace' }) {
				if !app.running {
					app.set_trace_state(recording, 'Start the project first: the commands go out on its channel')
				} else if recording {
					app.send_trace_cmd(telem.op_stop)
					app.set_trace_state(false, 'recording stopped (frozen)')
				} else if app.send_trace_cmd(telem.op_arm) {
					app.set_trace_state(true, 'recording…')
				}
			}
			vgui.same_line()
			if app.diag_button('Dump##trace') {
				if !app.running {
					app.set_trace_status('Start the project first: the dump is read on its channel')
				} else {
					app.reserve_tool_reader()
					spawn trace_dump_worker(app, tgt, tgt.core_mask(app.trace_core))
				}
			}
		}
		line := [status, if freeze != '' { 'target reports: ${freeze}' } else { '' }].filter(it != '').join(' · ')
		if line != '' {
			vgui.same_line()
			vgui.text_dim(line)
		}
		vgui.same_line()
		vgui.help_marker('A blobly_emb node built with [trace] in its ecu.toml keeps a flight recorder per core: thread switches, ISRs and, at level "all", every function-block handler run, stamped in microseconds. The target is one such node: every node of the system model (system.toml beside the project) whose ecu.toml declares [trace], on the channel named after the bus its frames are on, at the ids its generated manifest (gen/trace-manifest.csv beside the ecu.toml) states, else the channel\'s own `manifest:` of it, else the ecu.toml\'s; a channel\'s own `manifest:` for a node the model does not describe; and on a channel the model does not describe, whichever node answers the default ids. The manifest also names the lanes; without one they are numbered. On a node with several cores the commands go to every core, or the one chosen; a target keeps its core and whether it was armed while another is shown. Record clears the ring and lets it run (it runs from boot anyway). Stop freezes it; the board keeps running. Dump reads the frozen window out over ISO-TP and draws it below: one lane per core and thread plus ISRs, handler runs as bars inside their thread; the idle lane is derived, the gaps between thread runs. Dump first asks the image which manifest it was generated with and says so when the manifest is another build\'s, and lists the ids the dump records that the manifest does not name: a manifest is a build artifact, and an older one names lanes by the old numbering. A node without [trace] does not answer, and Dump times out. In the chart: drag pans, scroll zooms, a double click fits; A/B keys or dragging place the markers (they snap to edges; Alt places freely); M over a bar measures it.')
	}
	// Whether the lanes below are named from THIS image's manifest: the image's own answer to
	// op_ident, then what the dump's records contradict. A stale manifest fails nowhere else —
	// it names the ids it knows (some wrongly, where ids were reassigned) and numbers the rest.
	// Said only when it is news: a manifest the image confirms goes without a line.
	// said under the target it was asked of only
	asked_here := ident_of.key == tgt.key
	if ident_have && asked_here {
		if !ident_of.named {
			vgui.text_dim_wrapped(telem.image_ident_text(ident))
		} else {
			match ident_of.man.judge_ident(ident) {
				.same {}
				.different {
					vgui.text_colored_wrapped(230, 120, 120, '${ident_of.node}: ${ident_of.man.ident_text(ident)}')
				}
				.unreported, .unstamped {
					vgui.text_dim_wrapped('${ident_of.node}: ${ident_of.man.ident_text(ident)}')
				}
			}
		}
	} else if ident_asked && !busy && asked_here {
		vgui.text_dim(telem.ident_unanswered)
	}
	for n in check.notes(&app.trace_man) {
		vgui.text_colored_wrapped(230, 170, 70, n)
	}
	labels, bars, links, span := build_swimlane(app, trecs)
	if bars.len > 0 {
		// a new dump: the whole span in view, the A/B markers at its quarters — fitted once the
		// plot has drawn, since one clipped away (scrolled out of view) applies no refit
		refit := app.swim_gen != app.snap_dump_gen
		if refit {
			app.cursor_a = f64(span) * 0.25
			app.cursor_b = f64(span) * 0.75
		}
		vgui.text_dim('${dumped.label} · ${trecs.len} records · ${labels.len} lanes')
		if vgui.swimlane('##swim', labels, bars, links, span, &app.cursor_a, &app.cursor_b, refit) {
			app.swim_gen = app.snap_dump_gen
		}
		d := if app.cursor_b > app.cursor_a {
			app.cursor_b - app.cursor_a
		} else {
			app.cursor_a - app.cursor_b
		}
		vgui.text('A ${app.cursor_a:.0f} us    B ${app.cursor_b:.0f} us    Δ ${d:.0f} us (${d / 1000:.3f} ms)')
		vgui.same_line()
		if vgui.button('Reset markers') { // re-seat A/B to 1/4 and 3/4 of the view
			app.cursor_a = f64(span) * 0.25
			app.cursor_b = f64(span) * 0.75
		}
	} else {
		vgui.text_dim('no dump yet: Dump reads the recorder out into lanes here')
	}
	vgui.end()
}

// recheck_trace_locked reads the dump on screen against the manifest of the target it was read
// from (telem.check_dump), once a dump lands. Caller holds app.mu.
fn (mut app App) recheck_trace_locked() {
	app.trace_check_due = false
	if !app.trace_dumped.named || app.trecs.len == 0 {
		app.trace_check = telem.DumpCheck{}
		return
	}
	mut by_core := map[int][]telem.BlockRecord{}
	for tr in app.trecs {
		by_core[tr.core] << telem.BlockRecord{
			abs_us: tr.abs_us
			rec:    tr.rec
		}
	}
	mut blocks := []telem.Block{}
	for core, recs in by_core {
		blocks << telem.Block{
			core:    core
			records: recs
		}
	}
	app.trace_check = app.trace_dumped.man.check_dump(blocks)
}

// A real thread interval, for the idle complement below.
struct Span {
	s u64
	e u64
}

// synthesize_idle appends DERIVED idle bars (THREAD id 0) covering the gaps where no real thread
// ran — per core, bounded by that core's captured window. The wire carries only real events (the
// exec-hook targets emit nothing when nothing runs), so idle is the complement, computed here in
// the viewer where it can be seen and measured. Cores that already stream REAL idle records (the
// multicore host path) are left alone. Long gaps chunk at the u16 cpu_us ceiling.
fn synthesize_idle(recs []TRec) []TRec {
	mut out := recs.clone()
	mut cores := []int{}
	for tr in recs {
		if tr.core !in cores {
			cores << tr.core
		}
	}
	for core in cores {
		mut spans := []Span{}
		mut lo := u64(0)
		mut hi := u64(0)
		mut first := true
		mut has_real_idle := false
		for tr in recs {
			if tr.core != core {
				continue
			}
			s0 := tr.abs_us
			e0 := s0 + u64(tr.rec.cpu_us)
			if first || s0 < lo {
				lo = s0
			}
			if first || e0 > hi {
				hi = e0
			}
			first = false
			if tr.rec.kind() == telem.kind_thread {
				if tr.rec.id() == 0 {
					has_real_idle = true
				} else {
					spans << Span{s0, e0}
				}
			}
		}
		if first || has_real_idle || spans.len == 0 {
			continue // nothing captured, or the target already reports idle itself
		}
		spans.sort(a.s < b.s)
		// Gaps below ~20 us are context-switch/kernel/hook overhead between back-to-back slices —
		// a READY thread is usually waiting through them, so painting them "idle" lies at high
		// zoom (idle can't run while someone is ready). Only real gaps become idle bars.
		min_gap := u64(20)
		mut cur := lo
		for sp in spans {
			if sp.s > cur && sp.s - cur >= min_gap {
				out << idle_recs(core, cur, sp.s - cur)
			}
			if sp.e > cur {
				cur = sp.e
			}
		}
		if hi > cur && hi - cur >= min_gap {
			out << idle_recs(core, cur, hi - cur)
		}
	}
	return out
}

// idle_recs emits one derived idle interval as TRec(s), chunked so each fits Record's u16 cpu_us.
fn idle_recs(core int, start u64, dur u64) []TRec {
	mut out := []TRec{}
	mut s0 := start
	mut left := dur
	for left > 0 {
		chunk := if left > 0xFFFF { u64(0xFFFF) } else { left }
		out << TRec{
			ch:     0
			core:   core
			abs_us: s0
			rec:    telem.Record{
				entity_id: u16(telem.kind_thread) << 14 // THREAD id 0 = idle
				info:      telem.reason_block           // idle can't be "preempted" — no hatch
				cpu_us:    u16(chunk)
			}
		}
		s0 += chunk
		left -= chunk
	}
	return out
}

// build_swimlane turns decoded records into swimlane lanes + bars. A dumped stream mixes entity
// kinds, each an interval [start, start+cpu): FB (handler) runs, THREAD runs, and ISR runs each
// get a duration bar on their own lane; CONTROL records (block headers / epochs) are framing and
// were stripped by the dump worker. Lanes are grouped FB → threads → interrupts, by core.
// handler_core / thread_core resolve the core of a manifest id (-1 = unknown / no manifest).
fn handler_core(app &App, id u16) int {
	if h := app.trace_man.lookup(id) {
		return h.core
	}
	return -1
}

// fb_label prefixes the handler name with its core (c0/c1…) so a lane shows which
// core it belongs to.
fn fb_label(app &App, id u16) string {
	c := handler_core(app, id)
	base := app.trace_man.label(id)
	return if c >= 0 { 'c${c}  ${base}' } else { base }
}

// split_lane_key splits a '<core>:<id>' thread/isr lane key back into its parts.
fn split_lane_key(k string) (int, u16) {
	parts := k.split(':')
	if parts.len != 2 {
		return 0, 0
	}
	return parts[0].int(), u16(parts[1].int())
}

// thread_core_label labels a THREAD lane, prefixed with its (block) core. id 0 is idle (no
// manifest row); a real thread resolves its name from the manifest, else "thread N".
fn thread_core_label(app &App, core int, id u16) string {
	base := if id == 0 { 'idle' } else { app.trace_man.thread_label(core, id) }
	if id != 0 {
		if t := app.trace_man.by_tid[telem.tkey(core, id)] {
			if t.prio >= 0 {
				return 'c${core}  ${base} p${t.prio}'
			}
		}
	}
	return 'c${core}  ${base}'
}

// ThreadLane is a THREAD lane's key with what its place is decided by: its id, and its RTOS
// priority from the manifest, -1 where the manifest gives none.
struct ThreadLane {
	key  string
	id   u16
	prio int
}

// thread_lane_order puts known priorities first, ascending (p0 on top), each priority by id, then
// unknowns by id.
fn thread_lane_order(a &ThreadLane, b &ThreadLane) int {
	if a.prio >= 0 && b.prio >= 0 && a.prio != b.prio {
		return if a.prio < b.prio { -1 } else { 1 }
	}
	if a.prio >= 0 && b.prio < 0 {
		return -1
	}
	if b.prio >= 0 && a.prio < 0 {
		return 1
	}
	return if a.id < b.id {
		-1
	} else {
		if a.id > b.id { 1 } else { 0 }
	}
}

fn build_swimlane(app &App, trecs []TRec) ([]string, []vgui.Bar, []vgui.Link, f32) {
	if trecs.len == 0 {
		return []string{}, []vgui.Bar{}, []vgui.Link{}, f32(1)
	}
	// distinct lanes, first-seen. FB handler ids are globally unique; THREAD and ISR lanes are
	// keyed by (block core, id) — via TRec.core from the block header — so each core's idle (id 0,
	// shared across cores) and per-core ISR vectors get their own lane rather than merging.
	// lanes are laid out in a STABLE order (not first-seen-in-capture, which shuffles every
	// dump): handlers by manifest id, threads by RTOS priority (p0 at the top — the hierarchy
	// preemption is read against), unknown-prio threads after, by id.
	mut hids := []u16{}
	mut sh := map[u16]bool{}
	mut tkeys := []string{} // '<core>:<id>' for THREAD (incl. idle id 0)
	mut tseen := map[string]bool{}
	mut ikeys := []string{} // '<core>:<id>' for ISR
	mut iseen := map[string]bool{}
	for tr in trecs {
		r := tr.rec
		if r.kind() == telem.kind_fb {
			if r.id() !in sh {
				sh[r.id()] = true
				hids << r.id()
			}
		} else if r.kind() == telem.kind_thread {
			k := '${tr.core}:${r.id()}'
			if k !in tseen {
				tseen[k] = true
				tkeys << k
			}
		} else if r.kind() == telem.kind_isr {
			k := '${tr.core}:${r.id()}'
			if k !in iseen {
				iseen[k] = true
				ikeys << k
			}
		}
	}
	hids.sort()
	mut tlanes := []ThreadLane{cap: tkeys.len}
	for k in tkeys {
		core, id := split_lane_key(k)
		prio := if t := app.trace_man.by_tid[telem.tkey(core, id)] { t.prio } else { -1 }
		tlanes << ThreadLane{k, id, prio}
	}
	tlanes.sort_with_compare(thread_lane_order)
	tkeys = tlanes.map(it.key)
	ikeys.sort()
	// lay lanes out grouped by core: FB (handler) lanes first (by core), then a separator + thread
	// lanes (by core; real threads before idle within a core), then a separator + ISR lanes. So
	// each core's fb / thread / interrupt traces are visually grouped and split.
	mut lane_of := map[string]int{}
	mut labels := []string{}
	for core in 0 .. 16 {
		for id in hids {
			if handler_core(app, id) == core && 'h${id}' !in lane_of {
				lane_of['h${id}'] = labels.len
				labels << fb_label(app, id)
			}
		}
	}
	for id in hids { // unknown-core handlers (no manifest) last
		if 'h${id}' !in lane_of {
			lane_of['h${id}'] = labels.len
			labels << fb_label(app, id)
		}
	}
	if tkeys.len > 0 {
		labels << '──  threads  ──' // separator lane (no bars)
		for pass in 0 .. 2 { // pass 0 = real threads, pass 1 = idle (id 0) — idle at each core's foot
			for core in 0 .. 16 {
				for k in tkeys {
					kc, kid := split_lane_key(k)
					idle := kid == 0
					if kc == core && ((pass == 0 && !idle) || (pass == 1 && idle))
						&& 't${k}' !in lane_of {
						lane_of['t${k}'] = labels.len
						labels << thread_core_label(app, kc, kid)
					}
				}
			}
		}
		for k in tkeys { // cores outside 0..16 (garbage/unexpected header) — never drop a lane
			if 't${k}' !in lane_of {
				kc, kid := split_lane_key(k)
				lane_of['t${k}'] = labels.len
				labels << thread_core_label(app, kc, kid)
			}
		}
	}
	if ikeys.len > 0 {
		labels << '──  interrupts  ──' // separator lane (no bars)
		for core in 0 .. 16 {
			for k in ikeys {
				kc, kid := split_lane_key(k)
				if kc == core && 'i${k}' !in lane_of {
					lane_of['i${k}'] = labels.len
					labels << 'c${kc}  isr ${kid}'
				}
			}
		}
		for k in ikeys { // cores outside 0..16 — same catch-all as threads
			if 'i${k}' !in lane_of {
				kc, kid := split_lane_key(k)
				lane_of['i${k}'] = labels.len
				labels << 'c${kc}  isr ${kid}'
			}
		}
	}
	// time span over every interval record (abs_us folds epoch re-anchors; every kind has width).
	// Work in u64 and subtract tmin BEFORE the f32 cast: absolute µs can exceed f32's 24-bit
	// precision (~16.7 s) on a long capture, but the relative offsets are small and f32-exact.
	mut tmin := u64(0xffff_ffff_ffff_ffff)
	mut tmax := u64(0)
	for tr in trecs {
		s := tr.abs_us
		e := s + u64(tr.rec.cpu_us)
		if s < tmin {
			tmin = s
		}
		if e > tmax {
			tmax = e
		}
	}
	// TIME-BASE RECONSTRUCTION. A thread record's cpu_us is ISR-SUBTRACTED duration, but bar
	// positions are wall time — drawn as [start, start+cpu] a slice ends BEFORE reality and
	// overlaps ISR bars. Re-add the overlapping ISR durations to get the wall extent, then chop
	// the slice around the ISR spans: what remains is where the thread's code actually ran.
	// FB bars clip to these chunks (an FB record's duration IS wall — the Loom hook brackets by
	// clock), so neither a thread nor its FB can ever overlap an ISR again.
	mut isr_spans := map[int][]Span{}
	for tr in trecs {
		if tr.rec.kind() == telem.kind_isr {
			isr_spans[tr.core] << Span{tr.abs_us, tr.abs_us + u64(tr.rec.cpu_us)}
		}
	}
	for c, _ in isr_spans {
		isr_spans[c].sort(a.s < b.s)
	}
	mut tsl_key := []string{} // '<core>:<tid>' per thread slice
	mut tsl_core := []int{}
	mut tsl_id := []u16{}
	mut tsl_s := []u64{} // wall start
	mut tsl_e := []u64{} // wall END (ISR-extended)
	mut tsl_pre := []bool{} // ended by preemption
	mut tsl_chunks := [][]Span{} // run chunks: [s..e] minus ISR spans
	for tr in trecs {
		if tr.rec.kind() != telem.kind_thread || tr.rec.id() == 0 {
			continue
		}
		s0 := tr.abs_us
		mut e0 := s0 + u64(tr.rec.cpu_us)
		spans := isr_spans[tr.core] or { []Span{} }
		for isp in spans {
			if isp.s >= s0 && isp.s < e0 {
				e0 += isp.e - isp.s // an ISR inside the slice: the wall end moves right
			}
		}
		mut chunks := []Span{}
		mut cur := s0
		for isp in spans {
			if isp.e <= cur || isp.s >= e0 {
				continue
			}
			if isp.s > cur {
				chunks << Span{cur, isp.s}
			}
			if isp.e > cur {
				cur = isp.e
			}
		}
		if e0 > cur {
			chunks << Span{cur, e0}
		}
		tsl_key << '${tr.core}:${tr.rec.id()}'
		tsl_core << tr.core
		tsl_id << tr.rec.id()
		tsl_s << s0
		tsl_e << e0
		tsl_pre << (tr.rec.reason() == telem.reason_preempt)
		tsl_chunks << chunks
	}
	mut tslices := map[string][]Span{}
	for i, k in tsl_key {
		for ch in tsl_chunks[i] {
			tslices[k] << ch
		}
	}
	mut tid_of := map[string]u16{}
	for t in app.trace_man.threads {
		tid_of[t.name] = t.id
	}
	if tmin > tmax { // no interval records — nothing to draw
		return labels, []vgui.Bar{}, []vgui.Link{}, f32(1)
	}
	span := if tmax > tmin { f32(tmax - tmin) } else { f32(1) }
	mut bars := []vgui.Bar{cap: trecs.len}
	for tr in trecs {
		r := tr.rec
		mut key := ''
		if r.kind() == telem.kind_fb {
			key = 'h${r.id()}'
		} else if r.kind() == telem.kind_thread {
			if r.id() != 0 {
				continue // real thread slices are drawn from the reconstructed chunks below
			}
			key = 't${tr.core}:${r.id()}'
		} else if r.kind() == telem.kind_isr {
			key = 'i${tr.core}:${r.id()}'
		} else {
			continue // CONTROL framing — no bar
		}
		li := lane_of[key]
		// colour by (block) core so cores are visually distinct.
		c := lane_palette[tr.core % lane_palette.len]
		// FB warn = overran/saturated (a deadline concept — belongs to the handler). The preempt
		// hatch is THREAD-ONLY: preemption happens to threads, never to functions — the FB lane
		// shows execution chunks and the thread lane below carries the scheduling story.
		warn := if r.kind() == telem.kind_fb
			&& (r.flags() & (telem.flag_overran | telem.flag_saturated)) != 0 {
			1
		} else {
			0
		}
		preempted := if r.kind() == telem.kind_thread && r.reason() == telem.reason_preempt {
			1
		} else {
			0
		}
		if r.kind() == telem.kind_fb {
			s0 := tr.abs_us
			e0 := s0 + u64(r.cpu_us)
			mut hrow_thread := ''
			if h := app.trace_man.by_id[r.id()] {
				hrow_thread = h.thread
			}
			tid := tid_of[hrow_thread] or { u16(0) }
			if tid != 0 {
				spans := tslices['${tr.core}:${tid}'] or { []Span{} }
				mut chunks := []Span{}
				for sp in spans {
					cs := if sp.s > s0 { sp.s } else { s0 }
					ce := if sp.e < e0 { sp.e } else { e0 }
					if ce > cs {
						chunks << Span{cs, ce}
					}
				}
				if chunks.len > 0 {
					for ck in chunks {
						bars << vgui.Bar{
							t0:        f32(ck.s - tmin)
							dur:       f32(ck.e - ck.s)
							lane:      i32(li)
							color:     vgui.rgba(c[0], c[1], c[2], 235)
							warn:      i32(warn)
							preempted: 0 // functions don't get preempted — threads do (see the thread lane)
						}
					}
					continue
				}
			}
		}
		bars << vgui.Bar{
			t0:        f32(tr.abs_us - tmin) // relative µs (f32-exact even for long captures)
			dur:       f32(r.cpu_us)
			lane:      i32(li)
			color:     vgui.rgba(c[0], c[1], c[2], 235)
			warn:      i32(warn)
			preempted: i32(preempted)
		}
	}
	// thread execution chunks (ISR-chopped, wall-consistent), the torn edge on the LAST chunk of
	// a preempted slice, and a thin dim READY bar from the cut to the thread's next slice — the
	// whole preempted wait is visible, not just the cut instant.
	for i, k in tsl_key {
		li := lane_of['t${k}']
		c := lane_palette[tsl_core[i] % lane_palette.len]
		nch := tsl_chunks[i].len
		for j, ch in tsl_chunks[i] {
			bars << vgui.Bar{
				t0:        f32(ch.s - tmin)
				dur:       f32(ch.e - ch.s)
				lane:      i32(li)
				color:     vgui.rgba(c[0], c[1], c[2], 235)
				preempted: if tsl_pre[i] && j == nch - 1 { 1 } else { 0 }
			}
		}
		if tsl_pre[i] {
			// ready-but-waiting: until this thread's next slice starts
			mut nxt := u64(0)
			for j2, k2 in tsl_key {
				if k2 == k && tsl_s[j2] > tsl_e[i] && (nxt == 0 || tsl_s[j2] < nxt) {
					nxt = tsl_s[j2]
				}
			}
			if nxt > tsl_e[i] {
				bars << vgui.Bar{
					t0:    f32(tsl_e[i] - tmin)
					dur:   f32(nxt - tsl_e[i])
					lane:  i32(li)
					color: vgui.rgba(c[0], c[1], c[2], 90)
					style: 1
				}
			}
		}
	}
	// preemption cut-links: victim -> the thread whose slice starts at the (wall) cut.
	mut links := []vgui.Link{}
	for i, k in tsl_key {
		if !tsl_pre[i] {
			continue
		}
		cut := tsl_e[i]
		mut best_dt := u64(200)
		mut best_key := ''
		for j2, k2 in tsl_key {
			if k2 == k || tsl_core[j2] != tsl_core[i] {
				continue
			}
			dt := if tsl_s[j2] >= cut { tsl_s[j2] - cut } else { cut - tsl_s[j2] }
			if dt < best_dt {
				best_dt = dt
				best_key = k2
			}
		}
		if best_key != '' {
			links << vgui.Link{
				x:         f32(cut - tmin)
				lane_from: i32(lane_of['t${k}'])
				lane_to:   i32(lane_of['t${best_key}'])
			}
		}
	}
	return labels, bars, links, span
}

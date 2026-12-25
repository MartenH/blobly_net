module main

import os
import time
import blobly.transport
import blobly.wiretap
import blobly.telem
import blobly.canlog
import blobly.project
import blobly.sim
import blobly.j1939
import blobly.nm
import blobly.lindb
import blobly.sysview
import vgui
import tracecolor

struct TraceRow {
	t_ms f64
	ch   string
	// TX | TX-S | REP | RX. The old `dir` answered "did I press send", never "whose frame is
	// this" — and our own sends come back to the monitor, so they landed in the same RX pile as
	// the device under test's. TX-S is still a TX: the simulation is us. REP is the one that is
	// not a direction, because a recording does not say who transmitted its lines.
	origin string
	id     u32
	ext    bool
	rtr    bool
	// CAN-FD, as a KIND rather than a decoration: a 64-byte payload is visible from `data`, but
	// an FD frame carrying 8 bytes or fewer is otherwise indistinguishable from a classic one,
	// and BRS is invisible either way. The trace is the record people read back, so a row that
	// drops these describes a frame that was never on the bus.
	fd  bool
	brs bool
	// ESI is on the ROW but deliberately NOT in the group key or the echo identity: it is a
	// received status, so keying on it would split one message into two rows the moment its
	// transmitter went error-passive. Shown from the latest frame, which is where a reader
	// looking for a degrading bus would look.
	esi  bool
	name string
	data []u8
	// A SOME/IP message, not a CAN frame — a KIND, for the same reason `fd` is one above: `id`
	// here is a 32-bit service:method, and every CAN consumer of (id, ext) would otherwise read
	// it as a 29-bit arbitration id. The filter would match a real CAN frame of the same number,
	// the row click would offer it to Send, and the context menu would decode its payload with
	// whatever DBC frame happens to carry that id. So the row says what it is and those
	// consumers ask (panel_trace.v).
	someip bool
	// The SOME/IP message type (REQUEST/RESPONSE/NOTIFICATION/ERROR). Part of the row's group
	// identity: a request and its response share a service and method id, and a key without this
	// merged an exchange into one row that counted a question and its answer as one message.
	someip_type u8
	// The SOME/IP INTERFACE version: the deployment-managed version of the payload layout. Part
	// of the identity for the same reason the message type is — during a breaking upgrade both
	// versions are on the wire under one service and method, and a key without this compared
	// two incompatible schemas byte by byte as repetitions of one message.
	someip_iface u8
	// The PROTOCOL version. Part of the identity too, and for a sharper reason than the others:
	// the grouped view takes its label from the newest row of a group, so an anomalous header
	// merged with valid traffic had its `PROTO xx!` marker overwritten by the next good message
	// — the row said it and the view then unsaid it, with the counts and payload comparison
	// mixing a message that is not SOME/IP into ones that are.
	someip_proto u8
	// WHO SENT IT. A wildcard or multicast listener hears every instance on the wire, and two
	// instances of one service share their service, method, type and versions — so without this
	// their rows are indistinguishable and the grouped view merges their counts, cadence and
	// payload comparison into one apparent producer. Part of the identity, not decoration.
	someip_from string
	// Its header broke one of the wire's FIXED-FIELD rules (someip.check_fixed_fields): a
	// notification carrying a request id or a return code, a request carrying a return code.
	// Part of the identity for the same reason the protocol version is — the grouped view names
	// a group after its newest row, so an anomaly sharing a key with valid traffic is announced
	// and then silently unannounced by the next good message.
	someip_bad_fixed bool
	// A LIN frame (blobly/lin), not a CAN frame — a KIND as `someip` is: `id` is a LIN id
	// (0..63, or 0xFF where the record names none: a wakeup, a header that broke before its id),
	// `name` its LDF frame, `lin_flags` the flags column (lin.flags_text: its checksum model, an
	// event, its errors), and `lin_ldf` the LDF its bus read it through — the decode of an
	// expanded group, which no later rename, Stop or reloaded file can change.
	lin       bool
	lin_flags string
	lin_ldf   &lindb.Ldf = unsafe { nil }
	// The SOME/IP event the run's system model declares for this row's id (events.v), nil for none,
	// carried as `lin_ldf` is; and why the message is not decoded as that event, '' where it is.
	event         &sysview.SysEvent = unsafe { nil }
	event_refused string
	// The payload's TRUE length, when `data` holds only its head. A SOME/IP message may carry
	// ~64 KiB where a CAN frame carries 64, and the grouped view renders one widget PER BYTE —
	// a loop whose bound was CAN's maximum. One valid datagram would rebuild tens of thousands
	// of widgets every frame, and a ring of them would retain over a hundred megabytes. So the
	// row keeps a bounded head and states what it cut; the full payload still reaches a Lua
	// capture, which is where a whole payload belongs. 0 = nothing was cut.
	data_len int
	// End-to-end violation on a RECEIVED frame ('' = none, or not a protected message).
	// Carried on the row rather than computed at draw time because it depends on the PREVIOUS
	// frame's counter — a verdict the trace cannot reconstruct once the frames are just rows.
	e2e string
	// The row's group identity (gkey_fmt), formatted ONCE at push — the producer formats it
	// anyway to count the frame, and the grouped view formatted it again for every row on
	// every render, 2000 strings a frame (#299's follow-up). Empty on a row built without
	// one, which gkey() formats on demand.
	key string
	// From a loaded recording: stamped on the FILE's clock, not the app's. A live row appended
	// behind imported ones (Resume, no Start) is on another clock, and the cycle window has
	// to know where one clock ends and the other begins (cyclerule; codex on #266).
	imported bool
	// J1939 (#171). On a wire read as J1939, `name` carries the reading beside the database's
	// name — `EEC1  PGN 0xF004 SA 0x00 Engine` — stamped at push from what the listener knew
	// then (j1939_display_locked, cached per wire and id so the RX path formats nothing per
	// frame), and `reading` is that reading ALONE, so a database rename can rebuild `name`
	// (dbc_refresh_trace_names) without losing what the wire said (codex on #329). `tp` marks a
	// row that is not a frame: a transport-protocol message rejoined from its BAM/RTS packets,
	// carrying the WHOLE parameter group as data and the id a single frame of that PGN would
	// have carried, so the database decodes it like one; its reading carries the packet count.
	reading string
	tp      bool
	// CAN TP (cantp.v), on a wire whose databases carry messages by it: `part` a frame of the
	// transport, shown and counted and never decoded as the message whose identity it is on;
	// `whole` a carried message rejoined from its frames — not a frame, its whole payload as
	// data, and decoded, selected and plotted as the message. Stamped at push from the
	// databases as they were then.
	ctp CtpRow
	// The wire it came off (`trace_wire`): its destination key live; for an import the
	// configured wire the recorded bus was placed on, or the recorded bus itself. Every CAN row
	// carries it, and every row is DECODED against that wire's databases and SELECTED and
	// PLOTTED by it (#330; `watchrule`) — the channel name is not unique and cannot stand for
	// it (codex on #329).
	wire string
	// The destination of a rejoined CONNECTION-MODE message, where its composed identifier
	// cannot carry one: a PDU2 group has no destination field, so two transfers of that group
	// from one sender to different receivers wore the same identifier and became one producer
	// (codex). -1 on every other row, a broadcast included — that one really has none.
	tp_da int = -1
mut:
	// An outbound row is written at emit, so it states intent; `missed` says its echo window
	// closed with the frame never coming back off the wire. Those disagree in every bench
	// failure worth catching — CAN needs an ACK from at least one other node, so a lone node's
	// frames never reach the wire at all, and the same goes for a wrong bitrate, swapped
	// CANH/CANL or a down link.
	//
	// No `confirmed`: nothing displays "arrived as expected", and a field written but never read
	// is a claim nobody checks. `seq` DOES earn its place now: it is the row's global frame
	// index, written once by push_row_locked and read by the IDX column — the views filter and
	// regroup their row slices, so "position in the slice" stops being the identity the moment
	// a filter runs. Row LOOKUP (echo confirmation) still goes by position against trace_base.
	missed bool
	// The driver REFUSED this emission: nothing went on the line, and the row must say so —
	// a row that reads as an ordinary TX for a frame that never left the host is the trace
	// claiming a send that did not happen (maintainer, 2026-08-21). Distinct from `missed`:
	// refused never reached the driver's queue; missed left it and nobody answered.
	refused bool
	seq     u64
	// The DISPLAYED frame number, frozen at push as seq - trace_run_base. Computing it at draw
	// time required threading the base through every view (and pairing it with the row snapshot,
	// or a mid-frame Clear wrapped every idx to ~1.8e19 — codex #127 r1), and a base reset
	// still renumbered history: after Start, the file rows of a trimmed import would have
	// wrapped. Frozen, a row's number is a fact about the row; later resets only affect later
	// rows. Start/Clear/Load all reset the base, so a new measurement numbers from 0 — a
	// trimmed import pre-advances seq, so its rows freeze to the file's own frame numbers.
	idx u64
	// The measurement this row was pushed into: trace_run_base at push, which Start, Clear and
	// Load each move. Frozen on the row like idx, because the base itself remembers only the
	// NEWEST boundary — a group silent across two Starts still has rows from three
	// measurements in the ring, and the cycle window must restart at each (codex on #266).
	run u64
	// In a snapshot only: a row its group kept when it left the ring (App.gheld), and that group's
	// HeldMeta at App.snap_hmeta[held - 1]; 0 on every row of the ring.
	held int
}

// can is whether the row is a CAN frame: what every consumer of (id, ext) asks before it reads
// one — the filter, a plot, Send, a DBC decode — since a SOME/IP message's id is a
// service:method and a LIN frame's a LIN id.
fn (r TraceRow) can() bool {
	return !r.someip && !r.lin
}

// has_payload gates every SIGNAL-DECODING consumer of a row's data. An RTR frame's data is a
// zero-filled placeholder that carries only the requested DLC — live SocketCAN delivers it that
// way (the shim returns can_dlc bytes with no RTR check) and the canlog import now mirrors it —
// so decoding those bytes fabricates all-zero signal values from a frame that has NO payload.
// One predicate rather than a `!r.rtr` at each site, so the next decoder greps into the rule
// instead of rediscovering it (codex #127 r2).
fn (r TraceRow) has_payload() bool {
	// nor a CAN TP transport frame: its bytes are the transport's and a piece of the payload
	return !r.rtr && r.data.len > 0 && r.ctp != .part
}

// trace_payload_max bounds the bytes a single row keeps for the live view: a SOME/IP message that fills
// one Ethernet packet (1500 bytes less the IPv4, UDP and SOME/IP headers), so an event of a blobly_emb
// node (1,400 bytes at most) is whole and can be decoded, and small enough that a hostile or merely
// large one cannot make the renderer or the ring the problem.
const trace_payload_max = 1500 - 20 - 8 - 16

// full_len is the payload's length on the wire, which is what the len column must show — a row
// that displays its truncated length would under-report the traffic it is a record of.
fn (r TraceRow) full_len() int {
	return if r.data_len > r.data.len { r.data_len } else { r.data.len }
}

// truncated reports whether this row kept only the head of its payload.
fn (r TraceRow) truncated() bool {
	return r.data_len > r.data.len
}

struct TRec {
	ch     int
	core   int // the block's core (from its header) — authoritative for lane grouping (esp. idle)
	abs_us u64 // start_us folded across epoch re-anchors (µs; u64 so a long capture can't wrap)
	rec    telem.Record
}

// snap_gcount_locked brings the GUI thread's copy of the group totals up to date: in place,
// since a set on a key the copy holds copies no string where a clone copied every key each
// frame, and afresh when the totals were (gcount_gen). Caller holds app.mu.
fn (mut app App) snap_gcount_locked() {
	if app.snap_gcount_gen != app.gcount_gen {
		app.snap_gcount = map[string]u64{}
		app.snap_gcount_gen = app.gcount_gen
	}
	for k, v in app.gcount {
		app.snap_gcount[k] = v
	}
}

// reset_trace_locked empties the trace and everything keyed to it. Caller holds app.mu.
fn (mut app App) reset_trace_locked() {
	app.trace = []
	// The grouped view's label cache is keyed by group and only ever grows, so it is reset
	// with the trace — Start, Clear and Load all come through here, on the GUI thread, and
	// every key it holds describes rows that are gone.
	app.glabels.clear()
	app.gcount = map[string]u64{}
	app.gcount_gen++
	// replaced, not cleared: a cleared array keeps its elements, and with them every payload
	app.gheld = []cyclerule.Held[TraceRow]{}
	app.gheld_at = map[string]int{}
	app.gheld_seq = map[u64]int{}
	app.snap_gheld = []cyclerule.Held[TraceRow]{}
	app.gheld_chg = []tracecolor.Changes{}
	app.gheld_chg_was = []tracecolor.Changes{}
	// snap_gchg stays: the frame being drawn indexes it, and the next snapshot refills it
	app.snap_held = []TraceRow{}
	app.viewing_rec = '' // whatever replaces the rows, the view is no longer that recording
	// The address directory goes with the rows (and Start empties it too, run.v): a claim from
	// the previous measurement, or from a loaded file, is not evidence about this one. Nodes
	// answer a Request for Address Claimed, so a bench that wants the names back asks.
	app.j1939_nodes = map[string]j1939.Directory{}
	app.j1939_obs = map[string]&J1939Obs{}
	app.ctp = map[string]&CtpObs{}
	app.j1939_labels = map[string]&LabelCache{}
	app.j1939_undecoded = map[string]bool{}
	app.nm_rec = map[string]&nm.Tracker{} // an imported recording's NM reading goes with its rows
	app.nm_rec_end = 0
	app.trace_run_base = app.trace_seq // idx restarts at 0 for the new measurement's rows
	// The pending records STAY. An echo already in flight is still ours, and dropping the record
	// would turn the next few of our own frames into RX rows, recording entries and verifier
	// input. Row identities are monotonic and trace_base makes the old ones unresolvable, so a
	// surviving record suppresses its echo without confirming a row that came later.
	app.trace_base = app.trace_seq
}

// since_ms is the one clock every row and record is stamped from: f64 milliseconds since the
// app started, carried at the ns-resolution of the monotonic clock underneath. All stamp sites
// go through here — the previous arrangement had five copies of `f64(time.ticks() - t0)`, so a
// clock change meant five edits, and the chart's "now" (a sixth) could drift from the rows'.
fn (app &App) since_ms() f64 {
	return f64(time.sys_mono_now() - app.t0_ns) / 1_000_000.0
}

// since_s: the same instant in seconds — what canlog.LogEntry.t_s and the chart's x-axis speak.
// A sibling rather than four copies of `/ 1000.0`, for the same reason since_ms exists at all.
fn (app &App) since_s() f64 {
	return app.since_ms() / 1000.0
}

// push_row_locked appends a row, stamps its identity and trims the ring. Caller holds app.mu.
fn (mut app App) push_row_locked(row TraceRow) u64 {
	seq := app.trace_seq
	app.trace_seq++
	// spread, not `mut r := row`: pushing a mutable copy clones every string and the payload of
	// the row a second time, per row (V3's copy of a mutable struct)
	app.trace << TraceRow{
		...row
		seq: seq
		idx: seq - app.trace_run_base // frozen here — see the field
		run: app.trace_run_base
	}
	// Trimmed in CHUNKS. Reslicing to the cap on every append copies the whole ring each time —
	// unnoticeable at a few frames a second, and the dominant cost when a recording is imported,
	// which is exactly where the row count is largest. Letting it run to 1.5x and cutting back
	// to the cap makes the copying amortised O(1) per row; the visible window is unchanged.
	if app.trace.len > trace_cap + trace_cap / 2 {
		drop := app.trace.len - trace_cap
		// By index: a slice of the ring would make the delete_many below copy the survivors into
		// a fresh array, which the next pushes then grow again (~120 MB/s at 18 buses).
		for i in 0 .. drop {
			app.retire_locked(app.trace[i])
		}
		app.trace.delete_many(0, drop)
		app.trace_base += u64(drop)
	}
	return seq
}

// row_index_locked maps a row identity to its current position, or -1 once the ring has trimmed
// it away. Caller holds app.mu.
fn (app &App) row_index_locked(seq u64) int {
	// Every comparison in u64, and the ghost range rejected BEFORE any narrowing: V's int is
	// 32 bits, so int(ghost_base - 0) wraps to a small number — the first paused emissions were
	// resolving to rows 0, 1, 2 and marking healthy pre-pause traffic as never sent.
	if seq >= ghost_base || seq < app.trace_base {
		return -1
	}
	off := seq - app.trace_base
	return if off < u64(app.trace.len) { int(off) } else { -1 }
}

// expire_pending_locked marks the rows whose frame never came back off the wire.
fn (mut app App) expire_pending_locked(now_ms f64) {
	for seq in app.taps.expire(now_ms) {
		i := app.row_index_locked(seq)
		if i >= 0 {
			app.trace[i].missed = true
		} else {
			app.held_mark_locked(seq, false)
		}
	}
}

// note_emit records a frame we are about to put on the wire: one row stating intent, and one
// pending echo. Called BEFORE the send — the RX thread can see the frame the instant the driver
// takes it, and a pending entry added afterwards would arrive too late to claim its own echo.
// Returns the row identity and the RECORDING identity of the entry this call wrote, or rec_none
// when it wrote none. The retract path must not guess that from the backend (a bus that normally
// echoes also records at emit whenever no monitor is running) and must not search for it either:
// a scan can be outrun by traffic on a busy bus. And the run's tx epoch, and whether the echo was
// noted in the wiretap (a backend that echoes), which the send then settles.
fn (mut app App) note_emit(iface string, chan_name string, origin string, f transport.CanFrame) (u64, u64, u64, bool) {
	pe := probe_alloc_mark()
	defer {
		probe_alloc_note(.emit, pe)
	}
	// copied before the lock: an allocation under it keeps every other emitter and reader waiting
	data := f.data.clone()
	// The wait a send pays for the lock, on the emit path: this is the acquisition the
	// trace, the wiretap and the expiry run under, so a lock-wait figure that measured only
	// the guard's brief lock in TapBus.send said nothing about it (codex on #299 round 2).
	probe_note_emit()
	pt := probe_lock_begin()
	app.mu.lock()
	probe_lock_end(pt)
	// Sampled AFTER the lock. Another operation can hold app.mu for longer than the echo window
	// — opening a large recording during a measurement, say — and a time taken before blocking
	// would make the emission look two seconds old the instant it is registered, expiring it
	// before the frame has even been sent.
	t_ms := app.since_ms()
	// Under the lock, not before it. The run_workers drain covers the RX loops, which register
	// as lock-free readers; a tapped emitter — a simulated ECU, a diagnostic or flash worker
	// still draining after Stop — is not in that lifecycle, so resolving a name outside the
	// mutex could read app.dbs while a configuration edit replaces it.
	chn := if chan_name != '' { chan_name } else { app.chan_name_for(iface) }
	wire := app.dest_cached_locked(iface)
	dbname := app.lookup_name_on(wire, f.id, f.extended)
	jname, jreading := app.j1939_iface_locked(iface, f, dbname)
	name, reading, ctp_kind := ctp_frame(app.ctp_obs_locked(wire), f, dbname, jname, jreading)
	app.expire_pending_locked(t_ms)
	// Paused: the emission is STILL tracked so its echo is recognised as ours — otherwise a
	// paused trace would feed our own frames to the E2E verifier as the ECU's and log them to
	// the recording twice — it simply has no row to confirm.
	mut seq := ghost_base + app.ghost_seq
	app.ghost_seq++
	if !app.paused {
		k := gkey_frame(origin, chn, wire, f)
		seq = app.push_row_locked(TraceRow{
			t_ms:    t_ms
			ch:      chn
			origin:  origin
			id:      f.id
			ext:     f.extended
			fd:      f.fd
			brs:     f.brs
			esi:     f.esi
			rtr:     f.rtr
			name:    name
			reading: reading
			ctp:     ctp_kind
			data:    data
			key:     k
			wire:    wire
		})
		app.gcount[k]++
	}
	// Counted whether or not the trace is paused, and whether or not a row was written: pausing
	// freezes the table, it does not stop the bus.
	match origin {
		org_tx { app.tx_count++ }
		org_tx_sim { app.tx_sim_count++ }
		else {} // REP never reaches a bus; RX is not ours to count here
	}

	epoch := app.tx_epoch
	// ALWAYS record what we sent, on any backend that could echo — the emission is ours whether
	// or not a monitor happens to be open at this instant, and the sim emits its first frames
	// while the rx loops are still opening. Attributing those to the device under test breaks
	// the one promise this column makes.
	//
	// The monitor list rides along instead of gating: it says who could have seen this frame,
	// which decides who may claim it and whether "never came back" is evidence of anything. Asked
	// NOW rather than when the bus was opened, since a channel disabled mid-run takes its monitor
	// with it.
	// Recording at EMIT only where nothing will observe the frame FOR us: PCAN and Kvaser never
	// hand our own transmissions back, and a bus with no monitor running has nobody to write it
	// — a generator aimed at an off channel, or the simulation's first frames before the rx
	// loop opens, would otherwise vanish from the file while genuinely reaching the bus.
	// Everywhere else the echo records it, in observation order (see rx_loop); doing both would
	// duplicate the frame and put a fast responder's answer ahead of its request.
	//
	// Not gated on `paused`: pausing freezes the TABLE, not the recording.
	// ONCE each, under the lock they are valid under: the two were asked twice per emit, and
	// monitors_locked resolves the wire identity of every channel each time it is asked.
	echoes := transport.echoes_own_sends(iface)
	watchers := if echoes { app.monitors_locked(iface) } else { []int{} }
	watching := echoes && watchers.len > 0
	mut recorded_here := false
	mut rec_id := u64(0)
	if app.recording && !watching {
		// Stamped INSIDE the lock, like the rx path: a time taken before acquiring it can be
		// older than a line already written, and the file would then disagree with itself.
		rec_id = app.rec_append_locked(canlog.LogEntry{
			t_s:   app.since_s()
			iface: chn
			frame: f
			dir:   .tx
		})
		recorded_here = true
	}
	if echoes {
		// `recorded_here` travels with the emission: a monitor whose bus is OPEN but which has
		// not published readiness yet is invisible to the check above, so we record at emit and
		// its echo would then record the same frame again.
		for missed in app.taps.note(seq, iface, f, t_ms, watchers, chn, recorded_here) {
			i := app.row_index_locked(missed)
			if i >= 0 {
				app.trace[i].missed = true
			} else {
				app.held_mark_locked(missed, false)
			}
		}
	}
	// Rate-limited exactly like the rx path: a simulation emitting hundreds of frames a second
	// would otherwise post an event per frame and hold the UI at the traffic rate.
	now := time.ticks()
	if now - app.last_wake >= app.wake_ms {
		app.last_wake = now
		app.mu.unlock()
		vgui.wake()
	} else {
		app.mu.unlock()
	}
	return seq, if recorded_here {
		rec_id
	} else {
		rec_none
	}, epoch, echoes
}

// rec_append_locked appends to the recording and returns that entry's stable identity.
//
// EVERY append goes through here, because `rec` and `rec_ids` must stay index-for-index: the
// received frames and the echoes append too, and one that skipped the id would put the two arrays
// out of step — after which `unrecord`, which finds an entry by searching rec_ids, would delete
// somebody else's frame. Caller holds app.mu.
fn (mut app App) rec_append_locked(e canlog.LogEntry) u64 {
	id := app.rec_seq
	app.rec_seq++
	// Its OWN payload: a frame received off an in-process bus during a replay is a view into
	// the recording's arena, and this list outlives the run that held it.
	app.rec << e.owned()
	app.rec_ids << id
	// Trimmed in chunks and in place, as the trace ring is: cut back to the cap on every append,
	// each frame past it copied the whole buffer.
	if app.rec.len > rec_cap + rec_cap / 8 {
		drop := app.rec.len - rec_cap
		app.rec.delete_many(0, drop)
		app.rec_ids.delete_many(0, drop)
	}
	return id
}

// rec_cap is how many of the newest frames a recording keeps (up to an eighth more between trims).
const rec_cap = 200000

// unrecord drops a frame we recorded at emit but never managed to send, BY IDENTITY. The
// previous version searched backwards for a matching frame, which a busy bus outruns: a vendor
// driver can block long enough for the received traffic to push the entry out of any bounded
// window, leaving a frame in the file that was never transmitted.
//
// NOT gated on app.recording: the user may have stopped recording between the emit-append and
// the driver's refusal, and the entry is still in the buffer. (If Stop already WROTE the file,
// the frame is in it — nothing here can reach that, and a stopped recording is not rewritten.)
fn (mut app App) unrecord(rec_id u64) {
	if rec_id == rec_none {
		return
	}
	app.mu.lock()
	defer {
		app.mu.unlock()
	}
	// Located by its id, kept alongside each entry. Arithmetic on a base does not survive a
	// deletion in the MIDDLE — two emit-time sends on different interfaces can fail out of
	// order — after which every later id would point one entry off and a retraction would
	// delete an unrelated frame.
	i := app.rec_index_locked(rec_id)
	if i >= 0 {
		app.rec.delete(i)
		app.rec_ids.delete(i)
	}
}

// tx_counts renders what we transmitted, split the way the trace's origin column splits it:
// the tester's own sends and the simulated rest-of-bus are different facts. TX-S appears only
// once the simulation has actually sent something, so a pure-tester session is not padded with
// a permanent zero.
//
// Rendered ONCE per frame under app.mu, next to rx and the row snapshot, and passed down as a
// string. The panels run on the UI thread while sim/generator/diagnostic workers are counting;
// reading the two fields there would be a data race, and reading them separately could print
// "TX-S" with a count that a concurrent Clear had already zeroed. Caller holds app.mu.
fn (app &App) tx_counts_locked() string {
	if app.tx_sim_count == 0 {
		return 'TX ${app.tx_count}'
	}
	return 'TX ${app.tx_count} · ${org_tx_sim} ${app.tx_sim_count}'
}

// note_sent is what a send the driver ACCEPTED leaves, under one take of app.mu: its echo
// settled (settle_emit_locked) when note_emit noted one, the frame counted in its wire's load,
// and the `verify:` notice (note_self_sent_locked).
//
// The load is counted after the send and not at note_emit, so a refused frame never needs
// refunding (codex #263 r1); and onto the row that is RUNNING for the wire rather than the row
// named by the tap — two enabled rows on one destination share one reader and one running flag,
// and the load is the wire's, so the alias's frames would otherwise land on a row the panel and
// the toolbar skip (r1).
fn (mut app App) note_sent(seq u64, noted bool, iface string, f transport.CanFrame) {
	pt := probe_lock_begin()
	app.mu.lock()
	probe_lock_end(pt)
	defer {
		app.mu.unlock()
	}
	if noted {
		app.settle_emit_locked(seq)
	}
	key := app.dest_cached_locked(iface)
	app.note_self_sent_locked(iface, key, f)
	i := app.load_owner_locked(key)
	if i < 0 {
		return
	}
	nominal, data := app.wire_rates_locked(i)
	app.chans[i].load_bits += transport.frame_bits(f, nominal, data)
}

// load_owner_locked is the row that holds a wire's load right now: the running reader; failing
// that, the row whose reader is on its way up — a tap can win the race against rx_loop at
// Start, and a handoff has a moment with no running row (codex #263 r3); failing THAT, the
// wire's first enabled row — between `app.running = true` and the spawn loop that follows it
// nothing is marked yet, and a script's guardless tap can send in that window (r4). The roll
// runs on the GUI thread, the same thread start() runs on, so it cannot reset that row's
// bits in between. -1 when no enabled row is on the wire.
fn (mut app App) load_owner_locked(key string) int {
	mut spawning := -1
	mut enabled := -1
	for i, c in app.chans {
		if c.kind != .can || app.dest_cached_locked(c.iface) != key {
			continue
		}
		if c.running {
			return i
		}
		if c.spawning && spawning < 0 {
			spawning = i
		}
		if c.monitorable() && enabled < 0 {
			enabled = i
		}
	}
	if spawning >= 0 {
		return spawning
	}
	return enabled
}

// wire_rates_locked is the nominal and data rate a frame on row `i`'s WIRE is charged at —
// ONE answer per destination, whichever row asks: the nominal rate is the first enabled row's
// on that wire, and the data rate is the first enabled row's that declares one. On SocketCAN
// and the software buses two enabled rows may share a wire and disagree (the project warns
// rather than refuses, because those adapters do not configure timing), and the reader is
// whichever came first — so read from the reader's row, a BRS frame through a classic row
// had its whole payload charged at the nominal rate (codex #263 r4), and reordering two rows
// halved the load and a handoff reinterpreted an interval at another rate (r6). The first
// enabled row is still an order, but it is the same order for RX, TX and the handoff. And
// it is resolved ONCE per row per run and kept: enabling an alias that precedes the reader
// mid-run would otherwise change the answer under an interval whose bits were priced at the
// old one, and the roll would divide them by the new rate — a false spike or dip (r8).
//
// An UNSET nominal rate is the project's default, the one reading the open path and
// origination_framing already share (project.Channel.nominal_bitrate); the raw zero the row
// keeps would make load_percent answer 0 % for every interval on a live wire (r5).
fn (mut app App) wire_rates_locked(i int) (int, int) {
	nominal, data := app.wire_rates_now_locked(i)
	app.chans[i].load_nominal = nominal
	app.chans[i].load_data = data
	return nominal, data
}

// wire_rates_now_locked is wire_rates_locked's answer without keeping it: the run's, once kept,
// else wire_rates_rule_locked's.
fn (app &App) wire_rates_now_locked(i int) (int, int) {
	if app.chans[i].load_nominal > 0 {
		return app.chans[i].load_nominal, app.chans[i].load_data
	}
	return app.wire_rates_rule_locked(i)
}

// wire_rates_rule_locked is the engine's rule (project.wire_rates) over the rows that read a wire
// now, a wire none reads priced at row `i`'s own rate.
fn (app &App) wire_rates_rule_locked(i int) (int, int) {
	rows := app.chans.filter(it.monitorable()).map(project.Channel{
		iface:        it.iface
		bitrate:      it.bitrate
		data_bitrate: it.data_bitrate
	})
	own := if app.chans[i].bitrate > 0 { app.chans[i].bitrate } else { project.default_bitrate }
	return project.wire_rates(rows, app.chans[i].iface) or { own, 0 }
}

// retract_emit takes back an emission the driver refused. The row stays and is marked: the frame
// did not reach the wire, which is exactly what the mark says — but the pending record goes, so
// expiry does not report it a second time, and any echo it had claimed is claimed again
// (settle_echo_locked).
// A write that failed but may have gone out (`definite` false) keeps the echoes it claimed.
// Answers whether recording entry `rec_id`, the one this send wrote at note(), now stands for an
// echo and must stay (settle_echo_locked).
fn (mut app App) retract_emit(seq u64, origin string, epoch u64, noted bool, definite bool, rec_id u64) bool {
	app.mu.lock()
	mut kept := false
	if noted && definite {
		for rc in app.taps.refuse(seq) {
			if app.settle_echo_locked(rc, rec_id) {
				kept = true
			}
		}
	} else if noted {
		app.taps.unsure(seq)
	}
	// note_emit counted it before the driver was asked, because the echo can arrive first. The
	// driver refused, so it never reached the wire and the count must come back — but only to
	// the session that paid for it. A driver on one interface can block across a Clear while a
	// send on another succeeds into the fresh counters, and an unconditional decrement would
	// take the refund out of THAT frame's count instead.
	if epoch == app.tx_epoch {
		match origin {
			org_tx {
				if app.tx_count > 0 { app.tx_count-- }
			}
			org_tx_sim {
				if app.tx_sim_count > 0 { app.tx_sim_count-- }
			}
			else {}
		}
	}
	i := app.row_index_locked(seq)
	if i < 0 {
		app.held_mark_locked(seq, true)
	}
	if i >= 0 {
		app.trace[i].refused = true
		// the gcount refund, next to the TX-counter refund and under the same epoch guard:
		// note_emit counted this frame into the group total before the driver was asked, and
		// a sustained refusal (bus-off) otherwise grew count and held the cycle as if frames were
		// flowing while the header honestly said TX 0 (codex #143 r2). Only while the row is
		// still in the ring — the key is rebuilt from it; a retract lands ms after the emit,
		// so a trimmed row is a busy-bus corner where one count is the honest loss.
		if epoch == app.tx_epoch {
			k := app.trace[i].gkey()
			if app.gcount[k] > 0 {
				app.gcount[k]--
			}
		}
	}
	app.mu.unlock()
	return kept
}

// EchoObs is what the trace did with an echo claimed while its send was still open, kept for a
// refusal that gives the echo back (settle_echo_locked): its recording entry (found only in the
// capture that wrote it), the trace's epoch (a Clear moves it) and whether the trace was paused.
struct EchoObs {
	id     u64
	rec_id u64 = rec_none
	epoch  u64
	paused bool
}

const echo_obs_cap = 4096

// keep_echo_obs files `o` and returns the id the wiretap holds for it. Caller holds app.mu.
fn (mut app App) keep_echo_obs(o EchoObs) u64 {
	if app.echo_obs.len == 0 {
		app.echo_obs = []EchoObs{len: echo_obs_cap}
	}
	app.echo_obs_n++
	id := app.echo_obs_n
	app.echo_obs[int(id % echo_obs_cap)] = EchoObs{
		...o
		id: id
	}
	return id
}

// echo_obs_of is the observation `id` names, or none once the ring has reused its slot.
fn (app &App) echo_obs_of(id u64) ?EchoObs {
	if id == wiretap.none_ctx || app.echo_obs.len == 0 {
		return none
	}
	o := app.echo_obs[int(id % echo_obs_cap)]
	return if o.id == id { o } else { none }
}

// settle_emit is a send the driver took: the echoes it claimed are its own. Caller holds app.mu.
fn (mut app App) settle_emit_locked(seq u64) {
	app.taps.sent(seq)
}

// settle_echo_locked is what becomes of an echo a refused send had claimed, judged by what the
// trace did when it read it (EchoObs). Moved to another of our sends, its recording entry stays,
// under that send's channel; already accounted for by that send, the entry goes; nobody's send,
// the frame was somebody else's — the entry becomes RX, and an RX row is filed as rx_loop would
// have, unless the trace was paused or cleared since. `emit_rec` is the refused send's own entry,
// written at note() when nobody was ready to read its echo: with no entry of the echo's own it is
// the one that stands for the frame, in its place in the file, and it is kept (the answer) rather
// than unrecorded. Limits, stated: the E2E verifier never saw a foreign frame, its row is at its
// receipt time on the host clock, and it lands after the rows written while the send was stalled.
// Caller holds app.mu.
fn (mut app App) settle_echo_locked(rc wiretap.Reclaim, emit_rec u64) bool {
	obs := app.echo_obs_of(rc.ctx) or { EchoObs{} }
	mut ri := app.rec_index_locked(obs.rec_id)
	mut kept := false
	if ri < 0 && rc.first && rc.done {
		ri = app.rec_index_locked(emit_rec)
		kept = ri >= 0
	}
	// The monitor's row, if it is still the one that read the echo: the ring outlives Stop, and a
	// project load replaces the rows under it.
	row := if rc.monitor >= 0 && rc.monitor < app.chans.len
		&& transport.wire_key(app.chans[rc.monitor].iface) == rc.iface {
		rc.monitor
	} else {
		-1
	}
	match rc.fate() {
		.moved {
			if ri >= 0 {
				app.rec[ri] = canlog.LogEntry{
					...app.rec[ri]
					iface: if rc.to.tag != '' { rc.to.tag } else { app.rec[ri].iface }
					dir:   .tx
				}
				if rc.to.open {
					id := app.keep_echo_obs(EchoObs{
						...obs
						rec_id: app.rec_ids[ri]
					})
					app.taps.attach(rc.to.seq, rc.monitor, id)
				}
			}
		}
		.duplicate {
			if ri >= 0 && !kept {
				app.rec.delete(ri)
				app.rec_ids.delete(ri)
			}
			kept = false
		}
		.foreign {
			if ri >= 0 {
				app.rec[ri] = canlog.LogEntry{
					...app.rec[ri]
					iface: if row >= 0 { app.chans[row].name } else { app.chan_name_for(rc.iface) }
					dir:   .rx
					frame: rc.frame
				}
			}
			if row < 0 || !app.running || obs.id == 0 || obs.epoch != app.tx_epoch {
				return kept
			}
			c := app.chans[row]
			dest := transport.destination_key(c.iface)
			if !obs.paused {
				k := gkey_frame(org_rx, c.name, dest, rc.frame)
				dbname := app.lookup_name_on(dest, rc.frame.id, rc.frame.extended)
				jdisp, jreading := app.j1939_frame_locked(dest, dest, rc.frame, dbname)
				disp, reading, ctp_kind := ctp_frame(app.ctp_obs_locked(dest), rc.frame, dbname,
					jdisp, jreading)
				app.push_row_locked(TraceRow{
					t_ms:    rc.t_ms
					ch:      c.name
					origin:  org_rx
					id:      rc.frame.id
					ext:     rc.frame.extended
					fd:      rc.frame.fd
					brs:     rc.frame.brs
					esi:     rc.frame.esi
					rtr:     rc.frame.rtr
					name:    disp
					reading: reading
					ctp:     ctp_kind
					data:    rc.frame.data.clone()
					key:     k
					wire:    dest
				})
				app.gcount[k]++
			}
			nominal, data := app.wire_rates_locked(row)
			app.chans[row].load_bits += transport.frame_bits(rc.frame, nominal, data)
			app.chans[row].rx++
			app.rx++
			if rc.t_ms > app.chans[row].rx_last {
				app.chans[row].rx_last = rc.t_ms
			}
			app.chans[row].rx_seen++
			app.heard_frame_locked(dest, rc.frame, rc.t_ms)
		}
	}
	return kept
}

// rec_index_locked is the position of recording entry `rec_id`, or -1. Caller holds app.mu.
fn (app &App) rec_index_locked(rec_id u64) int {
	if rec_id == rec_none {
		return -1
	}
	mut lo := 0
	mut hi := app.rec_ids.len - 1
	for lo <= hi {
		mid := (lo + hi) / 2
		if app.rec_ids[mid] == rec_id {
			return mid
		}
		if app.rec_ids[mid] < rec_id {
			lo = mid + 1
		} else {
			hi = mid - 1
		}
	}
	return -1
}

// claim_echo_locked confirms the emission this frame is the echo of, and reports whether it
// found one. The matching rules (one-shot, oldest first, width-exact) and why they are what they
// are live in blobly/wiretap. Caller holds app.mu.
fn (mut app App) claim_echo_locked(monitor int, iface string, f transport.CanFrame, t_ms f64) ?wiretap.Claim {
	app.expire_pending_locked(t_ms)
	return app.taps.claim(monitor, iface, f, t_ms)
}

fn (mut app App) clear_trace() {
	app.mu.lock()
	app.reset_trace_locked()
	app.trecs = []
	app.recheck_trace_locked()
	app.trace_ident_have = false // the next Dump asks the image again
	app.trace_ident_asked = false
	app.rx = 0
	app.tx_count = 0
	app.tx_sim_count = 0
	app.tx_epoch++
	for i in 0 .. app.chans.len {
		app.chans[i].rx = 0
	}
	app.mu.unlock()
}

// toggle_record starts capturing frames, or stops and writes them to a candump .log.
// recordings_dir is where captures are written AND where File > Open Recording starts — one
// value, because the write side and the read side of the same feature disagreeing about where
// recordings live is exactly how a fresh capture became invisible to the picker. Beside the
// open project; for an unsaved project, projects/ (the picker's own fallback), then the CWD.
fn (app &App) recordings_dir() string {
	if app.proj_path != '' {
		return os.dir(app.proj_path)
	}
	if os.is_dir('projects') {
		return os.abs_path('projects')
	}
	return os.abs_path('.')
}

// fresh_rec_path picks a collision-proof destination — timestamped, -N suffix within the
// second — and RESERVES it by creating the file on the spot. Choosing without reserving left
// the whole capture interval as a race window: a second app instance recording beside the same
// project in the same second saw the name as free and truncated whichever capture finished
// first. Creation shrinks that window to the microseconds between the exists() probe and the
// create (vlib's open_file has no O_EXCL to close it entirely — its mode parser ignores
// unknown letters, verified, so 'wx' silently means 'w'). Reserving up front also means an
// unwritable destination fails AT THE RECORD PRESS, not after an hour of capturing.
// A crash mid-recording leaves the reserved file empty; it is timestamped and gitignored.
fn (app &App) fresh_rec_path() !string {
	dir := app.recordings_dir()
	stamp := time.now().custom_format('YYYYMMDD-HHmmss')
	mut path := os.join_path(dir, 'recording-${stamp}.log')
	mut n := 2
	for os.exists(path) {
		path = os.join_path(dir, 'recording-${stamp}-${n}.log')
		n++
	}
	mut f := os.create(path)!
	f.close()
	return path
}

// write_rec_locked=false snapshot writer: WRITE FIRST, DISCARD ON SUCCESS. The buffer used to
// be emptied before the write, so a full disk threw away up to 200k captured frames with only
// a toast to say so.
fn (mut app App) write_rec(entries []canlog.LogEntry, path string) bool {
	mut lines := []string{cap: entries.len}
	for e in entries {
		lines << canlog.format_line(e)
	}
	os.write_file(path, lines.join('\n') + '\n') or {
		app.notify('record write failed: ${err} — frames kept; press Record to retry the save')
		return false
	}
	app.mu.lock()
	app.rec = []
	app.rec_ids = [] // WITH the buffer: a stale id list makes the next retraction index past
	// the end of a shorter buffer, which panics rather than mislabels
	app.mu.unlock()
	app.notify('recorded ${entries.len} frames -> ${path}')
	return true
}

fn (mut app App) toggle_record() {
	if app.recording {
		app.mu.lock()
		entries := app.rec.clone()
		app.recording = false
		app.mu.unlock()
		app.write_rec(entries, app.rec_path)
	} else {
		app.mu.lock()
		frozen := app.rec.clone()
		app.mu.unlock()
		if frozen.len > 0 {
			// A non-empty buffer while not recording is a capture whose write FAILED. This
			// press retries the save — it does not arm a new capture, because rearming let
			// live frames append to (and, at the 200k cap, evict from) the very frames the
			// failure path had promised to preserve (codex #128 r1). And it retries to the
			// path ALREADY RESERVED for this capture: allocating a fresh name left the
			// reserved file behind empty, so the picker showed two files for one capture and
			// a later reader could open the wrong one and conclude frames were lost.
			app.write_rec(frozen, app.rec_path)
			return
		}
		path := app.fresh_rec_path() or {
			app.notify('cannot create a recording file here: ${err} — not recording')
			return
		}
		app.mu.lock()
		app.rec_ids = []
		app.recording = true
		app.rec_path = path
		app.mu.unlock()
		app.notify('recording -> ${path}')
	}
}

// note_self_sent_locked says, once per message per wire per run, that a frame this app HAS PUT on the
// wire carries a message the project's `verify:` lists (#95).
//
// CALLED FROM THE SEND'S SUCCESS PATH, not from note_emit. note_emit runs BEFORE the driver has
// the frame — deliberately, so a monitor cannot see an echo the record does not yet cover — and
// a send that is then refused (a listen-only wire, a frame the backend rejects, a transmit queue
// that stays full) retracts its row. Latched from there, a refusal produced a warning about a
// frame that never existed AND consumed the once-per-run latch, so the real transmission later
// in the same run could no longer report (codex on #289).
//
// Caller holds app.mu (note_sent).
//
// Cheap first: most projects publish no `verify:` at all for a wire, and this runs on every
// emission — so the empty-set case costs one map lookup and nothing else. The database walk
// behind verify_covers is what recognises a live J1939 id, whose priority and source address the
// DBC does not carry, and it is reached only for a wire that has entries to match against.
fn (mut app App) note_self_sent_locked(iface string, dest string, f transport.CanFrame) {
	if f.rtr {
		return
	}
	cover := app.verify_cover[dest] or { return }
	if cover.names.len == 0 {
		return
	}
	// THREE MAP LOOKUPS AT WORST, which is the point of the index: this runs on every successful
	// transmission, including high-rate simulation, generator and replay traffic that has
	// nothing to do with the verified message, and it runs under app.mu.
	hit := cover.covers(f.id, f.extended) or { return }
	// Latched on the MESSAGE `verify:` names, not on the id off the wire: a J1939 message arrives
	// under as many wire ids as there are source addresses, so keying on the id would say a
	// once-per-message line once per address.
	said_key := '${dest}|${hit}'
	if said_key in app.verify_said {
		return
	}
	app.verify_said[said_key] = true
	app.log_append_locked('${iface}: ${sim.self_sent_warning(cover.name_of(hit), f.id, f.extended)}')
}

module main

import os
import sync
import time
import runtime
import blobly.player
import blobly.project
import logfile
import loadrule
import watchrule
import pickrule
import blobly.transport
import gaterule
import txhealth
import diaghold
import blobly.wiretap
import blobly.candb
import prefs
import blobly.sysview
import blobly.telem
import blobly.sim
import blobly.canlog
import blobly.doip
import blobly.j1939
import blobly.cyclic
import blobly.nm
import rowrule
import tracecolor
import cyclerule
import vgui
import blobly.uds

const diag_tx_id = u32(0x7E0)
const diag_rx_id = u32(0x7E8)

const trace_cap = 2000

// Where a frame came from, OBSERVED rather than declared. On a normal bench three parties put
// frames on one wire — us as tester, us as the simulated surroundings, and the real ECU — and
// they all arrive at the monitor identically. Deriving the label from the project ("this id
// belongs to a sim node") would paint a real ECU's frame as simulated the moment it shares an
// id with one of ours, which is the single collision most worth catching.
// The labels and the matching live in blobly/wiretap, where they can be tested: this file is
// compile-linked by CI but never run by it.
// Identities for emissions made while the trace is paused: tracked (so their echoes are still
// recognised as ours) but with no row to mark. They come from the TOP of the range, which the
// row counter — one increment per appended row — can never reach, so the two can never collide
// and row_index_locked maps them to -1 without a special case. They must still be UNIQUE: with
// one shared value, retracting a failed send would forget an unrelated emission that was still
// waiting for its echo.
const ghost_base = u64(1) << 63

// No recording entry was written for this emission (see note_emit's second return value).
const rec_none = u64(0xFFFF_FFFF_FFFF_FFFF)

const org_tx = wiretap.tx
const org_tx_sim = wiretap.tx_sim
const org_rep = wiretap.rep
const org_rx = wiretap.rx

struct App {
mut:
	mu    AppLock
	chans []Chan
	trace []TraceRow
	// The render loop's per-frame snapshot of the three above, taken under app.mu and read
	// for the rest of the frame without it. GUI thread only. Kept, not cloned, so a frame
	// allocates nothing to draw the trace (main.v).
	snap_rows  []TraceRow
	snap_gheld []cyclerule.Held[TraceRow] // gheld, taken with snap_rows when held_wanted
	snap_gchg  []tracecolor.Changes       // gheld_chg, taken with it
	held_taken bool                          // whether this frame's snapshot took it
	snap_held  []TraceRow  // its rows, built from it after the snapshot (held_rows)
	snap_hmeta []HeldMeta // their groups' measurements and verdicts, by TraceRow.held
	snap_trecs []TRec
	snap_dumped ToolTarget // trace_dumped, taken with snap_trecs
	snap_dump_gen u64 // trace_dump_gen, taken with snap_trecs
	snap_chans []Chan
	// the names of the rows whose traffic is in the trace (RowKind.traced), in project order and
	// enabled or not — the order buses take their colours in (tracecolor), so ticking a row moves
	// no colour; refilled with snap_chans
	bus_order []string
	bus_own   []u32 // each bus_order row's own colour, 0 where it states none
	bus_cols  []u32 // the colour each takes (tracecolor.assign)
	// each row's project `enabled`, beside snap_chans: what the Buses tick shows (tickrule)
	snap_model_en []bool
	// The grouped Trace view's groups, kept between frames so that a repaint clears and refills
	// them rather than allocating them afresh (panel_trace.v; each view's index of them by key
	// is its GView.idx). GUI thread only.
	ggroups []GAgg
	gorder  []&GAgg // ggroups in the order drawn, rebuilt per repaint
	gchg    []tracecolor.Changes // each group's change times, by GAgg.chg
	glabels map[string]GLabel
	// the Trace and the Trace (filter) view's open groups and menu (GView)
	gview  GView
	fgview GView
	gfirst []int // each group's first line, by its place in gorder
	// The menu-bar wordmark: GL texture id + width/height ratio, 0 until load_logo ran.
	logo_tex    u32
	logo_aspect f32
	// Emissions still waiting for their echo, and the bookkeeping that lets one confirm its own
	// row: `trace_seq` is the next row's identity, `trace_base` the identity of trace[0].
	taps wiretap.Ring
	// Per RECORDING, for this run: whether a worker is alive, and whether it already ran to
	// completion. One marker cannot carry both — deleting it on exit made a finished group look
	// like one that needs starting, so enabling any unrelated channel restarted it; keeping it
	// made a group that had stopped unrestartable. Guarded by app.mu like the rest of App.
	replay_state map[string]ReplayState
	replay_token u64 // monotonic; identifies which worker owns a replay_state entry
	// Which recording is driving which destination, so two never reach one wire.
	// Destination -> the recording whose worker currently OWNS that wire. Keyed by
	// transport.destination_key(), not by the interface string: two spellings of one device are
	// one destination, and a table keyed by the spelling would hand the same wire to two
	// workers. It holds the entry until the worker's ownership-checked cleanup runs, so a
	// destination stays reserved while a stopping worker is still draining its last batch.
	replay_owner map[string]ReplayOwner
	// In-process consumers (simulated ECUs, diagnostic responders) per interface: how many were
	// spawned, and how many have actually attached to the bus. Counted on the spawn line itself
	// rather than by a second walk over the configuration -- the branches that decide what gets
	// spawned are intricate, and a separate count of them would be a second opinion to keep in
	// step.
	consumers_want  map[string]int
	consumers_ready map[string]int
	// …and the ones that could NOT attach, counted apart. Folding a failure into `ready` let the
	// gate open on it: the recording then transmitted its opening stimuli with the simulated ECU
	// absent, which is an incomplete experiment that looks like a normal start.
	consumers_failed map[string]int
	trace_seq        u64
	trace_base       u64
	// trace_seq as of the last reset OR Start — the base a pushed row's displayed idx is frozen
	// against (see TraceRow.idx). trace_seq itself deliberately survives resets (an in-flight
	// echo must stay unresolvable, never confirm a new run's row); this base is what makes idx
	// read as "frame number of this measurement" anyway, and Start resets it too, so a live run
	// after a trimmed import starts at 0 instead of the file's frame count. Distinct from
	// trace_base, which additionally advances on every ring trim.
	trace_run_base u64
	ghost_seq      u64                    // identities for emissions made while paused (see ghost_base)
	tx_mutexes     map[string]&sync.Mutex // per-interface send order (see TapBus.tx_mu)
	// Stable identity for recording entries, exactly like trace_seq/trace_base for rows: the
	// buffer is trimmed by re-slicing, so a plain index does not survive.
	rec_seq u64
	// what each provisional echo claim saw when it was read (EchoObs), by the id the wiretap
	// keeps for it: a fixed ring, so an id it no longer holds reads as unknown
	echo_obs   []EchoObs
	echo_obs_n u64
	rec_ids []u64 // one per app.rec entry, so an entry is found by IDENTITY not by offset
	// Guards tx_mutexes ALONE, deliberately not app.mu: open_tap is called with app.mu held
	// (set_sender_bus retargets a generator mid-run under the lock), and app.mu is not
	// reentrant — taking it again inside the tap constructor deadlocked the GUI thread.
	tx_map_mu sync.Mutex
	gcount    map[string]u64 // persistent per-group frame totals (survive the ring trim)
	gcount_gen u64 // moves when gcount is made afresh, so the GUI thread's copy is too
	// The GUI thread's copy of gcount, brought up to date each frame (snap_gcount_locked).
	snap_gcount     map[string]u64
	snap_gcount_gen u64
	// What each group kept of its rows that left the ring, so the grouped view still shows a
	// group whose frames are all older than the ring's (trace_held.v). Cleared with the trace.
	gheld    []cyclerule.Held[TraceRow]
	gheld_at map[string]int // each group's place in gheld, by its key
	gheld_seq map[u64]int   // the place of the group holding each held row, by the row's seq
	gheld_chg []tracecolor.Changes // each held group's byte changes, at its place in gheld
	gheld_chg_was []tracecolor.Changes // and before its newest frame was noted
	// One control block per RUNNING replay group (key = the group's spawn token, the same
	// identity ReplayState uses). The worker registers it at spawn and removes it on exit;
	// the Replay panel reads status and writes commands through it, all under app.mu — the
	// worker's Player itself never leaves the worker's stack.
	replay_ctls map[u64]&ReplayCtl
	// The seek slider's in-drag values, latched per group: ImGui does not write the backing
	// variable on the release frame, so a per-frame local re-seeded from the live position
	// committed "seek to where you already are" on every release.
	replay_seek map[u64]f32
	// The loop checkbox's pending target, latched per group until the worker publishes it.
	// A checkbox states a VALUE, so rendering it from the published `repeat` while a command is
	// in flight showed the old one for up to two worker ticks -- and a second click meant to
	// undo the first read that stale box and re-sent the SAME target, so the undo was swallowed
	// (codex #160 r2). GUI-thread state, like replay_seek above and pruned beside it.
	replay_loop map[u64]bool
	// Joined text for the three panels that render selectable console output, rebuilt only when
	// the matching *_gen moves (net#153). GUI-thread state, like the replay latches above.
	log_cache    LogCache
	// the Diagnostics panel's table: its copy of diag_log's entries (taken when diag_gen moves)
	// and its controls (diag_log.v). GUI-thread state.
	diag_rows     []DiagRow
	diag_rows_gen u64
	diag_tbl      DiagTableUi
	script_cache LogCache
	flash_cache  LogCache
	// Scan results for the Configure replay row, keyed by channel index — index-bound display
	// state, dropped by drop_index_bound_ui() at every event that shifts indices. Under mu: the
	// scan worker fills an entry from its thread.
	replay_scans map[int]&ReplayScan
	// The stopped Replay panel's precomputed grouping (see replay_view_groups): rebuilt when
	// replay_view_gen moves past replay_view_built. gen starts at 0 and rebuild_from_proj
	// bumps it, so the load in main() already leaves built(0) != gen(>=1) — the first frame
	// builds.
	replay_view_gen   u64
	replay_view_built u64
	replay_view       []ReplayGroupView
	trecs             []TRec
	trace_dump_gen    u64 // moves with every dump written into trecs: the chart fits a new one
	rx                u64 // total across channels
	rev               u64
	running           bool
	dbs               []candb.Database // all loaded DBCs (union; trace/symbol decode)
	dbs_paths         []string         // resolved file path per dbs entry (editor save target)
	// Live run workers reading the RUNTIME VIEW lock-free — app.dbs, and app.chans / app.senders
	// beside it. Those arrays are replaced wholesale by rebuild_from_proj, so this count is the
	// answer to "may the runtime view be replaced now?". app.running is NOT that answer: stop()
	// clears the flag, closes the buses and returns while its workers are still on their way out
	// — inside a 200 ms recv, a driver close, or a last batch. The rule is stated and tested in
	// cmd/blobly_net/drainrule.
	//
	// RESERVED BY THE SPAWNING THREAD, released by the worker in a defer. A worker that has not
	// been scheduled yet, or is inside a slow open — a CANsub open is seconds — has registered
	// nothing of its own, so a census the workers keep for themselves is blind to exactly the
	// ones a project switch is most likely to race (#125).
	//
	// It was `dbc_readers`, and counted rx loops only, from AFTER their open. The DBC editor and
	// the System panel already gated on it: both were right about the hazard and short by two
	// workers, since sim_loop and the generators' loops read app.chans and app.senders the same way.
	// SPLIT IN TWO, because the drain covers one of them and must never cover the other.
	//
	// run_workers are the workers a RUN owns — rx_loop, sim_loop, the generators' wire loops and
	// the pending-echo expiry (gen_wire.v), the diagnostic and UDS node servers, a replay group,
	// the DoIP watcher, the Diagnostics panel's connection holder (diag_hold.v) and a LIN bus's
	// worker (lin_panel.v). stop() ENDS them but does not wait;
	// rebuild_from_proj waits, because that is the operation that replaces what they read, and
	// waiting in stop() would put ~200 ms — or seconds, against an adapter that has gone — on
	// the GUI thread for every Stop. So `!app.running` is not on its own a licence to replace
	// the runtime view: going through rebuild_from_proj is.
	//
	// tool_readers are the workers the OPERATOR starts and a run does not own: a Lua script, a
	// flash, a shell command, a trace dump. Every one of them reads the
	// same arrays — most through bitrate_iface, which walks app.chans unlocked — and none is
	// ended by Stop: a script is explicitly allowed to outlive it and can run for minutes. So
	// they are counted for the "may the runtime view be replaced" question and excluded from
	// the wait, because waiting for one would hang on the operator's own tool. The DBC editor
	// and the System panel have gated on exactly this since long before #107, under the name
	// dbc_readers; what is new is that the bucket is COMPLETE rather than being the script
	// alone — three review rounds each found another worker nobody was counting.
	run_workers  int
	tool_readers int
	dbs_by_iface map[string][]candb.Database // per-channel DBCs (generator message picker scope)
	// each row's databases by row index, carrying the row's `fill:` (project.Channel.row_db):
	// what a generator's frame is built from, over its target rows (SenderRT.rows)
	dbs_by_row [][]candb.Database
	// every row's own `manifest:`, as read (tool_target.v): a node a row describes is a target of the
	// Trace Chart and the Shell on that row, beside the nodes the system model describes
	row_mans []sysview.RowManifest
	// Monotonic ns anchor for every row/record timestamp. Was `t0 i64` in ms via time.ticks(),
	// which quantised t_ms to whole milliseconds — a 1 kHz bus showed every frame at the same
	// stamp as its neighbour, and an FPS column computed from those stamps divides by zero.
	// t_ms stays f64 MILLISECONDS everywhere (charts, echo windows, telemetry all consume it);
	// only the clock behind it gained the missing decimals.
	t0_ns     u64
	wake_ms   i64
	last_wake i64
	// CLEARED BY rebuild_from_proj, not only rewritten at Start: a different project has
	// different `verify:` entries, and a Lua script's surviving bus can send on the same wire
	// after a Stop and a load. Judged against the old coverage it named a message the current
	// project does not list (codex on #289).
	//
	// Messages already reported as self-sent (#95), keyed by destination and message so each
	// wire says it once and two wires each say their own. On the APP and not on the VerifySet
	// that decides it: a set is built per rx_loop, so a reader handoff would rebuild it and repeat
	// a line that claims to be once per run — the same reason
	// the teardown carries health, cadence, diagnostics and load to the successor. Guarded by
	// app.mu; reset at Start with the other per-run state.
	verify_said map[string]bool
	// Per-WIRE fault-ladder state for the taps that ask it (#142, cmd/blobly_net/txhealth).
	// Keyed by transport.wire_key, because a fault belongs to the controller and several taps
	// share a wire. Guarded by app.mu; reset at Start with the other per-run state.
	tx_health map[string]&txhealth.Gate
	// Wires whose ONE reader failed to open, keyed by transport.wire_key. A per-WIRE fact, not a
	// per-row one: `start()` gives a wire one reader however many rows alias it, so recorded on
	// the chosen row alone every sibling looked monitored-and-fine and the wire read as owned
	// (#142, codex round 4). Cleared under the lock that publishes a run, since a new run opens
	// everything again. Guarded by app.mu.
	rx_open_failed map[string]bool
	// Which wires have already been told that their ladder cannot be read at all — the
	// needs_reader backends, said once per wire per run. A latch like verify_said beside it, and
	// reset in the same places.
	tx_health_noted map[string]bool
	// What each wire's `verify:` describes, INDEXED — built by start() from every SimCfg on the
	// destination, before a single emitter is released, and only read afterwards. Asked by
	// note_self_sent_locked on each successful send, which is why it is an index and not a walk: the
	// predicate it replaced scanned every message of every database on the wire, under this
	// mutex, for every frame. Keyed by transport.destination_key.
	verify_cover map[string]sim.Coverage
	proj_path    string
	proj_name    string
	dark         bool = true // theme
	paused       bool
	// J1939 (#171): read 29-bit ids as priority/PGN/source-address, rejoin transport-protocol
	// messages, follow address claims — PER WIRE, and chosen rather than inferred from the ids
	// (cmd/blobly_net/j1939.v says why). `j1939_dbs` is what the databases on each wire
	// declare (keyed by transport.destination_key; recomputed by every rebuild), `j1939_any`
	// whether any loaded database does (the answer for a wire the map cannot place), and
	// `j1939_override` the Trace panel's tri-state tick, which only a project load clears —
	// a bool here was overwritten by every Save (self-review of #171). All read by the RX
	// loops under app.mu at every push, written by the GUI thread under it.
	j1939_dbs      map[string]bool
	j1939_any      bool
	// Network management (nm.v): each CAN wire's NM configuration and its tracker, keyed by
	// transport.destination_key — published at Start and, while stopped, by the open panel;
	// fed by the RX loops under app.mu. `nm_rec` is an imported recording's, per recorded bus,
	// on the recording's clock up to `nm_rec_end`.
	nm_cfg     map[string]nm.Config
	nm_trk     map[string]&nm.Tracker
	nm_rec     map[string]&nm.Tracker
	nm_rec_end f64
	nm_cfg_at  f64 // when the stopped panel last re-read the configuration (host ms)
	// Which node each frame or datagram came from (heard.v): `ear` published at Start from the
	// model the run is described by, `heard` each node's last one this run (host ms), fed by the
	// RX loops under app.mu and read by the System panel.
	ear   sysview.Ear
	heard map[string]Heard
	// the System panel's copy of them and of the simulated nodes, and when it was taken (host
	// ms, -1 to take it at the next frame)
	heard_snap  map[string]Heard
	heard_known map[string]bool
	heard_sim   map[string]bool
	heard_at    f64 = -1
	// The SOME/IP events the same model declares (events.v), what this run heard of each, and the
	// panel's copy of that, taken with heard_snap.
	events     sysview.EventTable
	event_seen map[string]EventSeen
	event_snap map[string]EventSeen
	// the panel's views, rebuilt a few times a second (draw_nm), and when (host ms)
	nm_views     []NmSection
	nm_view_note string
	nm_view_at   f64
	j1939_override J1939Gate
	// Who holds which J1939 address, per wire (keyed by transport.destination_key for a live
	// bus, by the recording's own label for an import). Filled from Address Claimed frames by
	// whichever reader saw them; read at every push for the row's reading. Reset with the trace
	// and at Start, so a directory learned from a FILE never labels live frames.
	j1939_nodes map[string]j1939.Directory
	// The transport-protocol listener per wire (j1939_obs_locked), reset with the directory.
	j1939_obs map[string]&J1939Obs
	// CAN TP per wire (ctp_obs_locked): which identities its databases carry by CAN TP and the
	// transfers in progress on them. Reset with the J1939 listeners, and when the databases change.
	ctp map[string]&CtpObs
	// The name cell per wire and id on a J1939 wire — `EEC1  PGN 0xF004 SA 0x00 Engine` — so the
	// RX path formats each once (j1939_display_locked). Dropped per wire when its directory
	// changes, wholly when the databases or the override do.
	j1939_labels map[string]&LabelCache
	// Which rejoined parameter groups have been said to decode against nothing because their
	// definitions disagree (`candb.pgn_message_in`), by observed wire (live destination or
	// recorded bus), PGN and source — once each, reset wherever the labels are, since it too is
	// a fact about the databases.
	j1939_undecoded map[string]bool
	// transport.destination_key per interface, for the emit path (dest_cached_locked). Reset with
	// the runtime view.
	dest_cache map[string]string
	// Each configured CAN wire's databases, as indices into `dbs` in lookup order (scope.v):
	// built once per runtime view, because the decode of every row, watch and selection asks
	// it per frame and resolving it costs file-system calls per channel and database.
	wire_dbs   map[string][]int
	recording  bool
	rec        []canlog.LogEntry // captured while recording; written on stop
	// What WE put on the wire, split the way the trace splits it: the tester's own sends and
	// the simulation's are different facts, and one merged number re-collapses them in the one
	// place a user looks first. Counted at the tap (note_emit), so every emitter counts —
	// including the ones that never call tx_on. REP is not counted: nothing was transmitted.
	tx_count     u64
	tx_sim_count u64
	// Bumped whenever the counters are zeroed. An emission carries the epoch it was counted in,
	// so a send that fails AFTER a Clear cannot take its refund out of the new session's total
	// (the counters are aggregates — they cannot tell whose count they are giving back).
	tx_epoch  u64
	logs      []string           // Log panel (status/events, newest last)
	log_gen   u64                // bumped on every append/trim of logs -- the Log panel's cache key
	// panel visibility (View menu)
	// Default workspace is intentionally minimal: Buses + Trace + Log. Everything else is
	// off and toggled on via the activity bar / View menu (its dock slot is still reserved).
	show_buses    bool = true
	show_sim      bool
	show_symbols  bool
	show_trace    bool = true
	show_ftrace   bool
	show_tchart   bool
	show_signals  bool
	show_graphics bool
	show_diag     bool
	show_gen      bool
	show_script   bool
	show_network  bool
	show_stats    bool
	show_perf     bool
	show_nm       bool
	show_lin      bool
	perf          PerfView // the Performance panel's samples (panel_perf.v)
	show_log      bool = true
	show_replay   bool
	help_cache    map[string]string = map[string]string{} // markdown file -> contents (read once)
	// Signals selection + Graphics watch list (UI-thread only; RX never touches these)
	sel_id        int = -1 // selected message id (-1 = none)
	sel_ext       bool
	sel_wire      string  // the wire the selection came off (#330); '' = picked from a database, bound by bind_selection
	sel_da        int = -1 // and its receiver, where a PDU2 identifier cannot carry one
	sel_db        int = -1 // the database the selection was picked from (-1: from a row), which bind_selection binds by
	sel_tp        bool    // the selection is a rejoined TP message, not a frame (see Watch.tp)
	watch         []Watch // signals plotted in Graphics
	plot_win      f32  = 5    // Graphics x-window in seconds (0 = full history / autofit)
	plot_multi    bool = true // Graphics Y: per-signal real axes (up to 3) vs one shared axis
	trace_grouped bool = true // Trace: grouped-by-id (expandable) vs chronological
	trace_bus     string    // main Trace: show only this bus (channel name); '' = all
	ftrace_bus    string    // Trace (filter) panel: show only this bus; '' = all
	fwatch        []FrameId // Trace (filter) watch list — frames added from Trace/Symbols
	// TX buses — one open bus per channel iface, created at Start. Generators fire on their
	// own target bus (its channel, or a `bus:` override); the Send panel defaults to
	// send_iface (the first monitor channel).
	tx_buses          map[string]transport.Bus
	send_iface        string
	qs_iface          string // Quick send target bus (a channel iface); '' = send_iface default
	qs_row            int = -1 // the ROW the Quick Send combo picked: two rows may share qs_iface
	qs_format         transport.FrameFormat // Quick send's per-frame format (#203); .wire = as declared
	send_id_buf       []u8
	send_data_buf     []u8
	trace_filter_buf  []u8   // Trace substring filter
	trace_grouped2    bool   // second Trace (filter) panel: own view mode
	trace_filter2_buf []u8   // second Trace (filter) panel: own filter
	symbol_filter_buf []u8   // Symbol Browser search
	rec_path          string // FULL path Record writes on stop; chosen at start so the UI can show it
	// The recording the trace is SHOWING ('' = live). Importing one also PAUSES the capture:
	// the label alone let live frames keep pouring into the same ring, trimming the file's rows
	// away within seconds on a busy bus while the chip still named the file, and summing file
	// and live counts into one gcount total. Cleared by reset_trace_locked and by Start.
	viewing_rec string
	// Its full path, so the J1939 gate can re-import the file it changes the reading of
	// (meaningful only while viewing_rec is set).
	viewing_rec_path string
	// Diagnostics (UDS on a worker thread)
	diag_did_buf []u8
	diag_sel     int // which DiagTarget the panel addresses (index into the CURRENT list)
	// The selected target's LABEL, which is what the worker resolves by. An index is not an
	// identity: a hosted entity can lose its listener between the click and the worker running,
	// the list is rebuilt without it, and the same index then addresses a DIFFERENT ECU whose
	// answers are reported as the selected one's.
	diag_sel_key string
	diag_auto    DiagAutopress // BLOBLY_DIAG_PRESS dev hook (diag_auto.v); GUI thread only
	plot_auto PlotAuto // BLOBLY_PLOT (plot_auto.v)
	// the last view diag_publish_view handed the holder; GUI thread only
	diag_pub_open bool
	diag_pub_key  string
	diag_plan    []DiagTarget // what start() actually spawned, per bus
	// The DTC tab (diag_dtc.v), GUI thread only: its controls, and the system.toml that names the
	// targets' DTCs and DIDs — the System panel's when one is loaded there, else the one
	// sysview.find_system finds for the project (`diag_sys_key` says for which).
	dtc_ui       DtcUi
	did_ui       DidUi
	unlock_ui    UnlockUi // the General tab's security level (diag_unlock.v)
	diag_sys     sysview.System
	diag_sys_ok  bool
	diag_sys_key string
	diag_sys_print      string // what diag_sys_targets were last published from (diag_dtc.v)
	// the system's nodes as targets on the running channels named after their buses; written by
	// the GUI thread, read by the holder too (diag_targets), so guarded by mu
	diag_sys_targets []DiagTarget
	diag_sys_ident   string // diag_sys_key as last published, under mu: the holder's view of it
	// the system is loaded and describes no node on the default 0x7E0/0x7E8 pair: its label says
	// a silence there is expected. Published with diag_sys_targets, under mu
	diag_sys_default_unknown bool
	// the wire the default 0x7E0/0x7E8 target was on in the last run (diag_note_default), GUI
	// thread only: where it stays once stopped
	diag_default_last string
	// the DTC and DIDs tabs' content height, unscaled px; the divider above the log drags it
	diag_tab_h f32
	// Hosted DoIP entities, by interface. Held so Stop can close the listeners: an entity that
	// outlived Stop would keep port 13400 bound, and the next Start would fail to bind against
	// the previous run of the same application.
	doip_hosts map[string]&doip.DoipServer
	// Which RUN a worker belongs to. app.running alone is not enough: Stop and Start inside a
	// supervisor's sleep leave it observing `true` throughout, so it survives into the next run
	// holding a server Stop already closed — and then deregisters the LIVE supervisor's target
	// and competes with it to bind. Incremented by every Start; a worker exits when it differs.
	run_gen u64
	// The run's LIN buses (lin_panel.v), one per enabled LIN row: replaced by Start on the GUI
	// thread, each one's worker publishing into its own under its lock.
	lin_runs []&LinRun
	// The Configuration window's File tab: the project's own TEXT, edited in place.
	//
	// Text and not a re-serialisation, because `to_yaml()` does not preserve comments and this
	// file is where a bench setup is explained to the next person. Saving re-writes exactly
	// what is in the box; `parse()` is used only to refuse a file that would not load.
	cfg_tab int // 0 = buses, 1 = file
	// The file's text (TextFile: which path the buffer holds, whether it has been TYPED IN since
	// — without that there was no way to tell "showing the file" from "showing edits", so every
	// staleness question had the wrong answer: a project switch or a structured Save left old
	// YAML on screen that Save would then write over the new file — and the parse error holding
	// a save back, in .err).
	cfg_file     TextFile
	cfg_text_len int // bytes loaded, to notice when the box is nearly full
	// per-generator send count — the frames its bus took — which the value sources that step per
	// send (counter/stepmod) ride and the Generators panel shows. Keyed by SenderRT.uid, so a
	// removal cannot shift one generator's count onto another and a send in flight always writes
	// back onto the generator it read. Cleared for a new project / a new run (reset_gen_state),
	// where the sequences legitimately restart. Read and written under app.mu: a generator's
	// entry writes it from its wire's loop (gen_wire.v) while the panel reads it.
	gen_send_n map[u64]int
	// the slots of its cycle each generator left out because its loop or its last send was late
	// (sim.slots_skipped), by SenderRT.uid, beside gen_send_n and under the same rules
	gen_skipped map[u64]u64
	// Bumped whenever gen_send_n is reset or the sender set is reordered. An entry captures it
	// when it is made and writes a count back only while it still matches: a send can be blocked
	// in the driver while a new run starts or the project is replaced, and its late write would
	// otherwise land in the new run's counts. The same generation-guard shape the rx ring uses.
	gen_state_epoch u64
	// the next generator identity to hand out (see SenderRT.uid)
	gen_next_uid u64
	// THE GENERATORS' LOOPS (gen_wire.v, #691): each generator with a CAN target is an entry of
	// the run's wire to its destination (gen_wires, by transport.destination_key), one sending
	// thread per wire, as a headless run's are. Written on the GUI thread under app.mu
	// (sync_gen_entries, stop), read under it by every other thread.
	gen_entries map[u64]&GenEntry
	gen_wires   map[string]&cyclic.Wire
	// Moves (atomically) whenever something an entry reads of the GUI before it sends changes —
	// a trigger or a cycle, a tap filed, failed or dropped, a row retired — so an entry trusts
	// what it read last until then (genrule.relook) instead of taking app.mu on every pass of
	// its wire's loop. gen_bump_locked moves it and wakes the wires.
	gen_rev u64
	// The epoch the time-based value sources (sine/sawtooth/stepmod) are evaluated from: set at
	// Start, so a restarted measurement begins at the same phase instead of one that depends on
	// how long the GUI happened to be open. 0 = never started.
	wave_t0_ns u64
	// #80: a reserializing Save (Buses tab) drops the .blobnet's comments. On the first such Save
	// we warn and remember the MODEL we warned about (its to_yaml); the next Save proceeds only
	// if the model is byte-identical — so any structured edit, load or revert since the warning
	// re-warns rather than silently confirming (codex #268). '' = no pending confirmation.
	reserialize_confirm string
	// The project file's bytes as this app last read or wrote them, and the on-disk version an
	// external-change warning was raised for: a model Save over a file another editor changed
	// since is refused once, then overwrites that version (codex #307 r21).
	proj_disk      string
	proj_disk_path string // which file proj_disk is the bytes of: the baseline is valid only for THAT path (Save As
	// to a new destination has none), and an empty file is a valid baseline (codex #307 r23)
	external_confirm string
	// When the project (or the File tab's text) was last written, in time.ticks(): the toolbar
	// shows "saved" beside the project name for a few seconds after, so a Ctrl+S is answered on
	// the screen the user is looking at and not only in the Log (#247).
	saved_at i64
	// Whether the Configuration window's File tab was actually DRAWN this frame — not merely
	// selected in a window that is collapsed or docked behind another. That is what decides
	// whether Ctrl+S means the text or the project (codex round 3 on #250).
	cfg_file_visible bool
	// Lines each console pane (Log, Flash, Diagnostics, Script) showed last frame, by widget
	// id: what tells draw_copyable_log that there is something new to follow.
	console_shown map[string]int
	// The session log file (logfile): every Log line, and what used to go only to stderr.
	// none when it could not be opened — the app runs anyway and says so in the Log.
	session_log ?logfile.Session
	// Named transmit taps whose open FAILED this run, by tx_bus_key — a terminal answer the
	// generator loop reads: a sender waiting for its own tap falls back to the wire's shared
	// one once its own is known not to come (codex round 6 on #257). Cleared at Start.
	tap_failed map[string]bool
	// File ▸ Save was chosen this frame: performed by poll_shortcuts after the panels have
	// drawn, for the reason given there.
	save_requested bool
	// Editor fields whose text could not be committed to the model, rebuilt by every commit_cfg.
	//
	// A REJECTED FIELD HAS TO REACH START, not merely the Log. Leaving the previous value in the
	// model is right — a typo mid-edit must not discard a good stored rate — but on its own it
	// puts the editor and the model into disagreement, and Start then opened the channel at a
	// rate the operator could no longer see anywhere on screen. Refusing while any field is in
	// that state is what makes "keep the old value" safe (codex #181 r5).
	//
	// IT DESCRIBES THE BUFFERS, so it dies with them. Every place that discards or rebuilds
	// cfg_bufs clears this too: commit_cfg returns early when the buffer count does not match the
	// channel count, so a list left over from a REPLACED project could never be recomputed — and
	// it blocked Start and Save on the newly opened one until the operator happened to make
	// another structured edit. An error about a project that is no longer loaded (codex #183 r1).
	cfg_invalid []CfgInvalid
	cfg_chans   int // channels the text yields; cached, because parsing per frame is not free

	// Script (Lua on a worker thread)
	script_path_buf []u8
	script_hooks    ScriptHooks // what a script reaches the app through, made once (main)
	senders         []SenderRT      // flattened project senders (Generators)
	gen_bufs        []GenBuf        // per-sender editable fields (parallel to senders)
	dirty           bool            // project (config or generators) changed since load/save (● modified)
	proj            project.Project // the loaded project, kept so Save can persist edits
	// Configuration editor (stopped-only) + its per-bus edit buffers (parallel to proj.channels)
	show_config bool
	// Settings ▸ Preferences… (#306): what the app remembers across runs, see settings.v
	show_prefs       bool
	prefs            prefs.Prefs // ui_scale lives HERE: the one field every panel reads (apply_ui_scale)
	prefs_editor_buf []u8
	prefs_file       string          // resolved once at load
	prefs_caption    string          // the dialog's fixed line, built at open
	prefs_broken     bool            // the file did not parse: never overwritten except from the dialog
	prefs_dirty      bool            // this session changed a preference the file does not have yet
	layout_file      string          // ImGui's imgui.ini, which the app writes itself (#308); '' headless
	layout_warned    bool            // a failed layout write is said once, not every settling period
	panes_dragged    map[string]bool // which panes THIS instance dragged (pane_moved): what the exit save writes
	cfg_bufs         []CfgBuf
	arxml_pick ArxmlPick // which CAN cluster of an ARXML a channel reads
	arxml_rates_said []project.RowWarning // arxml_rate_findings as of the last rebuild; Start says the enabled rows'
	arxml_import ArxmlImportUi // Import system from ARXML (#439)
	restbus_new  RestbusNewUi  // New rest bus (restbus_new.v)
	// Discover-interfaces dialog (add buses from detected transports)
	disc_open   bool
	disc_list_h f32 // the interface list's height in Discover, unscaled px (#306)
	disc_list   []DiscoveredIface
	disc_tick   []bool // parallel to disc_list
	// The local scan (sys CAN + list_interfaces), cached so a landing browse merges into it
	// rather than running it again on the render thread.
	disc_scan []DiscoveredIface
	// CANsub devices, found by an mDNS browse that waits its whole window (#235) -- so it runs
	// on its own thread, started by Refresh and by opening the dialog, never by the buttons that
	// only re-mark the list. A MAILBOX under `mu`, read and written under it on both sides:
	// `disc_cansub_started` is the browse most recently begun, `disc_cansub_landed` the one whose
	// answer is in `disc_cansub`/`disc_cansub_note`, `disc_cansub_shown` the one the list was
	// last built from. Busy is started != landed; a browse that outlived a newer one is dropped
	// because its generation no longer matches. Nothing else -- flags written on two threads
	// were the #84 class in the first cut (self-review).
	disc_cansub         []transport.Iface
	disc_cansub_note    string
	// WSL distributions a CAN bridge can be started in (#451), read at Refresh, and the bridges
	// connected when the list was last built — when that changes, the list is rebuilt so a
	// bridge's channels appear as it dials in.
	disc_wsl     []string
	disc_bridges string
	// Where BLOBLY_BRIDGE_LISTEN made the bridge listener listen, '' when it is not set (#587):
	// the Discover dialog's LAN section says it.
	bridge_listen_at string
	disc_cansub_started u64
	disc_cansub_landed  u64
	disc_cansub_shown   u64
	// DoIP entities, found by a vehicle identification request on a worker thread (it waits out
	// its window). A mailbox under `mu`: `disc_doip` is what every find heard, merged by
	// address and logical address (doip_key), `disc_doip_busy` the finds still out,
	// `disc_doip_note` the last one's outcome. The ticks and the host field are the GUI
	// thread's own.
	disc_doip          []project.DoipFound
	disc_doip_note     string
	disc_doip_busy     int
	disc_doip_gen      u64 // bumped by Refresh: a find begun before it is dropped when it lands
	disc_doip_tick     map[string]bool
	disc_doip_host_buf []u8 = mkbuf('', 64)
	cfg_rows_open      bool // dev hook (BLOBLY_CFG_ROWS_OPEN): bus rows start expanded
	// Vector HARDWARE, which is a different question from the list above. That one shows
	// interfaces this app could open; this one shows physical channels the driver reports,
	// including the ones nothing is mapped to yet — which are exactly the ones a fresh bench
	// needs and the only ones the interface list can never contain (#186).
	disc_vector []transport.VectorMapping
	// Whether the driver knows the application at all. Its own field rather than "is disc_vector
	// empty", because a bench with hardware and no mappings and a bench whose driver could not be
	// asked look identical from the list alone (#190).
	disc_vector_app_seen bool
	// The application channel number the operator typed. A buffer, not a proposed int: nothing
	// suggests a value, so "empty" has to stay distinguishable from "they chose 0" (#192).
	disc_vector_ch_buf []u8 = mkbuf('', 8)
	// The application channels the driver CONFIRMED empty, as a display string. Reported, never
	// proposed — see the panel.
	disc_vector_free string
	// Whether the operator has said they mean to CREATE an application channel that is not
	// registered yet. Off by default, and deliberately not remembered across a Refresh: it
	// authorizes the one write whose safety the driver cannot confirm, so it has to be an act
	// rather than a setting left on from last time (codex #192 r9).
	disc_vector_create bool
	// File browser (Open / Save As / attach DBC / attach manifest)
	fb_open     bool     // browser window shown
	fb_save     bool     // true = save mode (filename input), false = open mode
	fb_dir      string   // current directory
	fb_name_buf []u8     // filename (save mode)
	fb_sel      string   // the highlighted row: a FILE name in fb_dir (a click enters a folder; #270)
	fb_burst    pickrule.Burst // the click burst, and whether the listing moved under it (#270)
	fb_dirs     []string // the listing, filled by fb_refresh — not read from disk per frame
	fb_roots    []string // the drive dropdown: drives and WSL distributions, read with the listing (#306)
	fb_root_lbl []string // the drive dropdown's items: a placeholder, then one label per root
	fb_files    []string
	fb_path_buf []u8 // the folder, typed — Enter or Go navigates; a file path selects it where it lives
	// ACCEPTED extensions, plural — the caption the browser shows and the match it applies both
	// derive from this one list, so a picker can no longer advertise '(*.log)' while listing
	// .mf4, which is what the single-string version with per-case aliases did. Empty = any.
	fb_ext    []string
	fb_target string // action on OK: 'open' | 'saveas' | 'dbc:<ci>' | 'manifest:<ci>' |
	// 'system' | 'flash' | 'recording' | 'script' — keep this list in step with the four dispatch
	// sites in panel_config.v (open_browser, browser_confirm, the title, match_ext)
	sims        []SimCfg        // per-channel in-process simulation workloads
	sim_enabled map[string]bool // sim_key(channel, node) -> enabled (Simulation panel)
	uds_enabled map[string]bool // sim_key(channel, node) -> its diagnostic server answers (rowrule.answers)
	sim_rows    rowrule.Rows    // the rows both are keyed against (rowrule.rekey_sim)
	sim_gen     u64             // bumped when sim_enabled changes -> sim_loop rebuilds
	// worker-thread outputs (guarded by mu)
	// The Diagnostics panel's response table: one entry per request, and the connection events
	// and lines beside them (uds.ExchangeLog, diag_log.v). Bounded.
	diag_log    uds.ExchangeLog
	diag_gen    u64 // moves with every change of diag_log: what the table's copy is refreshed by
	// the newest entry the press in progress put there (its request's), which a line about that
	// answer annotates (diag_say_for); 0 = none yet
	diag_press_seq u64
	diag_busy   bool
	diag_last_push_ns u64 // monotonic stamp of the last diag_push, for the autopress hook's timing
	// The largest P2* each diagnostic target announced (its 0x10 answers), by DiagTarget.key.
	// Every connection the panel opens builds a new client — it is let go on a target change,
	// a Disconnect, a failure, a script or a Stop (diag_hold.v) — so without this the next
	// connection waited on the default P2* whatever the ECU had said (#356). Carried only to LOOSEN (uds.Client
	// .loosen_p2_star). `diag_epoch` moves with a project load and every press carries the value
	// it was sent under (DiagReq.epoch), so a press still in flight across one writes nothing into
	// the new project — not this map, not the DTC tab, not the log (diaghold.view_writable).
	diag_timing map[string]int
	diag_epoch  u64
	// The panel's held connection (diag_hold.v). The holder thread of the run `diag_hold_gen`
	// (0 = none) takes presses from `diag_q`; `diag_status` is its strip; `diag_view_*` is what
	// the panel shows, published by the GUI for the holder's release rule; `diag_tools` counts
	// the operator tools speaking UDS (a script, a flash), while which the panel holds nothing.
	// Every release reaches the holder as a command for its generation (`diag_cmds`).
	diag_q              chan DiagReq
	diag_hold_gen       u64
	diag_status         DiagHoldStatus
	diag_view_open      bool
	diag_view_key       string
	diag_tools          int
	diag_cmds           diaghold.Commands // releases for the holder generation they name (diag_hold.v)
	diag_released       diaghold.Mark     // the last release a holder has acted on
	diag_holders_alive  int               // holder threads not yet exited, this run's and any before
	dtc_view            DtcView           // the DTC tab's last read (diag_dtc.v), written by the holder
	did_view            DidView           // the DIDs tab's reads (diag_did.v), written by the holder
	script_log  []string
	script_gen  u64 // cache key for the Script panel's joined text
	script_busy bool
	// The Script panel's editor (#270): the Configuration File tab's edit box, over the script.
	script_edit     bool     // editor shown
	script_ed_h     f32      // the editor's height, unscaled px; the divider under it drags it (#306)
	script_file     TextFile // the script's text, edited in place
	trace_busy      bool     // a trace-dump transfer is in flight (single-flight guard)
	trace_recording bool     // Record toggle: the target's capture is armed (optimistic)
	trace_status    string   // last dump status line, shown by the Trace Chart
	trace_freeze    string   // last TraceRsp state/cause (why it froze: trigger vs stop), from rx_loop
	// Which manifest the image says it was generated with (op_ident, asked by every Dump): the raw
	// answer, judged against whichever manifest is loaded when drawn, since that may change
	// after the dump. rx_loop writes it; trace_dump_worker clears it and marks it asked.
	trace_ident       telem.IdentRsp
	trace_ident_have  bool
	trace_ident_asked bool
	trace_check       telem.DumpCheck // app.trecs against the manifest (recheck_trace_locked)
	trace_check_due   bool            // a dump landed: recheck on the GUI thread, never the worker's
	// The Trace Chart's target (tool_target.v): its selection, the core(s) it addresses (-1 = every
	// core its manifest lists), and the target as last drawn — published under mu for rx_loop,
	// which routes the target's replies, and the panel's commands
	trace_sel_key string
	trace_core    int = -1
	trace_tgt     ToolTarget
	// what was known of each other target's recorder while this one is shown — the core(s) it
	// addresses, whether they were armed, what was said of it — so returning to it offers Stop and
	// dumps what was armed; under mu, with the fields it keeps
	trace_kept map[string]TraceKept
	// the target the dump on screen was read from, written with app.trecs by the dump worker, so a
	// selection changed afterwards does not rename its lanes; `trace_man` is its manifest as the frame
	// snapshotted it with the records (snap_dumped), which the lane labels read on the GUI thread
	trace_dumped ToolTarget
	trace_man    telem.Manifest
	// the target the last op_ident was asked of (trace_ident is its answer), set by the dump worker:
	// its manifest is what the answer is judged against, whether or not that dump then succeeded
	trace_ident_of ToolTarget
	cursor_a        f64      // Trace Chart measurement markers A/B (µs); the swimlane drags them
	cursor_b        f64
	swim_gen        u64 // the dump the chart's axes and A/B were last fitted to (trace_dump_gen)
	// Shell (the target's CAN command line; one worker spawn per submitted line)
	show_shell        bool
	show_dbc          bool
	dbc_ed            DbcEd
	show_sys          bool
	sys_path_buf      []u8
	sys               sysview.System
	sys_loaded        bool
	sel_ecu           string // selected node in the System panel's ECU master-detail
	sys_ecu_h         f32    // height of the System panel's ECU panes in UNSCALED px (a UI-scale change keeps the proportion); the splitter below them drags it (#270)
	sys_topo_h        f32    // height of the System panel's topology view in UNSCALED px, 0 its content's at 100%; the splitter below it drags it
	topo_px           int    // the topology's text size in px, its zoom; 0 to fit its view's width and -1 all of it, no larger than 100%
	topo_base         int    // the panel's text size when topo_px was chosen, so a UI-scale change keeps the zoom
	topo_scroll_x     f32 = -1 // a scroll the topology view takes next frame, -1 none
	topo_scroll_y     f32
	topo_wheel        f32  // Ctrl+wheel over the topology not yet a whole zoom step (a touchpad's fractions)
	topo_pan          bool // the press now held on the topology began on no box, so a drag pans
	shell_buf         []u8   // the input line (persistent; edited in place by console_input)
	eth_target_buf    []u8   // the eth shell's board ip (session-only; manifest carries the port)
	eth_shell_session u16    // persists across commands: a fresh client restarting at session 1
	// would let a late reply to a timed-out command complete the NEXT one
	// the Shell's target (tool_target.v), by its key; the Flash panel's, a node whose CAN shell
	// takes `boot`, is its own
	shell_sel_key string
	flash_sel_key string
	shell_lines  []string          // scrollback (guarded by mu; the worker appends)
	shell_busy   bool              // single-flight: one command in flight at a time
	shell_follow bool              // new output arrived — pin the scrollback to the bottom next frame
	// Flash (UDS firmware download THROUGH the blobly bootloader — blobly/flash;
	// the bootloader itself is not field-updatable by design, docs/bootloader.md)
	show_flash     bool
	flash_img_buf  []u8     // image path: a wrapped mkimage .img or a raw .bin
	flash_base_buf []u8     // app-slot base address, hex (bootmap.h APP_BASE)
	flash_req_buf  []u8     // boot rx id, hex
	flash_rsp_buf  []u8     // boot tx id, hex
	flash_ver_buf  []u8     // sw_version, decimal (raw .bin only — .img carries its own)
	flash_log      []string // milestones + errors (guarded by mu; the worker appends)
	flash_gen      u64      // cache key for the Flash panel's joined text
	flash_busy     bool     // single-flight: one download at a time
	flash_done     int      // transfer progress, blocks (worker-updated)
	flash_total    int
}

// SenderRT is a project sender bound to its channel iface (Generators panel).
struct SenderRT {
mut:
	// A STABLE IDENTITY, assigned once when the generator enters the runtime set. Per-generator
	// state (the send and skip counts, its entry on a wire) used to be keyed by array INDEX, and
	// every removal shifted the rest onto each other's entries — a send in flight then wrote its
	// count onto a different generator. An index is a position, not an identity; this is the
	// identity.
	uid u64
	// WHERE IT LIVES: the channel this generator is nested under in the project file. Both facts
	// are kept because neither is an identity on its own (#97) — on a shared wire the interface
	// cannot say which of two channels the generator was written under, and the name cannot say
	// what to open. `iface` is the target when `bus:` is empty, and is rebound when the channel's
	// address is edited.
	//
	// `own_idx` is the one that carries a generator home on Save, because a NAME cannot either:
	// nothing enforces unique channel names, so two indistinguishable rows would see the first
	// absorb the second's generators and the second lose them on reload. Channels are only ever
	// appended to or deleted from (add_bus / remove_bus — there is no reordering), and remove_bus
	// restacks these, so the index stays the identity it looks like. `own` is kept beside it as
	// the answer when the index cannot be trusted, and as what the file actually reads.
	own     string
	own_idx int
	iface   string
	// WHERE IT SENDS, RESOLVED from `sender.bus` against the channels — see
	// project.resolve_sender_bus. Recomputed by resolve_sender_targets_locked whenever the bus
	// value or the channel set changes, and never derived at a call site: `bus:` now has two
	// accepted forms, and two call sites deriving the answer separately is precisely how the
	// picker and the save path came to disagree in the first place. It is also read by the
	// generator's entry before it sends, with app.mu held, where re-resolving would allocate a
	// channel list per frame (codex round 1 on #261).
	tgt    string // the interface to transmit on ('' = nothing resolved; the generator is skipped)
	chan   string // the channel whose frames these are ('' = no single channel owns the target)
	// …and its project ROW, -1 exactly when `chan` is '': the row's identity, which its transmit
	// tap is keyed by (tx_bus_key) and its bus chip lit by. The name is what the frames carry,
	// and two rows may share it with their interface (#575).
	chan_idx int = -1
	// what resolve_sender_bus had to say about `bus:` ('' when it settled on one row or a bare
	// wire): the Generators panel shows it beside the chips, which then light every row it
	// could be (rowrule.chip_lit)
	bus_note string
	// the rows whose databases its frame is built from (project.sender_target_rows), as the
	// headless runner's: its own row alone, the named rows, or every row on a named wire
	rows   []int
	sender project.Sender
	// edits of what its frame is built from — a signal's value or source, the message, the raw
	// id or payload, the format — each moving it under app.mu, so its entry builds a frame
	// afresh after one and otherwise sends the frame it built last (genrule.stale)
	edits u64
}

// target is the interface this generator transmits on — the RESOLVED answer, not a re-derivation
// of `bus:`. Empty when nothing could be resolved, which every caller already treats as "no bus".
fn (sr SenderRT) target() string {
	return sr.tgt
}

// GenBuf holds a generator's editable text fields (parallel to App.senders).
struct GenBuf {
mut:
	name_buf []u8
	key_buf  []u8
	id_buf   []u8 // raw (non-DBC) generators: CAN id (hex)
	data_buf []u8 // raw generators: payload (hex)
}

// CfgBuf holds one bus's editable text fields in the Configuration editor (parallel to
// app.proj.channels). Enums (adapter/mode/protocol) and checkboxes edit the model directly;
// only the free-text fields need a buffer.
// CfgInvalid is one editor field that would not commit, and WHOSE row it belongs to.
//
// THE ROW MATTERS BECAUSE THE TWO CONSUMERS DIFFER. Save writes the whole project, so a bad value
// anywhere is a bad value it would persist. Start opens only the ENABLED rows, and refusing the
// run over a disabled channel's field stopped otherwise-valid buses from running until an unused
// row was corrected — a channel that will never be opened cannot be a reason not to open the
// others (codex #183 r2).
struct CfgInvalid {
	// THE ROW INDEX IS THE IDENTITY, not the name. Channel names are user-editable and need not
	// be unique — config.v says so where the picker targets are invalidated, for this same reason
	// — so a by-name lookup let a rejected edit on ONE row refuse an enable on a different row
	// that happened to share its label (codex #183 r4). `app.chans` is rebuilt one entry per
	// project channel in order, so the index means the same row on both sides.
	idx  int
	name string // for the message only; never matched on
	why  string
}

struct CfgBuf {
mut:
	name_buf    []u8
	network_buf []u8
	address_buf []u8
	bitrate_buf []u8
	// The CAN-FD data phase. A BUFFER rather than a number with a zero default, because empty and
	// zero have to stay distinguishable: empty means "no separate data phase, run it at the
	// nominal rate", which is a real CAN-FD configuration and not an absent answer.
	dbitrate_buf []u8
	manifest_buf []u8
	dbc_buf      []u8 // "+ Add DBC" typed-path fallback
	// DoIP
	tester_buf []u8
	group_buf  []u8 // someip: the multicast group to join
	gif_buf    []u8 // someip: the interface the group is joined on
	ecu_buf    []u8
	vin_buf    []u8
	// Replay
	replay_src_buf   []u8
	replay_speed_buf []u8
	// the row's `withhold:` as typed, ids and ranges by commas; applied once it reads
	replay_withhold_buf []u8
}

// SimCfg is one channel's in-process simulation workload (simulated ECUs + its DBC).
struct SimCfg {
	iface string
	// The project row this entry came from: its identity, which the node ticks are keyed by
	// (rowrule.sim_key). Its name and interface are not one — two rows may share both.
	proj_idx int
	who      string // how the panel names the row: rowrule.label, its number where its name is shared
	// The channel this entry came FROM, whole. Recovering it by interface picks the first
	// match, and two channels can share one interface string — a `type: doip` channel with no
	// `interface:` keeps the CAN default `vcan0`, so a lookup could hand the DoIP entity a CAN
	// channel's identity and mark its diagnostic target as CAN, leaving the hosted entity
	// unreachable. The carrier is read from here, never re-derived.
	pch   project.Channel
	db    candb.Database
	nodes []project.NodeCfg
	// Protection to CHECK on this bus, from the channel's `verify:` block. Separate from the
	// nodes because the ECU under test is the one a rest-bus deliberately does not simulate.
	verify []project.ProtectCfg
	// The database PATHS this entry attached, so a recording can rebuild that entry's own view
	// from the currently-loaded (edited) databases rather than an interface-wide merge.
	db_paths []string
}

// Watch identifies one plotted signal. WHAT MAKES TWO OF THEM DIFFERENT is
// `cmd/blobly_net/watchrule`, with its test: the answer got narrower twice in one review (`tp`,
// then `wire`) and each time landed in some of the places that ask it and not others, which
// review then found one site at a time.
type Watch = watchrule.Ident

// db_indices_for_gate is `dbs_for_gate`'s list with each database's index in `app.dbs`, for a
// caller that must say WHICH of them answered a lookup — two on one wire can define the same
// message, and the answer alone cannot tell them apart.
fn (app &App) db_indices_for_gate(gate string) []int {
	// the placement, not the reading — `dbs_for_gate`'s rule, asked here too (gaterule)
	return app.wire_dbs[gaterule.placement(gate)] or { []int{} }
}

// wires_of_db lists the wires whose databases include the one at `di` — what a DBC edit is an
// edit TO. A file may be attached to several channels, and a watch belongs to a wire, so the
// edit reaches a rejoined watch only where that wire is one of these (watchrule.rewritten_by).
fn (app &App) wires_of_db(di int) []string {
	if di < 0 || di >= app.dbs_paths.len {
		return []
	}
	path := app.dbs_paths[di]
	mut out := []string{}
	mut seen := map[string]bool{}
	for c in app.chans {
		if c.kind != .can {
			continue
		}
		gate := transport.destination_key_for(c.adapter, c.iface)
		if gate in seen {
			continue
		}
		for raw in c.databases {
			if app.db_ref(raw) == path {
				seen[gate] = true
				out << gate
				break
			}
		}
	}
	return out
}

// watch_ident builds a watch's identity, and is the ONE place its parameter group is computed:
// a rejoined message is matched against a DBC edit by PGN (its own identifier is composed and
// the database's `BO_` may spell another source address), so a caller that built the struct by
// hand would have to remember that. None of them do; this does.
// moved_watch is a watch following its message to a new DBC identifier.
//
// A FRAME's watch takes that identifier, because its rows are it. A REJOINED one takes the new
// GROUP and has its identifier RECOMPOSED from it, keeping the sender and priority its own rows
// carry — because a rejoined row's identifier comes from the transfer on the wire, so writing
// the database's raw `BO_` id into it points the watch at a number no row carries, and leaving
// the group alone leaves it on one the file no longer defines (codex, once in each direction).
fn moved_watch(w Watch, new_id u32) Watch {
	if !w.tp {
		return Watch{
			...w
			id: new_id
		}
	}
	pgn := j1939.pgn(new_id)
	mine := j1939.decompose(w.id)
	// THE RECEIVER THE WATCH CARRIES, not one read back out of its identifier: a PDU2
	// identifier cannot encode one, so `da()` answers global there and a move from a broadcast
	// group to an addressed one lost the connection's receiver entirely — which is why the
	// watch carries it beside the identifier at all (codex).
	addressed := w.da >= 0 || (mine.pdu1() && mine.da() != j1939.addr_global)
	recv := if w.da >= 0 { u8(w.da) } else { mine.da() }
	// AND THE STORED FIELD FOLLOWS THE NEW GROUP'S FORM, or the watch covers nothing: it is
	// there for a receiver the identifier CANNOT hold, so a PDU1 group carries it in the
	// identifier and stores -1, while a PDU2 group stores it and composes without it. Kept
	// across the move by the spread, it was -1 on rows that have one and set on rows that do
	// not (codex, on the previous round's own fix).
	stored := if addressed && (pgn >> 8) & 0xFF >= 0xF0 { int(recv) } else { -1 }
	return Watch{
		...w.moved_to(pgn)
		id: j1939.compose(mine.priority, pgn, recv, mine.sa)
		da: stored
	}
}

fn watch_ident(id u32, ext bool, tp bool, wire string, da int, sig string) Watch {
	return Watch{
		id:   id
		ext:  ext
		tp:   tp
		wire: wire
		da:   da
		sig:  sig
		pgn:  if tp { j1939.pgn(id) } else { 0 }
	}
}

fn (app &App) is_watched(id u32, ext bool, tp bool, wire string, da int, sig string) bool {
	want := watch_ident(id, ext, tp, wire, da, sig)
	for w in app.watch {
		if w.same(want) {
			return true
		}
	}
	return false
}

fn (mut app App) toggle_watch(id u32, ext bool, tp bool, wire string, da int, sig string) {
	want := watch_ident(id, ext, tp, wire, da, sig)
	for i, w in app.watch {
		if w.same(want) {
			app.watch.delete(i)
			return
		}
	}
	app.watch << want
}

// add_watch plots a signal (idempotent — no-op if already plotted). Used by the Trace
// right-click, which adds without removing an already-plotted signal.
fn (mut app App) add_watch(id u32, ext bool, tp bool, wire string, da int, sig string) {
	want := watch_ident(id, ext, tp, wire, da, sig)
	for w in app.watch {
		if w.same(want) {
			return
		}
	}
	app.watch << want
}

// app_icon renders a 32×32 RGBA window/taskbar icon: an accent-blue rounded square with
// three dashed "trace" lines (a bus-monitor motif). Procedural, and since the embedded
// B-on-blue icon took over (set_app_icon in logo.v) only the fallback for a failed decode.
fn app_icon() []u8 {
	sz := 32
	rad := 6
	mut px := []u8{len: sz * sz * 4}
	for y in 0 .. sz {
		for x in 0 .. sz {
			i := (y * sz + x) * 4
			// rounded corners: clamp to the nearest corner centre, drop pixels outside the radius
			cx := if x < rad {
				rad
			} else if x >= sz - rad {
				sz - 1 - rad
			} else {
				x
			}
			cy := if y < rad {
				rad
			} else if y >= sz - rad {
				sz - 1 - rad
			} else {
				y
			}
			dx := x - cx
			dy := y - cy
			if dx * dx + dy * dy > rad * rad {
				px[i], px[i + 1], px[i + 2], px[i + 3] = u8(0), 0, 0, 0
				continue
			}
			mut r := u8(0x1e)
			mut g := u8(0x88)
			mut b := u8(0xe5)
			// three light dashed trace lines across the middle
			if (y == 10 || y == 16 || y == 22) && x > 4 && x < sz - 4 && x % 3 != 0 {
				r, g, b = u8(0xea), u8(0xf2), u8(0xff)
			}
			px[i], px[i + 1], px[i + 2], px[i + 3] = r, g, b, u8(255)
		}
	}
	return px
}

// FrameId identifies one CAN frame (id + 29-bit flag) for the Trace (filter) watch list.
struct FrameId {
	id  u32
	ext bool
}

// find_message_kind is find_message with the row's KIND: a SOME/IP payload has no DBC frame
// behind it, so the lookup is refused rather than allowed to match a CAN id of the same number.
fn (app &App) find_message_kind(id u32, ext bool, someip bool) ?candb.Message {
	if someip {
		return none
	}
	return app.find_message(id, ext)
}

fn (app &App) is_fwatched(id u32, ext bool) bool {
	for f in app.fwatch {
		if f.id == id && f.ext == ext {
			return true
		}
	}
	return false
}

// add_fwatch adds a frame to the Trace (filter) watch list (no-op if already present).
fn (mut app App) add_fwatch(id u32, ext bool) {
	if !app.is_fwatched(id, ext) {
		app.fwatch << FrameId{id, ext}
		app.notify('added ${idstr(id, ext)} to Trace (filter)')
	}
}

fn (mut app App) remove_fwatch(id u32, ext bool) {
	for i, f in app.fwatch {
		if f.id == id && f.ext == ext {
			app.fwatch.delete(i)
			return
		}
	}
}

// NOTE concurrency: the DBC editor mutates app.dbs ONLY while stopped
// (read-only during a measurement), so these lock-free reads never race the
// editor — and load_recording may call them while holding app.mu.
fn (app &App) find_message(id u32, ext bool) ?candb.Message {
	for db in app.dbs {
		if m := db.lookup_frame(id, ext) {
			return m
		}
	}
	return none
}

fn (a &App) lookup_name(id u32, ext bool) string {
	for db in a.dbs {
		if m := db.lookup_frame(id, ext) {
			return m.name
		}
	}
	return ''
}

// notify appends a line to the Log panel (thread-safe).
fn (mut app App) notify(msg string) {
	app.mu.lock()
	app.log_append_locked(msg)
	app.mu.unlock()
	vgui.wake()
}

// log_append_locked is the ONE append+trim, callable inside a caller's own critical section —
// notify_gen needs the generation check and the append to be a single mutex-protected
// operation (codex #141 r2), and a second copy of the trim is how the two would drift.
// Caller holds app.mu.
fn (mut app App) log_append_locked(msg string) {
	// STAMPED, to the millisecond. A Log without a clock cannot say whether a line is new or
	// has sat there since the last run, and when "started" and a fault are seconds apart or
	// the same instant is exactly what a bench is asking (2026-08-29). Wall-clock, local, so
	// it lines up with whatever else the operator is looking at; the trace has its own
	// monotonic time base and the two are not meant to be subtracted.
	line := '${log_stamp()} ${msg}'
	app.logs << line
	app.log_gen++
	// AND THE FILE, from the one place the Log is written: the file and the panel cannot
	// disagree, and a crash a moment later leaves the line on disk (#258).
	if mut s := app.session_log {
		s.line(line)
	}
	if app.logs.len > 500 {
		app.logs = app.logs[app.logs.len - 500..].clone()
	}
}

// load_project (re)loads a project into the app: stops any measurement, clears the
// project-derived state, and rebuilds channels / DBCs / sims / senders. Keeps the input
// buffers + panel layout. Used at startup and by File > Open Example / Reload.
// load_project loads a project file: stop, reset the session buffers, parse into
// app.proj, then derive the runtime view (rebuild_from_proj). On a parse error the current
// project is left untouched.
fn (mut app App) load_project(path string) {
	app.stop()
	app.drop_index_bound_ui() // pending pickers and Scan results index the OLD channel set
	// ONE read: the bytes parsed are the bytes kept as the version a model Save may
	// overwrite — a second read could see a file replaced in between (codex #307 r22).
	disk := os.read_file(path) or {
		app.elog('load ${path}: ${err}')
		app.notify('load failed: ${err}')
		return
	}
	proj := project.parse_at(disk, os.dir(path)) or {
		app.elog('load ${path}: ${err}')
		app.notify('load failed: ${err}')
		return
	}
	app.proj_disk = disk
	app.proj_disk_path = path
	app.external_confirm = ''
	// THE VERSION GATE ON THE NORMAL OPEN PATH TOO. It existed only where the Configuration text
	// is applied, so File ▸ Open read a future-format file in silence — and a structured Save then
	// wrote back what this build understood, dropping whatever it had ignored. Said, not refused:
	// the file still opens, because most of it is readable and refusing would help nobody.
	if note := non_empty(proj.version_note()) {
		app.elog('${path}: ${note}')
		app.notify('${note} — saving from here would drop them')
	}
	// What reading the file had to say — the pre-v4 `bus:` migration (#97). Said on the Open path
	// for the same reason the version gate is: a value whose meaning this build had to convert, or
	// could not, is exactly what an operator needs told BEFORE a Save writes the result back.
	for n in proj.notes {
		app.elog('${path}: ${n}')
		app.notify(n)
	}
	app.set_project(proj, path)
	// Convenience: if a system.toml sits next to the project (the system_full layout),
	// load it into the System panel and open it — so the per-ECU dashboard is one click
	// away instead of a manual Browse/Load. Non-system projects (sim-demo) are unaffected.
	if path != '' {
		// The old project's system model is stale on EVERY successful switch — not only when
		// the new project happens to have a sibling. Leaving it set made draw_buses annotate
		// the new project's interfaces with the PREVIOUS system's ECUs (wrong topology), and
		// a malformed sibling would show the old nodes as if they were this project's. So
		// clear unconditionally, then autoload + open only on success (codex #65).
		app.sys = sysview.System{}
		app.sys_loaded = false
		app.sel_ecu = ''
		app.show_sys = false
		sys_cand := os.join_path(os.dir(path), 'system.toml')
		if os.is_file(sys_cand) {
			app.load_system(sys_cand)
			// loaded for Diagnostics and NM either way; the panel only where it is offered
			app.show_sys = app.sys_loaded && app.prefs.emb_panels
		}
	}
}

// set_project installs a parsed project (from a file, New, or a reload), resetting the
// session buffers and rebuilding the runtime view. path == '' marks an unsaved project.
// resolve_asset resolves a project-relative asset path (a DBC or manifest) against the
// project file's directory first, so a .blobnet's relative paths work regardless of the
// launch directory; it falls back to the path as-given (launch-dir relative) for projects
// that reference assets relative to the repo root. Absolute paths are used unchanged.
// resolve_asset delegates to project.resolve_asset — one implementation, shared with the
// headless runner, which had none and so loaded an empty database for any project kept outside
// the repository.
fn (app &App) resolve_asset(path string) string {
	return project.resolve_asset(os.dir(app.proj_path), path)
}

// db_ref is the key a project's database entry is loaded under in app.dbs_paths — resolved
// against the project, then canonical — so every lookup of a loaded database asks the rule the
// load did (loaded_dbs_for).
fn (app &App) db_ref(raw string) string {
	return candb.canonical_database_ref(app.resolve_asset(raw))
}

fn (mut app App) set_project(proj project.Project, path string) {
	// A capture belongs to the project it was recorded IN. Neither stop() nor the reset below
	// touches `recording`, so a Record left running across File > Open/New kept appending the
	// NEXT project's traffic to the old capture and saved the mixture beside the old project —
	// where the new project's picker never looks (codex #128 r4). Stop Rec here writes the
	// frames to the path the capture reserved; a failed write keeps them, same as any Stop.
	if app.recording {
		app.toggle_record()
	}
	app.arxml_pick.open = false // its row index belongs to the project being replaced
	app.arxml_import.open = false // it appends to the project being replaced
	// Warn HERE, not in load_project: this is the function that abandons the File tab's buffer
	// (via cfg_invalidate below), so every caller is covered — File ▸ New bypassed a warning
	// placed in load_project — and load_project's error path returns before reaching this, so
	// the log no longer claims text was discarded by a load that then failed.
	if app.cfg_file.dirty {
		app.notify('discarded unsaved Configuration ▸ File text from ${os.base(app.proj_path)}')
	}
	// A fault armed against the OLD project must not survive into a new one. Keys carry the
	// interface, node and message name, and a different project reusing all three would
	// silently start with frames dropped or corrupted — as if the tool were broken.
	sim.clear_all()
	app.reserialize_confirm = '' // a different project: a prior warning does not confirm THIS file's Save (codex #268)
	app.cfg_invalidate() // a different project: the File tab must not keep the old one's text
	app.diag_sys_key = '' // and the DTC tab finds its system.toml again
	app.diag_sys_print = ''
	app.dtc_ui = DtcUi{}
	app.did_ui = DidUi{}
	app.unlock_ui = UnlockUi{}
	app.mu.lock()
	app.reset_trace_locked()
	// A different project: what the operator said about the old one's buses does not carry.
	app.j1939_override = .follow
	app.trecs = []
	app.trace_dumped = ToolTarget{}
	app.trace_kept = map[string]TraceKept{} // another project's targets
	// and the one shown: the new project's are drawn afresh, nothing of the old one's recorder kept
	app.trace_tgt = ToolTarget{}
	app.trace_core = -1
	app.trace_recording = false
	app.trace_status = ''
	app.trace_freeze = ''
	app.trace_check = telem.DumpCheck{} // the cleared dump's
	app.trace_ident_have = false // another project's target said it
	app.trace_ident_asked = false
	app.diag_log.clear()
	app.diag_gen++ // a clear moves the buffer as surely as an append -- invalidate with it
	app.diag_timing = map[string]int{} // another project's ECUs said nothing to this one
	app.diag_epoch++
	app.dtc_view = DtcView{}
	app.did_view = DidView{}
	app.diag_sys_targets = []
	app.diag_sys_ident = ''
	app.diag_sys_default_unknown = false
	app.diag_default_last = ''
	app.script_log = []
	app.script_gen++
	app.watch = []
	app.fwatch = []
	app.rx = 0
	// A new project starts at zero on every counter. rx was reset here; the transmit counts were
	// not, so an empty session opened after a simulated one showed the previous project's total.
	app.tx_count = 0
	app.tx_sim_count = 0
	app.tx_epoch++
	app.proj_path = path
	app.proj_name = proj.name
	app.proj = proj
	app.dirty = false
	// A save acknowledged belongs to the project that was saved: a New or an Open within the
	// three seconds must not carry "saved" over to a project nobody wrote (codex round 1 on
	// #250).
	app.saved_at = 0
	// SAID IN THE LOG, so the session file names every project this launch has had — its
	// header names only the first, and a problem reproduced after an Open would otherwise be
	// filed against the wrong project (codex round 1 on #259). UNDER THE LOCK THIS FUNCTION
	// ALREADY HOLDS — a second take of a non-reentrant mutex here deadlocked every load,
	// the launch's own included (codex round 2 on #259).
	app.log_append_locked('project: ${if path == '' { 'new (unsaved)' } else { path }}')
	// drop editor state carried over from the previous project — stale cfg_bufs would otherwise
	// be flushed into the newly loaded project by the next commit_cfg (same channel count = no
	// resync in draw_config); stale discovery results belong to the old machine view.
	app.cfg_bufs = []
	app.cfg_invalid = [] // describes the buffers just discarded; see the field
	app.disc_list = []
	app.disc_tick = []
	// and every DoIP find: its rows, note and ticks were about the project being replaced, and a
	// find still out lands in nothing (the generation moves)
	app.disc_doip = []
	app.disc_doip_note = ''
	app.disc_doip_gen++
	app.disc_doip_tick = map[string]bool{}
	app.mu.unlock()
	app.rebuild_from_proj()
}

// rebuild_from_proj derives the runtime view (chans, dbs, sims, senders, manifest, default
// selection) from app.proj. Called after a load and after any config/generator edit, so the
// live panels reflect the edited model. Must be called while stopped (no RX threads running).
// reset_gen_state drops the per-generator send and skip counts, for a new project or a new run
// where the sequences legitimately restart. UNDER app.mu: a generator's entry blocked in its
// transport send writes these under it, so replacing the map unlocked is an unsafe concurrent
// map write.
fn (mut app App) reset_gen_state() {
	app.mu.lock()
	app.gen_send_n = map[u64]int{}
	app.gen_skipped = map[u64]u64{}
	app.gen_state_epoch++ // a send in flight must not write its count back onto the new set
	app.mu.unlock()
}

// LoadedDbs is the databases a rebuild loaded, by canonical reference (project.DatabaseLookup).
struct LoadedDbs {
	refs []string
	dbs  []candb.Database
}

fn (mut l LoadedDbs) database_at(ref string) ?candb.Database {
	i := l.refs.index(candb.canonical_database_ref(ref))
	return if i >= 0 && i < l.dbs.len { l.dbs[i] } else { none }
}

fn (mut app App) rebuild_from_proj() {
	app.diag_sys_key = '' // which system.toml applies follows the project's databases
	old_ctp := app.ctp_sig() // what the databases carry by CAN TP, before they are replaced
	// THE PRECONDITION ABOVE IS NOW TRUE, AND SAYS SO IF IT IS NOT. Every caller here has always
	// asked `app.running` before rebuilding, and until #107 that flag was false for the whole
	// window in which stop()'s workers were still leaving — so "stopped" meant "still being
	// read" for ~200 ms after every Stop. This function waits for those workers now, which makes
	// every caller's `!running` check lead somewhere safe, rather than teaching each one a new
	// question. NOT stop(), which would pay that wait on the GUI thread for every Stop.
	//
	// It REPORTS rather than refuses or defers. Refusing would leave app.proj holding a project
	// the runtime never adopted; deferring was tried and the deferral's own window — app.proj
	// new, app.chans old — broke the index alignment that the Buses tick and start() both rely
	// on. What can still hold a slot here is a Lua script, which is not part of a run and which
	// the DBC editor and System panel have gated on all along; that is unchanged by this and is
	// worth a line in the log rather than a silent race.
	// THE DRAIN, HERE AND NOT IN stop(). This is the function that replaces the arrays, so this
	// is where "has everybody finished reading them" has to be true. stop() has already ended
	// the run's workers; this waits for them to actually go — ~200 ms measured, bounded, and on
	// the GUI thread only for a project switch or a Save, never for a plain Stop.
	app.wait_for_run_workers()
	// the last run's LIN views are of the project being replaced; their workers have gone
	app.mu.lock()
	if !app.running {
		app.lin_runs = []&LinRun{}
	}
	app.mu.unlock()
	// THROUGH THE RULE, not a fourth open-coded copy of it: drainrule is the tested statement of
	// when this is safe, and a rule production code never calls is a rule that can drift from
	// the code it describes. ONE Census answers both halves — the verdict, and the words for it —
	// because asking twice can straddle a worker exiting and print a refusal whose reason is the
	// empty string.
	census := app.runtime_census()
	if !census.may_rebuild() {
		// notify(), not elog(): elog goes to stderr and the session log, and on the Windows
		// GUI-subsystem exe stderr goes nowhere — the same trap #256 recorded for a failed open.
		// This one is addressed to the operator, because the thing to do about it (stop the
		// script) is theirs.
		// why() is phrased for the panels that print it on its own — an instruction ("stop the
		// measurement first") or a bare phrase — so splicing it into a sentence here read as
		// nonsense in both branches. The count is what this message needs.
		app.notify('the project was changed while ${census.readers} worker(s) were still using it${if census.running {
			' and a measurement was running'
		} else {
			''
		}} — if a simulated ECU or a script behaves oddly, stop it and reload the project')
	}
	// The self-sent coverage describes the project being replaced (#95): a script's surviving bus
	// must not be judged against it, and Start republishes for whatever is loaded now.
	app.mu.lock()
	app.verify_cover = map[string]sim.Coverage{}
	app.verify_said = map[string]bool{}
	// A project being replaced takes its wires' ladder state with it: a gate kept across the
	// switch would hold what was said about a bus this project may not even have.
	app.tx_health = map[string]&txhealth.Gate{}
	app.tx_health_noted = map[string]bool{}
	app.rx_open_failed = map[string]bool{}
	app.mu.unlock()
	app.reset_gen_state()
	app.replay_view_gen++ // the grouping the stopped Replay panel caches is derived from what
	// this function rebuilds
	// this replaces app.dbs wholesale, so a pending endpoint edit must land first or it is
	// silently dropped along with the databases it referred to
	app.resolve_pending_bit_edit()
	proj := app.proj
	// SILENCE FIRST, before any of the loading below. The runtime rows do not exist yet, so this
	// publishes the FILE's enabled CAN rows -- and the rows are not the point, the timing is: the
	// marks are read per send, and everything between here and the republish at the end is
	// synchronous DBC, manifest and simulator loading that can take a visible moment on a large
	// project. A Lua script is explicitly allowed to outlive Stop still holding its bus, so for
	// exactly that long it would ask the table and be told the OLD project's answer -- and
	// transmit on a wire the new one marks listen-only (codex #164 r3).
	//
	// Of the two ways to be early, this is the safe one: a wire the new project silences goes
	// quiet at once, and a wire it releases stays quiet a moment longer than it must.
	project.apply_listen_only(proj.channels)
	// THE DEVICE NAME IS LOOKED UP NOW, NOT AT START. A CANsub row's open pays one cold mDNS
	// lookup, ~2.7 s on Windows, and the OS forgets the answer within a minute — so on the GUI
	// thread at Start it was the "three seconds before everything starts" (#240). Resolved in
	// the background as the project is applied, it is known by the time anybody presses ▶.
	transport.cansub_warm_all(proj.channels.map(it.iface_with_bitrate()))
	app.mu.lock()
	app.chans = []
	// rebuild runs for ordinary config ops too (add bus/DBC, adapter change) —
	// unsaved editor state must SURVIVE it: capture dirty in-memory databases
	// by path and restore them after the reload below
	mut dbc_keep := map[string]candb.Database{}
	for i, pth in app.dbs_paths {
		if app.dbc_ed.dirty[pth] {
			dbc_keep[pth] = app.dbs[i]
		}
	}
	keep_dirty := app.dbc_ed.dirty.clone()
	app.dbs = []
	app.dbs_paths = []
	app.dbs_by_iface = map[string][]candb.Database{}
	app.dbs_by_row = [][]candb.Database{len: proj.channels.len}
	old_wires := app.wire_dbs.keys()
	app.wire_dbs = map[string][]int{} // indices into the array just emptied; rebuilt below
	// selection indices go stale across a rebuild; the dragged dividers are the operator's and
	// stay (they are remembered across runs too, codex #307 r7)
	app.dbc_ed = DbcEd{
		left_w:  app.dbc_ed.left_w
		msgs_h:  app.dbc_ed.msgs_h
		props_h: app.dbc_ed.props_h
	}
	app.dbc_ed.dirty = keep_dirty.clone()
	app.sims = []
	app.senders = []
	app.gen_bufs = []
	app.row_mans = []
	app.sel_id = -1
	app.sel_db = -1
	// the Simulation ticks are keyed by row index: each follows its row into the new set where
	// one row has its name and interface (rowrule.rekey_sim)
	now_rows := sim_rows_of(proj.channels)
	app.sim_enabled = rowrule.rekey_sim(app.sim_enabled, app.sim_rows, now_rows)
	app.uds_enabled = rowrule.rekey_sim(app.uds_enabled, app.sim_rows, now_rows)
	app.sim_rows = now_rows
	app.mu.unlock()
	row_names := proj.channels.map(it.name)
	mut said_missing := map[string]bool{}
	mut rest_dbs := []candb.Database{} // the databases a rest bus was derived from (under_test:)
	for ci, ch in proj.channels {
		app.chans << Chan{
			proj_idx:       ci // this row's identity; see Chan.proj_idx
			senders_modelled: ch.kind().has_generators() // see Chan.senders_modelled
			name:           ch.name
			network:        ch.network
			adapter:        ch.adapter
			address:        ch.address
			iface:          ch.iface // the stable LOGICAL key (tx_buses/senders); @bitrate is added at open
			mode:           ch.mode.str()
			typ:            ch.typ
			bitrate:        ch.bitrate
			fd:             ch.fd
			data_bitrate:   ch.data_bitrate
			listen_only:    ch.listen_only
			sample_point:   ch.sample_point
			data_sample_point: ch.data_sample_point
			j1939:          ch.j1939
			databases:      ch.databases.clone()
			fill:           ch.fill
			profile:        ch.profile
			manifest:       ch.manifest
			kind:           ch.kind()
			group:          ch.group
			group_iface:    ch.group_iface
			enabled:        ch.enabled
			replay_src:     if r := ch.replay { app.resolve_asset(r.source) } else { '' }
			replay_bus:     if r := ch.replay { r.bus } else { '' }
			replay_exclude: if r := ch.replay { r.exclude.clone() } else { []string{} }
			replay_withhold: if r := ch.replay { r.withhold.clone() } else { []player.IdRange{} }
			replay_speed:   if r := ch.replay { player.usable_speed(r.speed) } else { 1.0 }
			replay_loop:    if r := ch.replay { r.repeat } else { false }
		}
		for dbpath in ch.databases {
			// canonical: two spellings of one file are ONE db (and an ARXML's `#Cluster`
			// rides along — every lookup keys through the same function)
			rp := app.db_ref(dbpath)
			// a DBC attached to several channels loads ONCE — duplicate dbs
			// entries would let the editor mutate one copy while decode reads
			// another
			prev := app.dbs_paths.index(rp)
			if prev >= 0 {
				app.dbs_by_iface[ch.iface] << app.dbs[prev]
				app.dbs_by_row[ci] << ch.row_db(app.dbs[prev])
				continue
			}
			if rp in dbc_keep {
				// this file has unsaved editor changes: the IN-MEMORY version
				// is the truth, not the disk copy
				app.dbs << dbc_keep[rp]
				app.dbs_paths << rp
				app.dbs_by_iface[ch.iface] << dbc_keep[rp]
				app.dbs_by_row[ci] << ch.row_db(dbc_keep[rp])
			} else if loaded := candb.open_database(rp) {
				app.dbs << loaded.db
				app.dbs_paths << rp // the editor saves back to this path (a .dbc; an .arxml is read-only there)
				app.dbs_by_iface[ch.iface] << loaded.db // scoped to this channel (generator picker)
				app.dbs_by_row[ci] << ch.row_db(loaded.db)
				for n in loaded.notes {
					app.elog('dbc ${n}') // the reader's honesty report: never dropped in silence
				}
			} else {
				app.elog('dbc ${rp}: ${err}')
			}
		}
		if ch.manifest != '' {
			// a load failure must be SEEN: in the Log here, and by the Trace Chart and the Shell
			// under the target it would have described
			path := app.resolve_asset(ch.manifest)
			mut rm := sysview.RowManifest{
				chan:  ch.name
				iface: ch.iface
				ref:   ch.manifest
				node:  manifest_owner(path)
			}
			if m := telem.load_manifest(path) {
				rm = sysview.RowManifest{
					...rm
					node: if m.node != '' { m.node } else { rm.node }
					m:    m
				}
			} else {
				app.elog('manifest ${ch.manifest}: ${err}')
				rm = sysview.RowManifest{
					...rm
					err: '${ch.manifest}: ${err}'
				}
			}
			app.row_mans << rm
		}
		// NOT ON A PASSIVE ROW, for the reason its simulation nodes are skipped below: a generator
		// here would appear in the Generators panel with its controls armed and could never fire —
		// `tap_plan_locked` omits its transmit tap, so a cyclic one is skipped forever and a manual
		// fire answers `no open bus`. Converting a CAN row to `someip` carries its generators
		// across, which is how a project reaches this without editing YAML, so the runtime drops
		// them rather than displaying what it will not do.
		row_senders := if ch.kind().has_generators() { ch.senders } else { []project.Sender{} }
		for s in row_senders {
			// `tgt` and `chan` are filled by resolve_sender_targets_locked once every channel has
			// been built — not here. A `bus:` may name a channel that appears LATER in the file,
			// and the hand-rolled scan this replaces resolved against app.proj.channels while
			// app.chans was still being assembled, which is two views of the project answering one
			// question (#97).
			app.gen_next_uid++
			app.senders << SenderRT{
				uid:     app.gen_next_uid
				own:     ch.name
				own_idx: ci
				iface:   ch.iface
				sender:  s
			}
			app.gen_bufs << GenBuf{
				name_buf: mkbuf(s.name, 48)
				key_buf:  mkbuf(s.key, 2)
				id_buf:   mkbuf('${s.id:X}', 24)
				data_buf: mkbuf(hex(s.data), 96)
			}
		}
		// the rest bus the project's `under_test:` gives the row, from the databases this rebuild
		// loaded for it
		if app.proj.derives_rest(ci) {
			rest_db := candb.merge_dbs(app.dbs_by_row[ci])
			app.proj.derive_rest(ci, rest_db)
			rest_dbs << rest_db
		} else {
			app.proj.derive_rest(ci, candb.Database{})
		}
		nodes := app.proj.channels[ci].all_nodes()
		// `verify:` alone is enough: a channel that simulates nothing and only WATCHES a real
		// bench still needs its verifiers built, which is the whole point of checking the ECU
		// under test's protection.
		// A DISABLED DoIP channel still gets an entry. Its supervisor exists whatever the tick
		// (start_doip_hosts runs over the project), so enabling it live brings the entity up —
		// and draw_sim renders app.sims only, so without this the ECU is running with no way to
		// switch it off. CAN keeps the old rule: nothing runs for it while it is disabled.
		// A disabled DoIP channel is kept ONLY so the Simulation panel can show its ECU (its
		// supervisor exists whatever the tick). It must not contribute a verifier entry: an
		// empty one made `verifiers.len == 1` false, and an unlabelled MF4 import stopped
		// resolving to the single simulated bus.
		keep_for_panel := ch.kind() == .doip && nodes.len > 0 && !ch.enabled
		// NOT A SOME/IP ROW. A SimCfg is what the Simulation panel draws enable/fault controls
		// from and what the Network panel lists ECUs and Diagnostics under — and nothing
		// simulates on a passive listener: `start()` skips sim_loop for it and the diagnostics
		// seeding skips it too. So a converted row carrying nodes offered a set of live-looking
		// controls that could not affect a single datagram. Its `verify:` entries are skipped
		// for the same reason: there is no CAN frame here to check a counter or a CRC on.
		if !ch.kind().simulates() {
			continue
		}
		if (ch.enabled || keep_for_panel) && (nodes.len > 0 || ch.verify.len > 0) {
			// THE DATABASES THIS REBUILD LOADED, not a second parse of the files (#445): one
			// file read twice in one rebuild could give the trace and the simulation two
			// databases, and the editor's unsaved copy (dbc_keep) is what app.dbs holds, so what
			// the trace decodes is what the simulated ECUs transmit. Keyed as the load loop
			// above keys them (db_ref), merged by candb's one rule. The reader's notes and a
			// file's failure to load were said by that loop; an enabled row simulating without
			// that file is said once per file and row.
			db_paths := ch.databases.map(app.db_ref(it))
			if ch.enabled {
				for rp in db_paths {
					if app.dbs_paths.index(rp) < 0 && '${ci}|${rp}' !in said_missing {
						said_missing['${ci}|${rp}'] = true
						app.elog('sim ${ch.name}: ${rp} did not load; its messages are not simulated')
					}
				}
			}
			sim_db := ch.row_db(candb.merge_dbs(app.loaded_dbs_for(db_paths)))
			app.sims << SimCfg{
				iface:    ch.iface
				proj_idx: ci
				who:      rowrule.label(row_names, ci)
				pch:      ch
				db:       sim_db
				nodes:    nodes
				verify:   ch.verify
				db_paths: db_paths
			}
		}
	}
	for w in project.under_test_notes(app.proj.under_test, rest_dbs) {
		app.elog('project: ${w}')
	}
	// what a row's profile names that the databases this rebuild loaded for it lack — asked of
	// them as loaded: the row's own no longer declare a window the profile says is not populated
	for ch in app.proj.channels {
		if ch.profile.messages.len > 0 {
			for w in ch.learned_notes(candb.merge_dbs(app.loaded_dbs_for(ch.databases.map(app.db_ref(it))))) {
				app.elog('project: ${w}')
			}
		}
	}
	for di, db in app.dbs {
		if db.messages.len > 0 {
			app.sel_id = int(db.messages[0].id)
			app.sel_ext = db.messages[0].ext
			app.sel_tp = false
			app.sel_wire = ''
			app.sel_da = -1
			app.sel_db = di
			break
		}
	}
	// AND AGAIN, now from the runtime rows: the file was only the pre-image published at the top
	// of this function, and app.chans is what the run actually holds -- a bus enabled or disabled
	// from the Buses panel never touches the file. Not in load_project either: an ordinary config
	// op (add bus, add DBC) reaches this function without going near one, and a listen-only tick
	// that only took effect on the next reload is a tick that lies until then.
	app.mu.lock()
	app.resolve_sender_targets_locked()
	app.push_listen_only_locked()
	// What the databases say about J1939, PER WIRE: a truck bus and a 29-bit diagnostic bus in
	// one project get their own answers. The operator's override (j1939_override) is NOT
	// touched here — this runs on every Save and Configuration edit, and a tick that a Save
	// silently reverted was the first thing the self-review of #171 found.
	// Aggregated under the SAME adapter-aware identity the readers key by: ORed over every row
	// on the wire, so two spellings of one wire (`vector:1`, `vector:ch1`) with the declaration
	// on one of them read the wire as J1939 from either — dbs_for_dest groups by the
	// platform-dependent destination_key, which off Windows tells those two apart (codex on #329).
	old_dbs := app.j1939_dbs.clone()
	old_any := app.j1939_any
	app.j1939_dbs = map[string]bool{}
	for c in app.chans {
		// NOT AN ETHERNET ROW of either kind. `doip` alone let a SOME/IP channel into the
		// census, so a database attached to one decided a gate for a UDP destination no CAN
		// frame is ever read against — and `dbs_for_gate` skips those rows, so the gate said
		// J1939 about a wire whose databases it would not then look at (codex).
		if c.kind != .can {
			continue
		}
		dk := transport.destination_key_for(c.adapter, c.iface)
		was := app.j1939_dbs[dk] or { false }
		// THE ROW'S OWN TICK counts as a declaration, because most J1939 databases carry none:
		// `VFrameFormat` is a Vector attribute they were written without, and the panel's
		// on/off override answers for every wire at once — the wrong shape for a bench with one
		// J1939 bus and one ordinary CAN bus beside it.
		app.j1939_dbs[dk] = was || c.j1939 || app.dbs_for(c.iface).any(it.j1939_declared())
	}
	// THE CHANNEL TICKS COUNT HERE TOO. This is the project-wide "does anything read as J1939",
	// and a project whose ONLY declaration is a tick answered false — so the fast paths that
	// ask it skipped a wire the gate beside it had just turned on (codex).
	app.j1939_any = app.dbs.any(it.j1939_declared())
		|| app.chans.any(it.kind == .can && it.j1939)
	// the databases may have changed under every cached name and key
	app.j1939_labels = map[string]&LabelCache{}
	app.j1939_undecoded = map[string]bool{}
	app.ctp = map[string]&CtpObs{}

	app.dest_cache = map[string]string{}
	app.wire_dbs = app.build_wire_dbs()
	// The ARXML rate check (#439), against the databases THIS rebuild loaded (app.dbs, by
	// canonical reference — each carries its cluster's bus facts), which is what this run uses:
	// no file I/O, and no later parse of the same path (an import dialog, a script) can stand in.
	// For every row, enabled or not: a tick while stopped causes no rebuild, so Start filters.
	mut loaded := &LoadedDbs{
		refs: app.dbs_paths
		dbs:  app.dbs
	}
	rows := app.runtime_rows()
	app.arxml_rates_said = project.arxml_rate_findings(rows, os.dir(app.proj_path), mut loaded)
	app.unbind_lost_wires(old_wires)
	// A recording on screen was stamped and rejoined under the reading in force when it was
	// loaded; in auto that reading just moved with the databases (a J1939 DBC attached or
	// removed), so the file is re-imported under the new one, as the J1939 button does when
	// the override moves (codex on #329). A project load never gets here with a recording on
	// screen: it resets the trace first.
	gate_moved := old_any != app.j1939_any || !same_gates(old_dbs, app.j1939_dbs)
	// THE ADDRESS DIRECTORY, only where the reading MOVED. What it holds was learned from
	// claims read while the reading was on, so a wire that went off and came back — a
	// declaration removed and restored — would label new rows with names claimed under a
	// configuration the operator has since changed. Emptied on EVERY rebuild, though, it threw
	// away the whole directory on an ordinary DBC save: nodes on a real bus claim at startup
	// and never again, so those names do not come back until the ECUs are power-cycled (codex,
	// on the previous round's own fix). Start still empties it unconditionally, which is right
	// there — a new measurement has seen no claims at all.
	if gate_moved {
		app.j1939_nodes = map[string]j1939.Directory{}
		// AND THE TRANSFER LISTENERS. A wire that went off and came back with no frame in
		// between keeps its half-assembled sessions, and the next data frame is then folded
		// into a transfer announced under a reading the operator has since changed — the same
		// argument as the directory beside it, for the other thing a listener remembers
		// (codex). Start clears both unconditionally, for the same reason.
		app.j1939_obs = map[string]&J1939Obs{}
	}
	// and where what the databases carry by CAN TP moved: a row's part in a transfer was
	// stamped under the old reading (cantp.v)
	ctp_moved := old_ctp != app.ctp_sig()
	reload := if app.viewing_rec != ''
		&& ((gate_moved && app.j1939_override == .follow) || ctp_moved) {
		app.viewing_rec_path
	} else {
		''
	}
	app.mu.unlock()
	if reload != '' {
		app.load_recording(reload)
	}
	// the NM configuration follows the project, so a script launched while stopped reads by it
	app.nm_follow(true)
}

// same_gates says whether two per-wire J1939 declarations agree everywhere.
fn same_gates(a map[string]bool, b map[string]bool) bool {
	if a.len != b.len {
		return false
	}
	for k, v in a {
		if bv := b[k] {
			if bv != v {
				return false
			}
		} else {
			return false
		}
	}
	return true
}

// resolve_sender_targets_locked answers every generator's `bus:` against the channels as they
// now stand — which interface it transmits on, and which channel owns its frames.
//
// HERE, at the end of the rebuild, because this is the one funnel every project change goes
// through: an added or removed bus, an edited address, a renamed channel, a file loaded, a text
// buffer applied. A generator's target depends on the whole channel set (a `bus:` naming a
// channel is only unambiguous relative to the others), so it cannot be settled while that set is
// still being built. Caller holds app.mu.
fn (mut app App) resolve_sender_targets_locked() {
	// NOT runtime_rows(): that attributes each generator to a row by reading SenderRT.chan and
	// .target(), which are the fields this function exists to fill — asking it here would resolve
	// against a view derived from the previous answer. resolve_sender_bus wants nothing but the
	// name and the interface of each channel, so that is what it is given.
	rows := app.sender_rows_locked()
	for i in 0 .. app.senders.len {
		app.resolve_one_sender_locked(i, rows)
	}
}

// resolve_one_sender_locked answers ONE generator's `bus:` against `rows`. Caller holds app.mu.
//
// It exists so a live edit writes only the entry it edited: recomputing all of them on
// set_sender_bus rewrote `tgt` and `chan` for every generator including ones nobody touched
// (codex round 2 on #97). A generator's entry (gen_wire.v) reads its target and owner under the
// lock, in one look, and leaves its wire once they are not the ones it was made for.
fn (mut app App) resolve_one_sender_locked(i int, rows []project.Channel) {
	if i < 0 || i >= app.senders.len {
		return
	}
	own := project.Channel{
		name:  app.senders[i].own
		iface: app.senders[i].iface
	}
	r := project.resolve_sender_bus(app.senders[i].sender.bus, own, rows)
	app.senders[i].tgt = r.iface
	app.senders[i].chan = r.chan
	app.senders[i].chan_idx = sender_row(r, app.senders[i].own_idx, own, rows)
	app.senders[i].rows = project.sender_target_rows(r, app.senders[i].chan_idx, rows).filter(it >= 0
		&& it < rows.len)
	app.senders[i].bus_note = if r.kind == .ambiguous { r.note } else { '' }
}

// sim_rows_of is a project's rows as the Simulation ticks are keyed against them.
fn sim_rows_of(chs []project.Channel) rowrule.Rows {
	return rowrule.Rows{
		names:  chs.map(it.name)
		ifaces: chs.map(it.iface)
	}
}

// sender_row is the project row a resolved `bus:` names, or -1 where it names none. `.own` is the
// row the generator is nested under (`own_idx`, which genhome keeps; else the one row with its
// owner's name and interface), the other kinds the row the resolver answered with.
fn sender_row(r project.SenderBus, own_idx int, own project.Channel, rows []project.Channel) int {
	return match r.kind {
		.own {
			if own_idx >= 0 && own_idx < rows.len && rows[own_idx].name == own.name
				&& rows[own_idx].iface == own.iface {
				own_idx
			} else {
				project.only_row_named(rows, own.name, own.iface) or { -1 }
			}
		}
		.named, .iface {
			r.row
		}
		else {
			-1
		}
	}
}

// sender_rows_locked is the channel list the resolver is asked against — name and interface only,
// which is all it reads. Caller holds app.mu.
fn (app &App) sender_rows_locked() []project.Channel {
	mut rows := []project.Channel{cap: app.chans.len}
	for c in app.chans {
		rows << project.Channel{
			name:  c.name
			iface: c.iface
		}
	}
	return rows
}

// LogCache holds one output buffer joined into a single string, for the panels that render
// their lines as SELECTABLE console text rather than as glyphs. The widget takes one string, so
// something has to join; doing it per frame would re-walk (and re-allocate) the whole buffer 60
// times a second for output that changes a few times a minute -- and script_log has no cap at
// all. Rebuilt only when the source's generation counter moves.
//
// GUI-thread state: only the draw functions touch a LogCache. The counters it compares against
// live under app.mu with the buffers they describe.
// log_stamp is the Log's clock: local time of day to the millisecond.
fn log_stamp() string {
	now := time.now()
	return '${now.hour:02}:${now.minute:02}:${now.second:02}.${now.nanosecond / 1_000_000:03}'
}

// elog is for what used to be eprintln: stderr AND the session log. On the Windows
// GUI-subsystem exe stderr goes nowhere, which is how "rx …: open failed" and "vgui.init
// failed" were invisible on the bench (2026-08-29). Not the Log panel: these are the lines a
// panel may not exist for yet, or that the panel already has by another route.
fn (mut app App) elog(msg string) {
	eprintln(msg)
	app.mu.lock()
	if mut s := app.session_log {
		s.line('${log_stamp()} ${msg}')
	}
	app.mu.unlock()
}

// open_session_log starts this launch's file and states the facts a bug report needs. Called
// FIRST, before the project loads, so a launch that dies on its first frame still leaves them.
fn (mut app App) open_session_log(proj_path string) {
	u := os.uname()
	facts := logfile.Facts{
		version: app_version
		os_name: u.sysname
		os_ver:  '${u.release} ${u.version}'.trim_space()
		arch:    u.machine
		cpus:    runtime.nr_cpus()
		v_hash:  @VCURRENTHASH // the V checkout's commit; V3's @VHASH is its compiler's build id
		project: proj_path
		args:    os.args
		started: time.now()
	}
	app.session_log = logfile.open(facts) or {
		eprintln('session log: ${err}')
		app.mu.lock()
		app.log_append_locked('session log could not be opened in ${logfile.dir()} — ${err}')
		app.mu.unlock()
		return
	}
}

// diagnostics_text is the header's facts and the Log's last lines — what Help ▸ Copy
// diagnostics puts on the clipboard for an issue.
fn (app &App) diagnostics_text() (string, int) {
	mut a := unsafe { app }
	a.mu.lock()
	n := if a.logs.len > 200 { 200 } else { a.logs.len }
	tail := a.logs[a.logs.len - n..].clone()
	a.mu.unlock()
	u := os.uname()
	mut b := []string{}
	b << 'blobly_net ${app_version} · ${u.sysname} ${u.release} ${u.version} · ${u.machine} · ${runtime.nr_cpus()} cpus · v ${@VCURRENTHASH}'
	b << 'project ${app.proj_path}'
	if s := app.session_log {
		b << 'session log ${s.path}'
	}
	b << ''
	b << tail
	return b.join('\n'), n
}

// roll_bus_load_locked advances each row's load to now — the strip on the Buses row and the
// number beside it. Called per frame with app.mu held; the rule is loadrule.roll (tested),
// this is only the glue: what the row is to its wire, and the wire's nominal rate. The
// handoff copies a wire's load to its successor under the same lock hold that clears the
// outgoing row's flag, so a roll cannot slip in between; and start() runs on this thread, so
// a roll cannot reset a row it is about to publish.
fn (mut app App) roll_bus_load_locked() {
	now := app.since_ms()
	for i in 0 .. app.chans.len {
		owner := if app.chans[i].running {
			loadrule.Owner.running
		} else if app.chans[i].spawning {
			loadrule.Owner.spawning
		} else {
			loadrule.Owner.unread
		}
		nominal, _ := app.wire_rates_locked(i)
		mut w := loadrule.Wire{
			bits:       app.chans[i].load_bits
			at:         app.chans[i].load_at
			pct:        app.chans[i].load_pct
			hist:       app.chans[i].load_hist
			carry_bits: app.chans[i].load_carry_bits
			carry_ms:   app.chans[i].load_carry_ms
		}
		loadrule.roll(mut w, owner, now, nominal, transport.load_percent)
		app.chans[i].load_bits = w.bits
		app.chans[i].load_at = w.at
		app.chans[i].load_pct = w.pct
		app.chans[i].load_hist = w.hist
		app.chans[i].load_carry_bits = w.carry_bits
		app.chans[i].load_carry_ms = w.carry_ms
	}
}

// worst_bus_load_locked is the highest current load among the running CAN wires, for the
// toolbar, and whether there is one to show: a running wire with a closed interval reads
// `load 0%` when idle, which is a measurement and not the absence of one (codex #263 r7).
fn (app &App) worst_bus_load_locked() (f32, bool) {
	mut worst := f32(0)
	mut any := false
	for c in app.chans {
		if c.running && c.kind == .can && c.load_hist.len > 0 {
			any = true
			if c.load_pct > worst {
				worst = c.load_pct
			}
		}
	}
	return worst, any
}

// log_clear empties the Log. The cache follows through the generation, as it does for an
// append; the Log is a window on the last 500 lines, not a record, so nothing is lost that
// the Trace, a recording or the Diagnostics pane would not still have.
fn (mut app App) log_clear() {
	app.mu.lock()
	app.logs = []string{}
	app.log_gen++
	app.mu.unlock()
}

struct LogCache {
mut:
	gen   u64
	text  string
	lines int
}

// refresh rebuilds the cache from a snapshot the caller took under the lock.
fn (mut c LogCache) refresh(gen u64, src []string) {
	c.gen = gen
	c.text = src.join('\n')
	// VISUAL lines, not array elements. console_text sizes its InputTextMultiline as
	// line_height * (nlines + 1), so one buffered string carrying an embedded newline
	// under-sizes the widget: the inner ImGui child grows its own scrollbar and the newest line
	// sits below the fold with the panel already scrolled to the bottom. The Shell -- the one
	// caller console_text had before this -- keeps the invariant at the source by splitting as
	// it appends; these four producers do not, and a Lua error carrying a newline reaches
	// script_push in one piece.
	c.lines = if c.text == '' { 0 } else { c.text.count('\n') + 1 }
}

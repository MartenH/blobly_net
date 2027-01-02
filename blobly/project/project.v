// project — Blobly Net project / configuration files (`.yml`).
//
// A project is the single source of truth for the bus setup: which channels
// (buses) exist and how each is configured — interface, bitrate/timing, the
// operating mode (off/monitor/replay), associated DBC databases, and (for
// replay) the recording to play. The GUI loads one at startup and Start/Stop
// attaches the enabled channels accordingly.
//
// Pure V (vlib `yaml`), GUI-free and independently testable. For `vcan0` the
// bitrate/timing fields are nominal; for a real `can0` they map to
// `ip link set can0 type can bitrate … sample-point …`.
module project

import arrays
import blobly.candb
import blobly.transport
import os
import yaml
import blobly.doip
import blobly.player
import strconv

// schema_version is the newest project-file format version this build understands. Bump it when
// the `.yml` schema grows something an older build would not preserve. Files carry `version:`,
// and the loader flags one whose version is NEWER than this app (is_supported / version_note, on
// the Open path as well as the text-apply one) so a future-format file is not read in silence.
//
// Save does NOT write this constant: it writes version_for(p), the version that PARTICULAR
// project needs. A project using no v3 feature still says v2 and stays openable by older builds
// with no note, and only one that would actually lose something is labelled v3.
pub const schema_version = 21

// version_for is the version a PARTICULAR project must declare — the HIGHEST of the features it
// uses. A generator `bus:` holding a channel NAME is v4 (#97); generator value sources (v3) are
// written as extra keys an older parser reads as unknown-key no-ops — it would treat the signal as
// its static value, and a structured Save there would drop the waveform for good. So a project
// that uses one says v3 while everything else keeps saying v2 and stays openable by older builds
// with no note at all.
//
// What the label buys, honestly: a build that CHECKS the version says so (version_note, now on the
// normal Open path as well as the text-apply one). A build already released without that check
// cannot be helped retroactively by anything written in the file — the label is for the ones that
// look, which from here on is all of them.
pub fn version_for(p Project) int {
	// v21 — what of a row's simulation is switched off (`switched_off:`), which an older build drops
	// on its next structured save, and all of it is simulated again
	if p.channels.any(it.kind() != .lin && !it.switched_off.is_empty()) {
		return 21
	}
	// v20 — a simulated ECU's routines (a node's `uds:` `routines:`, #638), which an older build
	// drops on its next structured save, and 0x31 goes unanswered
	for c in p.channels {
		for n in c.nodes {
			if u := n.uds {
				if u.routines.len > 0 || u.keeps('routines') {
					return 20
				}
			}
		}
	}
	// v19 — the interface a SOME/IP row joins its multicast group on (`group_iface`, #334), which
	// an older build drops on its next structured save, and the group is joined on the default
	// interface again with nothing said
	if p.channels.any(it.kind() == .someip && it.group != '' && it.group_iface != '') {
		return 19
	}
	// v18 — a row's own colour (`color:`), which an older build drops on its next structured save,
	// and the row takes the palette's next colour again
	if p.channels.any(it.color != none) {
		return 18
	}
	// v17 — ids a replay withholds whoever sends them (a replay's `withhold:`, #734), which an older
	// build drops on its next structured save, and the recording's diagnostics play back blind
	if p.channels.any(if r := it.replay { r.withhold.len > 0 } else { false }) {
		return 17
	}
	// v16 — what a recording taught about a bus (a CAN row's `learned:`), which an older build
	// drops on its next structured save, and the bus goes back to what its databases state alone
	if p.channels.any(it.learned != '') {
		return 16
	}
	// v15 — the ECUs under test named for the whole project (`under_test:`), which an older build
	// drops on its next structured save, and the rest bus is no longer simulated
	if p.under_test.len > 0 {
		return 15
	}
	// v14 — a stated fill for the bits no signal covers (`fill:`, on a row or a generator, #671),
	// which an older build drops on its next structured save, and the bits go out as 0 again; and a
	// simulated ECU answering in frames longer than 8 bytes (a node's `uds:` `tx_dl`, #679), which
	// an older build drops too, and the ECU answers in 8-byte frames
	if p.channels.any(it.fill != none || it.senders.any(it.fill != none)) {
		return 14
	}
	for c in p.channels {
		for n in c.nodes {
			if u := n.uds {
				if u.tx_dl != 0 {
					return 14
				}
			}
		}
	}
	// v13 — a CAN-FD data phase's own sample point (`data_sample_point`), which an older build
	// drops on its next structured save, and the data phase samples where the arbitration does;
	// a row turning off the built-in UDS server (`builtin_uds: false`), and a simulated ECU's IO
	// DIDs (`io:`) and memory ranges (`memory:`). An older build drops each on its next
	// structured save: the built-in server answers again, and 0x2F/0x23/0x3D go unanswered;
	// and a generator's `format:` (#608), which an older build drops too, and the generator's
	// frames go out in the row's format again with nothing said; and the simulated nodes' NM
	// announcements: a row's `nm:` `cycle_ms` (or an `nm:` with the cycle alone) and a node's own
	// `nm:`. An older build refuses the range-less `nm:` and drops the rest on its next structured
	// save, and the nodes stop announcing; and a CAN row's `diagnostics:` (a node described by
	// ODX), whose names an older build drops the same way, with nothing said; and AUTOSAR E2E
	// Profile 5 (#616), which an older build reads as an unknown profile and stamps sum8 into a
	// 16-bit field, so the entry goes out with a checksum no receiver accepts and nothing said —
	// v7's loss for Profile 1; and a protect:/verify: entry naming its window (`offset:`/`length:`,
	// #615), whose keys an older build drops: the entry protects the whole payload, a second entry
	// for the message replaces the first, and its structured save writes them back without the
	// window.
	if p.channels.any(it.data_sample_point != 0 || it.diagnostics.len > 0) {
		return 13
	}
	for c in p.channels {
		if c.kind() == .can && !c.builtin_uds {
			return 13
		}
		if c.verify.any(it.profile == 'autosar_p05' || it.offset != none || it.length != none
			|| it.window_malformed) {
			return 13
		}
		if c.senders.any(it.format != .wire) {
			return 13
		}
		if n := c.nm {
			if n.cycle_ms > 0 || !n.ranged {
				return 13
			}
		}
		if c.nodes.any(it.nm != none) {
			return 13
		}
		for n in c.nodes {
			if n.protect.any(it.profile == 'autosar_p05' || it.offset != none || it.length != none
			|| it.window_malformed) {
				return 13
			}
			if u := n.uds {
				if u.io.len > 0 || u.memory.len > 0 || u.keeps('io') || u.keeps('memory') {
					return 13
				}
			}
		}
	}
	// v12 — a LIN bus as a row of `buses:` (`adapter: lin`), which an older build reads as a CAN
	// channel. (v11's top-level `lin:` list is read into such rows.)
	if p.channels.any(it.kind() == .lin) {
		return 12
	}
	// v10 — a channel's own NM cluster (`nm:`). An older build drops the unknown key on its next
	// structured save, and the wire loses its network-management reading with nothing said.
	for c in p.channels {
		if c.nm != none {
			return 10
		}
	}
	// v9 — a CAN bridge channel (#451). An older build has no `bridge` adapter, so compose_iface
	// makes the address the interface name and the row becomes a CAN channel on an interface
	// called `Ubuntu-24.04/vcan0` that fails at Start — v5's loss, for the same reason.
	for c in p.channels {
		if c.adapter == 'bridge' {
			return 9
		}
	}
	// v8 — a simulated ECU answering a functional id (#366). An older build drops `functional:`
	// on its next structured save, and the ECU silently stops answering broadcasts.
	for c in p.channels {
		if !c.kind().nodes_have_can_ids() {
			continue // not written there (a DoIP node has no CAN ids), so nothing to lose
		}
		for n in c.nodes {
			if u := n.uds {
				if u.functional != 0 {
					return 8
				}
			}
		}
	}
	// v7 — AUTOSAR E2E Profile 1 (#271). An older build reads `autosar_p01` as an unknown
	// profile and stamps sum8, and its structured save drops `data_id_mode`, so the entry comes
	// back stamping a different checksum with nothing said — the loss v3 and v6 announce.
	for c in p.channels {
		mut entries := c.verify.clone()
		for n in c.nodes {
			entries << n.protect
		}
		for e in entries {
			if e.profile == 'autosar_p01' || e.data_id_mode != '' {
				return 7
			}
		}
	}
	// v6 — a channel's own `j1939:` tick (#171). An older build drops the unknown key, and its
	// STRUCTURED save then writes the file back without it: the declaration is gone, and the
	// bus that read as PGN and source address reads as a raw 29-bit identifier again, with
	// nothing said. That is the same loss v3 announces for a generator's value source, which a
	// build without it transmits as a constant — a setting silently dropped on a rewrite, not
	// a key harmlessly ignored (codex on #344). Asked first: the version is the HIGHEST a
	// project needs, and a truck bus may equally carry a SOME/IP row beside it.
	for c in p.channels {
		if c.j1939 {
			return 6
		}
	}
	// v5 — a SOME/IP channel. An older build does not merely drop the unknown `group:` key on its
	// next structured save: `someip` is not in its `adapters`, so compose_iface falls through to
	// "the address IS the interface name", the row becomes an ordinary CAN channel on an
	// interface called `0.0.0.0:30491`, and Start tries to OPEN it as one. A passive listener
	// silently turning into a failing CAN bus is exactly the loss this label exists to announce.
	for c in p.channels {
		if c.kind() == .someip {
			return 5
		}
	}
	// v4 — a generator's `bus:` that an older build would resolve DIFFERENTLY (#97). Such a build
	// reads the key as an interface and hands a channel name to the transport as a device name,
	// where it fails to open: the generator goes silent with a driver error and nothing says why.
	// Asked as that question (sender_bus_needs_v4) rather than as "is this the new form", because
	// the two forms overlap — a socketcan row named after its own address is both — and a file
	// that means the same thing to every build must not be labelled as if it did not.
	//
	// Checked before v3, because the version is the HIGHEST a project needs and a generator can
	// easily have both.
	for c in p.channels {
		for s in c.senders {
			if sender_bus_needs_v4(s.bus, c, p.channels) {
				return 4
			}
		}
	}
	for c in p.channels {
		for s in c.senders {
			for sg in s.signals {
				if sg.wave.typ != '' {
					return 3
				}
			}
		}
	}
	return 2
}

// Mode is a channel's operating mode within a measurement.
//
// TWO, NOT THREE. There was an `off`, "configured but not attached" — and the only thing that
// ever read it was the rule that decides whether a row's bus is opened, which is exactly what
// the row's enabled tick decides; two spellings of one fact, and the maintainer asked what the
// difference was (2026-08-29). A file that says `mode: off` loads as an unticked row. And
// `normal` was `monitor`, a name that read as "you cannot send" when what cannot send is a
// listen-only row: the mode is what the channel DOES with the bus, the tick is what it may put
// on it. `monitor` still loads as normal.
pub enum Mode {
	normal // live traffic in and out (the default)
	replay // play a recording onto the bus / into the trace
}

// Timing is advanced manual CAN bit timing (0 = derive from bitrate).
pub struct Timing {
pub:
	brp   int
	tseg1 int
	tseg2 int
	sjw   int = 1
}

// Replay configures a channel in replay mode.
pub struct Replay {
pub:
	source string // .log or .mf4 recording
	// WHICH recorded bus feeds this channel. A multi-bus `.mf4` holds several, and their names
	// are the recording's, not this project's — so nothing can infer the pairing. Either the
	// name the file gives a bus ('CAN1') or the label its frames carry ('mf4:group25'); empty
	// means the recording holds exactly one bus and there is nothing to choose.
	bus string
	// Nodes whose messages are NOT replayed: the ECU under test, so it stays the only
	// transmitter of its own frames instead of arbitrating against a recording of itself.
	// Resolved through the channel's databases by DBC sender.
	exclude []string
	// Ids NOT replayed, whoever sends them (`withhold:`): traffic the databases cannot attribute,
	// diagnostics as a rule, which played back blind answers beside the live ECU (#734).
	withhold []player.IdRange
	speed    f64 = 1.0
	repeat   bool // yaml key `loop`
	// The nodes simulated on the row's wire (`Project.live_on_wire`), whose recorded frames the
	// replay's report counts where it replays them too. Not in the file: set by whoever runs it.
	live []string
}

// replay_speed_of reads a replay speed typed as text: surrounding space is ignored (V3's `f64()`
// reads ' 2' as 0), the number is `f64()`'s reading of the leading digits (`2x` is 2), and a
// speed the player refuses (`player.speed_ok`) is 1, real time.
pub fn replay_speed_of(text string) f64 {
	spd := text.trim_space().f64()
	return if player.speed_ok(spd) { spd } else { 1.0 }
}

// GenCfg configures one signal's value generator for a simulated ECU. `typ`
// selects the kind; only the relevant params are used (see blobly/sim Gen).
pub struct GenCfg {
pub mut:
	signal    string
	typ       string = 'const' // const | sine | sawtooth | counter | stepmod
	value     f64 // const
	offset    f64 // sine bias
	amplitude f64 // sine amplitude
	freq      f64 // sine angular freq (rad/s·t)
	phase     f64 // sine phase
	min       f64 // sawtooth
	max       f64 // sawtooth
	period    f64 // sawtooth / stepmod period (s)
	start     f64 // counter start
	step      f64 = 1.0 // counter increment
	modulo    f64 // counter wrap
	count     f64 // stepmod step count
	base      f64 // stepmod base
}

// ResponseCfg configures a request→response rule for a simulated ECU.
pub struct ResponseCfg {
pub mut:
	request  u32
	response u32
	byte     int
	add      u8 = 1
}

// NodeCfg is a configured simulated ECU: its name (must match a DBC transmitter),
// per-signal generators, and response rules. With no signals/responses it falls
// back to the built-in defaults for that node.
pub struct NodeCfg {
pub mut:
	name      string
	signals   []GenCfg
	responses []ResponseCfg
	protect   []ProtectCfg
	uds       ?UdsCfg
	nm        ?NodeNm // its own NM entry, for what the cluster does not state about it
}

// UdsCfg is a diagnostic server attached to ONE simulated ECU: its own ISO-TP addresses and
// its own content.
//
// Without this there is a single server per channel on 0x7E0/0x7E8 serving built-in data, so
// every simulated ECU answers as the same target and a tester cannot tell them apart — which
// defeats the point of simulating several. Addresses are named from the TESTER's point of
// view, the way a diagnostic database describes them: `rx` is where the ECU listens for
// requests, `tx` is where it answers.
pub struct UdsCfg {
pub mut:
	// Fields whose written value was not a clean number. Kept so validation can name the typo:
	// a stripped character produces a DIFFERENT VALID id, which no range check can catch.
	malformed []string
	// u64 for the same reason DidCfg.id is u32: the value must survive parsing intact so the
	// range check can see it. Narrowed to a CAN id only once it is known to fit.
	rx   u64 // request id  (tester -> ECU)
	tx   u64 // response id (ECU -> tester)
	dids []DidCfg
	dtcs []DtcCfg
	// u32 for the same reason every other id here is wide: 265 narrowed at the cast becomes 9,
	// and the server then runs a session the project never asked for.
	session u32 = 1
	// A functional request id this ECU also answers (0x7DF on an 11-bit bus), 0 = none. The
	// answers go out on `tx` like any other; see uds.serve_step.
	functional u64
	// IO DIDs it controls through 0x2F, and memory ranges 0x23/0x3D read and write (v13)
	io     []IoCfg
	memory []MemCfg
	// The length of the frames it answers a long message in (isotp.tx_dls; above 8 CAN-FD, v14),
	// 0 = not stated: 8. Wide like `session`, so validation sees a value that is not one.
	tx_dl u32
	// routine controls it answers through 0x31 (v20)
	routines []RoutineCfg
	// a list key (dids, dtcs, io, memory, routines) written as something else, as written, so a
	// Save keeps it malformed rather than dropping it
	bad_lists map[string]string
	// per list key, its entries that are not mappings, as written, for the same reason
	bad_entries map[string][]string
}

// RoutineCfg is one routine a simulated ECU answers (0x31): the record after `71 <control> <id>`
// each of its controls answers — start, stop, request results — a control not given answered
// subFunctionNotSupported. `id` wide, like IoCfg's, so validation sees an out-of-range value.
pub struct RoutineCfg {
pub mut:
	id      u32
	start   ?[]u8
	stop    ?[]u8
	results ?[]u8
	// a control's answer where it is not quoted whole hex bytes, by control name, as YAML text a
	// Save writes back verbatim (`yaml_as_written`): the entry stays malformed, never bytes it was
	// not
	bad map[string]string
	// the id as written where it is not a clean hex id (the entry is malformed; an empty or missing
	// id is ''), written back as given, never the id `parse_id_wide` made of it
	id_text ?string
}

// controls are the routine's controls given, each with its answer record: (1 start, 2 stop, 3
// results).
pub fn (r RoutineCfg) controls() []RoutineAnswer {
	mut out := []RoutineAnswer{}
	if a := r.start {
		out << RoutineAnswer{1, a}
	}
	if a := r.stop {
		out << RoutineAnswer{2, a}
	}
	if a := r.results {
		out << RoutineAnswer{3, a}
	}
	return out
}

// RoutineAnswer is one control of a RoutineCfg and the record it answers.
pub struct RoutineAnswer {
pub:
	control u8
	answer  []u8
}

// IoCfg is one IO DID a simulated ECU controls (0x2F), zeros of `size` bytes at start. Both wide,
// like DidCfg.id, so validation sees an out-of-range value instead of a narrowed valid one.
pub struct IoCfg {
pub mut:
	id   u32
	size u32
	// the id as written where it is not a clean hex id, written back as given (RoutineCfg.id_text)
	id_text ?string
}

// MemCfg is one memory range a simulated ECU reads (0x23) and writes (0x3D), zeros at start.
pub struct MemCfg {
pub mut:
	address u64
	size    u32
	// the address as written when it is not a 64-bit number (a stray character, or past 2^64):
	// the entry is malformed and a Save writes this back, never a number it was not
	address_text string
}

// DidCfg is one ReadDataByIdentifier entry. The value is given either as `text` (ASCII, the
// common case for VIN and part numbers) or as `bytes` (hex, e.g. "01 00") — never inferred
// from the string's shape, which would make "0100" ambiguous between four characters and two
// bytes.
pub struct DidCfg {
pub mut:
	// u32, not u16: narrowing at parse time made 0x1F190 silently become 0xF190, which then
	// masquerades as — or overwrites — a different configured DID. Kept wide so validation can
	// see the mistake, and narrowed only once it is known to fit.
	id    u32
	text  string
	bytes []u8
	// the id as written where it is not a clean hex id, written back as given (RoutineCfg.id_text)
	id_text ?string
	// `bytes:` as YAML text (`yaml_as_written`) where it is not quoted whole hex bytes: the entry is
	// malformed and a Save writes this back, never bytes it was not
	bad_bytes ?string
}

// value_len is how many bytes this DID will actually carry on the wire.
pub fn (d DidCfg) value_len() int {
	return if d.bytes.len > 0 { d.bytes.len } else { d.text.len }
}

// DtcCfg is one stored fault: a 24-bit code and its status byte.
pub struct DtcCfg {
pub mut:
	// Both wide, for the same reason DidCfg.id is: narrowing at parse time turns a mistake
	// into a different VALID value — status 265 silently becomes 9, and the server then
	// reports bits the project never asked for. Checked before narrowing, never at the cast.
	code   u32
	status u32 = 0x09 // confirmed + testFailed
	// the code as written where it is not a clean hex id, written back as given (RoutineCfg.id_text)
	code_text ?string
}

// ProtectCfg — end-to-end protection for one of the node's messages: an alive counter and/or
// a checksum, named by SIGNAL so their placement and width come from the DBC rather than being
// re-stated (and re-broken) here. A real ECU rejects frames whose counter has not advanced or
// whose checksum does not match, so a rest-bus simulation without this can drive a demo bus
// but not the ECU under test.
pub struct ProtectCfg {
pub mut:
	message string // DBC message name
	// Optional CAN id AND frame format, for a channel-level `verify:` entry whose message name
	// is ambiguous — merged databases can carry one name at two ids, or at one id in both
	// formats, and a bench check bound to the wrong one is worse than no check.
	id       ?u32
	extended ?bool
	// Whether the written id / data_id were clean numbers. A stripped character yields a
	// DIFFERENT VALID value, so no range check can catch it — `0x2G2` became `0x22` and bound
	// to whatever lives there, while saving replaced the typo with the sanitized value. A bad
	// data_id is worse still: it mixes four unintended bytes into every checksum, so valid
	// traffic is reported corrupt.
	id_malformed       bool
	data_id_malformed  bool
	extended_malformed bool
	counter            string // signal carrying the alive counter ('' = none)
	crc                string // signal carrying the checksum ('' = none)
	profile            string = 'crc8_j1850' // autosar_p01 | autosar_p05 | crc8_j1850 | crc8_autosar | sum8 | xor8
	data_id_mode       string // autosar_p01's DataIDMode: both (default) | low | alt
	// Mixed into the checksum only; never occupies payload. An OPTION rather than a u32 with
	// 0 meaning unset: 0 is a valid Data ID. Carrying presence as a separate bool left three
	// places to remember it and the GUI forgot one, showing an explicit zero id as absent.
	data_id ?u32
	// The window it protects, in bytes (#615): `length` bytes from `offset`, both given or
	// neither — none is the message's whole payload. Several entries for one message each name
	// theirs, one window per signal group the frame carries.
	offset           ?int
	length           ?int
	window_malformed bool // either is not a whole number >= 0 (a length > 0), or only one is given
	// what a malformed window's keys said, none for a key not given, written back as given so a
	// save cannot widen the entry to the whole payload
	offset_text ?string
	length_text ?string
}

// window: the entry names a window of bytes rather than the whole payload.
pub fn (p ProtectCfg) window() bool {
	return p.length != none
}

// SenderSig is one signal value applied when building a Sender's frame: the
// signal `name` (must be a signal of the resolved message) set to `value`
// (physical units; encoded onto the payload via the DBC).
pub struct SenderSig {
pub mut:
	name  string
	value f64
	// Optional VALUE SOURCE. A generator signal used to be a constant while only a simulated
	// ECU's signals could sweep (sine/sawtooth/counter/stepmod) — the same waveform vocabulary,
	// welded to the wrong half. What a value is (const or a waveform) is orthogonal to WHO sends
	// it (the tester -> TX, a simulated ECU -> TX-S), so the source is the same GenCfg both use
	// and the same sim.gen_from_cfg evaluates. `wave.typ == ''` means "no source": send `value`.
	// The default is written out because GenCfg's own `typ` defaults to 'const' — without it a
	// code-built SenderSig would claim a source it never asked for (and save it back as one).
	wave GenCfg = GenCfg{
		typ: ''
	}
}

// Sender is a declarative "interactive generator" (IG-style): a named,
// user-triggerable frame. The frame is built either from `message` (a DBC
// message name → id/dlc, with `signals` encoded onto a zero payload) or from an
// explicit `id` + raw `data`. `key` is an optional single-character hotkey that
// fires it; `trigger` is manual (button only) | key (button + hotkey) | cyclic
// (auto-sent every `cycle_ms` while the measurement runs). GUI-free config; the
// app resolves the message and encodes signals using the loaded DBC at send time.
pub struct Sender {
pub mut:
	name     string
	key      string // single-character hotkey ('' = none)
	message  string // DBC message name (optional)
	id       u32    // explicit CAN id (used when message is empty / unresolved)
	ext      bool   // 29-bit extended id
	data     []u8   // explicit raw payload (optional; overrides the zero/dlc default)
	signals  []SenderSig
	// The CHANNEL to transmit on, by NAME — '' = the generator's own channel (#97). An interface
	// string is still understood, both for files written to the older documentation and because it
	// is the only way to name a wire that is not a configured channel at all. resolve_sender_bus
	// is the one place that decides which; nothing else may read this field raw.
	bus      string
	trigger  string = 'manual' // manual | key | cyclic
	cycle_ms int // cyclic period (ms); only used when trigger == cyclic
	// `format:` — the format its frames state (classic | fd | fd_brs); `wire` (absent) leaves it
	// to its message's declared format, else the row's (message_format)
	format transport.FrameFormat
	// `fill:` — the byte the bits no signal of its message covers take, over its row's (fill.v)
	fill ?u8
}

// Channel is one bus the tester attaches to.
//
// Schema v2 introduces `adapter` + `address` (the transport backend and its
// backend-specific address) and an optional `network` grouping label; `iface` is
// the derived internal scheme string that `transport.open()` consumes (composed
// from adapter+address). v1 files (`channels:` with `interface:`/`type:`) still
// load — the parser decomposes `interface` back into adapter+address so the editor
// always has them. See compose_iface / decompose_iface.
// all_digits_of is the "a rate that is nearly a number is not a number" rule, as a predicate.
// V's `.int()` takes a numeric prefix, so `250000garbage` reads as 250000 — the mistake this
// repo has now fixed once per caller. Non-empty and every byte a digit.
pub fn is_all_digits(s string) bool {
	if s.len == 0 {
		return false
	}
	for c in s {
		if !c.is_digit() {
			return false
		}
	}
	return true
}

// strict_rate reads a bits-per-second scalar from a project file, refusing one that is only
// PARTLY a number.
//
// THE SAME RULE AS EVERY OTHER READER OF A RATE, and the reason it is a function is that the rule
// had to be applied three times before it stopped being got wrong: transport.vendor_bitrate for
// the address, the editor buffer, and now the file itself. `2000000oops` reached the Vector
// backend as 2000000 through V's permissive `.int()`, so the Configuration ▸ File tab and the
// headless runner could run a data phase different from the one the project states — and the
// round-2 fix for the GUI validated only the editor buffer, leaving the file it saves to
// unguarded (codex #181 r3).
//
// REFUSES THE PROJECT rather than defaulting. A malformed rate has no safe reading: 0 means "run
// the data phase at the nominal rate", which is a real configuration and not what the file says,
// so silently choosing it puts a bench on a wire at a speed nobody asked for. The message names
// the field and the value, because this is a hand-edited file and the author can fix it.
fn strict_rate(c yaml.Any, key string) !int {
	v := c.value(key).default_to('').string().trim_space()
	if v == '' {
		return 0
	}
	if !is_all_digits(v) {
		return error('${key}: "${v}" is not a rate — digits only, in bits per second')
	}
	return v.int()
}

// default_bitrate is what an unset nominal rate MEANS, in the one place it is decided.
//
// It was written out as a bare 500000 in three places that have to agree — the struct default,
// the conflict check's `want`, and fd_wanted — and iface_with_bitrate had a FOURTH reading in
// which an unset rate meant "compose no address suffix at all". So a CAN-FD row with no explicit
// bitrate opened classic while the conflict check called the same wire CAN-FD at 500 kbit/s: the
// project refusing a mixture on a wire it was itself opening as the other half of that mixture
// (codex #181 r2). One constant, so a future default cannot move in some of them.
pub const default_bitrate = 500000

pub struct Channel {
pub mut:
	name         string = 'CAN'
	network      string // v2: optional grouping label (buses of one logical network)
	adapter      string = 'vcan'  // v2: virtual | vcan | socketcan | udp | pcan | kvaser | vector | doip
	address      string = 'vcan0' // v2: adapter-specific (CAN1 / vcan0 / can0 / grp:port / host:port)
	typ          string = 'can'   // yaml `type`/`protocol`: can | canfd | doip
	iface        string = 'vcan0' // derived scheme string (composed from adapter+address)
	bitrate      int    = default_bitrate
	fd           bool
	data_bitrate int
	sample_point f64
	timing       Timing
	mode         Mode = .normal
	listen_only  bool
	// j1939 says the traffic on this wire is SAE J1939, for a bus whose DATABASE does not say
	// so — `VFrameFormat` is a Vector attribute most J1939 files were written without, and the
	// trace's reading is gated per wire on what the databases declare (`j1939_on_locked`). The
	// Trace panel's on/off override answers the same question for EVERY wire at once, which is
	// the wrong shape for a bench carrying one J1939 bus and one ordinary CAN bus.
	//
	// It RAISES the schema version to v6 (version_for). The first reading of this was that an
	// older build merely ignores an unknown key and shows the raw identifier, as every build
	// did before #171 — but such a build's structured save writes the file back WITHOUT the
	// key, so the declaration is lost on a rewrite rather than ignored on a read, which is the
	// loss v3 already announces for a generator's value source (codex on #344).
	j1939        bool
	// nm is the wire's NM cluster when neither a system model nor an ARXML states one
	// (`nm: { lo: 0x500, hi: 0x53F, timeout_ms: 300 }`; blobly/nm's configure is the rule)
	nm           ?NmCfg
	// the diagnostic servers on this CAN row that an imported description names (`diagnostics:`)
	diagnostics []DiagNodeCfg
	enabled      bool = true
	databases    []string
	manifest     string // telemetry handler manifest (CSV) — resolves handler_id -> FB/handler/core
	// Protection to VERIFY on received frames. Independent of `simulation:` on purpose: in a
	// rest-bus setup the ECU under test is the one node NOT simulated, so its protected messages
	// can never be described by a simulated node's `protect:` — and it is precisely that ECU's
	// counter and checksum a bench needs checked.
	verify   []ProtectCfg
	simulate []string  // shorthand: ECU node names to simulate with default behaviour
	// the nodes the project's `under_test:` has this row simulate, set once the row's databases
	// are loaded (derive_rest, undertest.v); not in the file
	rest []string
	// `switched_off:` — the simulated nodes, diagnostic servers and messages switched off
	// (switched_off.v)
	switched_off SwitchedOff
	// builtin_uds false: no built-in 0x7E0/0x7E8 diagnostic server on this row's wire when no
	// node of it has a `uds:` block (`builtin_uds: false`, v13; builtin_uds_off is the rule)
	builtin_uds bool = true
	// `fill:` — the byte the bits no signal covers take in a frame built from the row's databases,
	// over each message's own (fill.v); none where the row states none
	fill     ?u8
	// `learned:` — the file holding what a recording taught about this bus (learned.v), and its
	// content once read, with the occurrences its track file holds (load_profiles; not in the file)
	learned  string
	profile  Learned
	// `color:` — the row's own colour in the trace and the panels, 0xRRGGBB (color.v); none takes
	// the palette's next
	color ?u32
	track    Track
	nodes    []NodeCfg // fully-configured simulated ECUs (signals + responses)
	senders  []Sender  // interactive generators: triggerable custom frames
	replay   ?Replay
	// DoIP (type: doip) — a diagnostics-over-Ethernet endpoint, NOT a CAN bus.
	// `iface` carries `doip:<host>[:<port>]`; bitrate/timing are meaningless here.
	// The logical addresses identify the tester (source) and ECU (target) per
	// ISO 13400; they replace the CAN diag pair (0x7E0/0x7E8).
	tester_addr u16 = 0x0E80 // our (tester) logical address
	ecu_addr    u16 = 0x1000 // the ECU's logical address
	// Simulated-entity identity (only used when this DoIP channel hosts a node):
	// the VIN + entity-id reported in vehicle announcements / discovery, so a
	// network of simulated entities is distinguishable. Empty = module defaults.
	vin string
	eid []u8
	// Power-on announcement, per ECU. Defaults are ISO 13400's (three, 500ms apart);
	// `announce_count: 0` is a silent ECU — a legitimate thing to simulate, and a fault worth
	// injecting deliberately at a tester that relies on discovery.
	announce_count    int = doip.announce_num_default
	announce_interval int = doip.announce_interval_default
	announce_to       string // '' = derive from the entity's own address
	// SOME/IP (type: someip) — a passive listener on a UDP endpoint, NOT a CAN bus and not a
	// diagnostics carrier. `iface` carries `someip:<bind-host>:<port>`; `group` is a multicast
	// group joined on that socket ('' = unicast only). What arrives is shown as trace rows
	// (message id, type, raw payload); nothing is sent. See docs/ethernet_architecture.md.
	group string
	// group_iface is the interface the group is joined on: an interface name or an address it
	// holds ('' = the default interface, schema v19); refused without a group
	group_iface string
	// A LIN row (kind .lin, lin.v): its LDF, role (master | slave | monitor) and the schedule its
	// master runs from the start; `simulate` is the LDF nodes it plays.
	ldf      string
	lin_role string
	schedule string

	// data_sample_point is where a CAN-FD data phase samples; 0 is where the arbitration phase
	// (`sample_point`) does. Carried to the controller by Vector only (iface_with_bitrate); v13.
	data_sample_point f64
}

// iface_scheme_is reports whether an interface string carries EXACTLY this scheme: the bare
// name, or the name followed by its colon. Not a prefix test — `someip0` and `doip1` are legal
// SocketCAN device names, and reading them as Ethernet would refuse every transmit path on a
// real CAN wire.
fn iface_scheme_is(iface string, scheme string) bool {
	t := iface.trim_space()
	return t == scheme || t.starts_with('${scheme}:')
}

// group_iface_refusal is why a row's `group_iface` cannot stand: it names where a SOME/IP row
// joins its group, so on another kind of row, or on one that joins no group, it would be ignored
// and dropped on Save; and one holding a control character names no interface (a NUL would be
// read cut short, a line break folded into a space by the next Save). The file's reader and the
// GUI's editor refuse by it.
pub fn (ch Channel) group_iface_refusal() ?string {
	if ch.group_iface == '' {
		return none
	}
	if ch.group_iface.bytes().any(it < 0x20 || it == 0x7F) {
		return 'group_iface ${ch.group_iface.replace('\0', '\\0').replace('\n', '\\n')} holds a control character'
	}
	if ch.kind() != .someip {
		return 'group_iface ${ch.group_iface} names where a SOME/IP row joins its multicast group; a ${ch.kind().name()} row joins none'
	}
	if ch.group == '' {
		return 'group_iface ${ch.group_iface} names where a multicast group is joined, but the row joins no group'
	}
	return none
}

// someip_endpoint parses `iface` ("someip:host:port" / "someip:host" / "someip") into the
// bind host + port, defaulting to 0.0.0.0:30490 — the wildcard, because a listener wants every
// interface (a multicast join needs it), where a DoIP client wants one peer. Only meaningful
// when kind() is .someip.
pub fn (ch Channel) someip_endpoint() (string, int) {
	return eth_endpoint(ch.iface, 'someip', '0.0.0.0', 30490)
}

// eth_endpoint is THE host:port grammar for an Ethernet interface string, for both kinds. It
// was doip_endpoint's body: bracketed IPv6, a single-colon split, and `valid_port` — a port that
// is not all-digits in 1..65535 keeps the whole string as the host so it fails loudly on
// bind/connect instead of silently jumping to the default. someip_endpoint had a second, lesser
// grammar for one release-candidate: `last_index(':')` + `.int()` accepted `:30491x` as 30491,
// read `:3O491` (letter O) as 3, and split `[::1]` inside the brackets. Two grammars for two
// `type:` values in one project file is one grammar too many — every fix to the bracket rule
// (itself a codex round on DoIP) would have to be re-found for the other kind.
fn eth_endpoint(iface string, prefix string, dflt_host string, dflt_port int) (string, int) {
	// Only an explicit `<prefix>[:host[:port]]` carries an endpoint. A `type:` channel that
	// omits `interface` inherits the CAN default (`vcan0`), which is NOT a host.
	trimmed := iface.trim_space()
	if !trimmed.starts_with(prefix) {
		// Not ours at all — an interface inherited from the CAN default, say. The bare default
		// endpoint is the right answer, as the note above says.
		return dflt_host, dflt_port
	}
	if !iface_scheme_is(trimmed, prefix) {
		// OURS BY ITS LETTERS BUT NOT BY ITS FORM: `someip0`, `someipx:30491`. Kept whole as the
		// host, so the bind fails naming what was actually written. Returning the default here
		// would listen on an endpoint nobody asked for and report success — the same silent
		// substitution this grammar refuses for a bad port.
		return trimmed, dflt_port
	}
	rest := if trimmed.starts_with('${prefix}:') { trimmed['${prefix}:'.len..] } else { '' }
	if rest == '' {
		return dflt_host, dflt_port
	}
	// Bracketed IPv6: `[host]` or `[host]:port`.
	if rest.starts_with('[') {
		if end := rest.index(']') {
			host := rest[1..end]
			after := rest[end + 1..]
			if after == '' {
				return host, dflt_port // bare [host]
			}
			if after.starts_with(':') {
				if p := valid_port(after[1..]) {
					return host, p
				}
			}
			// malformed suffix ([host]:badport or [host]junk) → keep the whole string as the
			// host so it fails loudly, matching the non-bracketed path.
			return rest, dflt_port
		}
		return rest, dflt_port // no closing bracket; let the caller's bind/dial surface it
	}
	// Split host:port only on a SINGLE colon whose suffix is a valid port. An unbracketed IPv6
	// literal (multiple colons) or a typo'd port is kept whole as the host with the default
	// port, so a bad value surfaces as a bind/connect error rather than silently mangling it.
	if rest.count(':') == 1 {
		i := rest.index(':') or { -1 }
		host := rest[..i]
		if p := valid_port(rest[i + 1..]) {
			return if host == '' { dflt_host } else { host }, p
		}
	}
	return rest, dflt_port
}

// doip_endpoint parses `iface` ("doip:host:port" / "doip:host" / "doip") into a
// host + port, defaulting to 127.0.0.1:13400. Only meaningful when kind() is .doip.
pub fn (ch Channel) doip_endpoint() (string, int) {
	return eth_endpoint(ch.iface, 'doip', '127.0.0.1', 13400)
}

// valid_port parses a TCP/UDP port: all-digits, 1..65535. Returns none otherwise
// (so a non-numeric or out-of-range suffix isn't mistaken for a port).
fn valid_port(s string) ?int {
	t := s.trim_space()
	if t == '' {
		return none
	}
	for c in t {
		if c < `0` || c > `9` {
			return none
		}
	}
	p := t.int()
	if p < 1 || p > 65535 {
		return none
	}
	return p
}

// all_nodes merges the rich `nodes:` configs with the `simulate:` shorthand and the row's rest
// bus (`rest`, what the project's `under_test:` adds): names not already configured become
// default-behaviour nodes.
pub fn (ch Channel) all_nodes() []NodeCfg {
	mut out := ch.nodes.clone()
	mut have := map[string]bool{}
	for n in ch.nodes {
		have[n.name] = true
	}
	for names in [ch.simulate, ch.rest] {
		for name in names {
			if name !in have {
				have[name] = true
				out << NodeCfg{
					name: name
				}
			}
		}
	}
	return out
}

// hosts_doip_entity is whether Start hosts a DoIP entity for `ch`: a DoIP channel that simulates
// at least one node. One without any is tester-only — it addresses somebody else's entity, and
// what only an entity uses (its announced VIN) does nothing there. The GUI's Start, the headless
// runner and the Configuration panel all ask this.
pub fn (ch Channel) hosts_doip_entity() bool {
	return ch.kind() == .doip && ch.all_nodes().len > 0
}

// Project is a parsed project file.
pub struct Project {
pub mut:
	name     string = 'untitled'
	version  int    = 1
	channels []Channel
	// `project: under_test:` — the ECUs under test: every other node a CAN row's databases give
	// a message to send is simulated on that row (undertest.v)
	under_test []string
	// What reading the file had to say about it — currently the pre-v4 `bus:` migration (#97).
	// NOT serialised: it describes this read, not the project, and `to_yaml` names its fields
	// explicitly so nothing here reaches the file.
	notes []string
	// every key of the file no section of key_table lists, and every word a key does not take
	// (unknown_keys), also among `notes`
	unknown_keys []string
	// what of the rows' `learned:` files is not read (load_profiles), also among `notes`
	learned_unread []string
}

// iface_with_bitrate is the interface string a transport should actually be opened with.
//
// Parsing splits the configured bitrate out of the interface, and the vendor backends default
// to 500 kbit/s when it is absent — so opening the bare `iface` silently ran a PCAN or Kvaser
// channel at the wrong rate and produced no traffic against a bus at any other. The GUI
// re-appended it and the headless runner did not, which is why the same project worked
// interactively and stayed silent under a script.
// nominal_bitrate is the arbitration rate this row will actually be OPENED with — the configured
// one, or the transport default when it is unset.
//
// ONE READING OF AN UNSET RATE, which the address composer below already insisted on and which
// origination_framing then read a second way: comparing a 500000 data phase against a RAW zero made
// the phases look different, so an equal-phase channel originated frames demanding a bit-rate
// switch the wire has no faster phase for (codex #202 r2). Both callers ask this now.
pub fn (c Channel) nominal_bitrate() int {
	return if c.bitrate > 0 { c.bitrate } else { default_bitrate }
}

pub fn (c Channel) iface_with_bitrate() string {
	// The MODE is split off first and put back last, because the two suffixes are not
	// interchangeable: `vector:1,silent@500000` puts the rate inside the mode, and the parser
	// reads the mode as "silent@500000" and refuses the whole channel. Appending blindly to a
	// stored interface that already carried `,silent` did exactly that.
	mut base := c.iface
	mut opts := []string{}
	if c.adapter == 'vector' && base.contains(',') {
		opts = base.all_after(',').split(',')
		base = base.all_before(',')
	}
	// THE SAME DEFAULT fd_wanted USES, and it has to be the same one. This block used to be
	// skipped entirely when `bitrate` was 0, so a row with `fd: true` and no nominal rate composed
	// a bare address and opened CLASSIC — while fd_wanted, reading that same 0 as the transport's
	// 500000 default, reported the wire as CAN-FD to every conflict check. The project refused
	// mixtures on a wire it was simultaneously opening as classic. One reading of an unset rate,
	// here, where the address is built (codex #181 r2).
	nominal := c.nominal_bitrate()
	if transport.adapter_configures_bitrate(c.adapter)
		&& (c.bitrate > 0 || (transport.adapter_configures_data_phase(c.adapter) && c.fd)) {
		base = '${base}@${nominal}'
		// THE DATA PHASE TRAVELS WITH THE RATE, on the backends that configure one. `fd` and
		// `data_bitrate` sat in the schema and in the editor and reached no transport at all: the
		// address is everything `open` is given, so a `canfd` Vector row opened CLASSIC and then
		// refused every FD frame at send() — the project saying one thing and the wire doing
		// another, which is the failure this whole function exists to stop.
		//
		// DEFAULTED TO THE ARBITRATION RATE rather than dropped when `data_bitrate` is unset. FD
		// at one rate is a real configuration (64-byte payloads, no bit-rate switch), and it is
		// the honest reading of "this channel is CAN-FD" with nothing said about its data phase.
		// Dropping the flag instead would silently downgrade the row to classic.
		if transport.adapter_configures_data_phase(c.adapter) && c.fd {
			dbr := if c.data_bitrate > 0 { c.data_bitrate } else { nominal }
			base = '${base}/${dbr}'
		}
	}
	// LISTEN-ONLY REACHES THE TRANSCEIVER, on the one backend that can do it. Everywhere else
	// `listen_only` stops the application transmitting and nothing more, so the adapter still
	// acknowledges every frame it sees — which is not what the flag says, and on a live vehicle
	// at the wrong bitrate it is the difference between hearing nothing and emitting error
	// frames. The XL backend takes `,silent`, so a project that asks for listen-only gets it.
	// THE SAMPLE POINT REACHES THE CONTROLLER on Vector, as options the wire's identity ignores
	// (`,sp=`, `,dsp=`), from the row's keys alone (address_config_error refuses them typed into
	// the address).
	if c.adapter == 'vector' {
		if c.sample_point != 0 {
			opts << 'sp=${num(c.sample_point)}'
		}
		if c.data_sample_point != 0 {
			opts << 'dsp=${num(c.data_sample_point)}'
		}
	}
	if c.adapter == 'vector' && c.listen_only {
		// THE FLAG WINS over a mode embedded in the address. The address is free text in the
		// editor, so `1,normal` with `listen_only: true` is a configuration that contradicts
		// itself — and it used to resolve toward the transceiver acknowledging, with the
		// application still believing the channel was listening quietly. Of the two readings,
		// only one can disturb a live bus.
		opts = opts.filter(vector_option_key(it) != 'mode')
		opts << 'silent'
	}
	return base + opts.map(',' + it).join('')
}

// vector_option_key names a Vector address option as parse_vector_spec reads it: the word
// before `=`, or `mode` for a bare one.
fn vector_option_key(o string) string {
	t := o.trim_space().to_lower()
	return if t.contains('=') { t.all_before('=').trim_space() } else { 'mode' }
}

// apply_listen_only publishes which wires refuse to transmit, from the rows AS THEY STAND.
//
// Takes rows rather than a Project for the reason destination_conflicts does, and the GUI's
// comment there says it best: one policy, and the front ends must not each keep their own
// reading of it. The GUI passes its RUNTIME channel set -- a bus enabled or disabled from the
// Buses panel mid-run never touches the file, so a version reading p.channels would publish a
// wire list the run had already moved past. The headless runner passes the file's.
//
// Rebuilt wholesale and swapped in one locked step. A channel unticked, renamed, retargeted or
// removed must not leave a wire silenced behind it.
pub fn apply_listen_only(chs []Channel) {
	mut quiet := []string{}
	for c in chs {
		// ENABLED ROWS DECIDE, the rule bitrate_iface already follows. A row switched off states
		// nothing about the wire -- and destination_conflicts skips disabled rows too, so a
		// disabled listen-only row silencing an enabled sibling would be a contradiction that
		// nothing in the project could even warn about.
		//
		// CAN ONLY, which is what the checkbox is offered for. A `doip:` row addresses a TCP
		// endpoint, not a wire that can be held quiet, and its editor never draws the tick — so
		// a flag left behind by an adapter change would silence an address no CAN bus opens and
		// could not be cleared from the UI that set it.
		if !c.enabled || !c.listen_only || c.kind() != .can {
			continue
		}
		quiet << c.iface_with_bitrate()
	}
	// ONE PUBLISH, silence and format together — see transport.WirePolicy. Two swaps were externally
	// observable as two policy versions: a bus a script still holds could send between them, with
	// the new silence state and the PREVIOUS project's format, which is exactly the stale policy the
	// per-send lookup exists to prevent (codex #202 r2).
	//
	// The name stays `apply_listen_only` because every caller means "publish this project's wire
	// policy" and always did; what it publishes has grown.
	transport.replace_wire_policy_rows(quiet, wire_framings(chs), row_framings(chs))
}

// apply_framing publishes what format each wire carries, so frames this app ORIGINATES on it are
// built the way the project declared (#185).
//
// BESIDE apply_listen_only AND CALLED WITH IT, because they are the same kind of statement — a
// policy on a wire, published where a project is APPLIED and consulted per send — and because a
// caller that remembered one and forgot the other would leave a CAN-FD channel silently building
// classic frames, which is the state this fixes.
//
// ENABLED CAN ROWS ONLY, exactly the rule above: a row switched off states nothing about the wire,
// and a `doip:` row addresses a TCP endpoint rather than a wire that carries a CAN format at all.
pub fn wire_framings(chs []Channel) map[string]transport.Framing {
	mut out := map[string]transport.Framing{}
	mut disputed := map[string]bool{}
	for c in chs {
		if !c.enabled || c.kind() != .can {
			continue
		}
		k := transport.wire_key(c.iface_with_bitrate())
		fr := c.origination_framing()
		// AN ADAPTER THAT REFUSES FD MUST NOT BE DECLARED FD. No CAN adapter is one since #217, so
		// this guards whatever comes next rather than a backend that exists today. It rejects rather than
		// truncating it (Kvaser did too until #200), so declaring this wire FD turns the row's
		// traffic into nothing at all — while fd_capability_warnings promises the classic half of
		// such a run is real. Asked through can_carry_fd rather than by naming adapters here, so
		// this follows the backend rather than restating it.
		// The warning says the row cannot do what it asked; it must not also take away what it
		// could still do (codex #202 r2).
		if fr.fd && !c.can_carry_fd() {
			continue
		}
		// ROWS ON ONE WIRE MUST AGREE. destination_conflicts refuses a canfd/can mixture only for
		// VECTOR, because only Vector configures a data phase — so on any other adapter two enabled
		// rows may legitimately name one wire and disagree about the format. This table is per
		// WIRE, so whichever was listed first would decide for both, and the classic row's frames
		// would go out FD. Neither row overrules the other: a disagreement leaves the wire
		// undeclared, which is the format every emitter builds anyway.
		//
		// Two formats on one wire is ordinary CAN-FD traffic, and this table cannot say it: it is
		// keyed by WIRE and the disagreement is between ROWS. Each row's own emitters keep their
		// row's format instead (Channel.emitter_framing, #384); what has no row — ISO-TP testers,
		// flash, the shell — originates classic on such a wire, or states a format per frame
		// (transport.FrameFormat, #203).
		if existing := out[k] {
			if existing.fd != fr.fd || existing.brs != fr.brs {
				disputed[k] = true
			}
			continue
		}
		out[k] = fr.to_wire()
	}
	for k, _ in disputed {
		out.delete(k)
	}
	// ONLY THE FD DECLARATIONS SURVIVE. Classic entries were carried this far so a second row on the
	// same wire could be compared against them — that comparison is what `disputed` is — but classic
	// is the absence of a declaration rather than a declaration of absence, and returning both would
	// hand the caller two ways to spell one state.
	mut classic := []string{}
	for k, fr in out {
		if !fr.fd {
			classic << k
		}
	}
	for k in classic {
		out.delete(k)
	}
	return out
}

// row_framings is, per wire, the format each FD row's own emitters raise their frames to, by row
// name (Channel.emitter_framing; transport.row_framing reads it per send, #384). A name two rows on
// one wire carry with different formats names neither, as a disagreement leaves a wire undeclared.
pub fn row_framings(chs []Channel) map[string]map[string]transport.Framing {
	mut seen := map[string]transport.Framing{} // by wire and row name
	mut split := map[string]bool{}
	for c in chs {
		if !c.enabled || c.kind() != .can {
			continue
		}
		key := compose_key(transport.wire_key(c.iface_with_bitrate()), c.name)
		fr := c.emitter_framing()
		if existing := seen[key] {
			if existing != fr {
				split[key] = true
			}
			continue
		}
		seen[key] = fr
	}
	mut out := map[string]map[string]transport.Framing{}
	for c in chs {
		if !c.enabled || c.kind() != .can {
			continue
		}
		k := transport.wire_key(c.iface_with_bitrate())
		key := compose_key(k, c.name)
		fr := seen[key] or { continue }
		if !fr.fd || key in split {
			continue
		}
		if k !in out {
			out[k] = map[string]transport.Framing{}
		}
		out[k][c.name] = fr
	}
	return out
}

// resolve_asset makes a project-relative path (a DBC, a recording) absolute against the
// project file's own directory.
//
// `dir` is the directory holding the project. A relative path is resolved against it when that
// resolves to something real, and returned unchanged otherwise so a repo-root-relative path
// still works. Without this the headless runner opened `databases:` entries as written, after
// runtests.sh had changed to the repository root — so a project kept anywhere else loaded an
// EMPTY database and the simulation emitted nothing, silently.
pub fn resolve_asset(dir string, path string) string {
	if path == '' || os.is_abs_path(path) {
		return path
	}
	// THE COMPLETE PATH FIRST: this resolves recordings and manifests too, and a file may carry
	// `.arxml#` in its own name (`capture.arxml#run.mf4`) — split before it is tried, that
	// recording resolved against a file that does not exist (codex on #273 round 33)
	whole := os.join_path(dir, path)
	if os.exists(whole) {
		return whole
	}
	// an ARXML reference may carry `#Cluster` (candb.split_database_ref): the file system is
	// asked about the FILE, and the fragment rides along on whatever answer comes back
	file, cluster := candb.split_database_ref(path)
	if cluster == '' {
		return path
	}
	rel := os.join_path(dir, file)
	return if os.exists(rel) { rel + '#' + cluster } else { path }
}

// is_supported reports whether this app understands the file's format version
// (i.e. it isn't newer than schema_version).
pub fn (p Project) is_supported() bool {
	return p.version <= schema_version
}

// version_note returns a human warning if the file came from a newer app, else ''.
pub fn (p Project) version_note() string {
	if p.version > schema_version {
		return 'file format v${p.version} is newer than this app (v${schema_version}) — some settings may be ignored'
	}
	return ''
}

// parse decodes a project `.yml` document.
pub fn parse(text string) !Project {
	doc := yaml.parse_text(text)!
	mut p := Project{}
	pj := doc.value('project')
	p.name = pj.value('name').default_to('untitled').string()
	// WHAT THE FILE SAID, kept apart from what this build assumes. An absent key still reads as the
	// newest schema for every other purpose (is_supported, version_note — unchanged), but the `bus:`
	// migration has to know the difference: v4 is the first version that changes what an existing
	// key MEANS, so a file that never declared one cannot have been written under it (#97).
	declared := if v := pj.value_opt('version') { v.int() } else { 0 }
	p.version = if declared > 0 { declared } else { schema_version }
	if v := pj.value_opt('under_test') {
		p.under_test = str_list(v, 'under_test')!
	}
	// v2 uses `buses:`; v1 used `channels:`. Accept either (buses wins if both present).
	chs := doc.value_opt('buses') or { doc.value_opt('channels') or { yaml.Any(yaml.Null{}) } }
	if chs !is yaml.Null {
		for c in chs.array() {
			if c is yaml.Null {
				continue
			}
			p.channels << if is_lin_row(c) { parse_lin_row(c, p.version)! } else { parse_channel(c)! }
		}
	}
	p.channels << parse_lin(doc.value('lin'), p.version)!
	check_lin_names(p)!
	// A pre-v4 file's `bus:` values were written under interface-first semantics; convert them
	// once, here, so nothing downstream has to know there was ever another rule (#97).
	p.notes = migrate_legacy_sender_buses(mut p, declared)
	p.notes << under_test_conflicts(p)
	p.unknown_keys = unknown_keys(doc.root)
	p.notes << p.unknown_keys
	return p
}

// strict_refusals is what a strict load refuses of the file itself and its rows' `learned:` files:
// the unknown keys and words and what of a profile is not read (load_profiles), unless the file is of a
// newer schema than this build's, whose keys this build cannot know.
pub fn (p Project) strict_refusals() []string {
	return if p.is_supported() { arrays.append(p.unknown_keys, p.learned_unread) } else { [] }
}

// load reads and parses a project file.
pub fn load(path string) !Project {
	return parse_at(os.read_file(path)!, os.dir(path))
}

// parse_at is parse for a project kept in `dir`: its notes include every reference that resolves
// only from the working directory (reference_notes), said once at the read rather than at every
// rebuild, and each CAN row's `learned:` file is read into the row (load_profiles).
pub fn parse_at(text string, dir string) !Project {
	mut p := parse(text)!
	p.notes << p.reference_notes(dir, [])
	p.notes << p.load_profiles(dir)
	return p
}

// default_project is the built-in fallback when no project file is available:
// a single vcan0 monitor channel decoding dbc/blobly_net.dbc.
pub fn default_project() Project {
	return Project{
		name:     'default'
		channels: [
			Channel{
				name:      'CAN1'
				iface:     'vcan0'
				databases: ['dbc/blobly_net.dbc']
			},
		]
	}
}

fn parse_channel(c yaml.Any) !Channel {
	mode := word_of(c.value('mode')) // `off` is an older file's way of saying the row is unticked — see Mode
	mut ch := Channel{
		name:         c.value('name').default_to('CAN').string()
		network:      c.value('network').default_to('').string()
		bitrate:      c.value('bitrate').default_to(i64(default_bitrate)).int()
		fd:           c.value('fd').default_to(false).bool()
		data_bitrate: strict_rate(c, 'data_bitrate')!
		sample_point: c.value('sample_point').default_to(f64(0)).f64()
		mode:         mode_from(mode)
		listen_only:  c.value('listen_only').default_to(false).bool() || says_listen_only(mode)
		j1939:        c.value('j1939').default_to(false).bool()
		builtin_uds:  c.value('builtin_uds').default_to(true).bool()
		enabled:      c.value('enabled').default_to(true).bool() && mode != 'off'
	}
	ch.data_sample_point = c.value('data_sample_point').default_to(f64(0)).f64()
	if fv := c.value_opt('fill') {
		ch.fill = parse_fill(fv, 'bus ${ch.name}')!
	}
	ch.learned = c.value('learned').default_to('').string()
	if v := c.value_opt('switched_off') {
		ch.switched_off = parse_switched_off(v, 'bus ${ch.name}')!
	}
	if v := c.value_opt('color') {
		ch.color = parse_color(v, 'bus ${ch.name}')!
	}
	// protocol/type: v2 `protocol:` (can|canfd), falling back to v1 `type:` (can|canfd|doip).
	mut proto := word_of(c.value('protocol'))
	if proto == '' {
		proto = word_of(c.value('type').default_to('can'))
	}
	// adapter/address: v2 `adapter:`+`address:` compose the iface; v1 `interface:` is
	// decomposed back into adapter+address so the editor always has both.
	if av := c.value_opt('adapter') {
		ch.adapter = av.string()
		ch.address = c.value('address').default_to('').string()
		// A mode written into a v2 ADDRESS is lifted into the flag, exactly as the v1 interface
		// spelling is. Left in the address it becomes a second source for one decision: the port
		// opens silently while the model still calls the channel transmit-capable, so the GUI
		// offers replay, generators and manual sends that VectorBus.send then refuses one frame
		// at a time. listen_only is the single place this is recorded.
		if ch.adapter == 'vector' {
			addr, silent, _ := split_vector_mode(ch.address)
			ch.address = addr
			if silent {
				ch.listen_only = true
			}
		}
		ch.iface = compose_iface(ch.adapter, ch.address)
	} else if iv := c.value_opt('interface') {
		raw := iv.string()
		ch.adapter, ch.address = decompose_iface(raw)
		// A legacy vendor iface embeds the bitrate (`pcan:CH@500000`): lift it into the bitrate
		// field (decompose stripped it from the address) and recompose a clean iface.
		// A legacy Vector iface may carry a mode with or WITHOUT a rate (`vector:1,silent` is
		// as valid as `vector:1@250000,silent`), so the mode is migrated on its own terms
		// rather than as a side effect of finding an `@`. Hanging it off the bitrate branch
		// left `vector:1,silent` opening silently at the hardware while the model believed the
		// channel could transmit — the editor offering sends that VectorBus.send then refuses.
		if ch.adapter == 'vector' && raw.contains(',') {
			// THE SHARED SPLITTER, which also refuses a stacked `1,silent,normal`. This branch
			// had its own copy that read only the final suffix, so that spelling left `,silent`
			// in the address while the flag said transmit-capable — the two halves of one
			// decision disagreeing, in the one path that still had its own rule.
			addr, silent, ok := split_vector_mode(ch.address)
			if ok {
				ch.address = addr
				// ONLY SETS. A v1 file carrying both `interface: vector:1,normal` and
				// `listen_only: true` states the safety flag explicitly, and clearing it from a
				// suffix would open the transceiver on a bench that asked for quiet —
				// iface_with_bitrate already makes the flag win over an embedded mode, and the
				// two must not disagree. The editor is where `,normal` can clear it, because
				// there somebody is choosing rather than a file being migrated.
				if silent {
					ch.listen_only = true
				}
			}
		}

		if transport.adapter_configures_bitrate(ch.adapter) && raw.contains('@') {
			// LAST `@`, then the mode: `vector:1@250000,silent` puts the suffix after the rate,
			// so all_after_last('@') is "250000,silent" and .int() would read 250000 only by
			// luck of parsing. Cut the mode off first and the number is the number.
			// MORE THAN ONE `@` is a contradiction, not a preference for the last one.
			// Taking all_after_last and recomposing a clean interface silently discarded the
			// first rate, so `vector:1@250000@500000` reached the driver as a tidy 500000 and
			// the strict parser downstream — the one this preservation exists to reach — never
			// saw the problem at all.
			// PRESERVED, then parsing CARRIES ON. Returning here skipped every field below —
			// databases, simulated nodes, senders, verification rules, timing, replay — so
			// opening such a project and saving it wrote those away as defaults. Preserving a
			// malformed rate must not cost the rest of the channel.
			mut two_rates := false
			if raw.count('@') > 1 {
				ch.address = raw.all_after('${ch.adapter}:')
				ch.iface = raw
				two_rates = true
			}
			mut tail := if two_rates { '' } else { raw.all_after_last('@') }
			if ch.adapter == 'vector' && tail.contains(',') {
				tail = tail.all_before_last(',')
			}
			// EVERY character, not merely a leading digit: V's `.int()` takes the numeric
			// prefix, so `250000garbage` parsed as 250000, took the success path, and the
			// recomposition dropped the garbage before the transport parser could object. A
			// rate that is nearly a number is not a number.
			// A CAN-FD RATE HAS TWO PHASES, and a v1 `interface:` may carry both — the address
			// form this release documents. Lifted here into `bitrate` + `data_bitrate` + `fd`,
			// because everything below reads those fields and `iface_with_bitrate` recomposes the
			// address from them. Left to the digits-only test, `500000/2000000` was "not a
			// number", so the whole spec was preserved verbatim AND another `@500000` was appended
			// to it — producing `vector:1@500000/2000000@500000`, which the strict parser then
			// refused for having two rates. A legacy project could not use the advertised FD form
			// at all (codex #181 r2).
			mut migrated_fd := false
			if transport.adapter_configures_data_phase(ch.adapter) && !two_rates
				&& tail.count('/') == 1 {
				fd_arb, fd_dat := tail.all_before('/'), tail.all_after('/')
				if is_all_digits(fd_arb) && is_all_digits(fd_dat) {
					arb, dat := fd_arb.int(), fd_dat.int()
					// SANITY ONLY, not the full range check: parse_vector_spec owns the ranges
					// and must stay the thing that refuses a bad one. What matters here is not to
					// migrate a pair that would compose into something worse than it started as —
					// anything this leaves alone falls through to the verbatim branch below and
					// is refused downstream with its evidence intact.
					if arb > 0 && dat > 0 {
						ch.bitrate = arb
						ch.fd = true
						ch.data_bitrate = dat
						ch.iface = compose_iface(ch.adapter, ch.address)
						migrated_fd = true
					}
				}
			}
			mut all_digits := tail.len > 0
			for ch_b in tail {
				if !ch_b.is_digit() {
					all_digits = false
					break
				}
			}
			br := if all_digits && !two_rates { tail.int() } else { 0 }
			if migrated_fd {
				// Already lifted into bitrate + data_bitrate + fd above; the verbatim branch
				// below would otherwise "preserve" a spec that is no longer malformed and undo
				// the migration by putting the two-phase rate back into the address.
			} else if br > 0 {
				ch.bitrate = br
				ch.iface = compose_iface(ch.adapter, ch.address)
			} else {
				// KEPT VERBATIM, for the same reason an unrecognised mode is. `vector:1@oops`
				// reads as 0, which is not a rate anybody asked for — and recomposing a clean
				// interface here would drop the evidence and open at the 500 kbit/s default,
				// putting an adapter on a live bus at a rate the project never named. Left as
				// written, the transport parser refuses it and says so.
				// IN THE ADDRESS, not only in the iface. decompose_iface has already cut
				// the rate off the address, so the next commit_cfg or save recomposes a
				// clean `vector:1` from adapter + address and the evidence is gone — the
				// bus then opens at the 500 kbit/s default this branch exists to prevent.
				// Keeping it where recomposition looks makes the refusal survive a save.
				// THIS ADAPTER'S prefix, not Vector's. The branch covers pcan and kvaser too
				// now, and cutting a hardcoded `vector:` off `pcan:PCAN_USBBUS1@oops` left the
				// prefix in the address — which recomposition then prefixed again, writing
				// `pcan:pcan:…` into the project. Preserving a rejected spec must not corrupt
				// the file it is preserved in.
				if !two_rates {
					ch.address = raw.all_after('${ch.adapter}:')
					ch.iface = raw
				}
			}
		} else if ch.adapter == 'vector' && raw.contains(',') {
			ch.iface = compose_iface(ch.adapter, ch.address)
		} else {
			ch.iface = raw
		}
	} else {
		ch.adapter = 'vcan'
		ch.address = 'vcan0'
		ch.iface = 'vcan0'
	}
	// coherence: a doip adapter (or v1 `type: doip`) is a DoIP endpoint, not a CAN bus.
	if ch.adapter == 'doip' || proto == 'doip' {
		ch.typ = 'doip'
		if ch.adapter != 'doip' {
			// An interface that was GIVEN but is not this scheme is kept verbatim (see below);
			// only an ABSENT one becomes the bare scheme.
			given := if _ := c.value_opt('interface') { true } else { false }
			// v1 `type: doip` — the interface may already carry `doip:<endpoint>`. Matched as a
			// SCHEME for its sibling's reason below.
			if iface_scheme_is(ch.iface, 'doip') {
				ch.adapter, ch.address = decompose_iface(ch.iface)
			} else if given {
				// see its sibling below for why this is a refusal rather than a preserved value
				return error('channel "${ch.name}": type is doip but interface "${ch.iface}" is not a doip endpoint (expected "doip" or "doip:<host>[:<port>]")')
			} else {
				ch.adapter = 'doip'
				ch.address = ''
				ch.iface = 'doip'
			}
		}
	} else if ch.adapter == 'someip' || proto == 'someip' {
		ch.typ = 'someip'
		if ch.adapter != 'someip' {
			// An interface that was GIVEN but is not this scheme is kept verbatim (see below);
			// only an ABSENT one becomes the bare scheme.
			given := if _ := c.value_opt('interface') { true } else { false }
			// THE SCHEME, not a prefix (iface_scheme_is, the rule the rest of this file uses).
			// `type: someip` beside a raw `someip0` or a malformed `someipx:30491` was read as a
			// scheme, handed to decompose_iface — which correctly calls it SocketCAN — and the
			// row came out `typ: someip` on a CAN adapter: someip_endpoint then fell back to
			// 0.0.0.0:30490 silently, and a structured save omitted the protocol (the row read as
			// SOME/IP) so the file reloaded as ordinary CAN. A bad spelling must fail, not bind
			// somewhere nobody named and change type on the way out.
			if iface_scheme_is(ch.iface, 'someip') {
				ch.adapter, ch.address = decompose_iface(ch.iface)
			} else if given {
				// REFUSED, not carried. Round 11 preserved the typo so the bind would name it,
				// and that value could not survive a save: the writer emits `adapter: someip` +
				// `address: <the typo>`, which reloads composed as `someip:someipx:30491` — a
				// valid-looking endpoint that may even resolve. A value that mutates into a
				// different configuration the next time the file is written is worse than a
				// refusal, and this shape cannot have been written by this app: a v1 `type:`
				// beside an interface that is not that type is a hand-edit with a mistake in it.
				return error('channel "${ch.name}": type is someip but interface "${ch.iface}" is not a someip endpoint (expected "someip" or "someip:<host>:<port>")')
			} else {
				ch.adapter = 'someip'
				ch.address = ''
				ch.iface = 'someip'
			}
		}
	} else {
		ch.typ = proto
		if proto == 'canfd' {
			ch.fd = true
		}
		// AND THE OTHER DIRECTION, for a v1 file that expresses FD only in its ADDRESS. The
		// migration above lifts `interface: vector:1@500000/2000000` into `fd` + `data_bitrate`,
		// but `protocol:`/`type:` is absent from such a file and defaults to `can` — so `typ` was
		// set to 'can' on a channel that opens as CAN-FD. The model then contradicted itself:
		// saving wrote `protocol: can` beside an FD data rate, and the editor lit the CAN toggle
		// on an FD channel. `fd` and `typ` are two spellings of one fact and must not disagree
		// whichever of them the file happened to carry (codex #182 r1).
		if ch.fd && ch.typ == 'can' {
			ch.typ = 'canfd'
		}
	}
	// CHECKED parse. yaml's i64() coerces a malformed scalar to 0, so `announce_count: three`
	// would have turned the ECU deliberately silent, and a bad interval would have fired the
	// whole sequence as a burst — a typo quietly changing behaviour instead of failing.
	if v := c.value_opt('announce_count') {
		ch.announce_count = int(checked_int(v.str(), 'announce_count', 0, 100)!)
	}
	if v := c.value_opt('announce_interval_ms') {
		ch.announce_interval = int(checked_int(v.str(), 'announce_interval_ms', 0, 60000)!)
	}
	ch.announce_to = c.value('announce_to').default_to('').string()
	ch.group = c.value('group').default_to('').string().trim_space()
	// spaces trimmed and nothing else, so a control character is left for the refusal to see
	ch.group_iface = c.value('group_iface').default_to('').string().trim(' ')
	if why := ch.group_iface_refusal() {
		return error('channel "${ch.name}": ${why}')
	}
	if v := c.value_opt('tester_address') {
		ch.tester_addr = parse_addr16(v.str()) or { return error('tester_address: ${err.msg()}') }
	}
	if v := c.value_opt('ecu_address') {
		ch.ecu_addr = parse_addr16(v.str()) or { return error('ecu_address: ${err.msg()}') }
	}
	ch.vin = c.value('vin').default_to('').string()
	if ch.vin != '' && ch.vin.len != 17 {
		return error('vin must be exactly 17 characters, got ${ch.vin.len} ("${ch.vin}")')
	}
	if e := c.value_opt('eid') {
		ch.eid = parse_eid(e.str()) or { return error('eid: ${err.msg()}') }
	}
	if dbs := c.value_opt('databases') {
		ch.databases = dbs.array().as_strings()
	}
	if mf := c.value_opt('manifest') {
		ch.manifest = mf.string()
	}
	if sim := c.value_opt('simulate') {
		ch.simulate = str_list(sim, '${ch.name}: simulate')!
	}
	if vs := c.value_opt('verify') {
		ch.verify = parse_protect_list(vs)
	}
	// Simulated ECUs. `simulation:` is the preferred key (separates the simulation
	// workload from the bus config visually); `nodes:` is the legacy alias. Both
	// append, so either — or both — work.
	if ns := c.value_opt('simulation') {
		for n in ns.array() {
			ch.nodes << parse_node(n)!
		}
	}
	if ns := c.value_opt('nodes') {
		for n in ns.array() {
			ch.nodes << parse_node(n)!
		}
	}
	if ss := c.value_opt('senders') {
		for s in ss.array() {
			ch.senders << parse_sender(s)!
		}
	}
	if v := c.value_opt('diagnostics') {
		if ch.kind() != .can {
			return error('diagnostics: a node named by an imported description is reached on a CAN row; ${ch.name} is not one')
		}
		for e in v.array() {
			d := parse_diag_node(e)!
			if ch.diagnostics.any(it.node == d.node) {
				return error('diagnostics: node ${d.node} is named twice on ${ch.name}')
			}
			ch.diagnostics << d
		}
	}
	if v := c.value_opt('nm') {
		if ch.kind() != .can {
			return error('nm: an NM cluster is a CAN bus property; ${ch.name} is an Ethernet channel')
		}
		ch.nm = parse_nm(v)!
	}
	if t := c.value_opt('timing') {
		ch.timing = Timing{
			brp:   t.value('brp').int()
			tseg1: t.value('tseg1').int()
			tseg2: t.value('tseg2').int()
			sjw:   t.value('sjw').default_to(i64(1)).int()
		}
	}
	if r := c.value_opt('replay') {
		// value_opt for the two optional keys, like `databases`/`simulate` above: `value()` on a
		// missing key yields a null node, and `.array()` on that produced a one-element list
		// containing the string "null" — an exclusion naming a node no database declares, which
		// the replay worker then correctly refused. An absent key must mean an empty list.
		mut rp := Replay{
			source: r.value('source').string()
			speed:  r.value('speed').default_to(f64(1)).f64()
			repeat: r.value('loop').default_to(false).bool()
		}
		if b := r.value_opt('bus') {
			rp = Replay{
				...rp
				bus: b.string()
			}
		}
		if ex := r.value_opt('exclude') {
			rp = Replay{
				...rp
				exclude: ex.array().as_strings()
			}
		}
		if w := r.value_opt('withhold') {
			if w is map[string]yaml.Any {
				return error('channel "${ch.name}": replay withhold: a list of ids, not a mapping')
			}
			items := if w is yaml.Null { []string{} } else { w.array().as_strings() }
			rp = Replay{
				...rp
				withhold: player.parse_id_ranges(items) or {
					return error('channel "${ch.name}": replay withhold: ${err.msg()}')
				}
			}
		}
		ch.replay = rp
	}
	return ch
}

// parse_node parses one simulated-ECU entry: name + signals[] + responses[].
// parse_protect_list parses a list of protection entries — shared by a node's `protect:` (what
// the simulation STAMPS) and a channel's `verify:` (what it CHECKS on receive), because the two
// describe the same thing from opposite ends of the wire.
fn parse_protect_list(ps yaml.Any) []ProtectCfg {
	mut out := []ProtectCfg{}
	for p in ps.array() {
		// presence, not value: `data_id: 0` is a legitimate id whose four zero bytes must still
		// reach the checksum, so it cannot be distinguished from absent by testing 0
		mut id := ?u32(none)
		mut idbad := false
		if v := p.value_opt('data_id') {
			raw := v.i64()
			idbad = raw < 0 || raw > i64(0xFFFFFFFF) || !hex_id_is_clean(v.str())
			id = clamp_i64_u32(raw) // present, even when 0 — that is a real id
		}
		mut mid := ?u32(none)
		mut mbad := false
		if v := p.value_opt('id') {
			mid = clamp_u32(parse_id_wide(v.str()))
			mbad = !hex_id_is_clean(v.str())
		}
		mut mext := ?bool(none)
		mut extbad := false
		if v := p.value_opt('extended') {
			// `.bool()` coerces anything it does not understand to FALSE, so a typo silently
			// became a standard-frame selector — and where a same-named standard message
			// exists, verification quietly checked the wrong frame while saving replaced the
			// typo with `extended: false`.
			t := v.str().trim_space().to_lower()
			if t in ['true', 'yes', '1'] {
				mext = true
			} else if t in ['false', 'no', '0'] {
				mext = false
			} else {
				extbad = true
			}
		}
		// the window: two whole numbers or none, read as written so a typo is not a window
		mut off := ?int(none)
		mut wlen := ?int(none)
		mut wbad := false
		mut off_text := ?string(none)
		mut len_text := ?string(none)
		if v := p.value_opt('offset') {
			off_text = v.str()
			if n := window_int(v.str()) {
				off = n
			} else {
				wbad = true
			}
		}
		if v := p.value_opt('length') {
			len_text = v.str()
			if n := window_int(v.str()) {
				if n > 0 {
					wlen = n
				} else {
					wbad = true
				}
			} else {
				wbad = true
			}
		}
		if (off == none) != (wlen == none) && !wbad {
			wbad = true
			off = none
			wlen = none
		}
		out << ProtectCfg{
			offset:             off
			length:             wlen
			window_malformed:   wbad
			offset_text:        if wbad { off_text } else { none }
			length_text:        if wbad { len_text } else { none }
			message:            p.value('message').default_to('').string()
			id:                 mid
			extended:           mext
			extended_malformed: extbad
			id_malformed:       mbad
			counter:            p.value('counter').default_to('').string()
			crc:                p.value('crc').default_to('').string()
			// read through the DBC's rule, so `P01` / `PROFILE_01` mean Profile 1 here too
			profile:            candb.profile_from_dbc(p.value('profile').default_to('crc8_j1850').string())
			data_id_mode:       p.value('data_id_mode').default_to('').string()
			data_id:            id
			data_id_malformed:  idbad
		}
	}
	return out
}

// window_int is a window's offset or length as written: decimal or 0x hex digits, at most 64 bytes'
// worth.
fn window_int(raw string) ?int {
	t := raw.trim_space()
	if t == '' {
		return none
	}
	if t.starts_with('0x') || t.starts_with('0X') {
		h := t[2..]
		if h == '' || h.len > 4 || !h.bytes().all(it.is_hex_digit()) {
			return none
		}
		return int(('0x' + h).parse_int(0, 32) or { return none })
	}
	if t.len > 4 || !t.bytes().all(it.is_digit()) {
		return none
	}
	return t.int()
}

fn parse_node(n yaml.Any) !NodeCfg {
	mut nm := n.value('name').default_to('').string()
	if nm == '' {
		nm = n.value('node').default_to('').string() // accept `node:` too
	}
	mut node := NodeCfg{
		name: nm
	}
	if sigs := n.value_opt('signals') {
		for s in sigs.array() {
			node.signals << parse_gencfg(s, 'const')
		}
	}
	if u := n.value_opt('uds') {
		// PRESENT-but-invalid only. An absent rx/tx reads back as an empty string, which
		// hex_id_is_clean rightly calls unclean — so omitting them was recorded as a malformed
		// identifier. On CAN that was masked (validate_uds reports the missing pair anyway); on
		// a DoIP node, where there are no CAN ids to give, it rejected every valid config.
		mut idfields := map[string]string{}
		if v := u.value_opt('rx') {
			idfields['rx'] = v.str()
		}
		if v := u.value_opt('tx') {
			idfields['tx'] = v.str()
		}
		if v := u.value_opt('functional') {
			idfields['functional'] = v.str()
		}
		mut ucfg := UdsCfg{
			rx:         parse_id_wide(u.value('rx').str())
			tx:         parse_id_wide(u.value('tx').str())
			functional: if f := u.value_opt('functional') { parse_id_wide(f.str()) } else { u64(0) }
			malformed: bad_ids(idfields)
			session:   clamp_i64_u32(u.value('session').default_to(i64(1)).i64())
			tx_dl:     clamp_i64_u32(u.value('tx_dl').default_to(i64(0)).i64())
		}
		if ds := u.value_opt('dids') {
			for d in uds_entries(ds, 'dids', mut ucfg) {
				id_text := d.value('id').str()
				mut dc := DidCfg{
					id:   clamp_u32(parse_id_wide(id_text))
					text: d.value('text').default_to('').string()
				}
				if !hex_id_is_clean(id_text) {
					ucfg.malformed << 'did ${id_text}'
					dc.id_text = id_text
				}
				if bv := d.value_opt('bytes') {
					if bv is yaml.Null {
						ucfg.dids << dc // `bytes:` with nothing is no bytes
						continue
					}
					// as a routine's answer: YAML has made an unquoted 0100 a number, whose text is
					// not the digits written
					dc.bytes = answer_bytes(bv) or {
						ucfg.malformed << 'did ${id_text} bytes ${bv.str()} (quoted hex bytes, as "01 00")'
						dc.bad_bytes = yaml_as_written(bv)
						[]u8{}
					}
				}
				ucfg.dids << dc
			}
		}
		if ts := u.value_opt('dtcs') {
			for t in uds_entries(ts, 'dtcs', mut ucfg) {
				code_text := t.value('code').str()
				mut tc := DtcCfg{
					code:   clamp_u32(parse_id_wide(code_text))
					status: clamp_i64_u32(t.value('status').default_to(i64(0x09)).i64())
				}
				if !hex_id_is_clean(code_text) {
					ucfg.malformed << 'dtc ${code_text}'
					tc.code_text = code_text
				}
				ucfg.dtcs << tc
			}
		}
		if xs := u.value_opt('io') {
			for x in uds_entries(xs, 'io', mut ucfg) {
				id_text := x.value('id').str()
				mut ic := IoCfg{
					id:   clamp_u32(parse_id_wide(id_text))
					size: clamp_i64_u32(x.value('size').default_to(i64(0)).i64())
				}
				if !hex_id_is_clean(id_text) {
					ucfg.malformed << 'io ${id_text}'
					ic.id_text = id_text
				}
				ucfg.io << ic
			}
		}
		if ms := u.value_opt('memory') {
			for m in uds_entries(ms, 'memory', mut ucfg) {
				text := m.value('address').str()
				address := parse_id_exact(text) or {
					ucfg.malformed << 'memory ${text}'
					ucfg.memory << MemCfg{
						address_text: text
						size:         clamp_i64_u32(m.value('size').default_to(i64(0)).i64())
					}
					continue
				}
				ucfg.memory << MemCfg{
					address: address
					size:    clamp_i64_u32(m.value('size').default_to(i64(0)).i64())
				}
			}
		}
		if rs := u.value_opt('routines') {
			for x in uds_entries(rs, 'routines', mut ucfg) {
				id_text := x.value('id').str()
				mut rc := RoutineCfg{
					id: clamp_u32(parse_id_wide(id_text))
				}
				if !hex_id_is_clean(id_text) {
					ucfg.malformed << 'routine ${id_text}'
					rc.id_text = id_text
				}
				for key in ['start', 'stop', 'results'] {
					v := x.value_opt(key) or { continue }
					// a quoted string of whole hex bytes only: YAML has made an unquoted 0100 a
					// number, whose text is not the digits written
					bs := answer_bytes(v) or {
						ucfg.malformed << 'routine ${id_text} ${key} answer ${v.str()} (quoted hex bytes, as "01 00")'
						rc.bad[key] = yaml_as_written(v)
						continue
					}
					match key {
						'start' { rc.start = bs }
						'stop' { rc.stop = bs }
						else { rc.results = bs }
					}
				}
				ucfg.routines << rc
			}
		}
		node.uds = ucfg
	}
	if ps := n.value_opt('protect') {
		node.protect << parse_protect_list(ps)
	}
	if v := n.value_opt('nm') {
		node.nm = parse_node_nm(nm, v)!
	}
	if rs := n.value_opt('responses') {
		for r in rs.array() {
			node.responses << ResponseCfg{
				request:  parse_id(r.value('request').str())
				response: parse_id(r.value('response').str())
				byte:     r.value('byte').int()
				add:      u8(r.value('add').default_to(i64(1)).int())
			}
		}
	}
	return node
}

// parse_sender parses one interactive-generator entry: name + key + the frame
// definition (message name or explicit id/data) + signal values + trigger.
fn parse_sender(s yaml.Any) !Sender {
	mut snd := Sender{
		name:     s.value('name').default_to('').string()
		key:      s.value('key').default_to('').string()
		message:  s.value('message').default_to('').string()
		ext:      s.value('extended').default_to(false).bool()
		bus:      s.value('bus').default_to('').string()
		trigger:  word_of(s.value('trigger').default_to('manual'))
		cycle_ms: s.value('cycle_ms').int()
	}
	if idv := s.value_opt('id') {
		snd.id = parse_id(idv.str())
	}
	if dv := s.value_opt('data') {
		snd.data = parse_hex_bytes(dv.str())
	}
	if fv := s.value_opt('format') {
		snd.format = transport.parse_frame_format(fv.str()) or {
			return error('generator ${snd.name}: format: ${err.msg()}')
		}
	}
	if fv := s.value_opt('fill') {
		snd.fill = parse_fill(fv, 'generator ${snd.name}')!
	}
	if sigs := s.value_opt('signals') {
		for sg in sigs.array() {
			// '' default: a generator signal with no `type:` is a plain constant `value`, which
			// is what every project written before waveforms reached generators says.
			mut w := parse_gencfg(sg, '')
			// A hand-written `type: const` on a GENERATOR signal means exactly what its static
			// `value` already means (they even read the same key), so it is folded into that
			// rather than kept as a second, separately-editable number the UI cannot show.
			if w.typ == 'const' {
				w = GenCfg{
					typ: ''
				}
			}
			snd.signals << SenderSig{
				name:  sg.value('name').string()
				value: sg.value('value').f64()
				wave:  w
			}
		}
	}
	return snd
}

// wave_kinds is the value-source vocabulary: what a `type:` may say. Shared by the simulator's
// signals and a generator's, because it is one vocabulary (see SenderSig.wave).
pub const wave_kinds = ['const', 'sine', 'sawtooth', 'counter', 'stepmod']

// wave_param_names is every parameter a value source may have, in GenCfg's order.
pub const wave_param_names = ['value', 'offset', 'amplitude', 'freq', 'phase', 'min', 'max',
	'period', 'start', 'step', 'modulo', 'count', 'base']

// wave_params is the parameters a source of type `typ` reads, in the order a project writes
// them; none for a type outside wave_kinds.
pub fn wave_params(typ string) []string {
	return match typ {
		'const' { ['value'] }
		'sine' { ['offset', 'amplitude', 'freq', 'phase'] }
		'sawtooth' { ['min', 'max', 'period'] }
		'counter' { ['start', 'step', 'modulo'] }
		'stepmod' { ['period', 'count', 'base'] }
		else { []string{} }
	}
}

// param is the source's parameter `name` (one of wave_param_names), 0 for any other name.
pub fn (g GenCfg) param(name string) f64 {
	return match name {
		'value' { g.value }
		'offset' { g.offset }
		'amplitude' { g.amplitude }
		'freq' { g.freq }
		'phase' { g.phase }
		'min' { g.min }
		'max' { g.max }
		'period' { g.period }
		'start' { g.start }
		'step' { g.step }
		'modulo' { g.modulo }
		'count' { g.count }
		'base' { g.base }
		else { 0 }
	}
}

// gen_source_invalid reports why a value source cannot be evaluated, or '' when it is fine. Two
// things make one unusable, and both otherwise reach sim.Gen.value() and come out as garbage on
// the wire: a type outside the vocabulary (gen_from_cfg falls through to a CONSTANT, so a
// misspelled `counterr` silently transmits a fixed value), and a zero divisor (sawtooth/stepmod
// divide by `period`, stepmod by `count`, so a zero yields a non-finite number that is then
// packed into raw signal bits).
pub fn gen_source_invalid(g GenCfg) string {
	if g.typ == '' {
		return '' // no source at all: the static value is used
	}
	if g.typ !in wave_kinds {
		return 'unknown type "${g.typ}" (use ${wave_kinds.join(", ")})'
	}
	if (g.typ == 'sawtooth' || g.typ == 'stepmod') && g.period == 0 {
		return '${g.typ} needs a non-zero period'
	}
	if g.typ == 'stepmod' && g.count == 0 {
		return 'stepmod needs a non-zero count'
	}
	return ''
}

// generator_source_warnings reports generator signals whose value source cannot be evaluated —
// said at load/Start rather than silently transmitting a constant or a non-finite value.
pub fn generator_source_warnings(chs []Channel) []string {
	mut out := []string{}
	for c in chs {
		for s in c.senders {
			for sg in s.signals {
				why := gen_source_invalid(sg.wave)
				if why != '' {
					out << '${c.name}: generator "${s.name}" signal "${sg.name}": ${why} — sending its static value instead'
				}
			}
		}
	}
	return out
}

// parse_gencfg reads one generator entry — the value source shared by a simulated ECU's signals
// and a generator's signals (see SenderSig.wave). `dflt_typ` is what an entry with no `type:` key
// means: 'const' for a simulated ECU (a bare value is a constant), '' for a generator signal
// (no source at all — its static `value` is used).
fn parse_gencfg(s yaml.Any, dflt_typ string) GenCfg {
	return GenCfg{
		signal:    s.value('name').string()
		typ:       s.value('type').default_to(dflt_typ).string()
		value:     s.value('value').f64()
		offset:    s.value('offset').f64()
		amplitude: s.value('amplitude').f64()
		freq:      s.value('freq').f64()
		phase:     s.value('phase').f64()
		min:       s.value('min').f64()
		max:       s.value('max').f64()
		period:    s.value('period').f64()
		start:     s.value('start').f64()
		step:      s.value('step').default_to(f64(1)).f64()
		modulo:    s.value('modulo').f64()
		count:     s.value('count').f64()
		base:      s.value('base').f64()
	}
}

// answer_bytes reads a YAML string of whole hex bytes, separated by spaces, tabs, colons or dashes
// or not at all ("01 00 2A", "01:00:2A", "01002A", "" for none), white space at either end (a block
// scalar's newline) left out; none for anything else — an odd digit, another character, or a value
// YAML read as something other than a string.
fn answer_bytes(v yaml.Any) ?[]u8 {
	if v !is string {
		return none
	}
	t := v.str().trim_space().bytes().filter(it !in [u8(` `), `\t`, `:`, `-`]).bytestr()
	if t.len % 2 != 0 || !t.bytes().all(it.is_hex_digit()) {
		return none
	}
	return parse_hex_bytes(t)
}

// keeps: whether a Save writes the uds: block's list `key` back as it was written, for a value or an
// entry that could not be read — which needs the schema version the list does
fn (u UdsCfg) keeps(key string) bool {
	return key in u.bad_lists || key in u.bad_entries
}

// uds_entries: the entries of a uds: block's list `key`, none where it is not a list, said in
// `malformed` and kept as written (a mapping's values read as entries would carry keys nothing
// checks), as is each entry that is not a mapping
fn uds_entries(v yaml.Any, key string, mut u UdsCfg) []yaml.Any {
	if v is []yaml.Any {
		mut out := []yaml.Any{cap: v.len}
		for e in v {
			if e is map[string]yaml.Any {
				out << e
				continue
			}
			// an entry that is not a mapping has no keys to read: malformed, kept as written
			text := yaml_as_written(e)
			u.malformed << '${key} entry ${text} (not a mapping)'
			u.bad_entries[key] << text
		}
		return out
	}
	if v !is yaml.Null {
		u.malformed << '${key} (not a list)'
		u.bad_lists[key] = yaml_as_written(v)
	}
	return []
}

// yaml_as_written is a value as YAML text of its own kind: a string quoted, a number or bool bare,
// a list or map in flow form — so a Save keeps a value that was not a string from reading back as
// one.
fn yaml_as_written(v yaml.Any) string {
	return match v {
		string { yaml_flow_scalar(v) }
		[]yaml.Any, map[string]yaml.Any { v.to_json() }
		else { v.str() }
	}
}

// parse_hex_bytes reads a raw CAN payload written as hex bytes, with or without
// separators: "DE AD BE EF", "DEADBEEF" and "de:ad" all give [0xDE,0xAD,…].
// Non-hex characters are skipped; an odd trailing nibble is dropped.
fn parse_hex_bytes(s string) []u8 {
	mut nibbles := []u8{}
	for ch in s.trim_space().trim('"') {
		d := if ch >= `0` && ch <= `9` {
			u8(ch - `0`)
		} else if ch >= `a` && ch <= `f` {
			u8(ch - `a`) + 10
		} else if ch >= `A` && ch <= `F` {
			u8(ch - `A`) + 10
		} else {
			continue
		}
		nibbles << d
	}
	mut out := []u8{}
	for i := 0; i + 1 < nibbles.len; i += 2 {
		out << (nibbles[i] << 4) | nibbles[i + 1]
	}
	return out
}

// parse_addr16 parses a 16-bit DoIP logical address ("0x"-hex or decimal),
// erroring if it isn't a valid integer or exceeds 0xFFFF. The range is checked
// during accumulation (in u64) so an overflowing value (e.g. 0x100000000) can't
// wrap through a narrower type and slip past the guard as 0.
fn parse_addr16(s string) !u16 {
	t := s.trim_space().trim('"')
	mut v := u64(0)
	hex := t.starts_with('0x') || t.starts_with('0X')
	body := if hex { t[2..] } else { t }
	if body == '' {
		return error('"${s}" is not a valid address')
	}
	base := if hex { u64(16) } else { u64(10) }
	for ch in body {
		d := if ch >= `0` && ch <= `9` {
			u64(ch - `0`)
		} else if hex && ch >= `a` && ch <= `f` {
			u64(ch - `a`) + 10
		} else if hex && ch >= `A` && ch <= `F` {
			u64(ch - `A`) + 10
		} else {
			return error('"${s}" is not a valid address')
		}
		v = v * base + d
		if v > 0xFFFF {
			return error('${s} out of range (DoIP logical addresses are 16-bit, max 0xFFFF)')
		}
	}
	return u16(v)
}

// parse_eid parses a DoIP entity id as EXACTLY six strict hex bytes. Separators
// (space / colon / dash) are allowed between bytes; any other character (incl. an
// `0x` prefix) or a length other than 6 bytes is an error — so a mistyped EID
// surfaces at project load instead of being silently mangled by parse_hex_bytes.
fn parse_eid(s string) ![]u8 {
	mut nibbles := []u8{}
	for c in s.trim_space() {
		if c == ` ` || c == `:` || c == `-` {
			continue
		}
		d := if c >= `0` && c <= `9` {
			u8(c - `0`)
		} else if c >= `a` && c <= `f` {
			u8(c - `a`) + 10
		} else if c >= `A` && c <= `F` {
			u8(c - `A`) + 10
		} else {
			return error('invalid hex in "${s}"')
		}
		nibbles << d
	}
	if nibbles.len != 12 {
		return error('must be exactly 6 bytes (12 hex digits), got ${nibbles.len} nibbles in "${s}"')
	}
	mut out := []u8{cap: 6}
	for i := 0; i < 12; i += 2 {
		out << (nibbles[i] << 4) | nibbles[i + 1]
	}
	return out
}

// DiagNodeCfg is one `diagnostics:` entry of a CAN row: a diagnostic server on it, described by an
// ODX source (a .pdx, an ODX file or a folder of them, relative to the project) and one base or
// ECU variant of it, reached at the request id `tx` and the response id `rx` (29-bit past 0x7FF).
pub struct DiagNodeCfg {
pub:
	node    string
	odx     string
	variant string
	tx      u32
	rx      u32
}

// parse_diag_node reads `{ node, odx, variant, tx, rx }`, every key required and each id a CAN id.
fn parse_diag_node(v yaml.Any) !DiagNodeCfg {
	mut words := map[string]string{}
	for key in ['node', 'odx', 'variant', 'tx', 'rx'] {
		t := v.value(key).default_to('').str().trim_space()
		if t == '' {
			return error('diagnostics: an entry needs node, odx, variant, tx and rx; ${key} is missing')
		}
		words[key] = t
	}
	mut ids := []u32{}
	for key in ['tx', 'rx'] {
		raw := words[key]
		if !nm_id_is_clean(raw) || parse_id_wide(raw) > 0x1FFFFFFF {
			return error('diagnostics: ${words['node']}: ${key} "${raw}" is not a CAN id')
		}
		ids << u32(parse_id_wide(raw))
	}
	if ids[0] == ids[1] {
		return error('diagnostics: ${words['node']}: tx and rx are both 0x${ids[0]:X}')
	}
	return DiagNodeCfg{
		node:    words['node']
		odx:     words['odx']
		variant: words['variant']
		tx:      ids[0]
		rx:      ids[1]
	}
}

// NmCfg is a channel's own NM cluster: the inclusive id range its nodes announce in, the
// timeout past which a silent node, or bus, has stopped asking for the network, and the cycle
// the row's simulated nodes announce on. Without a range (`nm: { cycle_ms: 200 }`) it states the
// cycle alone, for a cluster a system model or an ARXML gives.
pub struct NmCfg {
pub:
	lo         u32
	hi         u32
	ext        bool // 29-bit frames; a range above 0x7FF is 29-bit whether or not it says so
	timeout_ms int = 300
	cycle_ms   int  // the simulated nodes' NM message cycle; 0: not stated
	ranged     bool = true // lo and hi are stated
}

// NodeNm is a simulated node's own NM entry (`nm: { id: 0x511, nid: 0x11 }`): its NM frame's id
// and its source node id, for what the cluster's declaration of it does not state.
pub struct NodeNm {
pub:
	id  i64 = -1 // -1: not stated
	ext bool // `id` is 29-bit; an id above 0x7FF is 29-bit whether or not it says so
	nid int = -1 // -1: not stated
}

// parse_nm reads `nm: { lo, hi, ext, timeout_ms }`, checked: a range of CAN ids (29-bit at most, lo
// at or below hi), a timeout of 1 ms to a minute.
// nm_id_is_clean: a whole id literal, `0x`-prefixed hex or plain decimal digits and nothing else.
fn nm_id_is_clean(s string) bool {
	t := s.trim_space().trim('"')
	if t.starts_with('0x') || t.starts_with('0X') {
		return hex_id_is_clean(t)
	}
	return t.len > 0 && t.bytes().all(it >= `0` && it <= `9`)
}

fn parse_nm(v yaml.Any) !NmCfg {
	lo_raw := v.value('lo').default_to('').str()
	hi_raw := v.value('hi').default_to('').str()
	mut cycle := i64(0)
	if c := v.value_opt('cycle_ms') {
		cycle = checked_int(c.str(), 'nm: cycle_ms', 1, 60000)!
	}
	if lo_raw == '' && hi_raw == '' && cycle > 0 {
		if _ := v.value_opt('timeout_ms') {
			return error('nm: timeout_ms is the timeout of a range; give lo and hi with it')
		}
		return NmCfg{
			cycle_ms: int(cycle)
			ranged:   false
		}
	}
	if lo_raw == '' || hi_raw == '' {
		return error('nm: needs lo and hi, the NM id range')
	}
	if !nm_id_is_clean(lo_raw) || !nm_id_is_clean(hi_raw) {
		return error('nm: lo "${lo_raw}" / hi "${hi_raw}" must be CAN ids')
	}
	lo := parse_id_wide(lo_raw)
	hi := parse_id_wide(hi_raw)
	if lo > 0x1FFFFFFF || hi > 0x1FFFFFFF {
		return error('nm: lo/hi past 0x1FFFFFFF, the widest CAN id')
	}
	if lo > hi {
		return error('nm: lo 0x${lo:X} is above hi 0x${hi:X}')
	}
	mut timeout := i64(300)
	if t := v.value_opt('timeout_ms') {
		timeout = checked_int(t.str(), 'nm: timeout_ms', 1, 60000)!
	}
	ext := v.value('ext').default_to(false).bool() || hi > 0x7FF
	return NmCfg{
		lo:         u32(lo)
		hi:         u32(hi)
		ext:        ext
		timeout_ms: int(timeout)
		cycle_ms:   int(cycle)
	}
}

// parse_node_nm reads a simulated node's `nm: { id, nid, ext }`, checked: a CAN id (29-bit at
// most), a source node id of one byte, at least one of the two.
fn parse_node_nm(node string, v yaml.Any) !NodeNm {
	mut id := i64(-1)
	mut nid := i64(-1)
	if r := v.value_opt('id') {
		if !nm_id_is_clean(r.str()) {
			return error('${node}: nm: id "${r.str()}" must be a CAN id')
		}
		w := parse_id_wide(r.str())
		if w > 0x1FFFFFFF {
			return error('${node}: nm: id 0x${w:X} is past 0x1FFFFFFF, the widest CAN id')
		}
		id = i64(w)
	}
	if r := v.value_opt('nid') {
		if !nm_id_is_clean(r.str()) {
			return error('${node}: nm: nid "${r.str()}" must be a number')
		}
		w := parse_id_wide(r.str())
		if w > 0xFF {
			return error('${node}: nm: nid 0x${w:X} is past 0xFF, a source node id is one byte')
		}
		nid = i64(w)
	}
	if id < 0 && nid < 0 {
		return error('${node}: nm: needs id, nid or both')
	}
	return NodeNm{
		id:  id
		ext: v.value('ext').default_to(false).bool() || id > 0x7FF
		nid: int(nid)
	}
}

// parse_id reads a CAN id written as decimal or `0x`-prefixed hex.
// checked_int parses a plain decimal in [lo, hi], refusing anything else by name. Not i64(),
// which turns a typo into 0 and changes what the ECU does without saying so.
fn checked_int(raw string, field string, lo i64, hi i64) !i64 {
	t := raw.trim_space().trim('"')
	if t == '' {
		return error('${field}: empty')
	}
	for ch in t {
		if ch < `0` || ch > `9` {
			return error('${field}: "${t}" is not a whole number')
		}
	}
	n := t.i64()
	if n < lo || n > hi {
		return error('${field} must be ${lo}..${hi}, got ${n}')
	}
	return n
}

// bad_ids returns the labels of any field whose value is not a clean numeric id.
fn bad_ids(fields map[string]string) []string {
	mut out := []string{}
	for k, v in fields {
		if !hex_id_is_clean(v) {
			out << '${k} ${v}'
		}
	}
	out.sort()
	return out
}

// clamp_i64_u32 narrows a parsed integer without WRAPPING, so an out-of-range value stays out
// of range for validation instead of becoming a different valid one. Every narrowing in the
// uds/protect parse path goes through this or clamp_u32 — session, DTC status and data_id were
// each found separately, which is three times too many for one mistake.
fn clamp_i64_u32(v i64) u32 {
	if v < 0 || v > i64(0xFFFFFFFF) {
		// Both directions saturate to a value the range checks REJECT. Clamping a negative to
		// 0 made it valid: `session: -1` started session 0, and `status: -1` became status 0,
		// which vanishes from every nonzero mask query — then saving wrote the repaired zero
		// and the original mistake was gone.
		return u32(0xFFFFFFFF)
	}
	return u32(v)
}

// clamp_u32 narrows without WRAPPING: an over-wide value stays out of range so validation can
// still see and reject it, instead of becoming a different valid identifier.
fn clamp_u32(v u64) u32 {
	return if v > u64(0xFFFFFFFF) { u32(0xFFFFFFFF) } else { u32(v) }
}

// hex_id_is_clean reports whether every character after the 0x prefix is a hex digit, or, with no
// prefix, every character a decimal digit (`12junk` and `12.5` are not 12).
// parse_id_wide SKIPS anything else, so "0x7G1" quietly became 0x71 — a valid, unintended id.
pub fn hex_id_is_clean(s string) bool {
	t := s.trim_space().trim('"')
	body := if t.starts_with('0x') || t.starts_with('0X') {
		t[2..]
	} else {
		return t.len > 0 && t.bytes().all(it >= `0` && it <= `9`)
	}
	if body.len == 0 {
		return false
	}
	for ch in body {
		ok := (ch >= `0` && ch <= `9`) || (ch >= `a` && ch <= `f`) || (ch >= `A` && ch <= `F`)
		if !ok {
			return false
		}
	}
	return true
}

// parse_id_wide accumulates in u64 so an over-long identifier is still VISIBLE to validation.
// parse_id itself wraps at 32 bits, which made 0x1000007E0 arrive as a perfectly ordinary
// 0x7E0: the range check passed and the server started on an address nobody configured.
pub fn parse_id_wide(s string) u64 {
	t := s.trim_space().trim('"')
	if t.starts_with('0x') || t.starts_with('0X') {
		mut v := u64(0)
		for ch in t[2..] {
			d := if ch >= `0` && ch <= `9` {
				int(ch - `0`)
			} else if ch >= `a` && ch <= `f` {
				int(ch - `a`) + 10
			} else if ch >= `A` && ch <= `F` {
				int(ch - `A`) + 10
			} else {
				continue
			}
			if v > (u64(0xFFFFFFFFFFFFFFFF) - u64(d)) / 16 {
				return u64(0xFFFFFFFFFFFFFFFF) // saturate rather than wrap: still out of range
			}
			v = v * 16 + u64(d)
		}
		return v
	}
	return t.u64()
}

// parse_id_exact reads an identifier or address that must be all of 64 bits: hex after 0x, else
// decimal, none for a character that is not a digit or a value past 2^64-1 — where
// parse_id_wide skips the one and saturates the other, which for a 64-bit field is a valid value.
pub fn parse_id_exact(s string) ?u64 {
	t := s.trim_space().trim('"')
	if !hex_id_is_clean(t) {
		return none
	}
	if t.starts_with('0x') || t.starts_with('0X') {
		return strconv.parse_uint(t[2..], 16, 64) or { return none }
	}
	return strconv.parse_uint(t, 10, 64) or { return none }
}

fn parse_id(s string) u32 {
	t := s.trim_space().trim('"')
	if t.starts_with('0x') || t.starts_with('0X') {
		mut v := u32(0)
		for ch in t[2..] {
			d := if ch >= `0` && ch <= `9` {
				int(ch - `0`)
			} else if ch >= `a` && ch <= `f` {
				int(ch - `a`) + 10
			} else if ch >= `A` && ch <= `F` {
				int(ch - `A`) + 10
			} else {
				continue
			}
			v = v * 16 + u32(d)
		}
		return v
	}
	return u32(t.u64())
}

// adapters is the set of transport backends the editor offers (the `adapter:` value).
// Order = the picker order. `virtual`/`vcan`/`socketcan`/`udp` are cross-platform or
// Linux; `pcan`/`kvaser` are Windows CAN hardware; `doip` is an Ethernet diag endpoint.
pub const adapters = ['virtual', 'vcan', 'socketcan', 'udp', 'pcan', 'kvaser', 'vector', 'cansub',
	'bridge', 'doip', 'someip']

// WHICH ADAPTERS A PLATFORM MAY OFFER. `adapters` above is every name a project FILE may carry —
// these two are what an editor may put in front of somebody, and they live here, next to the
// registry, rather than in the GUI.
//
// The GUI's own copy is how CANsub shipped unselectable: registered in `adapters`, in
// compose_iface, in decompose_iface and in all three capability predicates, and absent from the
// single hardcoded list a user actually clicks — so the only way to reach the new backend was to
// edit the project file by hand (codex round 1 on #204). The registry test holds the union of
// these two to `adapters`, which is the assertion that would have caught it: a backend cannot be
// added to the engine and left unreachable from the editor.
//
// Split by platform because most backends are: SocketCAN and vcan are Linux kernel interfaces,
// PCAN/Kvaser/Vector are Windows vendor DLLs. CANsub is on BOTH — it is a network device the
// host reaches over USB-Ethernet, so there is no driver to be missing. A CAN bridge
// (`bridge:<name>/<channel>`) is Windows only for now: it is how the Windows build reaches the
// vcans in WSL, and the only bridge anything starts is one in a WSL distribution.
pub const windows_adapters = ['virtual', 'udp', 'pcan', 'kvaser', 'vector', 'cansub', 'bridge',
	'doip', 'someip']

pub const linux_adapters = ['virtual', 'vcan', 'socketcan', 'udp', 'cansub', 'doip', 'someip']

// adapter_silences_transceiver reports whether this app can put the adapter's CONTROLLER into
// listen-only — the half of the promise software cannot keep for itself, because an ACK is
// generated by the controller on every frame it accepts and no amount of not calling send
// suppresses it (transport/listen.v carries that argument in full).
//
// ALL FOUR VENDOR ADAPTERS NOW CAN: Vector through `,silent` on the port, CANsub through
// `listen_only` in the PHY object, and — since this change — PCAN through CAN_SetValue with
// PCAN_LISTEN_ONLY and Kvaser through canSetBusOutputControl(canDRIVER_SILENT). It was Vector and
// CANsub only, which is why this used to be a shorter list than `vendor_adapters`; it is now the
// same list, and it is kept as its own function anyway because the QUESTION is a different one
// from the default below and the two sets have already been apart once.
//
// The software and kernel adapters are not here and never will be: `inproc:`/`udp:` have no
// transceiver at all, and a SocketCAN interface is brought up by `ip link` by whoever chose its
// mode — which this app READS instead (adapter_reads_controller_mode).
pub fn adapter_silences_transceiver(adapter string) bool {
	return match adapter.trim_space().to_lower() {
		'vector', 'cansub', 'pcan', 'kvaser' { true }
		else { false }
	}
}

// adapter_reads_controller_mode reports whether this app reads the adapter's controller mode and
// says when it disagrees with the row's listen-only mark, without changing it (#454,
// transport/canlink.v): a SocketCAN interface, and one behind a CAN bridge, whose mode is set on
// its host with `ip link`.
pub fn adapter_reads_controller_mode(adapter string) bool {
	return match adapter.trim_space().to_lower() {
		'socketcan', 'bridge' { true }
		else { false }
	}
}

// adapter_starts_silent reports whether a NEW row on this adapter should begin listen-only.
//
// FALSE, FOR EVERY ADAPTER — a decision, not an oversight. From #204 until 2026-08-29 every
// hardware row (the `adapter_silences_transceiver` set) started listen-only, on the argument that
// a row arrives with a 500 kbit/s guess nobody has confirmed and a node joining a live vehicle
// able to acknowledge at the wrong rate disturbs what it came to observe. True, and the
// maintainer's answer is that this is a bus TESTER: the normal case is a bench where this app is
// meant to talk, and a tester whose every new row refuses to transmit until somebody finds the
// tick is the wrong default for it. The tick is still there, in the Configure row and on the
// Buses panel, for the case the old default was written for; and `,silent` in a Vector address
// still ticks it (the loader), because that is the operator saying so.
//
// KEPT AS A FUNCTION, with its registry test, so the next person to want the old default changes
// one line and one assertion instead of rediscovering the two `== 'vector'` comparisons #204
// removed from the GUI.
pub fn adapter_starts_silent(adapter string) bool {
	return false
}

// adapter_change_starts_silent reports whether changing a row's adapter from `was` to `now`
// should re-arm listen-only.
//
// THE DECISION, not just the property, because the property alone was not enough to get it right.
// Written in the GUI as "starts silent now and did not before", a transmit-enabled Vector row
// switched to CANsub kept `listen_only = false`: both answer true, so the condition never fired
// and the new controller opened able to ACK — the default defeated by the one case where BOTH
// adapters need it (codex round 6 on #204). What matters is that the HARDWARE changed, at a rate
// nobody has confirmed for the new one.
pub fn adapter_change_starts_silent(was string, now string) bool {
	return adapter_starts_silent(now) && was.trim_space().to_lower() != now.trim_space().to_lower()
}

// platform_adapters is what THIS build may offer.
pub fn platform_adapters() []string {
	$if windows {
		return windows_adapters
	} $else {
		return linux_adapters
	}
}

// compose_iface builds the internal scheme string `transport.open()` consumes from an
// adapter + its backend-specific address. It is the inverse of decompose_iface.
//   virtual  CAN1            -> inproc:CAN1   (bare `inproc` if address empty)
//   vcan     vcan0           -> vcan0         (raw; SocketCAN backend)
//   socketcan can0           -> can0          (raw; SocketCAN backend)
//   udp      239.0.0.1:5000  -> udp:239.0.0.1:5000  (bare `udp` if empty)
//   pcan     PCAN_USBBUS1    -> pcan:PCAN_USBBUS1
//   kvaser   0               -> kvaser:0
//   vector   1               -> vector:1
//   doip     127.0.0.1:13400 -> doip:127.0.0.1:13400 (bare `doip` if empty)
// split_vector_mode separates a `,silent` style suffix from a Vector address.
//
// Returns the address without it, whether it asked for listen-only, and whether the suffix was
// RECOGNISED at all. An unrecognised one is left on the address so the transport parser refuses
// it: `vector:1,silnt` is plainly a request for silence, and quietly dropping it would open the
// channel able to acknowledge.
//
// Shared, because the same rule has to hold on every path that can produce an address — the
// project loader, the editor's text field, and the migration of a v1 interface. It held on one
// of them for a while, and a `,silent` typed into the editor opened a silent port that the
// model still believed could transmit.
pub fn split_vector_mode(address string) (string, bool, bool) {
	if !address.contains(',') {
		return address, false, true
	}
	body := address.all_before_last(',')
	// ONE suffix. `1,silent,normal` recognised the final `,normal`, returned `1,silent`, and the
	// model then called the channel transmit-capable while the address it kept still said
	// silent — the two halves of one decision disagreeing again, from a spelling nobody should
	// be able to write and have quietly resolved.
	if body.contains(',') {
		return address, false, false
	}
	return match address.all_after_last(',').trim_space().to_lower() {
		'silent', 'listen_only', 'listenonly' { body, true, true }
		'normal' { body, false, true }
		else { address, false, false }
	}
}

pub fn compose_iface(adapter string, address string) string {
	a := address.trim_space()
	return match adapter {
		'lin' {
			'lin:${a}'
		}
		'virtual' {
			if a == '' {
				'inproc'
			} else {
				'inproc:${a}'
			}
		}
		'udp' {
			if a == '' {
				'udp'
			} else {
				'udp:${a}'
			}
		}
		'pcan' {
			'pcan:${a}'
		}
		'kvaser' {
			'kvaser:${a}'
		}
		'cansub' {
			'cansub:${a}'
		}
		'vector' {
			'vector:${a}'
		}
		'bridge' {
			'bridge:${a}'
		}
		'doip' {
			if a == '' {
				'doip'
			} else {
				'doip:${a}'
			}
		}
		'someip' {
			if a == '' {
				'someip'
			} else {
				'someip:${a}'
			}
		}
		// vcan / socketcan / unknown: the address IS the raw interface name.
		else {
			a
		}
	}
}

// decompose_iface splits a scheme string back into (adapter, address) so a v1 file (or
// any raw `iface`) presents in the editor. Inverse of compose_iface. A bare `vcanN` maps
// to the `vcan` adapter; anything else raw is treated as `socketcan` (real `canN`).
pub fn decompose_iface(iface string) (string, string) {
	s := iface.trim_space()
	if s == 'lin' {
		return 'lin', ''
	}
	if s.starts_with('lin:') {
		return 'lin', s['lin:'.len..]
	}
	if s == 'inproc' {
		return 'virtual', ''
	}
	if s.starts_with('inproc:') {
		return 'virtual', s['inproc:'.len..]
	}
	if s == 'udp' {
		return 'udp', ''
	}
	if s.starts_with('udp:') {
		return 'udp', s['udp:'.len..]
	}
	// Vendor backends carry the bitrate in the iface as `@<rate>` (a v1 convention). Strip it
	// from the address so it isn't re-appended at open (`…@500000@250000`) or treated as a
	// distinct bus; the rate is lifted into the bitrate field by parse_channel.
	if s.starts_with('pcan:') {
		return 'pcan', s['pcan:'.len..].all_before('@')
	}
	// `cansub:<id>/<channel>[@<rates>]` — the id AND channel are the address, so only the rate
	// suffix comes off, exactly as it does for the other three.
	//
	// CASE-INSENSITIVELY, unlike the branches around it, because the CANsub DISPATCHER is
	// (`open_windows.v` / `open_linux.v` both match `iface.to_lower()`). `pcan:`, `kvaser:` and
	// `vector:` are case-sensitive in both places and so agree with themselves; cansub was the one
	// that did not, so `CANSUB:E5A16ADF/1@250000` opened as a CANsub at 250k while this classified
	// the row as SocketCAN and never lifted the rate into the model — leaving the editor and every
	// conflict check reasoning about a different bus from the one that opens (codex round 3 on
	// #204).
	if s.to_lower().starts_with('cansub:') {
		return 'cansub', s['cansub:'.len..].all_before('@')
	}
	if s.starts_with('kvaser:') {
		return 'kvaser', s['kvaser:'.len..].all_before('@')
	}
	if s.starts_with('vector:') {
		// The mode suffix (`,silent`) rides along with the address rather than the bitrate, so
		// it is kept here: it is part of how the channel is opened, and dropping it would turn
		// a listen-only bench into one that acknowledges the next time the project is saved.
		body := s['vector:'.len..]
		mode := if body.contains(',') { ',' + body.all_after_last(',') } else { '' }
		return 'vector', body.all_before('@').all_before_last(',') + mode
	}
	if s.starts_with('bridge:') {
		return 'bridge', s['bridge:'.len..]
	}
	if s == 'doip' {
		return 'doip', ''
	}
	if s.starts_with('doip:') {
		return 'doip', s['doip:'.len..]
	}
	if s == 'someip' {
		return 'someip', ''
	}
	if s.starts_with('someip:') {
		return 'someip', s['someip:'.len..]
	}
	if s.starts_with('vcan') {
		return 'vcan', s
	}
	return 'socketcan', s
}

// mode_from maps a string to a Mode: `replay`, or `normal` — which is also what the older
// `monitor` and anything unknown map to, an unknown one said by the loader (unknown_keys). `off` is
// handled by the loader (an unticked row).
pub fn mode_from(s string) Mode {
	return match s.to_lower() {
		'replay' { Mode.replay }
		else { Mode.normal }
	}
}

// str renders a Mode for display.
pub fn (m Mode) str() string {
	return match m {
		.normal { 'normal' }
		.replay { 'replay' }
	}
}

// conflict_wire_key groups rows by the wire they reach, for checks that READ a project.
//
// Deliberately not transport.wire_key, which this module's own apply_listen_only uses: that one
// is platform-guarded, because it is naming a bus about to be opened HERE. This is analysis — a
// Linux GUI must resolve `vector:1` and `vector:ch1` to one wire while reading a project
// authored for a Windows bench, which is exactly what destination_key_for exists for.
//
// And the two families need different treatment of `@`: a bitrate suffix on a vendor address, a
// literal part of the name anywhere else, where `inproc:bench@A` is a bus called `bench@A`.
fn conflict_wire_key(c Channel) string {
	if transport.adapter_configures_bitrate(c.adapter) {
		return transport.wire_key_for(c.adapter, c.iface)
	}
	return transport.canonical_iface(c.iface)
}

// destination_conflicts reports configurations that two rows on ONE physical wire cannot both
// have. Empty means nothing to say.
//
// HERE, not in a front end, because both have to reach the same verdict on the same file and
// they did not: the GUI refused these at Start while the headless runner started the simulation
// anyway and discarded the refusals a frame at a time. The rules are about what a project MEANS,
// which is this module's job.
//
// Three of them now. Two come from a wire having one mode and one bitrate:
//   - a wire one row has set listen-only cannot carry another row's traffic — checked on EVERY
//     adapter since #117. It used to be Vector-only, because `,silent` reached only the Vector
//     transceiver and the flag did nothing anywhere else, so two rows disagreeing about it on a
//     PCAN or SocketCAN wire contradicted each other harmlessly. Now the wire itself refuses to
//     transmit, whichever row asked for it, so the disagreement costs the OTHER row its voice —
//     answerable before Start rather than discovered as silence afterwards.
//   - two rows cannot ask for different bitrates on it — vendor adapters only, which are the
//     ones we configure the rate on.
//
// And the third is about a wire being TWO rows without either of them saying so:
//   - two Vector application channels assigned to ONE physical channel (#167). Every check above
//     compares rows that destination_key has already agreed are the same wire; this one is for
//     rows it says are different and the hardware says are not.
//
// (Named vendor_destination_conflicts while both halves were vendor-only.)
// can_carry_fd reports whether this row's backend can put a CAN-FD frame on the wire.
//
// A METHOD ON THE ROW so a front end asks the project about a project row rather than importing
// the transport module to reason about an adapter string itself. The answer still comes from
// transport, which is where "who implemented FD" belongs; this is the seam, not a second copy.
pub fn (c Channel) can_carry_fd() bool {
	return transport.adapter_carries_fd(c.adapter)
}

// refuses_fd_frames reports whether a CAN-FD frame put to this row is REFUSED rather than carried.
//
// A classic row on a backend that CONFIGURES the data phase (`transport.adapter_configures_data_phase`
// — the vendor adapters) opens the controller classic, and every FD frame is then refused and
// counted as failed. SocketCAN and the software buses carry FD frames whatever the row says: there
// the data phase is the interface's (`ip link`, the MTU) or nobody's, and the row's `fd` bit is
// not handed to the open at all — so a classic row there refuses nothing, and a warning that said
// otherwise would be false on the default bench and taught to be ignored on the one where it is
// true. The replay preflight asks this (#184); it is the other direction of fd_capability_warnings,
// which asks whether an FD ROW sits on a backend that cannot carry FD.
pub fn (c Channel) refuses_fd_frames() bool {
	return !c.fd && transport.adapter_configures_data_phase(c.adapter)
}

// Framing is how a frame this app ORIGINATES on a channel should be put on the wire.
//
// A frame carries the format, and until now every frame the app built carried the classic one —
// so a channel configured as CAN-FD, opened as CAN-FD and verified at an 8 Mbit/s data phase could
// still only be exercised by REPLAY, which passes recorded frames through with their own flags
// (#185). Quick Send, the generators, the simulated ECUs and the diagnostics all built classic.
pub struct Framing {
pub:
	fd  bool
	brs bool
}

// origination_framing answers it from the CHANNEL, which is the only party that has declared
// anything.
//
// DECLARED, NOT INFERRED, which is this repo's habit whenever a wire format is at stake. The
// tempting inference is "a DBC message longer than eight bytes must be FD" — but that reads a
// format out of a payload size, and it is wrong in both directions: an 8-byte message on an FD
// wire is a perfectly good FD frame, and a 12-byte one on a classic wire is a mistake worth
// refusing rather than silently promoting. `type: canfd` in the project is the operator saying it.
//
// BRS FOLLOWS A DISTINCT DATA RATE, for the reason vectorcheck's own probe does the same: with
// equal phases there is no faster phase to switch into, and the XL library refuses the flag. So
// `canfd` at 500000/500000 originates 64-byte frames without the bit-rate switch, which is a real
// configuration and the only way to ask for it.
pub fn (c Channel) origination_framing() Framing {
	if !c.fd {
		return Framing{}
	}
	return Framing{
		fd:  true
		brs: c.data_bitrate > 0 && c.data_bitrate != c.nominal_bitrate()
	}
}

// emitter_framing is the format this row's OWN emitters raise a frame stating none to
// (row_framings, transport.row_framed, #384): its generators, its simulated ECUs and their diagnostic servers, a
// script's or a host's handle on it. An enabled CAN row's declaration — which on a wire two enabled
// rows dispute (wire_framings leaves it undeclared) is the only one that frame has; a disabled row
// declares nothing about the run, and an FD row whose adapter cannot carry FD is not declared FD,
// as wire_framings rules for the wire.
pub fn (c Channel) emitter_framing() transport.Framing {
	if !c.enabled || c.kind() != .can || !c.can_carry_fd() {
		return transport.Framing{}
	}
	return c.origination_framing().to_wire()
}

// framed returns `f` as this channel would put it on the wire.
//
// A FRAME THAT ALREADY SAYS `fd` KEEPS IT. Replay does not come through here, but the emitters that
// do include ones handling a frame somebody else built, and demoting an FD frame to classic
// silently would be the truncation this whole change exists to stop. Stamping only upward means
// this can add the channel's format and never contradict a caller who has already stated one.
pub fn (c Channel) framed(f transport.CanFrame) transport.CanFrame {
	return c.origination_framing().apply(f)
}

// apply is the stamp itself, on Framing rather than on Channel, because the two front ends reach it
// from different directions: the GUI has the row and the headless runner has only what it passed
// into its sim loop. One function either way, so they cannot drift about what `canfd` means.
pub fn (fr Framing) apply(f transport.CanFrame) transport.CanFrame {
	return fr.to_wire().apply(f)
}

// to_wire is this framing as the wire table holds it — the one stamp, transport.Framing.apply.
pub fn (fr Framing) to_wire() transport.Framing {
	return transport.Framing{
		fd:  fr.fd
		brs: fr.brs
	}
}

// address_config_error reports why this row's CAN-FD rates could not be opened, or none when they can.
//
// ASKS THE REAL PARSER rather than restating its rules, and asks it about the ADDRESS THIS ROW
// WILL ACTUALLY BE OPENED WITH. An editor enforcing its own copy is a second opinion about the
// same string, and it was one twice over: `commit_cfg` accepted any positive digit string, so a
// 250000 data phase under a 500000 nominal was accepted, persisted, and refused only at Start —
// and the first attempt at this check reached for vendor_split_fd_rate, which enforces the
// ordering and leaves the RANGES to parse_vector_spec, so 9 Mbit/s still slipped through
// (codex #183 r1; the second half was caught by this function's own test).
//
// Composing through iface_with_bitrate is what makes it exact: whatever that produces is what
// `transport.open` is handed, so anything this accepts, the open accepts.
pub fn (c Channel) address_config_error() ?string {
	// A DATA-PHASE SAMPLE POINT only Vector carries to the controller, and only on CAN-FD. (On
	// SocketCAN and the software buses the timing is the link's, as `sample_point`'s is.)
	if c.data_sample_point != 0 && transport.adapter_configures_bitrate(c.adapter) {
		if c.adapter != 'vector' {
			return "data sample point ${num(c.data_sample_point)}% cannot be configured on ${c.adapter} from here — only a Vector channel places the data phase's sample point, so remove the setting or use a different adapter"
		}
		if !c.fd {
			return 'data sample point ${num(c.data_sample_point)}% is for a CAN-FD data phase, and ${c.name} is classic CAN'
		}
	}
	// CANSUB IS ASKED ABOUT EVERY ROW, FD or not. The other vendor backends hand a nominal rate
	// to a driver that either produces it or says so; the CANsub derives its own bit timing from
	// an 80 MHz clock that must divide EXACTLY, so it is the first adapter here that can refuse a
	// plain CLASSIC rate. 333333 bit/s passed the editor's digits-only check, was saved, and was
	// refused only at Start — which is the exact failure the FD half of this function was written
	// to prevent, recurring one row-type over (codex round 1 on #204). The name says `address`
	// rather than `fd` for the same reason.
	if c.adapter == 'cansub' {
		// THE ADDRESS FIELD CARRIES NO RATE. `iface_with_bitrate()` appends the row's rate fields,
		// so a suffix left in the address is either duplicated (two `@`, refused) or — when the
		// nominal field is unset — passed through untouched, in which case the backend opens at
		// the address's rate while `nominal_bitrate()` and `destination_conflicts()` model the row
		// at the 500 kbit/s default. A rate conflict on that wire then goes unnoticed and the
		// controller runs at a rate the editor never showed (codex round 8 on #204).
		//
		// Refused rather than migrated: moving it silently would change what the row means without
		// the operator seeing it, and the rate fields are right there. v1 files are unaffected —
		// `decompose_iface` lifts their suffix into `bitrate` on load, which is what that code is
		// for.
		if c.address.contains('@') {
			return 'the address field holds a rate (${c.address}) — put the rates in the bitrate fields instead; the address is just the device id and channel'
		}
		// A SAMPLE POINT THE BACKEND CANNOT BE TOLD ABOUT IS REFUSED, not ignored. The CANsub
		// address carries a device, a channel and rates — there is nowhere in it for a sample
		// point, so `cansub_timing_for` is always asked for the 80% default. A project that set
		// 75% for a long bus therefore ran timing it never asked for, silently, and the errors
		// that produces appear under load and nowhere else (codex round 10 on #204).
		//
		// Refused rather than carried, because carrying it means putting it in the address, and
		// the address is the wire's IDENTITY — `destination_key` derives from it, so a sample
		// point in there would split one wire into two for every rule keyed on it. Zero means
		// unset, which is what almost every row has.
		// THE WHOLE VALUE, not its integer part: `int(80.5)` is 80, so a row asking for 80.5%
		// passed this check and then ran at exactly 80% anyway — the same silent substitution one
		// decimal place down (codex round 11 on #204).
		if c.sample_point != 0 && c.sample_point != f64(transport.cansub_default_sample_point) {
			return 'sample point ${c.sample_point}% cannot be configured on a CANsub from here — it solves both phases at ${transport.cansub_default_sample_point}%, so remove the setting or use a different adapter'
		}
		return transport.cansub_address_error(c.iface_with_bitrate())
	}
	// THE SAME RULE FOR PCAN, and for the same reason: its address carries a channel and rates and
	// has nowhere to put a sample point, so a row asking for one that will not be used runs timing
	// it never requested, silently — the failure this repo's own parity table faults Kvaser for.
	//
	// BUT THE ANSWER DEPENDS ON THE MODE, which the first version of this check missed. An FD
	// channel is SOLVED, at the 80% default. A classic channel is LOOKED UP, in a fixed BTR table
	// whose entries do not agree with each other or with 80: 500 kbit/s samples at 87.5%, 1 Mbit/s
	// at 75%. Applying the FD default to a classic row refused the sample point that channel
	// actually has and accepted one it does not (codex round 3 on #217). So each mode is asked
	// about its own timing.
	// A SAMPLE POINT IN A VECTOR ADDRESS is a second source beside the row's keys, which the
	// conflict check reads; refused, as a rate in a CANsub address is.
	if c.adapter == 'vector' && c.address.contains(',') {
		for o in c.address.all_after(',').split(',') {
			if vector_option_key(o) in ['sp', 'dsp'] {
				return 'the address field holds a sample point (${c.address}) — put it in sample_point / data_sample_point instead'
			}
		}
	}
	if c.adapter == 'pcan' && c.sample_point != 0 {
		if c.fd && c.can_carry_fd() {
			if c.sample_point != f64(transport.pcan_default_sample_point) {
				return 'sample point ${c.sample_point}% cannot be configured on a PCAN from here — it solves both phases at ${transport.pcan_default_sample_point}%, so remove the setting or use a different adapter'
			}
		} else if actual := transport.pcan_classic_sample_point(c.nominal_bitrate()) {
			// A rate with no BTR code at all is not this check's business: it is refused when the
			// channel opens, and answering here would report the wrong fault first.
			if c.sample_point != actual {
				return 'sample point ${c.sample_point}% cannot be configured on a classic PCAN from here — ${c.nominal_bitrate()} bit/s uses a fixed BTR code that samples at ${actual}%, so remove the setting or use a different adapter'
			}
		}
	}
	// CLASSIC ROWS TOO. This returned `none` for every classic row, so a classic rate the backend
	// refuses (333333 on Kvaser or PCAN, which open from a fixed table) was accepted here and
	// refused at Start — the failure this function exists to move into the editor (codex on #441,
	// where an import that claims to refuse what cannot open let it through). The validators read
	// a classic address as readily as an FD one: whatever iface_with_bitrate composes is what
	// `transport.open` is handed.
	//
	// PER ADAPTER, because each backend's parser owns its own rates and ranges. Asking
	// Vector's validator about a Kvaser address would answer about the wrong hardware --
	// and answering `none` for every non-Vector adapter, which is what this did while
	// Vector was the only one with a data phase, is how a Kvaser row with an impossible
	// rate got persisted and refused at Start instead of in the editor.
	return match c.adapter {
		'vector' { transport.vector_address_error(c.iface_with_bitrate()) }
		'kvaser' { transport.kvaser_address_error(c.iface_with_bitrate()) }
		'cansub' { transport.cansub_address_error(c.iface_with_bitrate()) }
		'pcan' { transport.pcan_address_error(c.iface_with_bitrate()) }
		'bridge' { transport.bridge_address_error(c.iface) }
		else { none }
	}
}

// fd_capability_warnings reports enabled rows configured for CAN-FD on an adapter whose backend
// refuses an FD frame — said ONCE, at Start, before any traffic flows.
//
// WHY A WARNING AND NOT A REFUSAL (issue #170). The failure it describes is quiet in the worst
// way: replay counts refused frames into `failed` and keeps going, so a recording that is part
// classic and part FD replays its classic half and produces "a convincing-looking measurement
// that is missing traffic". But the run is not worthless — the classic half is real, and a bench
// may deliberately be exercising it — so refusing to start would take away something that works.
// The honest answer is to say so before the operator reads the results, which is what #141
// established for a channel that cannot open at all.
//
// NOT a destination_conflicts entry, for that reason: everything in there refuses the project.
// This is one row being wrong about its own hardware rather than two rows contradicting each
// other on one wire.
// someip_endpoint_warnings names two enabled SOME/IP rows that bind ONE endpoint. Nothing else
// will report it: this V forces SO_REUSEADDR on every UDP socket, so the second bind succeeds and
// the kernel then hands each unicast datagram to exactly one of the two rows — both show green,
// each shows part of the stream, and neither is told why it is missing messages. The CAN side has
// `check_destinations` for the same class of mistake; a listener needs its own because "the same
// endpoint" here is a bind address, not a wire.
// normalised_bind_host folds the spellings of one bind address that a person actually writes:
// case, brackets, and the loopback names. It does NOT resolve — this runs on every Start and per
// row in the Buses panel, and a validator that performs DNS answers differently depending on the
// network it is asked on, which is the last thing a config check should do. The authority for
// "these two are the same socket" is transport.claim_endpoint, which resolves because it runs once,
// at the moment of binding, and must not disagree with the bind. This is the cheap half: it
// catches what someone types, and the claim catches the rest.
fn normalised_bind_host(host string) string {
	// A MATCHING PAIR ONLY (transport.unbracket), the same rule the claim registry uses. An
	// unmatched bracket is a malformed address that eth_endpoint keeps whole so the bind fails
	// naming it; trimming it here repaired it into a valid one, so this warning reported a row
	// that cannot bind at all as splitting a stream with a row that can, and offered a port
	// change as the remedy.
	h := transport.unbracket(host.trim_space()).to_lower()
	return match h {
		// the IPv4 wildcard. NOT `::` — that is the v6 wildcard and covers a different set
		// (both families, this V enabling dual-stack on its v6 sockets), which transport.addr_covers
		// knows; folding them together here reported a valid dual-stack pair as a clash.
		'', '0.0.0.0' { '0.0.0.0' }
		// the loopback, which does NOT: folded to one spelling rather than into the wildcard, or
		// a `localhost` row would be reported as colliding with a bench-NIC row it cannot reach.
		// `localhost` is 127.0.0.1 on most machines and ::1 on some, and on the latter this
		// over-reports by one pair — a cheap wrong answer in the direction of saying something,
		// where the claim registry (which resolves) gives the exact one at bind time.
		'localhost', '127.0.0.1' { '127.0.0.1' }
		else { h }
	}
}

pub fn someip_endpoint_warnings(chs []Channel) []string {
	mut out := []string{}
	// PAIRWISE, on transport.addr_covers — the same rule the claim registry refuses by, so a
	// Start-time warning cannot contradict the refusal that follows it. Two rows overlap when the
	// kernel could deliver one datagram to either: the same address twice, or a wildcard that
	// covers the other WITHIN ITS FAMILY. `0.0.0.0` and `[::1]` are a valid dual-stack pair and
	// are not reported; `0.0.0.0` and `127.0.0.1` are one socket and are.
	mut rows := []Channel{}
	for c in chs {
		// ENABLED ROWS ONLY, the rule every check here follows.
		if c.enabled && c.kind() == .someip {
			rows << c
		}
	}
	for i, a in rows {
		ha, pa := a.someip_endpoint()
		for b in rows[i + 1..] {
			hb, pb := b.someip_endpoint()
			if pa != pb {
				continue
			}
			na := normalised_bind_host(ha)
			nb := normalised_bind_host(hb)
			if !transport.addr_covers(na, nb) && !transport.addr_covers(nb, na) {
				continue
			}
			out << '${a.name} and ${b.name} both listen on port ${pa}; UDP lets both bind, then each datagram reaches only ONE of them — give them different ports, or keep one'
		}
	}
	return out
}

pub fn fd_capability_warnings(chs []Channel) []string {
	mut out := []string{}
	for c in chs {
		// ENABLED ROWS ONLY, the rule every check here follows: a row switched off states nothing
		// about the run and will open nothing.
		if !c.enabled || !c.fd {
			continue
		}
		if c.can_carry_fd() {
			continue
		}
		if c.kind() != .can {
			// A `doip:`/`someip:` row with `type: canfd` is a different mistake — an Ethernet
			// channel carrying a CAN protocol flag — and naming CAN-FD support would answer a
			// question nobody asked. Said as what it is.
			out << '${c.name} is a ${c.kind().name()} channel configured as CAN-FD; the protocol flag does not apply to it and is ignored'
			continue
		}
		out << '${c.name} is configured as CAN-FD on ${c.adapter}, whose backend refuses CAN-FD frames — its classic traffic will run and every FD frame will be counted as failed'
	}
	return out
}

// fd_wanted reduces a channel's CAN-FD configuration to the one comparable number
// destination_conflicts groups on: 0 for classic, and otherwise the data bitrate the wire's
// payload phase would run at.
//
// THE DEFAULT MATCHES iface_with_bitrate's. A row marked FD with no data bitrate opens at its
// arbitration rate, so that is the figure it must be compared with — reading it as 0 here would
// make an FD row look classic and let it share a wire with one.
fn fd_wanted(c Channel) int {
	if !c.fd {
		return 0
	}
	if c.data_bitrate > 0 {
		return c.data_bitrate
	}
	return if c.bitrate > 0 { c.bitrate } else { default_bitrate }
}

// data_rate is the data-phase rate this row opens with: 0 for a classic row, the arbitration
// rate for an FD row with none configured.
pub fn (c Channel) data_rate() int {
	return fd_wanted(c)
}

// fd_describe names an fd_wanted value the way an operator would read it back.
fn fd_describe(v int) string {
	return if v == 0 { 'classic CAN' } else { 'CAN-FD with a ${v} bit/s data phase' }
}

pub fn destination_conflicts(chs []Channel) []string {
	return check_destinations(chs).problems
}

// The refusals that need no driver. Split out so check_destinations can add the alias verdict from
// its own single sweep instead of triggering a second one.
fn destination_conflicts_without_alias(chs []Channel) []string {
	mut out := []string{}
	mut quiet := map[string]string{}
	mut rate := map[string]int{}
	mut rate_row := map[string]string{}
	// The protocol a wire runs, as a comparable value: 0 classic, otherwise the data bitrate.
	// One map rather than two, because "is it FD" and "at what data rate" are one answer — a row
	// asking FD at 2 Mbit/s disagrees with a classic row and with an FD row at 4 Mbit/s alike.
	mut fd_mode := map[string]int{}
	mut fd_row := map[string]string{}
	mut sp_of := map[string]transport.VectorSampling{}
	mut sp_row := map[string]string{}
	for c in chs {
		if !c.enabled {
			continue
		}
		// Keyed on what the bus will be OPENED with, so this groups rows exactly as the
		// transport table does — a mark filed under one spelling and looked up under another
		// finds nothing, and would report agreement between rows that will not agree at run time.
		if c.listen_only && c.kind() == .can {
			quiet[conflict_wire_key(c)] = c.name
		}
		if !transport.adapter_configures_bitrate(c.adapter) {
			continue
		}
		// WITHOUT THE RATE. The rate is what these rows disagree about, so a key containing it
		// gave each of them their own and the comparison below never happened.
		k := transport.wire_key_for(c.adapter, c.iface)
		want := if c.bitrate > 0 { c.bitrate } else { default_bitrate }
		if prev := rate[k] {
			if prev != want {
				out << '${c.name} and ${rate_row[k]} share ${c.iface} but ask for ${want} and ${prev} bit/s'
			}
		} else {
			rate[k] = want
			rate_row[k] = c.name
		}
		// THE PROTOCOL AND ITS DATA PHASE, checked exactly as the rate above and for the same
		// reason: a wire runs one of them. Two enabled rows that disagree have stated something
		// the hardware cannot do — the Vector backend refuses the second port with -1011/-1012 —
		// and that is answerable here, from the file, instead of as a channel that fails to open
		// halfway through a Start.
		//
		// WHERE A DATA PHASE IS CONFIGURED, unlike the rate above. The asymmetry was the point
		// while an adapter existed that configured none — PCAN opened both rows on the same
		// classic bus and refused each FD frame individually, so refusing the WHOLE PROJECT here
		// overrode fd_capability_warnings, whose entire policy is that an FD row on such an
		// adapter is a warning because its classic
		// traffic still runs. Two rules contradicting each other, with the stricter one
		// silently winning (codex #181 r5).
		// The comparison is on the ROW's fields rather than on its address, because that is what
		// the operator edits and what iface_with_bitrate composes the address from; comparing the
		// composed strings would make this a test of the composer.
		if !transport.adapter_configures_data_phase(c.adapter) {
			continue
		}
		fdw := fd_wanted(c)
		if prev := fd_mode[k] {
			if prev != fdw {
				out << '${c.name} and ${fd_row[k]} share ${c.iface} but ask for ${fd_describe(fdw)} and ${fd_describe(prev)}'
			}
		} else {
			fd_mode[k] = fdw
			fd_row[k] = c.name
		}
		// WHERE IT SAMPLES, on the one backend that carries a sample point to the controller: the
		// ports pin it like the rates (-1014), so two rows disagreeing are answered from the file.
		// Compared by the segments each row's open configures, and only between rows that agree
		// on the rates (which time the segments, and are said above when they differ).
		if c.adapter == 'vector' {
			if spw := transport.vector_sampling(c.iface_with_bitrate()) {
				if prev := sp_of[k] {
					if prev.key != spw.key && rate[k] == want && fd_mode[k] == fdw {
						out << '${c.name} and ${sp_row[k]} share ${c.iface} but ask to sample ${spw.text} and ${prev.text}'
					}
				} else {
					sp_of[k] = spw
					sp_row[k] = c.name
				}
			}
		}
	}
	// DISAGREEMENT IS THE CONFLICT, not "would this row transmit".
	//
	// This reverses an earlier reading of mine, and the reason is worth keeping: I judged a row
	// passive from its CONFIGURATION — no simulated nodes, no replay — and concluded it could
	// share a silenced wire harmlessly. Runtime does not respect that. A Lua script can call
	// bus.send on any channel, and so can Quick Send, the shell and the diagnostic panel; the
	// row's configuration says nothing about whether somebody will ask it to talk.
	//
	// A wire has one mode. Two enabled rows on it that disagree about it have stated something
	// that cannot be done, whoever ends up transmitting, and that is answerable now instead of a
	// frame at a time later.
	for c in chs {
		if !c.enabled || c.listen_only {
			continue
		}
		if who := quiet[conflict_wire_key(c)] {
			out << '${c.name} shares ${c.iface} with ${who}, which is listen-only'
		}
	}
	// NO DRIVER BELOW THIS LINE, and no alias verdict either — check_destinations appends that from
	// the ONE sweep it owns. This function used to end by scanning and appending it itself, which
	// meant check_destinations swept twice and reported a stable alias twice over; worse, the two
	// verdicts came from two snapshots, so a changing XL answer produced a combination that
	// described neither moment (codex #199 r2). Everything above is pure and stays that way.
	return out
}

// scan_physical asks the driver ONCE about every enabled row, and returns both answers the alias
// rule needs: the rows it could resolve, and the rows it could not.
//
// ONE SWEEP, TWO ANSWERS, and that is the whole point of it existing. Asking twice — once for the
// conflict check and again for the warning — lets the two disagree about the same row, because the
// driver's answer can change between them: a lookup that failed for the comparison and succeeded
// for the warning leaves a row neither checked NOR reported, which is the exact gap the warning was
// added to close (codex #199 r1).
fn scan_physical(chs []Channel) (map[string]string, []string) {
	mut phys := map[string]string{}
	mut unread := []string{}
	for c in chs {
		if !c.enabled {
			continue
		}
		reach, k := transport.physical_wire(c.adapter, c.iface)
		match reach {
			.resolved { phys[c.iface] = k }
			.unreadable { unread << '${c.name} (${c.iface})' }
			.nothing {}
		}
	}
	return phys, unread
}

// check_destinations is destination_conflicts and its warnings from a SINGLE driver sweep.
//
// Every caller that starts a project should use this rather than the two separately: the refusals
// and the warning are two readings of one set of answers, and taking them from two sweeps is how
// they come to contradict each other.
pub struct DestinationCheck {
pub:
	problems []string // any one of these refuses the project
	warnings []string // said, never refused — see alias_unreadable_warnings
}

pub fn check_destinations(chs []Channel) DestinationCheck {
	phys, unread := scan_physical(chs)
	mut problems := destination_conflicts_without_alias(chs)
	problems << alias_conflicts(chs, phys)
	problems << address_problems(chs)
	return DestinationCheck{
		problems: problems
		warnings: alias_unreadable_lines(unread)
	}
}

// address_problems asks every enabled row whether its own address can be opened as configured.
//
// IN THE SHARED CHECK, because until now `address_config_error` had exactly one caller: the GUI
// editor. So everything it refuses — an impossible FD rate pair, a CANsub rate the clock cannot
// divide, a rate suffix left in the address field, a sample point the backend cannot be told about
// — was enforced while somebody typed and enforced nowhere at all for a `.blobnet` started
// headless. `cmd/script/run.v` calls this function and went straight past all of it (codex round
// 11 on #204).
//
// The editor keeps its own call: it needs the answer per row, as the row changes, to mark the
// field. This is the same question asked once more at the moment a project is about to run, which
// is the only moment the headless runner has.
//
// ENABLED ROWS ONLY, like every other check here. A disabled row is not going to be opened, and
// refusing to start because of one is refusing over a wire nobody asked for.
fn address_problems(chs []Channel) []string {
	mut out := []string{}
	for c in chs {
		if !c.enabled {
			continue
		}
		if why := c.address_config_error() {
			out << '${c.name}: ${why}'
		}
	}
	return out
}

// alias_unreadable_warnings names the enabled rows whose physical channel the driver would not
// report, so the operator knows which rows the alias check above could not cover.
//
// A WARNING, NOT A REFUSAL, and the split matters. Everything destination_conflicts returns stops
// a project; this cannot, because "the driver would not answer" is a state a perfectly good bench
// passes through — the XL library mid-upgrade, or a moment of contention with another tool. Fail
// closed there and every project on that machine is rejected for a question nobody could answer.
//
// But silence is not right either. The gap it leaves is precisely the #167 alias — two rows on one
// transceiver, reasoned about as two wires by the rate check, the listen-only check, the
// one-monitor rule and the pin guard. Saying which rows were unresolvable turns an invisible gap
// into one the operator can close by asking again.
pub fn alias_unreadable_warnings(chs []Channel) []string {
	return check_destinations(chs).warnings
}

// The wording, split out PURE so it can be tested at all. On Linux physical_wire answers `.nothing`
// for everything, so a test driving alias_unreadable_warnings there can only ever see the empty
// case — the same reason alias_conflicts is separate from the resolver that feeds it.
fn alias_unreadable_lines(rows []string) []string {
	if rows.len == 0 {
		return []
	}
	// ONE LINE FOR THE SET, not one per row. The condition is a property of the driver at this
	// moment rather than of any individual row, so repeating it per row would say the same thing
	// several times — the same reasoning alias_conflicts uses for `said`.
	return [
		'could not read which physical channel ${rows.join(', ')} ${if rows.len == 1 {
			'reaches'
		} else {
			'reach'
		}} — the check for two channels sharing one transceiver could not cover ${if rows.len == 1 {
			'it'
		} else {
			'them'
		}}; Refresh or restart to ask the driver again',
	]
}

// alias_conflicts reports rows that this app calls different wires and the hardware calls one.
//
// SEPARATE, AND PURE, so it can be tested at all. `phys` maps a row's interface to the physical
// channel it resolves to, for the rows where that is knowable; a row absent from the map is one
// nobody could resolve, and it is left alone rather than assumed distinct. Splitting it this way
// is what lets the comparison — which is the part with the mistakes in it — be exercised on
// Linux, where the resolver itself can only ever answer none.
//
// THE CONFLICT IS A DISAGREEMENT BETWEEN THE TWO KEYS, not a shared physical channel on its own.
// `vector:1` and `vector:ch1` share one, and must: they are one wire under both readings, which
// is exactly what destination_key exists to say. What cannot stand is two rows whose wire keys
// DIFFER while their hardware is the same — that is one transceiver being reasoned about as two,
// which is how a listen-only tick fails to silence its own bus and two monitors split one receive
// queue between them.
fn alias_conflicts(chs []Channel, phys map[string]string) []string {
	mut out := []string{}
	mut owner := map[string]string{} // physical channel -> the wire key that claimed it
	mut owner_row := map[string]string{}
	// ONE LINE PER PHYSICAL CHANNEL, not one per pair, and not per row after the first. Three
	// rows aliased onto one channel is a SINGLE mistake in the assignment; saying it twice more
	// tells the operator nothing the first line did not, and a set is what keeps that true —
	// dropping the claim instead would let the third row re-claim the channel and the fourth
	// report it all over again.
	mut said := map[string]bool{}
	for c in chs {
		if !c.enabled {
			continue
		}
		pk := phys[c.iface] or { continue }
		if pk in said {
			continue
		}
		// conflict_wire_key, NOT transport.wire_key_for, though only Vector rows can reach here
		// today and the two agree on those. This file already has ONE answer to "which wire is
		// this row on" and every other check in it goes through that answer; a second copy is
		// how they drift. It is not hypothetical either — wire_key_for splits a vendor `@rate`
		// suffix unconditionally, so the moment physical_wire_key learns another adapter,
		// `inproc:bench@A` and `inproc:bench@B` would compare equal HERE while the rest of
		// destination_conflicts goes on treating them as two hubs.
		wk := conflict_wire_key(c)
		if prev := owner[pk] {
			if prev != wk {
				out << '${c.name} (${c.iface}) and ${owner_row[pk]} are different channels in this project but are assigned to the same physical adapter channel — one transceiver cannot be two wires; give them separate channels in Vector Hardware Manager, or remove one'
				said[pk] = true
			}
			continue
		}
		owner[pk] = wk
		owner_row[pk] = c.name
	}
	return out
}

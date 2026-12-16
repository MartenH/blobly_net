// arxml — read an AUTOSAR 4.x system description (.arxml) into the candb model (#272).
//
// An ARXML is what an OEM hands an AUTOSAR ECU supplier, and often there is no DBC at all —
// or the DBC is a lossy export with the protection and timing stripped. So this is a SECOND
// database front end beside dbc.v: it produces the same `Database` the DBC parser does, one
// per CAN cluster, plus what a DBC has no home for (`ArxmlFrame`): the PDU's TX timing as the
// fragment writes it, its receivers, and the E2E and SecOC layout. It is an EXTRACTOR into the model
// that already exists, deliberately not a model of ARXML — the schema is enormous and a
// reader that mirrored it would be maintained forever.
//
// The split rule: `Message` carries what a DBC can say (ids, layout, senders, cycle time, and
// the transmission timing as the GenMsg* attributes say it — send type, repetitions, delay);
// `ArxmlFrame` carries the rest, keyed by the same identity the rest of candb uses — id and
// frame kind (`frame_key`), never the SHORT-NAME, which AUTOSAR scopes per package.
//
// The walk (System Template, 4.x element names — 3.x renamed half of them and is not shipped
// any more):
//
//   CAN-CLUSTER → CAN-PHYSICAL-CHANNEL → CAN-FRAME-TRIGGERING (id, addressing mode, FD)
//     → FRAME-REF → CAN-FRAME (length) → PDU-TO-FRAME-MAPPING (PDU offset)
//       → PDU-REF → I-SIGNAL-I-PDU (timing) → I-SIGNAL-TO-I-PDU-MAPPING (start, byte order)
//         → I-SIGNAL-REF → I-SIGNAL (length, base type) → SYSTEM-SIGNAL (scaling, description)
//           → COMPU-METHOD (factor/offset, enums), UNIT, DATA-CONSTR (range)
//     → FRAME-PORT-REF → ECU-INSTANCE (sender / receivers, by port direction)
//   ECU-INSTANCE → ASSOCIATED-COM-I-PDU-GROUP → I-SIGNAL-I-PDU-GROUP (the other sender answer)
//   END-TO-END-PROTECTION-SET → per protected I-SIGNAL-I-PDU: profile, data id, offsets
//   SECURED-I-PDU → freshness and MAC layout, then PAYLOAD-REF → the authentic I-SIGNAL-I-PDU
//
// Everything cross-references by package path (`/Pkg/Sub/Name`, in a `*-REF` element whose
// DEST names the target kind), so the reader first indexes every identifiable element (one
// with a SHORT-NAME) by its path and then follows references through that index.
//
// Read only; no schema validation beyond arxml_leaves.v — a table of the LEAF elements this
// reader depends on and what each may hold, checked once over the whole tree before extraction
// (#280: the class behind fifteen review rounds of one lenient parse at a time). Three honesty
// rules, all in `ArxmlReport`:
//   1. a reference that does not resolve is REPORTED, by referrer and target — a dangling REF
//      is how an extract silently yields a frame with no signals;
//   2. what was ignored is COUNTED by element kind (container PDUs, LIN clusters, ...) — an
//      importer that quietly drops a PDU is worse than one that refuses;
//   3. a leaf value the table refuses is REPORTED, once, and the field is then not read — a
//      lenient parser hands back 0, and 0 is a legitimate value in every field it guards.
// `load_arxml_file` caches the parse per file content: a real file is tens of MB and seconds
// to parse, and a project opens each channel's databases several times per Start.
//
// Bit numbering: an ARXML START-POSITION is the LSB for MOST-SIGNIFICANT-BYTE-LAST (Intel)
// and the MSB for MOST-SIGNIFICANT-BYTE-FIRST (Motorola), in byte-wise LSB-0 numbering —
// the same convention the DBC `@1` / `@0` start bit uses, and what `Signal.start_bit`
// holds, so the number is carried across as is (plus the PDU's own offset in the frame).
// cantools agrees (sut/arxml_oracle.py diffs the two against cmd/arxml2dbc --dump).
module candb

import arxmodel
import crypto.sha256
import flatxml
import math
import os
import sync
import time

// ArxmlE2e is the AUTOSAR end-to-end protection declared for one PDU. Offsets are in BITS as
// the file states them: `crc_offset`/`counter_offset` within the protected window (profiles
// 1 and 2), `offset` the window's header position (profiles 4 to 7, which declare ONE offset
// and a fixed header layout — `has_crc_counter` says which kind was declared; of those, only
// Profile 5's is modelled: a 16-bit CRC at the offset, low byte first, then an 8-bit counter). `pdu_offset` is where the PDU sits in its FRAME, so the byte positions below
// are frame-relative, which is what blobly_emb's `[[frame]].e2e` and #271's attributes take.
pub struct ArxmlE2e {
pub:
	profile         string // END-TO-END-PROFILE CATEGORY: PROFILE_01, PROFILE_02, PROFILE_05 …
	data_id         u32
	data_ids        []u32 // every declared DATA-ID (profile 1 may alternate between two)
	data_id_mode    string // DATA-ID-MODE (ALL-16-BIT, LOWER-12-BIT, LOWER-8-BIT, ALTERNATING-8-BIT) or ''
	has_crc_counter bool // CRC-OFFSET and COUNTER-OFFSET were declared (profiles 1/2/11/22)
	has_offset      bool // OFFSET was declared (the fixed-header profiles 4/5/6/7)
	// why the declaration cannot be trusted at all: a DATA-ID or an offset that is not an
	// integer, which the lenient parser read as 0 — and 0 is a legitimate id and a legitimate
	// offset, so the export would have published a different contract (round 39). '' when sound
	malformed      string
	crc_offset     int // bits, within the data window
	counter_offset int // bits, within the data window
	offset         int // bits, OFFSET of the fixed header (profiles 4/5/6/7), else 0
	data_offset    int // bits, where the protected window starts in the PDU
	data_length    int // bits
	pdu_offset     int // bits, where the PDU starts in the frame (PDU-TO-FRAME-MAPPING)
}

// p05_header reports a Profile 5 protection with its header OFFSET declared — the one
// fixed-header layout this reader models.
pub fn (e ArxmlE2e) p05_header() bool {
	return e.profile == 'PROFILE_05' && e.has_offset
}

// field_widths are the CRC's and the counter's widths in bits: Profile 5's 16 and 8, else 8 and 4.
pub fn (e ArxmlE2e) field_widths() (int, int) {
	return if e.p05_header() { 16, 8 } else { 8, 4 }
}

// crc_bit is the CRC's frame-relative bit position; crc_byte the byte it starts in. Profile 5's
// CRC is at its header OFFSET and its counter in the byte after the CRC's two.
pub fn (e ArxmlE2e) crc_bit() int {
	if e.p05_header() {
		return e.pdu_offset + e.data_offset + e.offset
	}
	return e.pdu_offset + e.data_offset + e.crc_offset
}

pub fn (e ArxmlE2e) counter_bit() int {
	if e.p05_header() {
		return e.crc_bit() + 16
	}
	return e.pdu_offset + e.data_offset + e.counter_offset
}

pub fn (e ArxmlE2e) crc_byte() int {
	return e.crc_bit() / 8
}

pub fn (e ArxmlE2e) counter_byte() int {
	return e.counter_bit() / 8
}

// ArxmlSecOc is the SecOC layout of a SECURED-I-PDU: the authentic PDU, then the transmitted
// part of the freshness value, then the truncated MAC, packed BIT-contiguously and padded
// only at the end. `fresh_bit`/`mac_bit` are exact; the byte forms are what blobly_emb's
// `[[frame]].secoc` takes and are only meaningful when `byte_aligned` — a 4-bit freshness
// puts the MAC in the middle of a byte, and then no byte position is honest. The key is
// never in an ARXML.
pub struct ArxmlSecOc {
pub:
	data_id          u32
	freshness_len    int // FRESHNESS-VALUE-LENGTH, bits, the full counter
	freshness_tx_len int // FRESHNESS-VALUE-TX-LENGTH, bits actually on the wire
	auth_info_tx_len int // AUTH-INFO-TX-LENGTH, bits of MAC on the wire
	authentic_len    int // bytes of the authentic (payload) PDU
	pdu_offset       int // bits, where the secured PDU starts in the frame
	fresh_bit        int // FRAME-relative bit offset of the freshness value
	mac_bit          int // FRAME-relative bit offset of the MAC
	byte_aligned     bool // freshness and MAC both start on a byte boundary AND fill whole bytes
	fresh_byte       int
	mac_byte         int
	mac_len          int // bytes of MAC (exact when byte_aligned)
}

// ArxmlFrame is what the system description says about a message that a DBC has no field for,
// and the TX timing as the fragment writes it (the Message carries it as GenMsg* says it).
pub struct ArxmlFrame {
pub mut:
	pdu           string // the I-SIGNAL-I-PDU short name behind the frame (or the secured PDU's)
	pdu_kind      string // DEST of the PDU behind the frame: I-SIGNAL-I-PDU, SECURED-I-PDU, N-PDU, NM-PDU …
	// the frame's NM-PDU, whichever of its mappings carries it: the byte it starts at (-1: none)
	// and its declared length in bytes (0: not stated)
	nm_byte int = -1
	nm_len  int
	tx_mode       string // 'cyclic' | 'event' | 'mixed' | '' — from the transmission-mode timing
	cycle_ms      int
	min_delay_ms  int
	repetitions   int // event-controlled: a change is sent 1 + repetitions times …
	repetition_ms int // … this far apart. Message.repetitions / cycle_fast_ms; blobly_emb sends once, the fragment says so
	fd            bool // CAN-FRAME-TX-BEHAVIOR / RX-BEHAVIOR = CAN-FD
	// received in either format (CAN-FRAME-RX-BEHAVIOR = ANY, no TX behaviour): a short one is
	// not fd, but an FD bus may carry it so
	either bool
	receivers     []string // ECUs with an IN frame port, or an IN I-PDU group, for it
	// the first PDU's UNUSED-BIT-PATTERN: the byte every bit no signal maps takes (Message.fill)
	fill          u8
	e2e           ?ArxmlE2e
	secoc         ?ArxmlSecOc
}

// ArxmlCluster is one CAN cluster: the bus, its Database, and the per-message extras.
pub struct ArxmlCluster {
pub:
	name        string // the SHORT-NAME — package-scoped, so two clusters may share it
	path        string // the AUTOSAR path, unique
	bus         string // the collision-free identifier: the SHORT-NAME, or package-qualified when shared
	baudrate    int
	fd_baudrate int
	db          Database
	frames      map[string]ArxmlFrame // keyed by frame_key(id, ext)
}

// frame_key is the identity candb uses for a message everywhere else (merge.v, the trace):
// the id and the frame kind, never the name.
pub fn frame_key(id u32, ext bool) string {
	return '${id}|${ext}'
}

// carries_fd says whether the cluster runs as CAN-FD: it carries an FD frame. A declared CAN-FD
// baudrate alone is not enough — a classic bus may state one it never uses — and an FD channel
// carries classic frames too, so one FD frame decides it. The ONE rule: the export's bus line
// and the project import's rates (project.arxml_cluster_rates) both ask it.
pub fn (c ArxmlCluster) carries_fd() bool {
	for _, f in c.frames {
		// a frame received in either format on a bus with a data rate: opened classic, the
		// bus could not receive the FD form the file allows
		if f.fd || (f.either && c.fd_baudrate > 0) {
			return true
		}
	}
	return false
}

// bus_facts is what the cluster states about its bus, as a database built from it carries it
// (Database.arxml); `file` is the file's base name, for messages.
pub fn (c ArxmlCluster) bus_facts(file string) ArxmlBus {
	return ArxmlBus{
		name:        c.bus
		file:        file
		baudrate:    c.baudrate
		fd_baudrate: c.fd_baudrate
		fd:          c.carries_fd()
		nm:          c.nm_frames()
	}
}

// nm_frames are the cluster's frames that map an NM-PDU, by id: what network management
// reads the cluster's NM range and its members from.
pub fn (c ArxmlCluster) nm_frames() []ArxmlNmFrame {
	mut out := []ArxmlNmFrame{}
	for m in c.db.messages {
		f := c.frame_of(m) or { continue }
		if f.nm_byte < 0 {
			continue
		}
		senders := m.senders()
		out << ArxmlNmFrame{
			id:   m.id
			ext:  m.ext
			ecu:  if senders.len > 0 { senders[0] } else { '' }
			byte: f.nm_byte
			len:  f.nm_len
			frame_len: m.dlc
		}
	}
	out.sort_with_compare(fn (a &ArxmlNmFrame, b &ArxmlNmFrame) int {
		if a.ext != b.ext {
			return if a.ext { 1 } else { -1 }
		}
		return if a.id < b.id { -1 } else if a.id > b.id { 1 } else { 0 }
	})
	return out
}

// frame_of returns the extras for a message of this cluster, if the file said anything.
pub fn (c ArxmlCluster) frame_of(m Message) ?ArxmlFrame {
	return c.frames[frame_key(m.id, m.ext)] or { return none }
}

// ArxmlReport carries the three honesty rules' output.
pub struct ArxmlReport {
pub mut:
	unresolved []string // "<referrer> <TAG> -> <target> (<DEST>)"
	ignored    map[string]int // element kind -> how many were seen and not extracted
	notes      []string // things extracted PARTIALLY, one line each
	schema     string // the XSD the file declares (AUTOSAR_4-2-2, AUTOSAR_00046), or 'unstated'
	merged_by  string // what the files were merged by: a schema, a rules file, or the built-in rules
	// the files the merge rules were read from (arxmodel's Opened.rule_files): the rules file, or
	// the configuration naming the schema directory and every schema read, imports included
	rule_files []string
}

// lines renders the findings for a terminal or a log, one line each.
pub fn (r ArxmlReport) lines() []string {
	mut out := []string{}
	if r.merged_by != '' && r.merged_by != 'built-in identity rules' {
		out << 'merged by the ${r.merged_by}'
	}
	for u in r.unresolved {
		out << 'unresolved reference: ${u}'
	}
	mut kinds := r.ignored.keys()
	kinds.sort()
	for k in kinds {
		out << 'ignored: ${r.ignored[k]} × ${k}'
	}
	for n in r.notes {
		out << 'note: ${n}'
	}
	return out
}

// Arxml is a parsed system description.
pub struct Arxml {
pub:
	clusters []ArxmlCluster
	report   ArxmlReport
	// ECU-INSTANCE path -> the name it goes by in the databases (package-qualified when shared,
	// suffixed past a collision): how an ECU named by its path is found among a cluster's nodes
	ecu_names map[string]string
}

// cluster selects a CAN cluster by SHORT-NAME or by AUTOSAR path; '' means "the only one".
// Refused, naming the choices, when there are several and none is named, and when the name
// is one two packages share (a SHORT-NAME is package-scoped) — rather than picking the first,
// because a bus chosen silently is a database applied to the wrong wire.
pub fn (a Arxml) cluster(name string) !ArxmlCluster {
	if a.clusters.len == 0 {
		return error('no CAN cluster in the file')
	}
	if name == '' {
		if a.clusters.len > 1 {
			return error('${a.clusters.len} CAN clusters (${a.cluster_names().join(', ')}): name one')
		}
		return a.clusters[0]
	}
	mut hits := []ArxmlCluster{}
	for c in a.clusters {
		if c.path == name || c.bus == name {
			return c
		}
		if c.name == name {
			hits << c
		}
	}
	if hits.len == 1 {
		return hits[0]
	}
	if hits.len > 1 {
		return error('"${name}" names ${hits.len} CAN clusters: use ${hits.map(it.bus).join(' or ')}, or the path')
	}
	return error('no CAN cluster "${name}" (have ${a.cluster_names().join(', ')})')
}

// cluster_names lists the clusters by the identifier `cluster()` accepts and the export
// writes as the bus: the SHORT-NAME where unique, package-qualified where two packages
// share one (`A_Bus`, `B_Bus`) — an identifier, so it can be a `[bus.<name>]` in ecu.toml.
pub fn (a Arxml) cluster_names() []string {
	return a.clusters.map(it.bus)
}

// allocate_names gives every path in `paths` the name it goes by, in TWO passes: first every
// unique SHORT-NAME is reserved as itself, then every shared one is allocated its
// package-qualified form against that set. One pass in document order was not enough — with
// /A/Bus, /B/Bus and /C/A_Bus it handed `A_Bus` to /A/Bus and `A_Bus_2` to the cluster whose
// own name is A_Bus, so selecting the latter by its documented name loaded the former.
fn allocate_names(paths []string) map[string]string {
	mut count := map[string]int{}
	for p in paths {
		count[p.all_after_last('/')]++
	}
	mut taken := map[string]bool{}
	mut out := map[string]string{}
	for p in paths {
		short := p.all_after_last('/')
		if count[short] == 1 {
			out[p] = short
			taken[short] = true
		}
	}
	for p in paths {
		if p !in out {
			out[p] = claim_name(mut taken, package_qualified(p))
		}
	}
	return out
}

// allocate_names_first_keeps is allocate_names for frames and signals, whose rule since round 4
// is that the FIRST of a shared SHORT-NAME keeps it and the later ones are qualified — but, as
// for clusters and ECUs, every UNIQUE short name is reserved first, so a later frame whose own
// name is `B_F` is not renamed because an earlier duplicate took `B_F` as its qualified form
// (codex on #273 round 30). Document order decides only among the duplicates themselves.
fn allocate_names_first_keeps(paths []string) map[string]string {
	mut count := map[string]int{}
	for p in paths {
		count[p.all_after_last('/')]++
	}
	mut taken := map[string]bool{}
	mut out := map[string]string{}
	for p in paths {
		short := p.all_after_last('/')
		if count[short] == 1 {
			out[p] = short
			taken[short] = true
		}
	}
	mut first_seen := map[string]bool{}
	for p in paths {
		if p in out {
			continue
		}
		short := p.all_after_last('/')
		if short !in first_seen && short !in taken {
			first_seen[short] = true
			out[p] = claim_name(mut taken, short)
		} else {
			out[p] = claim_name(mut taken, package_qualified(p))
		}
	}
	return out
}

// FrameAdmission is what a CAN-FRAME-TRIGGERING and its frame resolve to — or why they are not
// read. ONE predicate for the naming pre-pass and the import pass, so what one reserves the other
// imports (round 37).
struct FrameAdmission {
	refusal string // '' when admissible
	id      u32
	ext     bool
	dlc     int
	fd      bool
	either  bool // received in either format (ArxmlFrame.either)
	stated  bool // a TX or RX behaviour states the format (CAN-20 or CAN-FD; ANY states neither)
}

// frame_admission validates the identifier and the frame length where they are read: no schema
// validation happens anywhere else. An id read as 0 for want of a number would claim the real
// id-0 frame; an oversized one reaches the simulator and is refused there; a simulated sender
// allocates its payload from the length, so a negative one panicked and one over 64 went to a
// transport that cannot carry it; and a classic frame over 8 bytes would simulate three ways —
// the software buses carry it, SocketCAN clamps it, the vendor backends refuse it (rounds 34–36).
fn frame_admission(ft flatxml.MNode, frame flatxml.MNode, fname string) FrameAdmission {
	// The VALUES are the table's business (arxml_leaves.v) and check_leaves has said what was
	// wrong with each; a refusal here says only that the FRAME is dropped for it — one line per
	// frame, not a second diagnosis of the value — and adds the relations the table cannot state.
	// A MISSING element is not the table's to see, so that one is spelled out
	for tag in ['CAN-ADDRESSING-MODE', 'CAN-FRAME-TX-BEHAVIOR', 'CAN-FRAME-RX-BEHAVIOR'] {
		if el := child(ft, tag) {
			if l := leaf_rule('CAN-FRAME-TRIGGERING', tag) {
				if leaf_refuses(l, el_text(el)) {
					// read as STANDARD, an extended frame whose id fits 11 bits went out in the
					// wrong format and could claim a standard triggering's key (round 40); an
					// unknown behaviour read as classic (#280)
					return FrameAdmission{
						refusal: 'frame ${fname} is not read: its ${tag} was refused'
					}
				}
			}
		}
	}
	mode := child_text(ft, 'CAN-ADDRESSING-MODE').trim_space()
	ext := mode == 'EXTENDED'
	// an id read as 0 for want of a number would claim the real id-0 frame; an oversized one
	// reaches the simulator and is refused there (rounds 35–36)
	ident := int_in(ft, 'IDENTIFIER') or {
		return FrameAdmission{
			refusal: frame_refusal(fname, 'IDENTIFIER', err.msg())
		}
	}
	if !ext && ident > 0x7FF {
		return FrameAdmission{
			refusal: 'IDENTIFIER ${ident} is outside 0..2047 for a STANDARD frame; not read'
		}
	}
	// a simulated sender allocates its payload from the length, so a negative one panicked and
	// one over 64 went to a transport that cannot carry it (rounds 34, 38–39)
	dlc := int(int_in(frame, 'FRAME-LENGTH') or {
		return FrameAdmission{
			refusal: frame_refusal(fname, 'FRAME-LENGTH', err.msg())
		}
	})
	// FD is what BOTH behaviours say: TX and RX disagreeing made the frame one thing on the wire
	// and another in the file (#280)
	// and (an RX behaviour of ANY receives either, so it disagrees with nothing)
	tx_b := child_text(ft, 'CAN-FRAME-TX-BEHAVIOR').trim_space()
	rx_b := child_text(ft, 'CAN-FRAME-RX-BEHAVIOR').trim_space()
	if tx_b != '' && rx_b != '' && rx_b != 'ANY' && tx_b != rx_b {
		return FrameAdmission{
			refusal: 'frame ${fname}: CAN-FRAME-TX-BEHAVIOR ${tx_b} and CAN-FRAME-RX-BEHAVIOR ${rx_b} disagree; not read'
		}
	}
	// a receiver taking either format with no transmitter stated: a length only CAN-FD carries
	// says it is FD
	fd := tx_b == 'CAN-FD' || rx_b == 'CAN-FD' || (rx_b == 'ANY' && tx_b == '' && dlc > 8)
	if !fd && dlc > 8 {
		// a classic frame cannot carry it: the software buses would, SocketCAN clamps and the
		// vendor backends refuse, so the same file would simulate three ways (round 35)
		return FrameAdmission{
			refusal: 'frame ${fname} is classic CAN with FRAME-LENGTH ${dlc}, above the 8 bytes classic carries; not read'
		}
	}
	if fd && dlc > 8 && dlc !in [12, 16, 20, 24, 32, 48, 64] {
		// no DLC expresses it: the software buses pad it and the vendor backends refuse it, so
		// an in-process test passes and the bench stops transmitting (round 40)
		return FrameAdmission{
			refusal: 'frame ${fname} is CAN-FD with FRAME-LENGTH ${dlc}, which no DLC expresses (0..8, 12, 16, 20, 24, 32, 48, 64); not read'
		}
	}
	return FrameAdmission{
		id: u32(ident)
		ext: ext
		dlc: dlc
		fd: fd
		either: rx_b == 'ANY' && tx_b == ''
		stated: fd || tx_b != '' || (rx_b != '' && rx_b != 'ANY')
	}
}

// frame_refusal is the one line a frame gets for a leaf it cannot be read without: a MISSING
// element (or a missing rule) is spelled out, since the table sees only what is present; a
// present value the table refused was said by check_leaves, so only the consequence is added.
fn frame_refusal(fname string, tag string, msg string) string {
	if msg.starts_with('no ') || msg.contains('no rule') || msg.contains('no integer rule') {
		return 'frame ${fname} is not read: ${msg}'
	}
	return 'frame ${fname} is not read: its ${tag} was refused'
}

// signal_fits_frame: does the signal's whole bit traversal lie inside a `dlc`-byte payload?
// set_raw drops what lies outside and raw_value reads it as 0, so a signal past the payload
// simulated truncated while the export advertised it whole (round 37). Motorola descends within
// a byte and then to the next byte's MSB, so its last byte is counted from what is left of the
// first byte below the start bit.
fn signal_fits_frame(s Signal, dlc int) bool {
	if s.start_bit < 0 || s.length <= 0 {
		return false
	}
	last_byte := if s.byte_order == .little_endian {
		(s.start_bit + s.length - 1) / 8
	} else {
		first_byte := s.start_bit / 8
		in_first := s.start_bit % 8 + 1 // bits available from the start bit down to bit 0 of its byte
		if s.length <= in_first { first_byte } else { first_byte + (s.length - in_first + 7) / 8 }
	}
	return last_byte < dlc
}

// name_clusters gives every cluster its `bus` identifier — see allocate_names.
fn (mut r ArxmlReader) name_clusters(clusters []ArxmlCluster) []ArxmlCluster {
	names := allocate_names(clusters.map(it.path))
	mut out := []ArxmlCluster{cap: clusters.len}
	for c in clusters {
		bus := names[c.path]
		if bus != c.name {
			r.report.notes << '${c.path}: cluster name ${c.name} is used by another package too; this one is ${bus}'
		}
		out << ArxmlCluster{
			...c
			bus: bus
		}
	}
	return out
}

// --- the per-file parse cache ---------------------------------------------------------------
struct ArxmlCached {
	sha string
	// the files the merge rules were read from that the inputs do not name (a schema imported
	// from outside the schema directory), each `path<US>sha256` by the path the read went
	// through (a link retargeted is followed again), part of sha
	extra []string
	a     Arxml
	err string // a parse that FAILED for these bytes: remembered, so a broken file attached to a project is not reparsed on every rebuild (round 29)
}

__global (
	arxml_cache_mu       sync.Mutex
	arxml_cache          map[string]ArxmlCached
	arxml_cache_hits     int // parses answered from the cache — successes AND remembered failures
	// the keys a parse is RUNNING for: a second miss on one of them waits for that parse rather
	// than starting its own — a real file is seconds and hundreds of MB, and a project rebuild
	// overlapping a script reload would otherwise pay twice (codex on #273 round 28)
	arxml_cache_inflight map[string]bool
)

// content_key is a file's identity as read: its real path and the SHA-256 of `text`, its bytes.
// THE rule for "is this still the file I read" — not size and mtime, which a same-length rewrite
// within one second defeats. Here for the ARXML cache, and for sysview's model sources.
pub fn content_key(path string, text string) (string, string) {
	return os.real_path(path), sha256.hexhash(text)
}

// load_arxml_file reads and parses a .arxml from disk, once per file CONTENT: the GUI and
// the headless runner open each channel's databases several times per Start, and a real
// system description costs seconds and hundreds of MB to parse, where reading and hashing it
// cost milliseconds. Keyed on the real path and the SHA-256 of the bytes — not size and
// mtime, which a same-length rewrite within one second defeats. Process-wide, never evicted:
// a bench holds one or two of these.
//
// A model file (`<name>.arxmodel.toml`, `arxmodel.is_model_file`) is read as the system it
// describes: its files, merged by its schema (else this machine's, else the built-in rules).
pub fn load_arxml_file(path string) !Arxml {
	a, _ := load_arxml_content(path)!
	return a
}

// load_arxml_content is load_arxml_file with the fingerprint of what it read (ArxmlInputs): the
// key a caller compares to tell whether the description changed since (the import dialog).
pub fn load_arxml_content(path string) !(Arxml, string) {
	inputs := arxml_inputs([path])!
	a, fp, _ := load_inputs(inputs)!
	return a, fp
}

// arxml_fingerprint is the fingerprint load_arxml_content gives, without parsing anything: every
// file the description is read from, by content.
pub fn arxml_fingerprint(path string) !string {
	return arxml_inputs([path])!.fingerprint()
}

// load_arxml_inputs reads the system description a command line names: one model file, read as
// the files it describes merged by its schema, or an input set of ARXML files.
pub fn load_arxml_inputs(paths []string) !(Arxml, ArxmlSet) {
	return load_arxml_from(arxml_inputs(paths)!)
}

// load_arxml_from reads a system description from inputs already expanded: for a caller that
// must know exactly which files the read was of (arxml2dbc, which refuses to overwrite them).
pub fn load_arxml_from(inputs ArxmlInputs) !(Arxml, ArxmlSet) {
	a, _, set := load_inputs(inputs)!
	return a, set
}

// ArxmlSet is the files one system description was read from, in the order read, and the
// SHA-256 of each one's bytes.
pub struct ArxmlSet {
pub:
	files  []string
	sha256 []string
	// the real path of every input as it resolved when it was read, files then dependencies:
	// what a guard against overwriting a source must cover, whatever a name resolves to later
	read []string
	// the fingerprint of every input, the merge's dependencies included (ArxmlInputs.fingerprint):
	// what changes when anything the read depends on changes, the ARXML bytes or not
	fingerprint string
}

// ArxmlInputs is every file one system description is read from: its ARXML files, in the order
// read, and everything else the read depends on (deps) — the model file naming them, every
// @FILE list, the rules, policy and schema files the merge is by. THE one answer to "what was
// this read from": the cache keys on it, the import dialog compares it, and arxml2dbc refuses to
// overwrite any of it.
pub struct ArxmlInputs {
pub:
	files    []string
	deps     []string
	opts     arxmodel.OpenOptions
	warnings []string // paths of the input set that named nothing, and what an E3 project selects that cannot be read
mut:
	// what they were expanded from, to expand them again (again): the paths named, and, for
	// an input set opened with options of its own (load_arxml_set), those options
	named []string
	given ?arxmodel.OpenOptions
}

// arxml_inputs is the inputs of the description the paths name: one model file, one E3 project
// file (`e3proj.v`: the files it selects, by E3's rules), or an input set of ARXML files
// (arxmodel's rules: files, directories, globs, @FILE lists, sorted by path).
pub fn arxml_inputs(paths []string) !ArxmlInputs {
	mut deps := []string{}
	mut set_paths := paths.clone()
	mut opts := arxmodel.OpenOptions{}
	mut notes := []string{}
	mut walked := []string{}
	if paths.len == 1 && is_e3proj(paths[0]) {
		proj := load_e3proj(paths[0])!
		if proj.files.len == 0 {
			return error('${paths[0]}: selects no .arxml file')
		}
		deps << paths[0]
		set_paths = proj.files
		notes = proj.notes
		walked = proj.folders
	} else if paths.len == 1 && arxmodel.is_model_file(paths[0]) {
		mf := arxmodel.load_model_file(paths[0])!
		deps << paths[0]
		set_paths = mf.paths
		opts = mf.options()!
	} else {
		for p in paths {
			if arxmodel.is_model_file(p) || is_e3proj(p) {
				return error('${p}: a project or model file describes a whole system; name it alone')
			}
		}
	}
	found := inputs_of(set_paths, opts, deps)!
	mut warnings := notes.clone()
	warnings << found.warnings
	// an E3 project's files come from the folders it walks: an .arxml written into one of them is
	// read next time, which is what arxml2dbc's guard asks of the roots
	mut roots := found.opts.roots.clone()
	roots << walked
	return ArxmlInputs{
		...found
		opts:     arxmodel.OpenOptions{
			...found.opts
			roots: roots
		}
		warnings: warnings
		named:    paths.clone()
	}
}

// again is the inputs expanded again from what they were expanded from: what a read checks
// itself against, since the model file and the lists may change while it runs.
fn (i ArxmlInputs) again() !ArxmlInputs {
	if given := i.given {
		return ArxmlInputs{
			...inputs_of(i.named, given, [])!
			named: i.named
			given: given
		}
	}
	return arxml_inputs(i.named)
}

// same reports whether two expansions name the same files and options.
fn (i ArxmlInputs) same(o ArxmlInputs) bool {
	return i.files == o.files && i.deps == o.deps && i.opts.schema_dir == o.opts.schema_dir
		&& i.opts.schema == o.opts.schema && i.opts.rules_file == o.opts.rules_file && i.opts.policy == o.opts.policy
		&& i.opts.config == o.opts.config && i.opts.exclude == o.opts.exclude
		&& i.opts.roots == o.opts.roots
}

fn inputs_of(paths []string, opts arxmodel.OpenOptions, deps0 []string) !ArxmlInputs {
	found := arxmodel.find_arxml(paths, arxmodel.LoadOptions{
		exclude: opts.exclude
	})!
	if found.failed.len > 0 {
		return error(found.failed.map(it.msg).join('; '))
	}
	if found.files.len == 0 {
		return error('no .arxml file at ${paths.join(', ')}')
	}
	mut deps := deps0.clone()
	deps << found.lists
	// named or not, present or not: one created later is a change (deps_hash)
	for f in [opts.schema, opts.rules_file, opts.config] {
		if f != '' {
			deps << f
		}
	}
	if opts.policy !in ['', 'spec', 'automat'] {
		deps << opts.policy
	}
	if opts.schema_dir != '' && os.is_dir(opts.schema_dir) {
		// every schema below the directory, its extension in any case: which one is found
		// depends on all of them. One imported from elsewhere is known only once read (the
		// cache's `extra`, the report's rule_files)
		mut xsds := os.walk_ext(opts.schema_dir, '').filter(it.to_lower().ends_with('.xsd'))
		xsds.sort()
		deps << xsds
	} else if os.is_file(opts.schema_dir) {
		// a schema directory that is a file is the one schema merged by
		deps << opts.schema_dir
	}
	return ArxmlInputs{
		files:    found.files
		deps:     deps
		// the read is of bytes (one read, ArxmlSnapshot): where they came from is what a policy
		// filter's relative file glob is read from
		opts:     arxmodel.OpenOptions{
			...opts
			roots: found.bases
		}
		warnings: found.warnings
	}
}

// ArxmlSnapshot is the inputs read once: the ARXML files' bytes, the one read that is hashed,
// parsed and named in a provenance line, so a file rewritten meanwhile cannot be cached, or
// stamped, under another content than the one read.
struct ArxmlSnapshot {
	srcs []arxmodel.Source
	set  ArxmlSet
	key  string // the cache key: every input's real path
	base string // the fingerprint of the inputs, without what only a read finds (`extra`)
	deps string // the dependencies' part of it, which the merge rereads by path (deps_hash)
}

fn (i ArxmlInputs) snapshot() !ArxmlSnapshot {
	mut parts := []string{}
	mut srcs := []arxmodel.Source{cap: i.files.len}
	mut shas := []string{cap: i.files.len}
	mut reals := []string{cap: i.files.len + i.deps.len}
	for f in i.files {
		real := os.real_path(f)
		data := os.read_bytes(f)!
		sha := sha256.sum(data).hex()
		srcs << arxmodel.Source{
			path: f
			data: data
		}
		shas << sha
		reals << real
		parts << '${real}=${sha}'
	}
	for f in i.deps {
		reals << os.real_path(f)
	}
	deps := i.deps_hash()
	parts << '+${deps}'
	parts << 'rules=${i.opts.schema_dir};${i.opts.schema};${i.opts.rules_file};${i.opts.policy}'
	// where the files came from, which a policy filter's relative file glob is read from: one
	// set of files reached by two expressions may be filtered two ways
	roots := 'roots=' + i.opts.roots.map(os.real_path(it)).join(';')
	parts << roots
	return ArxmlSnapshot{
		srcs: srcs
		set:  ArxmlSet{
			files:  i.files
			sha256: shas
			read:   reals.clone()
		}
		key:  reals.join('\n') + '\n' + roots
		base: sha256.hexhash(parts.join('\n'))
		deps: deps
	}
}

// deps_hash is a SHA-256 over every dependency's real path and content. The ARXML bytes are
// parsed from the snapshot; the rules, policy, configuration and schema files the merge reads
// again by path, so the read is checked against this after it (load_inputs).
fn (i ArxmlInputs) deps_hash() string {
	mut parts := []string{cap: i.deps.len}
	for f in i.deps {
		// a dependency that cannot be read is one: absent, it is no change until it appears
		sha := if data := os.read_bytes(f) { sha256.sum(data).hex() } else { 'unread' }
		parts << '${os.real_path(f)}=${sha}'
	}
	return sha256.hexhash(parts.join('\n'))
}

// with_extra is a fingerprint with the content of the files only a read found: `path<US>sha`
// each (extra_sep), as recorded; its current content where reread.
fn with_extra(base string, extra []string) string {
	return if extra.len == 0 { base } else { sha256.hexhash(base + '\n' + extra.join('\n')) }
}

// extra_sep separates an extra file's path from its hash: a byte no path holds.
const extra_sep = '\x1f'

// extra_now is each extra file as it is now: `path<US>sha`, an empty sha for one that cannot be
// read.
fn extra_now(extra []string) []string {
	return extra.map(fn (e string) string {
		path := e.all_before_last(extra_sep)
		data := os.read_bytes(path) or { return path + extra_sep }
		return path + extra_sep + sha256.sum(data).hex()
	})
}

// fingerprint is a SHA-256 over every input's path and content, in order: a change to any file
// the description is read from is a change to the description — a schema imported from outside
// the schema directory included, once a read has found it.
pub fn (i ArxmlInputs) fingerprint() !string {
	snap := i.snapshot()!
	arxml_cache_mu.lock()
	extra := if c := arxml_cache[snap.key] { c.extra } else { []string{} }
	arxml_cache_mu.unlock()
	return with_extra(snap.base, extra_now(extra))
}

// load_arxml_set reads the system description the input set at paths makes, merged by opts.
pub fn load_arxml_set(paths []string, opts arxmodel.OpenOptions) !(Arxml, ArxmlSet) {
	inputs := ArxmlInputs{
		...inputs_of(paths, opts, [])!
		named: paths.clone()
		given: opts
	}
	a, _, set := load_inputs(inputs)!
	return a, set
}

// load_inputs reads a description from its inputs, once per content of all of them (the cache:
// a real file is seconds and hundreds of MB to parse, and a project opens each channel's
// databases several times per Start), and returns the read, its fingerprint and the files read.
fn load_inputs(inputs ArxmlInputs) !(Arxml, string, ArxmlSet) {
	// inputs that changed during the read are expanded and read again: the model and its
	// fingerprint are of one content, or neither is returned
	mut cur := inputs
	for _ in 0 .. 3 {
		a, fp, set, stable := load_once(cur)!
		if stable {
			return a, fp, ArxmlSet{
				...set
				fingerprint: fp
			}
		}
		cur = inputs.again()!
	}
	return error('the system description changed during every read of it; try again')
}

// load_once is load_inputs's one attempt; not stable when a dependency changed during the
// read, which is then not cached.
fn load_once(inputs ArxmlInputs) !(Arxml, string, ArxmlSet, bool) {
	snap := inputs.snapshot()!
	key := snap.key
	for {
		arxml_cache_mu.lock()
		if c := arxml_cache[key] {
			// rereading the extra files outside the lock: they are few, and a schema is not small
			extra := c.extra
			arxml_cache_mu.unlock()
			fp := with_extra(snap.base, extra_now(extra))
			arxml_cache_mu.lock()
			if c2 := arxml_cache[key] {
				if c2.sha == fp {
					arxml_cache_hits++
					arxml_cache_mu.unlock()
					if c2.err != '' {
						return error(c2.err)
					}
					return with_set_notes(c2.a, inputs.warnings), fp, snap.set, true
				}
			}
		}
		if key !in arxml_cache_inflight {
			arxml_cache_inflight[key] = true
			arxml_cache_mu.unlock()
			break
		}
		// somebody is parsing these very files: wait for their answer instead of parsing again
		arxml_cache_mu.unlock()
		time.sleep(10 * time.millisecond)
	}
	defer {
		arxml_cache_mu.lock()
		arxml_cache_inflight.delete(key)
		arxml_cache_mu.unlock()
	}
	a := read_arxml(snap.srcs, inputs.opts) or {
		// remembered under the same inputs and content, so repaired bytes retry and the same
		// broken bytes do not cost seconds and hundreds of MB per rebuild. Not for a merge by
		// schema: a failed schema read does not say which files it read (arxmodel#12), so a
		// repaired import would go unseen
		if inputs.opts.schema_dir != '' || inputs.opts.schema != '' {
			return err
		}
		arxml_cache_mu.lock()
		arxml_cache[key] = ArxmlCached{
			sha: snap.base
			err: err.msg()
		}
		arxml_cache_mu.unlock()
		return err
	}
	// what the read was of is what the inputs still say: the model file and the lists expand
	// as they did, and the files the merge reread by path hash as they did
	now := inputs.again() or { return a, '', snap.set, false }
	if !inputs.same(now) || now.deps_hash() != snap.deps {
		return a, '', snap.set, false
	}
	// the rule files the inputs do not name are inputs too, found by this read
	named := snap.set.read
	mut seen := map[string]bool{}
	mut outside := []string{}
	for f in a.report.rule_files {
		real := os.real_path(f)
		if real !in named && real !in seen {
			seen[real] = true
			outside << os.abs_path(f)
		}
	}
	outside.sort()
	extra := extra_now(outside.map(it + extra_sep))
	fp := with_extra(snap.base, extra)
	arxml_cache_mu.lock()
	arxml_cache[key] = ArxmlCached{
		sha:   fp
		extra: extra
		a:     a
	}
	arxml_cache_mu.unlock()
	return with_set_notes(a, inputs.warnings), fp, snap.set, true
}

// with_set_notes is a read with what its input set said (a glob or a directory that matched no
// .arxml file): a model read partly because a path named nothing is said so.
fn with_set_notes(a Arxml, warnings []string) Arxml {
	if warnings.len == 0 {
		return a
	}
	mut report := a.report
	report.notes = warnings.map('input: ${it}')
	report.notes << a.report.notes
	return Arxml{
		...a
		report: report
	}
}


// arxml_cache_hit_count is how many loads the cache answered — for the test that pins it.
pub fn arxml_cache_hit_count() int {
	arxml_cache_mu.lock()
	defer {
		arxml_cache_mu.unlock()
	}
	return arxml_cache_hits
}

// parse_arxml parses ARXML text. Pure (no I/O) so it is directly unit-testable.
pub fn parse_arxml(text string) !Arxml {
	return read_arxml([arxmodel.Source{
		path: 'arxml'
		data: unsafe { text.str.vbytes(text.len) }
	}], arxmodel.OpenOptions{})
}

// read_arxml reads one system description from the files it is made of, merged into one model
// by arxmodel (a package, a cluster or an ECU may be described across several files). Every
// file must be an AUTOSAR 4.x document.
pub fn read_arxml(srcs []arxmodel.Source, opts arxmodel.OpenOptions) !Arxml {
	mut o := arxmodel.open_sources(srcs, opts) or {
		return error(if opts.schema_dir != '' || opts.schema != '' || opts.rules_file != '' {
			err.msg()
		} else {
			'not XML: ${err}'
		})
	}
	defer {
		o.free()
	}
	for d in o.model.set.docs {
		root := d.root_node()
		if root.local_name() != 'AUTOSAR' {
			return error('${where(o, d)}root element is <${root.name()}>, not <AUTOSAR>')
		}
		// the namespace the ROOT is in, whatever prefix spells it: 3.x (autosar.org/3.x.y)
		// renames half the elements this walk names, so nothing below would match — say so
		// rather than returning an empty database
		ns := d.ns_uri(d.ns_of(root.i))
		if ns != '' && !ns.contains('autosar.org/schema/r4') {
			return error('${where(o, d)}AUTOSAR schema ${ns} is not 4.x')
		}
	}
	mut r := &ArxmlReader{
		o: o
	}
	r.report.merged_by = o.rules
	r.report.rule_files = o.rule_files.clone()
	for n in o.notes {
		r.report.notes << n
	}
	r.note_schema()
	r.note_merge()
	r.check_leaves(o.root(), '', '') // every leaf the table names, once, before anything reads it
	r.count_ignored()
	r.name_ecus()
	r.load_e2e()
	r.load_pdu_groups()
	mut clusters := []ArxmlCluster{}
	for path in r.kind_paths('CAN-CLUSTER') {
		clusters << r.load_cluster(path)
	}
	named := r.name_clusters(clusters)
	return Arxml{
		clusters:  named
		report:    r.report
		ecu_names: r.ecus.clone()
	}
}

// where names a file in a message about it, when the model has more than one.
fn where(o &arxmodel.Opened, d &flatxml.Doc) string {
	return if o.model.set.docs.len > 1 { '${d.path}: ' } else { '' }
}

// --- the walk ----------------------------------------------------------------------------

// Element kinds seen in a file and deliberately not extracted. Counted whether or not a frame
// leads to them: the report is about the FILE, so a reader of it knows what the export lacks.
const arxml_ignored_kinds = [
	'LIN-UNCONDITIONAL-FRAME',
	'LIN-SPORADIC-FRAME',
	'LIN-EVENT-TRIGGERED-FRAME',
	'MULTIPLEXED-I-PDU',
	'CONTAINER-I-PDU',
	'N-PDU',
	'NM-PDU',
	'DCM-I-PDU',
	'USER-DEFINED-I-PDU',
	'GENERAL-PURPOSE-I-PDU',
	'GENERAL-PURPOSE-PDU',
	'I-SIGNAL-GROUP',
	'LIN-CLUSTER',
	'FLEXRAY-CLUSTER',
	'ETHERNET-CLUSTER',
	'J-1939-CLUSTER', // a whole bus, discarded; counted, or the file read as complete (round 28)
	'END-TO-END-PROTECTION-VARIABLE-PROTOTYPE',
	'SO-AD-ROUTING-GROUP',
	'SOCKET-CONNECTION-BUNDLE',
]

struct ArxmlReader {
mut:
	o       &arxmodel.Opened = unsafe { nil } // the files, merged, and their elements by path
	e2e     map[string]ArxmlE2e   // protected I-SIGNAL-I-PDU path -> its protection
	pdu_out map[string][]string   // I-SIGNAL-I-PDU path -> ECUs whose OUT I-PDU group carries it
	pdu_in  map[string][]string   // ... and whose IN group does
	compu   map[string]ArxmlScale // COMPU-METHOD path -> its scale, read once
	ecus    map[string]string     // ECU-INSTANCE path -> the name it goes by (package-qualified when shared)
	report  ArxmlReport
}

// node_at is the element at an AUTOSAR path. Several elements holding one path is the file's
// own defect, said once by note_merge; the first is read.
fn (r &ArxmlReader) node_at(path string) ?flatxml.MNode {
	n := r.o.at(path)
	return if n.ok() { n } else { none }
}

// kind_paths are the paths of every identifiable element of a kind, in document order.
fn (r &ArxmlReader) kind_paths(kind string) []string {
	return r.o.of_kind(kind).map(r.o.path_of(it))
}

// note_merge says what merging the files found: an element two of them describe differently,
// a path several elements hold — the first is what is read.
fn (mut r ArxmlReader) note_merge() {
	for path in r.o.index.dup() {
		r.report.notes << '${path}: held by ${r.o.holders(path).len} elements; the first is read'
	}
	// what the policy rates `ignore` (an item the schema keys, written without its key) is
	// ordinary in real files and says nothing about what this reader extracted
	for f in r.o.findings {
		if f.severity != .ignore {
			r.report.notes << '${f.path}: ${f.message}'
		}
	}
	for x in r.o.repeated {
		r.report.notes << '${x.all_before(': ')}: described more than once in one file, read as one (${x.all_after(': ')})'
	}
}

fn (mut r ArxmlReader) count_ignored() {
	for k in arxml_ignored_kinds {
		n := r.o.of_kind(k).len
		if n > 0 {
			r.report.ignored[k] = n
		}
	}
}

// deref follows a `*-REF` child of `n` named `tag`, returning the target and its path, and
// recording a dangling one against `from` (the referrer's path, for the report).
fn (mut r ArxmlReader) deref(n flatxml.MNode, tag string, from string) ?(flatxml.MNode, string) {
	ref := child(n, tag) or { return none }
	return r.deref_node(ref, from)
}

fn (mut r ArxmlReader) deref_node(ref flatxml.MNode, from string) ?(flatxml.MNode, string) {
	target := el_text(ref)
	if t := r.node_at(target) {
		return t, target
	}
	dest := ref.attr('DEST')
	r.report.unresolved << '${from} ${lname(ref)} -> ${target} (${if dest == '' { '?' } else { dest }})'
	return none
}

fn (r ArxmlReader) path_of(n flatxml.MNode, fallback string) string {
	if p := r.o.index.path_of(n.i) {
		return p
	}
	if sn := child(n, 'SHORT-NAME') {
		return '${fallback}/${el_text(sn)}'
	}
	return fallback
}

// ecu_of climbs a port path (/ECUs/ECU_A/Conn/PortOut) to the ECU-INSTANCE that owns it.
fn (r ArxmlReader) ecu_of(port_path string) ?string {
	mut p := port_path
	for p.len > 0 {
		if n := r.ecus[p] {
			return n
		}
		i := p.last_index('/') or { return none }
		p = p[..i]
	}
	return none
}

// package_qualified is the name a package-scoped SHORT-NAME goes by when another package
// uses the same one: the package path joined by `_`, then the name — `Other_F` for
// /Other/F. Identifier-safe, deterministic, and said in the report wherever it is applied.
fn package_qualified(path string) string {
	pkg := path.trim_left('/').all_before_last('/').replace('/', '_')
	return '${pkg}_${path.all_after_last('/')}'
}

// claim_name hands out `want` if nobody in this namespace has it, else `want_2`, `want_3`…
// — because package qualification alone is not injective (/A_B/F and /A/B_F both qualify to
// A_B_F, and a plain /C/A_Node is spelled like a qualified /A/Node), so every name is
// allocated against the set already given out. Deterministic in document order.
fn claim_name(mut taken map[string]bool, want string) string {
	mut name := want
	mut i := 2
	for (name in taken) {
		name = '${want}_${i}'
		i++
	}
	taken[name] = true
	return name
}

// name_ecus decides what every ECU-INSTANCE is called: its SHORT-NAME, unless another
// package has an ECU of the same SHORT-NAME — a legal AUTOSAR shape that, reduced to the
// last path component, would fold two ECUs into one sender and one `--ecu` selection.
fn (mut r ArxmlReader) name_ecus() {
	r.ecus = allocate_names(r.kind_paths('ECU-INSTANCE'))
	for p in r.kind_paths('ECU-INSTANCE') {
		short := p.all_after_last('/')
		if r.ecus[p] == 'Vector__XXX' {
			// the DBC's placeholder for "no transmitter": an ECU that legitimately bears the
			// name would be normalised away by senders() and simulate nothing, and a DBC round
			// trip would lose it as the sender — so it gets a collision-free exported name and
			// a note (codex on #273 round 27)
			mut taken := map[string]bool{}
			for _, n in r.ecus {
				taken[n] = true
			}
			nn := claim_name(mut taken, package_qualified(p))
			r.ecus[p] = nn
			r.report.notes << '${p}: ECU name Vector__XXX is the DBC placeholder for "no transmitter"; this ECU is exported as ${nn}'
			continue
		}
		if r.ecus[p] != short {
			r.report.notes << '${p}: ECU name ${short} is used by another package too; this one is ${r.ecus[p]}'
		}
	}
}

// load_pdu_groups reads the SECOND way a system description says who sends and who listens:
// each ECU-INSTANCE's ASSOCIATED-COM-I-PDU-GROUP-REFS name I-SIGNAL-I-PDU-GROUPs with a
// COMMUNICATION-DIRECTION and the I-SIGNAL-I-PDUs in them (groups may contain groups). The
// first way is the FRAME-PORTs on the frame triggering; a file may carry either or both, and
// cantools reads only this one, so both are read and unioned.
fn (mut r ArxmlReader) load_pdu_groups() {
	for ecu_path in r.kind_paths('ECU-INSTANCE') {
		ecu := r.node_at(ecu_path) or { continue }
		name := r.ecus[ecu_path] or { continue }
		for gref in descendants(ecu, 'ASSOCIATED-COM-I-PDU-GROUP-REF') {
			group, gpath := r.deref_node(gref, ecu_path) or { continue }
			r.collect_pdu_group(group, gpath, name, '', 0)
		}
	}
}

fn (mut r ArxmlReader) collect_pdu_group(group flatxml.MNode, group_path string, ecu string, dir_in string, depth int) {
	if depth > 8 {
		r.report.notes << '${group_path}: I-PDU groups nested deeper than 8, stopped'
		return
	}
	mut dir := child_text(group, 'COMMUNICATION-DIRECTION')
	if dir == '' {
		dir = dir_in
	}
	// DIRECT members only: a deep search would also visit a contained group's PDUs under
	// THIS group's direction, and the recursion below visits them again under their own —
	// an ECU that only receives a subgroup's PDU then transmitted it too
	if pdus := child(group, 'I-SIGNAL-I-PDUS') {
		for cond in children(pdus, 'I-SIGNAL-I-PDU-REF-CONDITIONAL') {
			pref := child(cond, 'I-SIGNAL-I-PDU-REF') or { continue }
			_, target := r.deref_node(pref, group_path) or { continue }
			if dir == 'OUT' {
				if ecu !in r.pdu_out[target] {
					r.pdu_out[target] << ecu
				}
			} else if dir == 'IN' {
				if ecu !in r.pdu_in[target] {
					r.pdu_in[target] << ecu
				}
			}
		}
	}
	if subs := child(group, 'CONTAINED-I-SIGNAL-I-PDU-GROUP-REFS') {
		for cref in children(subs, 'CONTAINED-I-SIGNAL-I-PDU-GROUP-REF') {
			sub, spath := r.deref_node(cref, group_path) or { continue }
			r.collect_pdu_group(sub, spath, ecu, dir, depth + 1)
		}
	}
}

// load_e2e collects every END-TO-END-PROTECTION into a map keyed by the protected PDU's path,
// so a frame can ask "is my PDU protected?" in one lookup.
fn (mut r ArxmlReader) load_e2e() {
	for set_path in r.kind_paths('END-TO-END-PROTECTION-SET') {
		set := r.node_at(set_path) or { continue }
		for prot in descendants(set, 'END-TO-END-PROTECTION') {
			prot_path := r.path_of(prot, set_path)
			profile := child(prot, 'END-TO-END-PROFILE') or {
				r.report.notes << '${prot_path}: END-TO-END-PROTECTION without an END-TO-END-PROFILE, skipped'
				continue
			}
			mut ids := []u32{}
			mut malformed := ''
			for d in descendants(profile, 'DATA-ID') {
				v := leaf_int('DATA-IDS', 'DATA-ID', el_text(d)) or {
					malformed = 'its ${err.msg()}'
					continue
				}
				ids << u32(v)
			}
			mut crc_off := 0
			mut ctr_off := 0
			mut hdr_off := 0
			for off in ['CRC-OFFSET', 'COUNTER-OFFSET', 'OFFSET'] {
				if child(profile, off) == none {
					continue
				}
				v := int_in(profile, off) or {
					malformed = 'its ${err.msg()}'
					continue
				}
				match off {
					'CRC-OFFSET' {
						crc_off = int(v)
					}
					'COUNTER-OFFSET' {
						ctr_off = int(v)
					}
					else {
						hdr_off = int(v)
					}
				}
			}
			if dm := child(profile, 'DATA-ID-MODE') {
				// the export branches on this string: a value the table refused must refuse the
				// export too, or the note says "not read" about what decided it (self-review of #280)
				if l := leaf_rule('END-TO-END-PROFILE', 'DATA-ID-MODE') {
					if why := leaf_reason(l, el_text(dm)) {
						malformed = 'its ${why}'
					}
				}
			}
			category := child_text(profile, 'CATEGORY')
			has_cc := child(profile, 'CRC-OFFSET') != none && child(profile, 'COUNTER-OFFSET') != none
			has_off := child(profile, 'OFFSET') != none
			if !has_cc && !(category == 'PROFILE_05' && has_off) {
				r.report.notes << '${prot_path}: ${category} declares no CRC-OFFSET/COUNTER-OFFSET (a fixed-header profile); its layout is not modelled'
			}
			e := ArxmlE2e{
				profile: category
				data_id: if ids.len > 0 { ids[0] } else { 0 }
				data_ids: ids
				data_id_mode: child_text(profile, 'DATA-ID-MODE')
				has_crc_counter: has_cc
				has_offset: has_off
				malformed: malformed
				crc_offset: crc_off
				counter_offset: ctr_off
				offset: hdr_off
			}
			for tgt in descendants(prot, 'END-TO-END-PROTECTION-I-SIGNAL-I-PDU') {
				ref := child(tgt, 'I-SIGNAL-I-PDU-REF') or {
					// a target with no reference is a contract that protects nothing, silently (#280)
					r.report.notes << '${prot_path}: END-TO-END-PROTECTION-I-SIGNAL-I-PDU without an I-SIGNAL-I-PDU-REF; it protects nothing'
					continue
				}
				_, pdu_path := r.deref_node(ref, prot_path) or { continue }
				if pdu_path in r.e2e {
					r.report.notes << '${pdu_path}: protected by more than one END-TO-END-PROTECTION, the first is kept'
					continue
				}
				// the window's own numbers, bounded like the profile's: a DATA-OFFSET of `invalid`
				// read as 0 and pointed the contract at the wrong bytes (round 40)
				mut window_bad := e.malformed
				mut d_off := 0
				mut d_len := 0
				if child(tgt, 'DATA-OFFSET') != none {
					d_off = int(int_in(tgt, 'DATA-OFFSET') or {
						window_bad = 'its ${err.msg()}'
						0
					})
				}
				if child(tgt, 'DATA-LENGTH') != none {
					d_len = int(int_in(tgt, 'DATA-LENGTH') or {
						window_bad = 'its ${err.msg()}'
						0
					})
				}
				r.e2e[pdu_path] = ArxmlE2e{
					...e
					malformed: window_bad
					data_offset: d_off
					data_length: d_len
				}
			}
		}
	}
}

// ArxmlPorts accumulates who sends and who listens for one frame, from both sources (frame
// ports, I-PDU groups) through one rule: the first OUT ECU is the sender, later ones are
// additional transmitters, IN ECUs are receivers — each once.
struct ArxmlPorts {
mut:
	sender    string
	tx_nodes  []string
	receivers []string
}

fn (mut p ArxmlPorts) tx(ecu string) {
	if p.sender == '' {
		p.sender = ecu
	} else if ecu != p.sender && ecu !in p.tx_nodes {
		p.tx_nodes << ecu
	}
}

fn (mut p ArxmlPorts) rx(ecu string) {
	if ecu !in p.receivers {
		p.receivers << ecu
	}
}

fn note_node(mut nodes []string, ecu string) {
	if ecu !in nodes {
		nodes << ecu
	}
}

fn (mut r ArxmlReader) load_cluster(path string) ArxmlCluster {
	cl := r.node_at(path) or { return ArxmlCluster{} }
	name := path.all_after_last('/')
	// the bus parameters sit at CAN-CLUSTER-VARIANTS/CAN-CLUSTER-CONDITIONAL, and a
	// depth-first search from the cluster would walk every triggering to find them
	// A cluster may carry several CAN-CLUSTER-CONDITIONAL variants (a variant-rich system
	// description); the bus and the frames are read from the FIRST, because reading the bus
	// from one variant and the frames from all of them describes a bus that exists in no
	// variant. The others are reported, not merged.
	mut baud := 0
	mut fd_baud := 0
	mut scope := cl
	if variants := child(cl, 'CAN-CLUSTER-VARIANTS') {
		conds := descendants(variants, 'CAN-CLUSTER-CONDITIONAL')
		if conds.len > 0 {
			scope = conds[0]
			baud = int(r.int_of(scope, 'BAUDRATE', path) or { 0 })
			if child(scope, 'CAN-FD-BAUDRATE') != none {
				fd_baud = int(r.int_of(scope, 'CAN-FD-BAUDRATE', path) or { 0 })
			}
		}
		if conds.len > 1 {
			r.report.notes << '${path}: ${conds.len} CAN-CLUSTER-CONDITIONAL variants; the first is read, the other ${conds.len - 1} are not'
		}
	}
	mut msgs := []Message{}
	mut frames := map[string]ArxmlFrame{}
	mut nodes := []string{}
	mut taken_names := map[string]bool{} // message names given out in this cluster
	// NAMES FIRST, over every frame this cluster triggers: a unique SHORT-NAME is reserved as
	// itself before any duplicate is qualified, as allocate_names does for clusters and ECUs.
	// One pass in document order handed `B_F` to the duplicate /B/F and then renamed the frame
	// whose own name is B_F to `C_B_F` (codex on #273 round 30). A second triggering of an id
	// already seen is skipped below and reserves nothing here.
	mut fpaths := []string{}
	mut seen_keys := map[string]bool{}
	for ft in descendants(scope, 'CAN-FRAME-TRIGGERING') {
		// a QUIET lookup: the loop below reports a dangling FRAME-REF once, and this pass must
		// not report it a second time — and ONLY admissible triggerings, by the same predicate
		// the import pass refuses with, or a rejected /A/F reserved `F` and the imported /B/F
		// came out `B_F` (round 37)
		fp := el_text(child(ft, 'FRAME-REF') or { continue })
		fnode := r.node_at(fp) or { continue }
		adm := frame_admission(ft, fnode, child_text(fnode, 'SHORT-NAME'))
		if adm.refusal != '' {
			continue
		}
		k := frame_key(adm.id, adm.ext)
		if k in seen_keys || fp in fpaths {
			continue
		}
		seen_keys[k] = true
		fpaths << fp
	}
	frame_names := allocate_names_first_keeps(fpaths)
	// every allocated name is TAKEN before any is given out, so a frame triggered under two ids
	// (its second occurrence suffixed below) cannot take a name reserved for a frame not yet
	// reached — `/A/F` twice and then `/B/F_2` gave the repeat `F_2` and the real F_2 `F_2_2`
	// (round 32). A path's FIRST occurrence takes its own allocation as it stands
	for _, n in frame_names {
		taken_names[n] = true
	}
	mut seen_fpaths := map[string]bool{}
	for ft in descendants(scope, 'CAN-FRAME-TRIGGERING') {
		ft_path := r.path_of(ft, path)
		frame, fpath := r.deref(ft, 'FRAME-REF', ft_path) or {
			if child(ft, 'FRAME-REF') == none {
				r.report.notes << '${ft_path}: CAN-FRAME-TRIGGERING without a FRAME-REF, skipped'
			}
			continue
		}
		mut fname := child_text(frame, 'SHORT-NAME')
		adm := frame_admission(ft, frame, fname)
		if adm.refusal != '' {
			r.report.notes << '${ft_path}: ${adm.refusal}'
			continue
		}
		id := adm.id
		ext := adm.ext
		dlc := adm.dlc
		key := frame_key(id, ext)
		if key in frames {
			r.report.notes << '${ft_path}: a second triggering for id 0x${id:X} (${fname}); the first is kept'
			continue
		}
		// a message NAME is an identity to everything downstream (the generator picker, the
		// protect: map), and AUTOSAR scopes a frame's SHORT-NAME per package — a second frame
		// of the same name at another id is qualified by its package, and said, rather than
		// shadowing the first
		want := frame_names[fpath] or { fname }
		claimed := if fpath in seen_fpaths { claim_name(mut taken_names, want) } else { want }
		seen_fpaths[fpath] = true
		if claimed != fname {
			r.report.notes << '${ft_path}: frame name ${fname} is already used by another id in this cluster; this one is ${claimed}'
			fname = claimed
		}
		mut info := ArxmlFrame{
			fd:     adm.fd
			either: adm.either
		}
		// the format the behaviours state: CAN-FD switching its bit rate where the cluster's data
		// rate differs from its arbitration rate (project.origination_framing's rule), CAN-20
		// classic, neither (no behaviour, or RX ANY) none
		format := if !adm.stated {
			MsgFormat.unstated
		} else if !adm.fd {
			MsgFormat.classic
		} else if fd_baud > 0 && fd_baud != baud {
			MsgFormat.fd_brs
		} else {
			MsgFormat.fd
		}

		// who sends, who listens: the frame ports on the triggering, by direction
		mut ports := ArxmlPorts{}
		for pref in descendants(ft, 'FRAME-PORT-REF') {
			port, port_path := r.deref_node(pref, ft_path) or { continue }
			ecu := r.ecu_of(port_path) or { continue }
			dir := child_text(port, 'COMMUNICATION-DIRECTION').trim_space()
			if child(port, 'COMMUNICATION-DIRECTION') == none {
				r.report.notes << '${port_path}: no COMMUNICATION-DIRECTION; the port is not read'
				continue
			}
			if dir !in ['OUT', 'IN'] {
				// read as IN, a malformed sender port left the frame with no transmitter (round 42)
				// which value it was, check_leaves said
				continue
			}
			note_node(mut nodes, ecu)
			if dir == 'OUT' {
				ports.tx(ecu)
			} else {
				ports.rx(ecu)
			}
		}
		// and the I-PDU ports on the PDU triggerings this frame triggering references: a system
		// description may declare its endpoints there ALONE, with no frame ports at all, and a
		// frame with no sender simulates nothing (codex on #273 round 15). An OUT port sends the
		// frame; an IN port listens to ITS PDU only — so on a frame mapping several PDUs the IN
		// side is kept per PDU (by the triggering's I-PDU-REF) and reaches only that PDU's
		// signals, like an I-PDU group's receivers do, and the frame keeps the union (round 16)
		mut pdu_port_rx := map[string][]string{}
		for tref in descendants(ft, 'PDU-TRIGGERING-REF') {
			trig, trig_path := r.deref_node(tref, ft_path) or { continue }
			mut ipdu_path := ''
			mut ipdu_unresolved := false
			if iref := child(trig, 'I-PDU-REF') {
				if _, ip := r.deref_node(iref, trig_path) {
					ipdu_path = ip
				} else {
					ipdu_unresolved = true // the dereference recorded it
				}
			}
			for pref in descendants(trig, 'I-PDU-PORT-REF') {
				port, port_path := r.deref_node(pref, trig_path) or { continue }
				ecu := r.ecu_of(port_path) or { continue }
				dir := child_text(port, 'COMMUNICATION-DIRECTION').trim_space()
				if child(port, 'COMMUNICATION-DIRECTION') == none {
					r.report.notes << '${port_path}: no COMMUNICATION-DIRECTION; the port is not read'
					continue
				}
				if dir !in ['OUT', 'IN'] {
					// which value it was, check_leaves said
					continue
				}
				note_node(mut nodes, ecu)
				if dir == 'OUT' {
					ports.tx(ecu)
				} else if ipdu_unresolved {
					// the port listened to a PDU this file cannot resolve: NOT the frame's
					// receiver, which would claim every other mapped PDU's signals for it
					// (round 49). The ECU is still a node; the unresolved list says the rest
					continue
				} else if ipdu_path == '' {
					ports.rx(ecu) // no PDU to scope it to: the frame's
				} else if ecu !in pdu_port_rx[ipdu_path] {
					pdu_port_rx[ipdu_path] << ecu
				}
			}
		}

		// the frame ports' receivers listen to the WHOLE frame; a PDU's I-PDU-group receivers
		// listen to that PDU's signals only, which is what the signals carry (a DBC states
		// receivers per signal) — the frame's receivers stay the union
		frame_rx := ports.receivers.clone()
		// the PDU behind the frame. A frame may map several; their signals all belong to the
		// message, but ArxmlFrame holds ONE timing and ONE protection, so the first PDU's are
		// kept and the rest are reported rather than letting document order decide silently.
		mut sigs := []Signal{}
		mut pdus := 0
		mut trigger_note := '' // the first PDU's path, where its timing sends on a change
		mut sig_paths := []string{} // one per entry of `sigs`: named LAST, over the whole message
		for pm in descendants(frame, 'PDU-TO-FRAME-MAPPING') {
			pref := child(pm, 'PDU-REF') or {
				// a mapping with no reference is a frame with no signals and no word why (round 40)
				r.report.notes << '${ft_path}: PDU-TO-FRAME-MAPPING ${child_text(pm, 'SHORT-NAME')} of frame ${fname} has no PDU-REF; not read'
				continue
			}
			pdu, pdu_path := r.deref_node(pref, r.path_of(pm, '/' + fname)) or { continue }
			// A PDU is a byte array laid into the frame at a BYTE; its PACKING-BYTE-ORDER only
			// says how START-POSITION counts that byte — the LSB of it (MOST-SIGNIFICANT-
			// BYTE-LAST, bit 8k) or the MSB (MOST-SIGNIFICANT-BYTE-FIRST, bit 8k+7), and real
			// exports write 0 either way. Both land on byte k = position / 8, so the PDU's
			// bytes are never reversed by it. Verified on a SystemWeaver export whose only
			// CAN PDU is packed MSB-first: cantools reads it the same way. A position that
			// is neither is not byte-aligned, which no PDU layout is — said.
			// VALIDATED BEFORE the byte normalisation below, bounded: -1 rounded to byte 0, -8 with
			// a signal at 16 came out at frame bit 8, a missing or non-numeric position read as 0
			// shifted every signal of the PDU, and an overflowing one did the same (rounds 38–40)
			pdu_pos := int(r.int_of(pm, 'START-POSITION', '${ft_path}: PDU ${child_text(pdu, 'SHORT-NAME')}') or {
				continue
			})
			pdu_off := (pdu_pos / 8) * 8
			// the WHOLE PDU inside the frame, not only its first byte: an 8-byte PDU at byte 4 of
			// an 8-byte frame imported its first four bytes of signals and lost the rest (#280)
			if plen := int_in(pdu, 'LENGTH') {
				if pdu_off + int(plen) * 8 > dlc * 8 {
					r.report.notes << '${ft_path}: PDU ${child_text(pdu, 'SHORT-NAME')} (${plen} bytes) at byte ${pdu_off / 8} runs past the ${dlc}-byte frame ${fname}; not read'
					continue
				}
			}
			if pdu_pos % 8 != 0 && pdu_pos % 8 != 7 {
				r.report.notes << '${ft_path}: PDU ${child_text(pdu, 'SHORT-NAME')} starts at bit ${pdu_pos} of frame ${fname}, not on a byte; read from byte ${pdu_pos / 8}'
			}
			pdus++
			first_pdu := pdus == 1
			if !first_pdu {
				r.report.notes << "${ft_path}: frame ${fname} maps ${pdus} PDUs; the signals of ${child_text(pdu, 'SHORT-NAME')} are read, its timing and protection are not (the first PDU's are kept)"
			} else {
				info.pdu = child_text(pdu, 'SHORT-NAME')
				info.pdu_kind = attr_or(pref, 'DEST', lname(pdu))
			}
			// network management reads the NM-PDU wherever the frame maps it, to its own end
			if info.nm_byte < 0 && attr_or(pref, 'DEST', lname(pdu)) == 'NM-PDU' {
				info.nm_byte = pdu_off / 8
				info.nm_len = int(int_in(pdu, 'LENGTH') or { 0 })
			}
			mut sig_pdu := pdu
			mut sig_pdu_path := pdu_path
			if attr_or(pref, 'DEST', lname(pdu)) == 'SECURED-I-PDU' {
				// the authentic PDU is behind PAYLOAD-REF -> PDU-TRIGGERING -> I-PDU-REF;
				// followed ONCE here, and handed to the layout reader
				if child(pdu, 'PAYLOAD-REF') == none {
					// its signals, timing and layout all live behind that reference (round 41)
					r.report.notes << '${pdu_path}: SECURED-I-PDU without a PAYLOAD-REF; its authentic PDU cannot be found, no signals'
					continue
				}
				trig, _ := r.deref(pdu, 'PAYLOAD-REF', pdu_path) or { continue }
				iref := child(trig, 'I-PDU-REF') or {
					r.report.notes << '${pdu_path}: PAYLOAD-REF target has no I-PDU-REF, no signals'
					continue
				}
				sig_pdu, sig_pdu_path = r.deref_node(iref, pdu_path) or { continue }
				if first_pdu {
					// no layout at all from an unreadable authentic length: computed from a zero-byte
					// payload it advertised freshness and MAC positions at the wrong offsets (round 41)
					if authentic := r.int_of(sig_pdu, 'LENGTH', sig_pdu_path) {
						info.secoc = r.load_secoc(pdu, pdu_path, int(authentic), pdu_off)
					}
					if info.secoc != none {
						// CARRIED, NOT APPLIED, like E2E below — and with less behind it: the
						// native simulation has no SecOC stamping at all, so a simulated sender
						// of this frame puts its authentic bytes on the wire with freshness and
						// MAC as the frame's fill, which a conforming receiver rejects (round 18)
						r.report.notes << '${fname}: declares SecOC protection; carried to the fragment, but NOT applied by the native simulation, which has no SecOC stamping — freshness and MAC bytes go out as the bits no signal covers (the frame\'s fill)'
					}
				}
			}
			if lname(sig_pdu) != 'I-SIGNAL-I-PDU' {
				// N-PDU (ISO-TP), NM-PDU, container, multiplexed …: a real frame with a real
				// id, carried with no signals, exactly as a DBC would list it. Counted by
				// count_ignored, so nothing here is silent.
				continue
			}
			mut loaded, loaded_paths := r.load_signals(sig_pdu, sig_pdu_path, pdu_off)
			// INSIDE THE PAYLOAD, every bit of it: the two lists stay aligned through the filter
			mut pdu_sigs := []Signal{}
			for si, ls in loaded {
				if signal_fits_frame(ls, dlc) {
					pdu_sigs << ls
					sig_paths << loaded_paths[si]
				} else {
					r.report.notes << '${loaded_paths[si]}: ${ls.length}-bit signal at frame bit ${ls.start_bit} extends past the ${dlc}-byte frame ${fname}; not read'
				}
			}
			ubp := child_text(sig_pdu, 'UNUSED-BIT-PATTERN').trim_space()
			if ubp != '' {
				// the fill of every bit no signal maps (Message.fill), the first PDU's like its timing
				// and protection; read by its table row, so an overflowing pattern is said there (#280)
				if ubp_v := int_in(sig_pdu, 'UNUSED-BIT-PATTERN') {
					if ubp_v > 0xFF {
						r.report.notes << '${sig_pdu_path}: UNUSED-BIT-PATTERN ${ubp} is not a byte; not applied, so the unmapped bits take the row\'s fill, else 0'
					} else if first_pdu {
						info.fill = u8(ubp_v)
					} else if u8(ubp_v) != info.fill {
						r.report.notes << '${sig_pdu_path}: UNUSED-BIT-PATTERN ${ubp} differs from the first PDU of ${fname}; the frame is filled with the first PDU\'s (0x${info.fill:02X})'
					}
				} else {
					// what the value was, check_leaves said; the consequence is the same
					r.report.notes << '${sig_pdu_path}: UNUSED-BIT-PATTERN ${ubp} is not applied, so the unmapped bits take the row\'s fill, else 0'
				}
			}
			mut pdu_rx := frame_rx.clone()
			for ecu in r.pdu_in[sig_pdu_path] {
				if ecu !in pdu_rx {
					pdu_rx << ecu
				}
			}
			// the I-PDU ports' IN side, scoped to this PDU: the triggering names the MAPPED PDU
			// (the secured one, for SecOC), the signals sit behind it — either key is this PDU
			for pk in [pdu_path, sig_pdu_path] {
				for ecu in pdu_port_rx[pk] {
					if ecu !in pdu_rx {
						pdu_rx << ecu
					}
				}
			}
			for mut s in pdu_sigs {
				s.receivers = pdu_rx.clone()
			}
			sigs << pdu_sigs
			if first_pdu {
				tm := r.load_timing(sig_pdu, sig_pdu_path)
				info.tx_mode = tm.tx_mode
				info.cycle_ms = tm.cycle_ms
				info.min_delay_ms = tm.min_delay_ms
				info.repetitions = tm.repetitions
				info.repetition_ms = tm.repetition_ms
				if tm.tx_mode in ['event', 'mixed'] {
					// said below, once the frame is known to have a sender and signals
					trigger_note = sig_pdu_path
				}
				if tm.repetitions > 0 && tm.repetition_ms <= 0 {
					// repetitions with no period between them: spaced as the simulation spaces a
					// change send with no fast cycle
					r.report.notes << '${sig_pdu_path}: event-controlled timing repeats a change ${tm.repetitions} more times with no REPETITION-PERIOD; the simulation spaces them by the MINIMUM-DELAY, else by its default change gap'
				}
				if tm.offset_ms > 0 {
					// the phase between cyclic frames: the simulation starts every cyclic frame at
					// 0, and the fragment carries no phase either (round 18)
					r.report.notes << '${sig_pdu_path}: cyclic TIME-OFFSET ${tm.offset_ms} ms is not modelled; the simulation starts every cyclic frame at 0, and the fragment carries no phase'
				}
				if e := r.e2e[sig_pdu_path] {
					// APPLIED when it can be stated: the contract goes onto Message.e2e (#271),
					// which the simulation stamps; one that cannot is said below, by the same
					// predicate the export refuses with
					info.e2e = ArxmlE2e{
						...e
						pdu_offset: pdu_off
					}
				}
			}
			// the I-PDU-group answer to who sends and who listens, unioned with the ports'
			for ecu in r.pdu_out[sig_pdu_path] {
				note_node(mut nodes, ecu)
				ports.tx(ecu)
			}
			for ecu in r.pdu_in[sig_pdu_path] {
				note_node(mut nodes, ecu)
				ports.rx(ecu)
			}
			for pk in [pdu_path, sig_pdu_path] {
				for ecu in pdu_port_rx[pk] {
					ports.rx(ecu)
				}
			}
		}
		info.receivers = ports.receivers
		if trigger_note != '' && sigs.len > 0 && (ports.sender != '' || ports.tx_nodes.len > 0) {
			// the timing goes onto the Message (arxml_send_type), so the simulation sends a change
			// and its repetitions as the ECU does (#339); what it cannot tell is WHICH signals
			// trigger: COM sends on a change of a TRIGGERED signal only, TRANSFER-PROPERTY is not
			// read, and a frame mapping several PDUs takes the first PDU's timing for all of them
			r.report.notes << '${trigger_note}: event-controlled timing; the simulation sends frame ${fname} on a change of any of its signals, since TRANSFER-PROPERTY (which signals trigger a send) is not read'
		}
		// NAMES LAST, over the whole message (round 30): a unique SHORT-NAME is reserved as itself
		// before any duplicate is qualified — one pass in mapping order gave the duplicate /B/V
		// the name `B_V` and renamed the signal whose own name is B_V. A signal name is how
		// everything downstream addresses it, and a DBC refuses a duplicate SG_, so what
		// allocate_names cannot separate (one signal mapped twice) claim_name still does
		// over the DISTINCT paths: one signal mapped twice is one allocation, and the claim
		// below is what tells the two mappings apart (`V`, `V_2`) — allocating per occurrence
		// let the second overwrite the first's name with a qualified one (round 31)
		mut distinct := []string{}
		for sp in sig_paths {
			if sp !in distinct {
				distinct << sp
			}
		}
		sig_names := allocate_names_first_keeps(distinct)
		// seeded with every allocation, so a repeated mapping's suffix cannot take a name
		// reserved for a signal not yet reached (`/A/V` twice, then `/B/V_2` — round 32)
		mut taken_sigs := map[string]bool{}
		for _, n in sig_names {
			taken_sigs[n] = true
		}
		mut seen_sigs := map[string]bool{}
		for i, mut s in sigs {
			wanted := sig_names[sig_paths[i]] or { s.name }
			given := if sig_paths[i] in seen_sigs {
				claim_name(mut taken_sigs, wanted)
			} else {
				wanted
			}
			seen_sigs[sig_paths[i]] = true
			if given != s.name {
				r.report.notes << '${sig_paths[i]}: signal name ${s.name} is already used in this message; this one is ${given}'
				s.name = given
			}
		}
		send_name := arxml_send_type(info.tx_mode, info.repetitions, info.min_delay_ms)
		msg := Message{
			name: fname
			id: id
			ext: ext
			dlc: dlc
			sender: ports.sender
			tx_nodes: ports.tx_nodes
			cycle_ms: info.cycle_ms
			// the first PDU's timing, as a DBC's GenMsg* attributes put it on the model (#339)
			send_type_name: send_name
			send_type: send_type_of(send_name)
			cycle_fast_ms: info.repetition_ms
			repetitions: info.repetitions
			delay_ms: info.min_delay_ms
			format: format
			signals: sigs
			fill: info.fill
		}
		if e := info.e2e {
			// what the DBC attributes cannot say, by the SAME predicate the export refuses with
			// (e2e_export_refusal): the fragment carries the contract, a DBC-only consumer never
			// sees the fragment, and the DBC would otherwise lose it without a word (rounds 26–27)
			why := e2e_export_refusal(msg, e)
			if why != '' {
				// and the simulation, which stamps what Message.e2e carries, sends it unprotected:
				// a simulated transmitter the declared receiver would reject (round 17)
				r.report.notes << '${fname}: its E2E contract is neither applied by the simulation nor carried as DBC attributes — ${why}; the fragment names the contract'
			} else if !dbc_exports_profile(e2e_profile_primitive(e.profile)) {
				// applied here, but the export leaves it out of the DBC blobly_emb builds from
				r.report.notes << '${fname}: its E2E ${e.profile} contract is applied by the simulation but not exported as DBC attributes — blobly_emb implements Profiles 1 and 5 only'
			}
		}
		msgs << msg
		frames[key] = info
	}
	// the E2E contract onto the model, as a DBC's attributes put it there (#271): the ONE
	// predicate the export answers by, so a message carries exactly what the export writes
	probe := ArxmlCluster{
		db:     Database{
			messages: msgs
		}
		frames: frames
	}
	for i, m in msgs {
		if s := probe.e2e_signals(m) {
			msgs[i].e2e = [
				E2eDecl{
					counter:     s.counter
					crc:         s.crc
					profile:     s.profile
					data_id:     s.data_id
					has_data_id: true
				},
			]
		}
	}
	return ArxmlCluster{
		name: name
		path: path
		baudrate: baud
		fd_baudrate: fd_baud
		db: Database{
			messages: msgs
			nodes: nodes
		}
		frames: frames
	}
}

// arxml_send_type is a transmission mode as a GenMsgSendType choice the writer declares
// (send_type_choices) and send_type_of reads back to the same SendType: '' for none stated. The
// choice names what Vector's enum can: an event burst `spontaneousWithRepetition`, else a
// minimum delay `...WithDelay`; a delay beside a burst, or repetitions on a mixed PDU, have no
// choice of their own and are carried by GenMsgDelayTime / GenMsgNrOfRepetition alone.
fn arxml_send_type(mode string, repetitions int, delay_ms int) string {
	return match mode {
		'cyclic' {
			'cyclic'
		}
		'event' {
			if repetitions > 0 {
				'spontaneousWithRepetition'
			} else if delay_ms > 0 {
				'spontaneousWithDelay'
			} else {
				'spontaneous'
			}
		}
		'mixed' {
			if delay_ms > 0 { 'cyclicAndSpontaneousWithDelay' } else { 'cyclicAndSpontaneous' }
		}
		else {
			''
		}
	}
}

struct ArxmlTiming {
	tx_mode       string
	cycle_ms      int
	offset_ms     int // CYCLIC-TIMING TIME-OFFSET: the phase, which nothing downstream carries
	min_delay_ms  int
	repetitions   int // EVENT-CONTROLLED-TIMING: how many repeats a change sends
	repetition_ms int // … and how far apart
}

// load_timing reads the TRUE transmission mode of an I-SIGNAL-I-PDU: cyclic if it has a
// CYCLIC-TIMING, event if an EVENT-CONTROLLED-TIMING, mixed if both. The FALSE mode (what
// the PDU does when its mode condition is off) is not read: COM's mode switching is ECU
// configuration, and a bench needs the cadence the bus is expected to carry.
fn (mut r ArxmlReader) load_timing(pdu flatxml.MNode, pdu_path string) ArxmlTiming {
	specs := descendants(pdu, 'I-PDU-TIMING')
	if specs.len > 1 {
		// timing per configuration variant: the first is read, like every other variant
		// container here, and the rest are said (codex on #273 round 28)
		r.report.notes << '${pdu_path}: ${specs.len} I-PDU-TIMING specifications; the first is read, the others are not'
	}
	spec := first(pdu, 'I-PDU-TIMING') or { return ArxmlTiming{} }
	if first(spec, 'TRANSMISSION-MODE-FALSE-TIMING') != none {
		// COM's mode switching is ECU configuration this reader does not evaluate, so the TRUE
		// mode's cadence is what the bus is expected to carry — said, since the false branch
		// may be the active one on a given ECU (codex on #273 round 29)
		r.report.notes << "${pdu_path}: declares a TRANSMISSION-MODE-FALSE-TIMING too; the TRUE mode's timing is read and the mode condition is not evaluated"
	}
	min_delay := r.timing_ms(first_text(spec, 'MINIMUM-DELAY'), pdu_path, 'MINIMUM-DELAY')
	tt := first(spec, 'TRANSMISSION-MODE-TRUE-TIMING') or {
		return ArxmlTiming{
			min_delay_ms: min_delay
		}
	}
	mut cycle := 0
	mut offset := 0
	mut mode := ''
	if ct := first(tt, 'CYCLIC-TIMING') {
		if tp := first(ct, 'TIME-PERIOD') {
			cycle = r.timing_ms(first_text(tp, 'VALUE'), pdu_path, 'TIME-PERIOD')
		}
		if to := first(ct, 'TIME-OFFSET') {
			offset = r.timing_ms(first_text(to, 'VALUE'), pdu_path, 'TIME-OFFSET')
		}
		mode = 'cyclic'
	}
	mut reps := 0
	mut rep_ms := 0
	if ev := first(tt, 'EVENT-CONTROLLED-TIMING') {
		mode = if mode == 'cyclic' { 'mixed' } else { 'event' }
		if child(ev, 'NUMBER-OF-REPETITIONS') != none {
			reps = int(r.int_of(ev, 'NUMBER-OF-REPETITIONS', pdu_path) or { 0 })
		}
		if rp := first(ev, 'REPETITION-PERIOD') {
			rep_ms = r.timing_ms(first_text(rp, 'VALUE'), pdu_path, 'REPETITION-PERIOD')
		}
	}
	if mode in ['cyclic', 'mixed'] && cycle <= 0 {
		// cyclic in name only: the simulation sends on the cycle, and there is none (round 40);
		// a mixed PDU is still sent on a change
		what := if mode == 'mixed' { 'nothing on a cycle' } else { 'nothing' }
		r.report.notes << '${pdu_path}: CYCLIC-TIMING with no usable TIME-PERIOD; the simulation sends ${what} for this frame'
	}
	return ArxmlTiming{
		tx_mode: mode
		cycle_ms: cycle
		offset_ms: offset
		min_delay_ms: min_delay
		repetitions: reps
		repetition_ms: rep_ms
	}
}

// timing_ms converts a declared time to the model's whole milliseconds and SAYS when that
// loses something: a sub-millisecond period rounded to 0 would turn a cyclic frame into an
// event-driven one (period_ms <= 0 is "not cyclic" downstream), so a declared period is
// never less than 1 ms, and any value that is not a whole millisecond is noted.
fn (mut r ArxmlReader) timing_ms(s string, at string, what string) int {
	if s.trim_space() == '' {
		return 0
	}
	if !is_number(s) {
		// read as 0 through the lenient float parser, a `TIME-PERIOD` of `x` left a cyclic
		// frame with no cycle and the simulation sending nothing, without a word (round 40);
		// which value it was, check_leaves said
		return 0
	}
	secs := parse_num(s)
	if secs <= 0 {
		return 0
	}
	ms := seconds_to_ms(s)
	exact := f64(ms) / 1000.0
	if ms == 0 {
		r.report.notes << '${at}: ${what} ${s} s is below a millisecond; read as 1 ms'
		return 1
	}
	if secs != exact {
		r.report.notes << '${at}: ${what} ${s} s is not a whole millisecond; read as ${ms} ms'
	}
	return ms
}

// load_secoc reads a SECURED-I-PDU's layout; `authentic` is the payload PDU's length in bytes
// (the caller has already followed PAYLOAD-REF, so a dangling one is reported once) and
// `pdu_off` where the secured PDU sits in its frame, so the positions are frame-relative.
fn (mut r ArxmlReader) load_secoc(pdu flatxml.MNode, pdu_path string, authentic int, pdu_off int) ?ArxmlSecOc {
	props := first(pdu, 'SECURE-COMMUNICATION-PROPS') or {
		r.report.notes << '${pdu_path}: SECURED-I-PDU without SECURE-COMMUNICATION-PROPS, layout unknown'
		return none
	}
	// every length bounded and fallible: read as 0 or negative, the modulo checks below still
	// called the layout byte-aligned and the fragment showed `mac_len = 0` (round 40)
	fresh_tx := int(r.int_of(props, 'FRESHNESS-VALUE-TX-LENGTH', pdu_path) or { return none })
	auth_tx := int(r.int_of(props, 'AUTH-INFO-TX-LENGTH', pdu_path) or { return none })
	fresh_len := int(r.int_of(props, 'FRESHNESS-VALUE-LENGTH', pdu_path) or { return none })
	sec_id := u32(r.int_of(props, 'DATA-ID', pdu_path) or { return none })
	payload_freshness := child(props, 'AUTH-DATA-FRESHNESS-START-POSITION') != none
	if payload_freshness {
		r.report.notes << '${pdu_path}: AUTH-DATA-FRESHNESS (freshness taken from the payload) is not modelled; no byte layout is given'
	}
	fresh_bit := pdu_off + authentic * 8
	mac_bit := fresh_bit + fresh_tx
	// a byte layout (blobly_emb's fresh_pos/mac_pos/mac_len) can state this only if the
	// freshness is the trailing one this model assumes, fills whole bytes, AND the MAC does:
	// a 28-bit MAC rounded up to 4 bytes would describe a 32-bit one
	aligned := !payload_freshness && fresh_tx % 8 == 0 && auth_tx % 8 == 0
	if fresh_tx % 8 != 0 {
		r.report.notes << '${pdu_path}: a ${fresh_tx}-bit freshness puts the MAC at bit ${mac_bit}, not on a byte boundary; no byte layout is given'
	} else if auth_tx % 8 != 0 {
		r.report.notes << '${pdu_path}: a ${auth_tx}-bit MAC does not fill whole bytes; no byte layout is given'
	}
	// and the whole layout inside the SECURED PDU: authentic bytes, then freshness, then MAC —
	// positions past its LENGTH were advertised as a usable byte layout (round 42)
	secured_len := int(r.int_of(pdu, 'LENGTH', pdu_path) or { return none })
	if authentic * 8 + fresh_tx + auth_tx > secured_len * 8 {
		r.report.notes << '${pdu_path}: ${authentic} authentic bytes + ${fresh_tx}-bit freshness + ${auth_tx}-bit MAC exceed the ${secured_len}-byte secured PDU; no byte layout is given'
		return none
	}
	// (inside the FRAME too, by construction: the caller has refused a secured PDU that runs
	// past its frame before this is asked — #280's frame-bound finding is that rule's)
	return ArxmlSecOc{
		data_id: sec_id
		freshness_len: fresh_len
		freshness_tx_len: fresh_tx
		auth_info_tx_len: auth_tx
		authentic_len: authentic
		pdu_offset: pdu_off
		fresh_bit: fresh_bit
		mac_bit: mac_bit
		byte_aligned: aligned
		fresh_byte: fresh_bit / 8
		mac_byte: mac_bit / 8
		mac_len: auth_tx / 8
	}
}

// load_signals reads every I-SIGNAL-TO-I-PDU-MAPPING of an I-SIGNAL-I-PDU. `pdu_off` is the
// PDU's bit offset inside the frame, added to each start position — it is byte-aligned in
// any real file, so it shifts an Intel and a Motorola start alike.
fn (mut r ArxmlReader) load_signals(pdu flatxml.MNode, pdu_path string, pdu_off int) ([]Signal, []string) {
	mut out := []Signal{}
	mut paths := []string{} // the I-SIGNAL path of each entry of `out`, for the naming pass
	// the PDU's own length bounds its signals: the frame check alone let a 16-bit signal of a
	// one-byte PDU run into the PDU behind it (round 41). Unreadable, said and NO signals: a
	// bound that cannot be applied is not one that may be skipped (round 42)
	pdu_len := int(r.int_of(pdu, 'LENGTH', pdu_path) or { return out, paths })
	for m in descendants(pdu, 'I-SIGNAL-TO-I-PDU-MAPPING') {
		// a signal-GROUP mapping has no I-SIGNAL-REF; its members are mapped individually — and
		// a mapping with NEITHER reference maps nothing, which is said rather than skipped (#280)
		if child(m, 'I-SIGNAL-REF') == none {
			if child(m, 'I-SIGNAL-GROUP-REF') == none {
				r.report.notes << '${r.path_of(m, pdu_path)}: I-SIGNAL-TO-I-PDU-MAPPING with neither I-SIGNAL-REF nor I-SIGNAL-GROUP-REF; not read'
			}
			continue
		}
		isig, isig_path := r.deref(m, 'I-SIGNAL-REF', r.path_of(m, pdu_path)) or { continue }
		mut name := child_text(isig, 'SHORT-NAME')
		// missing, zero or malformed: no width to decode at, and `1 << (length - 1)` below it
		// would be a negative shift. Reported and left out, before its name is claimed (rounds
		// 33, 40); wider than 64 has its own line below
		length := int(r.int_of(isig, 'LENGTH', isig_path) or { continue })
		// read as 0 for want of a number, the signal landed at the PDU's first bit over whatever
		// sits there; negative, it indexed below the payload (rounds 35, 37, 40)
		in_pdu := int(r.int_of(m, 'START-POSITION', isig_path) or { continue })
		start := in_pdu + pdu_off
		packing := child_text(m, 'PACKING-BYTE-ORDER').trim_space()
		if packing == '' && child(m, 'PACKING-BYTE-ORDER') != none {
			// present and EMPTY is a value the table refused, and said (self-review of #280)
			continue
		}
		if packing == '' && length != 1 {
			// no order declared: a multi-bit signal's START-POSITION means its LSB in one order
			// and its MSB in the other, and its bytes read in two significances — so there is
			// nothing to read it by, and little-endian was an invention (round 51). A one-bit
			// signal has one bit in either reading
			r.report.notes << '${isig_path}: no PACKING-BYTE-ORDER; a ${length}-bit signal has no byte order to be read by, not read'
			continue
		}
		if packing !in ['', 'MOST-SIGNIFICANT-BYTE-FIRST', 'MOST-SIGNIFICANT-BYTE-LAST', 'OPAQUE'] {
			// read as little-endian, a typo in a big-endian mapping changed every value (round 41);
			// which value it was, check_leaves said
			continue
		}
		order := if packing == 'MOST-SIGNIFICANT-BYTE-FIRST' {
			ByteOrder.big_endian
		} else {
			ByteOrder.little_endian
		}
		// wider than the scalar model: read as bytes where it starts on a byte boundary and is
		// whole bytes long (Signal.kind), else reported and left out — BEFORE its name is claimed,
		// or a supported signal of the same name behind it is renamed for a collision with a
		// signal the database does not contain (round 19)
		wide := length > scalar_bits
		if wide && !Signal{
			start_bit:  start
			length:     length
			byte_order: order
		}.is_bytes() {
			r.report.notes << '${isig_path}: ${length}-bit signal is wider than the 64-bit scalar model and not whole bytes from a byte boundary; not read'
			continue
		}
		if child(m, 'UPDATE-BIT-POSITION') != none {
			// a receiver may treat the signal as not updated while the bit is clear, and a
			// simulated frame leaves every unlisted bit clear — said, since nothing sets it
			if ubit := int_in(m, 'UPDATE-BIT-POSITION') {
				r.report.notes << '${isig_path}: declares an update bit at bit ${ubit + pdu_off}; not modelled, a simulated frame leaves it clear'
			} else {
				r.report.notes << '${isig_path}: ${err.msg()}; the update bit is not modelled either way'
			}
		}
		// a byte signal carries bytes, not a quantity: no compu method, unit or range, as OPAQUE
		opaque := packing == 'OPAQUE' || wide
		if opaque && !wide {
			// a byte array, not a number: read as a little-endian integer the bytes round-trip
			// exactly, but the value has no numeric meaning and a factor or a range on it
			// would be fiction — said, so nobody scales it; and a COMPU-METHOD or DATA-CONSTR
			// the system signal carries is NOT applied either, or the bytes would be scaled on
			// the way out after all (round 20)
			r.report.notes << '${isig_path}: OPAQUE packing (a byte array) read as a little-endian integer; its value is not a quantity, and no compu method, unit or constraint is applied to it'
		}
		if iv := child(isig, 'INIT-VALUE') {
			// what the ECU transmits before the first write. This reader does not carry it into
			// the model (Signal.start_raw, where a DBC's GenSigStartValue goes), so the simulated
			// ECUs start such a signal at raw 0 — a nonzero declaration is a payload that differs
			// from the file, and is said. Judged by the DIRECT form: a deep search for a VALUE
			// would read a TEXT-VALUE's label as 0 and an ARRAY's first element as the whole.
			// Zero is what the frame does anyway. After the width guard, so nothing is said
			// about the simulated outcome of a signal the model does not carry
			if num := child(iv, 'NUMERICAL-VALUE-SPECIFICATION') {
				ivt := child_text(num, 'VALUE').trim_space()
				// by the fallible reader: a VALUE that was not a number read as the supported 0
				// (#280); one that is not, check_leaves said
				if iv_v := num_text(ivt) {
					if iv_v != 0 {
						r.report.notes << '${isig_path}: declares an initial value of ${ivt}; not modelled, the simulated ECUs start it at raw 0'
					}
				}
			} else {
				r.report.notes << '${isig_path}: declares an initial value in a form not read (not a NUMERICAL-VALUE-SPECIFICATION); not modelled, the simulated ECUs start it at raw 0'
			}
		}

		// base type: signedness (and the one encoding this model cannot hold). The props
		// may come in several variants (a variation point); the first is read and the
		// rest are reported, since nothing here evaluates a variation condition
		mut is_signed := false
		props := first(isig, 'SW-DATA-DEF-PROPS-CONDITIONAL') or {
			flatxml.MNode{}
		}
		r.note_variants(isig, isig_path)
		if bt, _ := r.deref(props, 'BASE-TYPE-REF', isig_path) {
			enc := first_text(bt, 'BASE-TYPE-ENCODING')
			if wide {
				// a byte signal is its bytes, whatever encoding they hold
			} else if enc == '2C' {
				is_signed = true
			} else if enc == '1C' || enc == 'SM' {
				// one's complement and sign-magnitude are signed, but the model decodes
				// two's complement only: negative values come out wrong by one (1C) or as
				// large negatives (SM). Said, since a raw value that decodes wrong in
				// silence is the worst kind
				is_signed = true
				r.report.notes << "${isig_path}: ${enc} encoding is not modelled; decoded as two's complement, so negative values are wrong"
			} else if enc.starts_with('IEEE754') {
				r.report.notes << '${isig_path}: IEEE754 (floating-point) signal read as an unsigned integer'
			} else if enc != '' && enc != 'NONE' && enc != 'BOOLEAN' {
				// BCD-P, BCD-UP, DSP-FRACTIONAL, the string encodings, VOID: none of them is a
				// binary integer, and 0x12 read as one is 18 where packed BCD means 12. Said,
				// like the three above, rather than silently binary (codex on #273 round 15)
				r.report.notes << '${isig_path}: BASE-TYPE-ENCODING ${enc} is not modelled; read as an unsigned binary integer'
			}
		}

		// scaling and enums: the compu method on the SYSTEM-SIGNAL's physical props (where the
		// standard puts the physical meaning, and the only place cantools looks), else the one
		// on the I-SIGNAL's network representation. Unit: the physical props' own, else the
		// compu method's, else the network representation's.
		mut factor := 1.0
		mut offset := 0.0
		mut values := map[u64]string{}
		mut unit := ''
		mut minimum := 0.0
		mut maximum := 0.0
		mut sys_path := ''
		mut phys := flatxml.MNode{}
		mut sys := flatxml.MNode{}
		if s, sp := r.deref(isig, 'SYSTEM-SIGNAL-REF', isig_path) {
			sys = s
			sys_path = sp
			if pp := first(s, 'PHYSICAL-PROPS') {
				phys = first(pp, 'SW-DATA-DEF-PROPS-CONDITIONAL') or { phys }
				r.note_variants(pp, sp)
			}
		}
		mut cm := flatxml.MNode{}
		mut cm_path := ''
		if opaque {
			// a byte array has no scale, no enum, no unit
		} else if c, cp := r.deref(phys, 'COMPU-METHOD-REF', sys_path) {
			cm = c
			cm_path = cp
		} else if c, cp := r.deref(props, 'COMPU-METHOD-REF', isig_path) {
			cm = c
			cm_path = cp
		}
		mut scale := ArxmlScale{}
		if cm_path != '' {
			scale = r.load_compu(cm, cm_path)
			factor = scale.factor
			offset = scale.offset
			// the table is cached UNMASKED (one method serves signals of several widths):
			// the width-sized raw pattern, which is what raw_value produces, is this signal's
			mask := if length >= 64 { ~u64(0) } else { (u64(1) << length) - 1 }
			for k, v in scale.values {
				// ONLY KEYS THIS WIDTH CAN HOLD: masking every key aliased 256 onto raw 0 of an
				// 8-bit signal and labelled a value the table never named (codex round 16). A
				// non-negative key fits below the mask; a signed signal also takes a negative
				// one — a sign-extended pattern with the width's top bit set
				// BY THE LITERAL'S SIGN, which the pattern alone cannot say at width 64 (-2^63
				// and +2^63 are one pattern): a negative literal fits a SIGNED width whose top
				// bit it sets and whose upper bits it sign-extends; a non-negative one fits a
				// signed width below its top bit (200 in an 8-bit signed signal is 0xC8, which
				// decodes as -56) and an unsigned one up to its mask (rounds 17–18)
				top := if length >= 64 { u64(1) << 63 } else { u64(1) << (length - 1) }
				fits := if is_signed { k < top } else { k <= mask }
				if !fits {
					sgn := if is_signed { 'signed' } else { 'unsigned' }
					r.report.notes << '${isig_path}: enum key ${k} ("${v}") of ${cm_path} does not fit a ${length}-bit ${sgn} signal; dropped'
					continue
				}
				values[k & mask] = v
			}
			for k, v in scale.neg_values {
				top := if length >= 64 { u64(1) << 63 } else { u64(1) << (length - 1) }
				// the INTEGER must lie in [-2^(width-1), -1]: a pattern test let -257 through for an
				// 8-bit signal (all-one upper bits, low sign bit set) and labelled raw -1 (round 34)
				if !(is_signed && i64(k) < 0 && i64(k) >= -i64(top)) {
					sgn := if is_signed { 'signed' } else { 'unsigned' }
					r.report.notes << '${isig_path}: enum key ${i64(k)} ("${v}") of ${cm_path} does not fit a ${length}-bit ${sgn} signal; dropped'
					continue
				}
				values[k & mask] = v
			}
		}
		if opaque {
		} else if u, _ := r.deref(phys, 'UNIT-REF', sys_path) {
			unit = first_text(u, 'DISPLAY-NAME')
		}
		if unit == '' && cm_path != '' {
			if u, _ := r.deref(cm, 'UNIT-REF', cm_path) {
				unit = first_text(u, 'DISPLAY-NAME')
			}
		}
		if unit == '' && !opaque {
			if u, _ := r.deref(props, 'UNIT-REF', isig_path) {
				unit = first_text(u, 'DISPLAY-NAME')
			}
		}

		// range: a data constraint's physical limits, else its internal ones scaled, else the
		// domain of the linear compu scale (raw) scaled — the last being cantools' answer
		mut dc := flatxml.MNode{}
		mut has_dc := false
		if opaque {
			// nor a range
		} else if d, _ := r.deref(phys, 'DATA-CONSTR-REF', sys_path) {
			dc = d
			has_dc = true
		} else if d, _ := r.deref(props, 'DATA-CONSTR-REF', isig_path) {
			dc = d
			has_dc = true
		}
		if has_dc {
			d := dc
			rules := descendants(d, 'DATA-CONSTR-RULE').len
			if rules > 1 {
				// several rules (per constraint level, typically): the first physical — else the
				// first internal — constraint found is read as THE range, and the rest are not
				// weighed (round 23)
				r.report.notes << '${isig_path}: the data constraint has ${rules} DATA-CONSTR-RULEs; the first physical (else internal) constraint is read as the range, the others are not'
			}
			if first(d, 'SCALE-CONSTRS') != none {
				// restricted or disjoint sub-intervals inside the bounds: the range model is one
				// interval, so the gaps between them are advertised as valid (round 19)
				r.report.notes << '${isig_path}: the data constraint has SCALE-CONSTRS (sub-intervals) which the single-interval range model cannot hold; only the outer bounds are read'
			}
			if pc := first(d, 'PHYS-CONSTRS') {
				if lo_v := r.num_of(pc, 'LOWER-LIMIT', isig_path) {
					if hi_v := r.num_of(pc, 'UPPER-LIMIT', isig_path) {
						minimum = lo_v
						maximum = hi_v
						r.note_open_bounds(pc, isig_path)
					}
				}
			} else if ic := first(d, 'INTERNAL-CONSTRS') {
				if lo_v := r.num_of(ic, 'LOWER-LIMIT', isig_path) {
					if hi_v := r.num_of(ic, 'UPPER-LIMIT', isig_path) {
						minimum, maximum = scaled_range(lo_v, hi_v, factor, offset)
						r.note_open_bounds(ic, isig_path)
					}
				}
			}
		} else if scale.has_domain {
			minimum, maximum = scaled_range(scale.lower, scale.upper, factor, offset)
			for f in scale.domain_open {
				r.report.notes << "${isig_path}: the compu scale's ${f}; read as a closed (inclusive) bound, which the range model is"
			}
		}

		// description: the system signal's, else the I-SIGNAL's own
		mut desc := r.desc_of(sys, sys_path)
		if desc == '' {
			desc = r.desc_of(isig, isig_path)
		}

		if !signal_fits_frame(Signal{ start_bit: in_pdu, length: length, byte_order: order }, pdu_len) {
			r.report.notes << '${isig_path}: ${length}-bit signal at PDU bit ${in_pdu} extends past the ${pdu_len}-byte PDU; not read'
			continue
		}
		// RECORDED BESIDE THE SIGNAL, after every skip above, so the two lists stay aligned — named
		// after the whole message is known (see the caller)
		paths << isig_path
		out << Signal{
			name: name
			start_bit: start
			length: length
			factor: factor
			offset: offset
			minimum: minimum
			maximum: maximum
			unit: unit
			desc: desc
			values: values
			is_signed: is_signed
			byte_order: order
		}
	}
	return out, paths
}

// note_variants reports a SW-DATA-DEF-PROPS-VARIANTS with more than one conditional: the
// reader takes the first and says so, rather than letting document order choose a signal's
// signedness or scaling without a word.
fn (mut r ArxmlReader) note_variants(n flatxml.MNode, at string) {
	if v := first(n, 'SW-DATA-DEF-PROPS-VARIANTS') {
		conds := children(v, 'SW-DATA-DEF-PROPS-CONDITIONAL')
		if conds.len > 1 {
			r.report.notes << '${at}: ${conds.len} SW-DATA-DEF-PROPS-CONDITIONAL variants; the first is read'
		}
	}
}

struct ArxmlScale {
	factor f64 = 1.0
	offset f64
	values map[u64]string // UNMASKED raw values: one method serves signals of several widths
	// the keys spelled with a minus sign, KEPT APART: -1 and 2^64-1 are one u64 pattern, and one
	// method shared by a signed and an unsigned 64-bit signal may name both (round 21)
	neg_values  map[u64]string
	has_domain  bool // the linear scale declared LOWER-LIMIT/UPPER-LIMIT (raw)
	domain_open []string // which of those bounds is OPEN/INFINITE: said by the signal that uses the domain
	lower       f64
	upper       f64
}

// scaled_range maps a raw interval to physical and ORDERS it: a negative factor turns the raw
// lower limit into the physical maximum.
fn scaled_range(lo f64, hi f64, factor f64, offset f64) (f64, f64) {
	a := lo * factor + offset
	b := hi * factor + offset
	if a <= b {
		return a, b
	}
	return b, a
}

// load_compu reads a COMPU-METHOD's internal-to-physical scales, once per method (OEM files
// share one enum table across thousands of signals): one LINEAR scale gives the factor and
// offset (numerator V0 = offset, V1 = factor, over denominator V0); TEXTTABLE scales with
// equal limits give the enum; SCALE_LINEAR_AND_TEXTTABLE gives both. A rational function
// with a non-constant denominator is not a factor/offset and is noted — once.
fn (mut r ArxmlReader) load_compu(cm flatxml.MNode, cm_path string) ArxmlScale {
	if s := r.compu[cm_path] {
		return s
	}
	mut factor := 1.0
	mut offset := 0.0
	mut values := map[u64]string{}
	mut neg_values := map[u64]string{}
	mut linear_seen := false
	mut has_domain := false
	mut lower := 0.0
	mut upper := 0.0
	mut domain_open := []string{}
	// a BITFIELD_TEXTTABLE labels raw values by MASK, so one label applies to every raw value
	// that matches under it — which a value table keyed by exact raw value cannot say. Said
	// once, and its labels are NOT filed as exact keys (codex on #273 round 15)
	masked := child_text(cm, 'CATEGORY') == 'BITFIELD_TEXTTABLE' || descendants(cm, 'MASK').len > 0
	if masked {
		r.report.notes << '${cm_path}: a masked bitfield text table (BITFIELD_TEXTTABLE / MASK) is not modelled; its labels are dropped'
	}
	if itp := first(cm, 'COMPU-INTERNAL-TO-PHYS') {
		for s in descendants(itp, 'COMPU-SCALE') {
			lo := child_text(s, 'LOWER-LIMIT')
			hi := child_text(s, 'UPPER-LIMIT')
			if k := first(s, 'COMPU-CONST') {
				if masked {
					continue
				}
				if child(k, 'VT') == none {
					// a NUMERIC constant (TAB-NOINTP: raw 0 means physical 10) is a lookup
					// this model has no home for — a label would be empty and the value
					// would decode as its raw self
					r.report.notes << '${cm_path}: a numeric lookup table (COMPU-CONST/V) is not modelled; read as factor 1 offset 0'
					continue
				}
				label := first_text(k, 'VT')
				// a singleton is two INTEGRAL bounds spelling one integer: `1.1`..`1.9` both
				// truncate to raw 1 and would file a label for a range that EXCLUDES raw 1
				singleton := lo != '' && hi != '' && integral_literal(lo) && integral_literal(hi)
				klo := key_of(lo)
				khi := key_of(hi)
				if klo == none || khi == none {
					// past what a 64-bit raw key holds: the 0 fallback filed the label on raw
					// zero, an out-of-domain label on a value the table never named (round 20)
					r.report.notes << '${cm_path}: the bounds ${lo}..${hi} of "${label}" do not fit a 64-bit raw key; dropped'
					continue
				}
				k_lo := klo or { 0 }
				k_hi := khi or { 0 }
				// the SIGN is part of the value: `-1` and `18446744073709551615` are one u64
				// pattern and two integers, so a range between them is not a singleton (round 22).
				// `-0` is zero: a sign with no sign bit
				neg_lo := lo.trim_space().starts_with('-') && k_lo != 0
				neg_hi := hi.trim_space().starts_with('-') && k_hi != 0
				if singleton && neg_lo == neg_hi && k_lo == k_hi {
					// one label per raw value: a second scale on the same key kept whichever came
					// LAST, so the table depended on document order in silence (#280)
					taken := if neg_lo { k_lo in neg_values } else { k_lo in values }
					prev := if neg_lo { neg_values[k_lo] or { '' } } else { values[k_lo] or { '' } }
					if taken {
						if prev != label {
							r.report.notes << '${cm_path}: raw ${lo.trim_space()} is labelled both "${prev}" and "${label}"; the first is kept'
						}
					} else if neg_lo {
						neg_values[k_lo] = label
					} else {
						values[k_lo] = label
					}
				} else {
					r.report.notes << '${cm_path}: maps the range ${lo}..${hi} to "${label}", which a value table (one exact raw value per label) cannot express; dropped'
				}
				continue
			}
			if rc := first(s, 'COMPU-RATIONAL-COEFFS') {
				mut num := []f64{}
				mut den := []f64{}
				mut bad := false // a flag, not the text: an EMPTY <V/> is not a number either, and
				// as the sentinel it read as "none bad" and became a coefficient of 0 (round 55)
				if nn := first(rc, 'COMPU-NUMERATOR') {
					for v in descendants(nn, 'V') {
						if !is_number(el_text(v)) {
							bad = true
						}
						num << parse_num(el_text(v))
					}
				}
				if dd := first(rc, 'COMPU-DENOMINATOR') {
					for v in descendants(dd, 'V') {
						if !is_number(el_text(v)) {
							bad = true
						}
						den << parse_num(el_text(v))
					}
				}
				if bad {
					// read as 0, a malformed coefficient invented an offset or a factor (round 41);
					// which one, check_leaves said
					continue
				}
				if num.len == 0 {
					// structurally valid, numerically empty: said rather than indexed (round 32)
					r.report.notes << '${cm_path}: rational coefficients without a numerator; read as factor 1 offset 0'
					continue
				}
				d := if den.len > 0 { den[0] } else { 1.0 }
				// linear means: every denominator coefficient past the constant is zero, and
				// every numerator coefficient past the linear one is — any later nonzero term
				// is a curve, whatever the ones before it are
				if den.len > 1 && den[1..].any(it != 0) {
					r.report.notes << '${cm_path}: a rational function (non-constant denominator), read as factor 1 offset 0'
					continue
				}
				if num.len > 2 && num[2..].any(it != 0) {
					r.report.notes << '${cm_path}: a polynomial of degree ${num.len - 1}, read as factor 1 offset 0'
					continue
				}
				if d == 0 {
					// a zero constant denominator is not a conversion at all: said, and NOT
					// counted as the linear scale, so a valid one later still applies (round 35)
					r.report.notes << '${cm_path}: a linear scale with denominator 0 is not a conversion; read as factor 1 offset 0'
					continue
				}
				if linear_seen {
					r.report.notes << '${cm_path}: more than one linear scale, the first is kept'
					continue
				}
				linear_seen = true
				if d != 0 {
					offset = if num.len > 0 { num[0] / d } else { 0.0 }
					// a one-term numerator is a CONSTANT: every raw value maps to it, which no
					// factor/offset pair can say (factor 0 divides by zero on encode). Not
					// modelled: said, and the raw value is what decodes
					// … in either spelling: a one-term numerator, or a linear term of ZERO, which
					// is the same constant and would otherwise become factor 0 and a division
					// by zero on encode (round 21)
					if num.len == 1 || num[1] == 0 {
						r.report.notes << '${cm_path}: a constant conversion (every raw value is ${fmt_num(num[0])}) is not modelled; read as factor 1 offset 0'
						offset = 0.0
						factor = 1.0
					} else {
						factor = num[1] / d
					}
				}
				lo_n := num_text(lo)
				hi_n := num_text(hi)
				lo_present := child(s, 'LOWER-LIMIT') != none
				hi_present := child(s, 'UPPER-LIMIT') != none
				if lo_present != hi_present {
					// one bound without the other is no domain, and an ABSENCE is nothing the
					// table can see (self-review of #280)
					which := if lo_present {
						'a LOWER-LIMIT and no UPPER-LIMIT'
					} else {
						'an UPPER-LIMIT and no LOWER-LIMIT'
					}
					r.report.notes << '${cm_path}: a scale with ${which}; the domain is not read'
				} else if lo_present && (lo_n == none || hi_n == none) {
					// present and not a finite number: an empty INFINITE bound or INF/NaN (the
					// table accepts those; the model keeps closed ranges, so said here) — or a
					// malformed one check_leaves already said. The signal keeps the unspecified
					// [0|0] range either way (round 44)
					if lo == '' || hi == '' || lo in non_finite_limits || hi in non_finite_limits {
						r.report.notes << '${cm_path}: a scale bound with no finite value (${lo}..${hi}); the domain is not read'
					}
				} else if lo_n != none && hi_n != none {
					has_domain = true
					lower = lo_n
					upper = hi_n
					// the scale's domain becomes the signal's range when no data constraint
					// overrides it, so an OPEN or INFINITE bound here is the same lost meaning
					// the constraint path reports — CARRIED, and said only by a signal that
					// selects this domain: a method whose every user has a constraint is not a
					// partial read (rounds 24–25)
					domain_open = open_bound_facts(s)
				}
			}
		}
	}
	if dv := first(cm, 'COMPU-DEFAULT-VALUE') {
		// the label for every raw value no scale names: a value table has no default entry, so
		// those values decode as their number in the editor and the export (round 19)
		r.report.notes << '${cm_path}: declares a COMPU-DEFAULT-VALUE ("${first_text(dv, 'VT')}${first_text(dv, 'V')}") for raw values no scale names; not modelled, those values decode as their number'
	}
	if first(cm, 'COMPU-INTERNAL-TO-PHYS') == none && first(cm, 'COMPU-PHYS-TO-INTERNAL') != none {
		// the inverse direction only: not inverted here (a linear inverse is invertible, but a
		// table or a curve is not, and one rule for the direction beats two), and the identity
		// it falls back to is said rather than silently applied to every signal on the method
		r.report.notes << '${cm_path}: gives only a physical-to-internal conversion (COMPU-PHYS-TO-INTERNAL); not inverted, read as factor 1 offset 0'
	}
	sc := ArxmlScale{
		factor: factor
		offset: offset
		values: values
		neg_values: neg_values
		has_domain: has_domain
		domain_open: domain_open
		lower: lower
		upper: upper
	}
	r.compu[cm_path] = sc
	return sc
}

// --- XML helpers ---------------------------------------------------------------------------

// lname is an element's LOCAL name: a document may bind the AUTOSAR namespace to a prefix
// (`<ar:AUTOSAR xmlns:ar=…>`), and a prefix is the author's choice, not part of the name.
// Every comparison of an element name in this file goes through it.
fn lname(n flatxml.MNode) string {
	return n.local_name().clone()
}

// name_id is the id local name `name` has in the model's name table; none where no element of
// the model is named so.
fn name_id(n flatxml.MNode, name string) ?u32 {
	if !n.ok() {
		return none
	}
	return n.m.set.tab.id(name)
}

// descendants returns every element named `name` below `n` (not `n` itself), document
// order, by LOCAL name.
fn descendants(n flatxml.MNode, name string) []flatxml.MNode {
	mut out := []flatxml.MNode{}
	id := name_id(n, name) or { return out }
	collect_named(n, id, mut out)
	return out
}

fn collect_named(n flatxml.MNode, id u32, mut out []flatxml.MNode) {
	for c in n.children() {
		if c.tag() == id {
			out << c
		}
		collect_named(c, id, mut out)
	}
}

// child returns the first DIRECT child element named `name`.
fn child(n flatxml.MNode, name string) ?flatxml.MNode {
	id := name_id(n, name) or { return none }
	for c in n.children() {
		if c.tag() == id {
			return c
		}
	}
	return none
}

// children returns the DIRECT child elements named `name`, document order.
fn children(n flatxml.MNode, name string) []flatxml.MNode {
	mut out := []flatxml.MNode{}
	id := name_id(n, name) or { return out }
	for c in n.children() {
		if c.tag() == id {
			out << c
		}
	}
	return out
}

fn child_text(n flatxml.MNode, name string) string {
	c := child(n, name) or { return '' }
	return el_text(c)
}

// first returns the first element named `name` anywhere below `n`, document order.
fn first(n flatxml.MNode, name string) ?flatxml.MNode {
	id := name_id(n, name) or { return none }
	return first_named(n, id)
}

fn first_named(n flatxml.MNode, id u32) ?flatxml.MNode {
	for c in n.children() {
		if c.tag() == id {
			return c
		}
		if f := first_named(c, id) {
			return f
		}
	}
	return none
}

fn first_text(n flatxml.MNode, name string) string {
	c := first(n, name) or { return '' }
	return el_text(c)
}

// attr_or is an attribute's value, or `absent` where the element does not carry it.
fn attr_or(n flatxml.MNode, name string, absent string) string {
	for f in n.fragments() {
		if f.has_attr(name) {
			return f.attr(name).clone() // outlives the model, as el_text's does
		}
	}
	return absent
}

// desc_text reads a DESC's first language entry.
// desc_of is desc_text with the report: a DESC in several languages keeps its first entry only
// — Signal.desc is one string — and says so, since the other translations do not reach the
// database or the export (codex on #273 round 27).
fn (mut r ArxmlReader) desc_of(n flatxml.MNode, path string) string {
	if d := child(n, 'DESC') {
		langs := descendants(d, 'L-2')
		if langs.len > 1 {
			first_lang := attr_or(langs[0], 'L', '?')
			r.report.notes << '${path}: the description has ${langs.len} languages; only the first (${first_lang}) is kept'
		}
	}
	return desc_text(n)
}

// desc_text is a description's text: every descendant's text in document order, since a
// description may carry inline markup (<E>, <TT>, …), with each run of white space one space —
// the line breaks of a description are its file's layout, not its words.
fn desc_text(n flatxml.MNode) string {
	d := child(n, 'DESC') or { return '' }
	l := first(d, 'L-2') or { return '' }
	return deep_text(l.fragment(0)).fields().join(' ')
}

// deep_text is every descendant's text in document order. The parser keeps no text node of
// white space only, so `<E>a</E> <E>b</E>` holds no separator between its two elements: one is
// put back between two elements with no text between them (in `<E>a</E><E>b</E>` too, which
// the source cannot tell apart).
fn deep_text(n flatxml.Node) string {
	runs := n.text_runs()
	mut by_slot := map[int]string{}
	for r in runs {
		by_slot[r.slot] = by_slot[r.slot] + r.text
	}
	mut out := by_slot[0]
	mut slot := 0
	for c in n.children() {
		slot++
		if out != '' && !out.ends_with(' ') && by_slot[slot - 1] == '' && slot > 1 {
			out += ' '
		}
		out += deep_text(c)
		out += by_slot[slot]
	}
	return out
}

// el_text is the element's own text (not its children's), trimmed and decoded: a copy, since
// what is read outlives the model (a view would keep the whole file in memory with it).
fn el_text(n flatxml.MNode) string {
	runs := n.text_runs()
	return match runs.len {
		0 { '' }
		1 { runs[0].text.trim_space().clone() }
		else { runs.map(it.text).join('').trim_space() }
	}
}

// key_of is parse_key that can SAY NO: a literal no 64-bit raw key can hold — `18446744073709551616`,
// a magnitude past 2^63 with a minus sign — is none, where the fallback to 0 filed its label on
// raw zero (codex on #273 round 20). The value-table filing asks this; parse_key, the 0-fallback
// form, is the tests' alone.
fn key_of(s string) ?u64 {
	t := s.trim_space().trim_left('+')
	if t.starts_with('-') {
		mag := key_of(t[1..])?
		if mag > u64(1) << 63 {
			return none
		}
		return (~mag) + 1 // two's-complement negate, valid for 2^63 itself
	}
	if t.starts_with('0x') || t.starts_with('0X') {
		return t[2..].parse_uint(16, 64) or { return none }
	}
	if whole := integral_decimal(t) {
		return whole.parse_uint(10, 64) or { return none }
	}
	if t.contains('.') || t.contains('e') || t.contains('E') {
		// a REAL fraction, non-negative here (the sign went above), so straight to u64: through
		// i64 a key at or above 2^63 saturates, and `1.8E19` and `1.9E19` become one entry at
		// INT64_MIN. Integral spellings never reach this line
		f := t.f64()
		if f < 0 || f >= 18446744073709551616.0 || f != f {
			return none
		}
		return u64(f)
	}
	return t.parse_uint(10, 64) or { return none }
}

// int_text reads `t` as an integer in [lo, hi] — or says WHY it cannot: not an integer (`x`,
// `1.5`, `0xZZ`), past what a 64-bit key holds, outside the bounds. THE ONE reader for every
// field that means a count, a width, an offset or an id (round 40 — the class behind rounds
// 35–39: the lenient parsers hand back 0 for anything they cannot read, and 0 is a legitimate
// value in every one of those fields, so a malformed file was imported as a different one).
fn int_text(tag string, t string, lo i64, hi i64) !i64 {
	s := t.trim_space()
	if !integral_literal(s) {
		return error('${tag} "${s}" is not an integer')
	}
	neg := s.starts_with('-')
	body := one_sign(s) or { '' }
	mag := key_of(body) or { return error('${tag} ${s} is outside ${lo}..${hi}') }
	if mag > u64(9223372036854775807) {
		return error('${tag} ${s} is outside ${lo}..${hi}')
	}
	v := if neg { -i64(mag) } else { i64(mag) }
	if v < lo || v > hi {
		return error('${tag} ${s} is outside ${lo}..${hi}')
	}
	return v
}

// one_sign strips at most ONE leading sign and returns what follows — none when a second sign
// follows the first: `+-256` passed as an integer and was read as 256 (round 41).
fn one_sign(t string) ?string {
	body := if t.starts_with('+') || t.starts_with('-') { t[1..] } else { t }
	if body.starts_with('+') || body.starts_with('-') {
		return none
	}
	return body
}

// num_of is num_text over a child element by its table row: a MISSING element is said here (the
// table checks what is present); a present one that is not a number was said by check_leaves,
// so it is skipped in silence — one note per defect (round 42, then #280).
fn (mut r ArxmlReader) num_of(n flatxml.MNode, tag string, path string) ?f64 {
	l := leaf_rule(lname(n), tag) or {
		r.report.notes << '${path}: the reader has no rule for ${lname(n)}/${tag}; not read'
		return none
	}
	if l.kind != .number {
		r.report.notes << '${path}: the reader has no number rule for ${lname(n)}/${tag}; not read'
		return none
	}
	c := child(n, tag) or {
		r.report.notes << '${path}: no ${tag}; not read'
		return none
	}
	t := el_text(c).trim_space()
	if t == '' {
		// the table exempts an empty INFINITE bound (the attribute is the value); the model
		// keeps closed ranges, so there is nothing to read — said, not silent
		r.report.notes << '${path}: ${tag} has no value (INTERVAL-TYPE ${attr_or(c, 'INTERVAL-TYPE', 'unstated')}); not read'
		return none
	}
	if t in non_finite_limits {
		r.report.notes << '${path}: ${tag} ${t} is not a finite bound; not read'
		return none
	}
	return num_text(t) or { return none }
}

// int_in is int_text over a child element with the bounds the table gives it, refusing a missing
// element and an element the table has no row for — a field read without a rule is a defect of
// the reader, and it says so rather than inventing bounds.
fn int_in(n flatxml.MNode, tag string) !i64 {
	l := leaf_rule(lname(n), tag) or { return error('the reader has no rule for ${lname(n)}/${tag}') }
	if l.kind != .integer {
		return error('the reader has no integer rule for ${lname(n)}/${tag}')
	}
	c := child(n, tag) or { return error('no ${tag}') }
	return int_text(tag, el_text(c), l.lo, l.hi)
}

// int_of is int_in with the report, and none says "skip": a missing element (or a missing rule)
// is said here; text the rule refuses was said by check_leaves and is skipped in silence.
fn (mut r ArxmlReader) int_of(n flatxml.MNode, tag string, path string) ?i64 {
	l := leaf_rule(lname(n), tag) or {
		r.report.notes << '${path}: the reader has no rule for ${lname(n)}/${tag}; not read'
		return none
	}
	if l.kind != .integer {
		r.report.notes << '${path}: the reader has no integer rule for ${lname(n)}/${tag}; not read'
		return none
	}
	c := child(n, tag) or {
		r.report.notes << '${path}: no ${tag}; not read'
		return none
	}
	return int_text(tag, el_text(c), l.lo, l.hi) or { return none }
}

// num_text reads a number in every form parse_num accepts — decimal, with a fraction or an
// exponent, or 0x hex, one sign — and says no to anything else, where parse_num hands back 0:
// a TIME-PERIOD of `x` switched a cyclic frame off, a LOWER-LIMIT of `invalid` invented a range,
// and a decimal-only check refused the hex `0x10` parse_num had always taken (rounds 40–42).
fn num_text(t string) ?f64 {
	s := t.trim_space()
	body := one_sign(s) or { return none }
	if body.starts_with('0x') || body.starts_with('0X') {
		if !integral_literal(body) {
			return none
		}
		// past 64 bits: parse_num's fallback read `0x10000000000000000` as 0 (#280)
		mag := body[2..].parse_uint(16, 64) or { return none }
		return if s.starts_with('-') { -f64(mag) } else { f64(mag) }
	}
	if body.len == 0 || !body.bytes().any(it >= `0` && it <= `9`) {
		return none
	}
	if !body.bytes().all((it >= `0` && it <= `9`) || it in [u8(`.`), `e`, `E`, `+`, `-`]) {
		return none
	}
	// one point at most, one exponent at most, and a sign only right after the exponent
	if body.count('.') > 1 || body.count('e') + body.count('E') > 1 {
		return none
	}
	for i, c in body {
		if (c == `+` || c == `-`) && !(i > 0 && body[i - 1] in [u8(`e`), `E`]) {
			return none
		}
	}
	if body.contains_any('eE') {
		// digits on BOTH sides of the exponent: `1e`, `1e+` and `1e.2` had a digit and only
		// allowed characters, and read as 1 (#280)
		e_at := body.index_any('eE')
		exponent_of(body[e_at + 1..]) or { return none }
		if !body[..e_at].bytes().any(it >= `0` && it <= `9`) {
			return none
		}
	}
	v := parse_num(s)
	if math.is_inf(v, 0) || math.is_nan(v) {
		return none // `1e309`: complete syntax, no finite value (#280)
	}
	return v
}

fn is_number(t string) bool {
	return num_text(t) != none
}

// integral_literal is whether a numeric literal spells an INTEGER: a bare digit string, a hex
// one, or a decimal/exponent form integral_decimal accepts. `1.1` and `1.9` are not, and must
// not be compared as the raw keys they truncate to.
fn integral_literal(s string) bool {
	t := one_sign(s.trim_space()) or { return false }
	if t.starts_with('0x') || t.starts_with('0X') {
		// at least one digit, and nothing but digits: `0xZZ` passed as hex and parsed as 0 (round 38)
		h := t[2..]
		return h.len > 0 && h.bytes().all(is_hex_digit(it))
	}
	if t.len > 0 && t.bytes().all(it >= `0` && it <= `9`) {
		return true
	}
	return integral_decimal(t) != none
}

fn is_hex_digit(c u8) bool {
	return (c >= `0` && c <= `9`) || (c >= `a` && c <= `f`) || (c >= `A` && c <= `F`)
}

// integral_decimal is the integer a decimal literal spells when its value IS an integer, as a
// digit string: `9007199254740993.0`, `9.007199254740993E15` and `9007199254740993` are one
// key, and so is `-9007199254740993.0` — none of which may go through f64, where the low bits
// above 2^53 round away and the label lands on the neighbouring raw value. The point is moved by
// the exponent in DIGITS, not arithmetic: an exponent that leaves a non-zero fraction, a bare
// integer (nothing to normalise) and anything that is not a decimal literal answer none.
fn integral_decimal(t string) ?string {
	if !t.contains('.') && !t.contains_any('eE') {
		return none
	}
	mut body := t
	mut sign := ''
	if body.starts_with('-') {
		sign = '-'
		body = body[1..]
	}
	mut exp := 0
	if body.contains_any('eE') {
		e_at := body.index_any('eE')
		exp = exponent_of(body[e_at + 1..]) or { return none } // `E015` is fifteen; `+-1` is no exponent
		body = body[..e_at]
	}
	whole := body.all_before('.')
	frac := if body.contains('.') { body.all_after('.') } else { '' }
	mut digits := whole + frac
	if digits.len == 0 || !digits.bytes().all(it >= `0` && it <= `9`) {
		return none
	}
	// the point sits after `whole`; the exponent moves it right (positive) or left (negative)
	mut point := whole.len + exp
	if point < 0 {
		return if digits.count('0') == digits.len { '0' } else { none }
	}
	// insignificant leading zeroes first (`0.1E20` is 1E19, twenty digits, and fits), THEN the
	// bound: no 64-bit key has more than 20 digits, and `1E100000000` is not expanded to find out
	lead := digits.len - digits.trim_left('0').len
	digits = digits[lead..]
	point -= lead
	if point < 0 {
		// every significant digit sits right of the point: zero if there is none (`0.0E1`), else
		// a real fraction
		return if digits.len == 0 { '0' } else { none }
	}
	if point > 20 {
		return none
	}
	if point > digits.len {
		return sign + digits + '0'.repeat(point - digits.len)
	}
	rest := digits[point..]
	if rest.len > 0 && rest.count('0') != rest.len {
		return none // a real fraction remains
	}
	int_part := digits[..point].trim_left('0')
	return if int_part == '' { '0' } else { sign + int_part }
}

// exponent_of reads an exponent: ONE optional sign, then at least one digit — the one grammar
// integral_decimal and num_text share, since two copies disagreed (`10e+-1` was 1 to the first,
// which stripped a `+` and then a `-`, and not a number to the second).
fn exponent_of(s string) ?int {
	body := one_sign(s) or { return none }
	if body.len == 0 || !body.bytes().all(it >= `0` && it <= `9`) {
		return none
	}
	v := body.int()
	return if s.starts_with('-') { -v } else { v }
}

// parse_i64 reads an integer literal as an integer — an enum key above 2^53 would lose its
// low bits through f64. Hex, decimal, or a float that is integral.
fn parse_i64(s string) i64 {
	t := s.trim_space().trim_left('+')
	if t == '' {
		return 0
	}
	if t.starts_with('-') {
		// THE SIGN IS ONE RULE for every form below: `-0x1E` tested as hex only without its sign
		// fell through to the float fallback (it contains an E) and read as -0.0
		return -parse_i64(t[1..])
	}
	if t.starts_with('0x') || t.starts_with('0X') {
		return i64(t[2..].parse_uint(16, 64) or { 0 })
	}
	if whole := integral_decimal(t) {
		return whole.i64()
	}
	if t.contains('.') || t.contains('e') || t.contains('E') {
		return i64(t.f64())
	}
	return t.i64()
}

fn parse_num(s string) f64 {
	t := s.trim_space().trim_left('+')
	if t.starts_with('-') {
		// the sign is one rule here too: `-0x1E` tested as hex only without it read as 0
		// through f64 (codex on #273 round 21)
		return -parse_num(t[1..])
	}
	if t.starts_with('0x') || t.starts_with('0X') {
		return f64(t[2..].parse_uint(16, 64) or { 0 })
	}
	return t.f64()
}

// note_open_bounds says when a constraint's bound is not the closed one the model keeps. A DBC
// range is inclusive on both ends, so an OPEN bound (the value itself excluded) or an INFINITE
// one (no bound; the value is meaningless) read as a closed bound advertise the excluded value
// as valid — in the editor, in the exported DBC, and to range-based fault handling. Said,
// since the constraint changed meaning on the way in.
fn (mut r ArxmlReader) note_open_bounds(c flatxml.MNode, path string) {
	for f in open_bound_facts(c) {
		r.report.notes << '${path}: ${f}; read as a closed (inclusive) bound, which the range model is'
	}
}

// open_bound_facts names each bound of `c` that is not CLOSED — `LOWER-LIMIT 0 is OPEN` — pure,
// so a scale can carry them until a signal actually USES its domain as the range (round 25).
fn open_bound_facts(c flatxml.MNode) []string {
	mut out := []string{}
	for lim in ['LOWER-LIMIT', 'UPPER-LIMIT'] {
		l := child(c, lim) or { continue }
		kind := attr_or(l, 'INTERVAL-TYPE', 'CLOSED')
		if kind != 'CLOSED' {
			out << '${lim} ${el_text(l)} is ${kind}'
		}
	}
	return out
}

// seconds_to_ms converts an ARXML time (seconds, "0.1" or "1.0E-2") to whole milliseconds,
// rounded — a 100 ms period written as 0.1 must not come back as 99.
fn seconds_to_ms(s string) int {
	if s.trim_space() == '' {
		return 0
	}
	return int(parse_num(s) * 1000.0 + 0.5)
}

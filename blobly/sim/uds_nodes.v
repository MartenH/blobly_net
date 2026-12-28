// Building per-ECU diagnostic servers from a project. Shared by the GUI and the headless
// runner, because a scripted diagnostic test must reach the same servers the interactive one
// does — the class of divergence that produced three copies of build_node and two database
// merges before it.
module sim

import blobly.candb
import blobly.project
import blobly.uds
import blobly.doip
import blobly.isotp
import blobly.transport

// UdsNode is one simulated ECU's diagnostic server, with the addresses it answers on.
pub struct UdsNode {
pub:
	// Index of the node in the slice passed to uds_nodes(). The caller needs to know which
	// CONFIGURED node a server came from, and node NAMES are not unique across a bus: two
	// channel entries sharing an interface can each define "SUT", and a name-keyed lookup on
	// the caller's side then attributed both servers to one channel.
	src  int
	name string
	rx   u32  // request id  (tester -> ECU)
	tx   u32  // response id (ECU -> tester)
	ext  bool // 29-bit addressing, inferred from the ids
	// the functional id it also answers, 0 = none (and its width, inferred like the pair's)
	functional u32
	fext       bool
	// the length of the frames it answers a long message in (its `uds:` tx_dl, one of isotp.tx_dls)
	tx_dl u8 = 8
pub mut:
	server uds.Server
	// the described node it answers as (describe_uds_nodes), '' = the project's content
	described string
}

// uds_nodes builds a server for every node on the channel that configures one.
//
// Returns EMPTY when no node does, and the caller then runs the single built-in server on the
// channel's default addresses as before. That rule — configure one and you own diagnostics on
// this channel — is what keeps the two from fighting over 0x7E0: a default that kept running
// alongside would answer requests meant for a configured ECU whenever the ids overlapped, and
// which reply the tester saw would depend on scheduling.
pub fn uds_nodes(nodes []project.NodeCfg) []UdsNode {
	mut out := []UdsNode{}
	// Two passes. `claimed` may only ever hold ids belonging to servers that are actually
	// going to START: reserving them from a config that is itself rejected poisoned the id for
	// a valid node, which was then skipped too and the channel default started in its place.
	mut claimed := map[u64]bool{}
	for ni, n in nodes {
		cfg := n.uds or { continue }
		if !structurally_ok(cfg) {
			continue // reported by validate_uds
		}
		if cfg.rx in claimed || cfg.tx in claimed {
			continue // collides with an earlier accepted server, either direction
		}
		claimed[cfg.rx] = true
		claimed[cfg.tx] = true
		out << UdsNode{
			src:    ni
			name:   n.name
			rx:     u32(cfg.rx)
			tx:     u32(cfg.tx)
			// 29-bit addressing is inferred, because an id above 0x7FF cannot be anything
			// else. Opened as standard, SocketCAN masks it to 11 bits and 0x18DAF110 goes out
			// as 0x110 — a different, probably occupied, address.
			ext:    isotp.pair_ext(false, u32(cfg.rx), u32(cfg.tx))
			tx_dl:  if tx_dl_usable(cfg.tx_dl) { u8(cfg.tx_dl) } else { u8(8) }
			server: build_server(cfg, max_response, max_dtcs)
		}
	}
	// A functional id is SHARED by design (every ECU on a bus answers 0x7DF), so it claims
	// nothing — but it must not be any accepted server's physical id, or one ECU would read its
	// neighbour's requests (or replies) as broadcasts. Decided once every physical id is known.
	for i, u in out {
		cfg := nodes[u.src].uds or { continue }
		if functional_usable(cfg.functional, u.ext, claimed) {
			out[i] = UdsNode{
				...u
				functional: u32(cfg.functional)
				fext:       cfg.functional > 0x7FF
			}
		}
	}
	return out
}

// tx_dl_usable is whether a `uds:` tx_dl is one a channel sends in; 0 states none.
fn tx_dl_usable(dl u32) bool {
	return dl != 0 && int(dl) in isotp.tx_dls
}

// isotp_settings is what the node's ISO-TP channel sends in on `row`, the row it answers as: its
// frames at its TX_DL, or 8 bytes and the reason where the row cannot carry them
// (isotp.Settings.row_refusal), said at Start; and in the frame format the row's databases `db`
// state for the message on its response id, where they state one and the TX_DL allows it. Where that
// message is the Flow Control of the node's requests (candb.CanTp), its block size and STmin are the
// server's. The GUI and the headless runner both ask this.
pub fn (u UdsNode) isotp_settings(row project.Channel, db candb.Database) (isotp.Settings, string) {
	mut format := u.answer_format(db)
	if format in [.fd, .fd_brs] && !row.emitter_framing().fd {
		format = .wire // the row's classic, whatever the database states
	}
	bs, stmin := u.flow_control(db)
	plain := isotp.Settings{
		block_size: bs
		stmin:      stmin
	}
	s := isotp.settings_with(0, 0, 0, u.tx_dl, format) or { return plain, '' }
	if why := s.row_refusal(row.emitter_framing().fd) {
		return plain, 'uds on "${u.name}": ${why} — answers in 8-byte frames'
	}
	return isotp.Settings{
		...s
		block_size: bs
		stmin:      stmin
	}, ''
}

// flow_control is the block size and the STmin byte `db` states for the Flow Control the node's
// requests are answered with; 0 and 0, the whole message at once, where it states none.
fn (u UdsNode) flow_control(db candb.Database) (u8, u8) {
	i := db.message_index(u.tx, u.ext) or { return 0, 0 }
	tp := db.messages[i].tp
	if !tp.answers || tp.data_id != u.rx || tp.data_ext != u.ext {
		return 0, 0
	}
	return tp.bs, tp.stmin
}

// answer_format is the frame format `db` states for the message on the node's response id: a
// classic ECU's answers stay classic on a CAN-FD row. `wire`, the row's own, where it states none
// or states classic for answers in longer frames.
fn (u UdsNode) answer_format(db candb.Database) transport.FrameFormat {
	i := db.message_index(u.tx, u.ext) or { return .wire }
	return match db.messages[i].format {
		.unstated { .wire }
		.classic {
			if u.tx_dl > 8 { .wire } else { .classic }
		}
		.fd { .fd }
		.fd_brs { .fd_brs }
	}
}

// DiagServers is which diagnostic servers a wire's simulated nodes start.
pub enum DiagServers {
	nodes    // the nodes' own (uds_nodes found some)
	builtin  // the built-in server on 0x7E0/0x7E8: no node has a `uds:` block
	off      // none: an enabled row of the wire says `builtin_uds: false`
	rejected // none: every `uds:` block was refused, and the built-in one does not stand in
}

// diag_servers decides it for the wire `row` is on, given the servers uds_nodes built from the
// wire's nodes `peers` and the project's rows. The GUI and the headless runner both ask this.
pub fn diag_servers(servers []UdsNode, peers []project.NodeCfg, rows []project.Channel, row project.Channel) DiagServers {
	if servers.len > 0 {
		return .nodes
	}
	if peers.any(it.uds != none) {
		return .rejected
	}
	if project.builtin_uds_off(rows, row) {
		return .off
	}
	return .builtin
}

// functional_usable: a configured functional id that is a CAN id of the node's own frame format
// (an 11-bit broadcast to a 29-bit ECU is a combination no ISO 15765-4 tester uses) and no
// served ECU's physical id. The ONE rule: uds_nodes applies it, validate_uds explains it.
fn functional_usable(f u64, ext bool, physical map[u64]bool) bool {
	return f != 0 && f <= can_id_max && (f > 0x7FF) == ext && f !in physical
}

// physical_ids are the ids the servers that will actually start listen and answer on.
fn physical_ids(servers []UdsNode) map[u64]bool {
	mut ids := map[u64]bool{}
	for u in servers {
		ids[u64(u.rx)] = true
		ids[u64(u.tx)] = true
	}
	return ids
}

// build_server turns one node's `uds:` content into a server, whose answers are at most `cap`
// bytes (max_response, or max_response_doip). Carrier-independent otherwise: what an ECU answers
// does not depend on how it is reached, and having the DoIP path build its own would be the
// fourth copy of this logic in the file's history.
fn build_server(cfg project.UdsCfg, cap int, max_dtc int) uds.Server {
	max_did := uds.did_value_max(cap)
	mut srv := uds.Server{
		session: u8(cfg.session)
	}
	srv.spec.max_response = cap
	for d in cfg.dids {
		if d.id > 0xFFFF || d.value_len() > max_did {
			continue // reported by validate_uds
		}
		if u16(d.id) in srv.dids {
			continue // duplicate: FIRST wins, so the served value cannot depend on order
		}
		srv.dids[u16(d.id)] = if d.bytes.len > 0 { d.bytes.clone() } else { d.text.bytes() }
	}
	for t in cfg.dtcs {
		if t.code > 0xFFFFFF || t.status > 0xFF {
			continue // reported by validate_uds
		}
		if srv.dtcs.len >= max_dtc {
			break // reported by validate_uds; a longer table cannot be transmitted at all
		}
		srv.dtcs << uds.Dtc{
			code:   t.code
			status: u8(t.status)
		}
	}
	declare_io_memory(mut srv, cfg, cap)
	return srv
}

// max_memory_range is the largest memory range a simulated ECU declares: its contents are held
// in memory, and one 0x23 answer carries at most a carrier's transfer of it anyway.
pub const max_memory_range = 1 << 20

// io_refused_vin is the VIN DID, which no node declares under `io:`: a DoIP entity announces the
// VIN it serves, and only a 0x2E write keeps the announcement with it (doip_host.v).
const io_refused_vin = u32(0xF190)

// declare_io_memory gives a server the block's IO DIDs (0x2F), memory ranges (0x23/0x3D) and
// routine controls (0x31), the ones validate_content does not refuse, for answers of at most `cap`
// bytes. Shared by the project's servers and the described ones.
fn declare_io_memory(mut srv uds.Server, cfg project.UdsCfg, cap int) {
	max_io := uds.io_value_max(cap)
	for x in cfg.io {
		if x.id > 0xFFFF || x.id == io_refused_vin || x.size == 0 || x.size > u32(max_io)
			|| u16(x.id) in srv.io_start {
			continue // reported by validate_content
		}
		srv.declare_io(u16(x.id), int(x.size))
	}
	for m in cfg.memory {
		if m.address_text != '' || m.size == 0 || m.size > max_memory_range
			|| m.address > max_u64 - u64(m.size) + 1 {
			continue // reported by validate_content
		}
		srv.declare_memory(m.address, int(m.size))
	}
	max_rt := uds.routine_answer_max(cap)
	mut seen_rt := map[u32]bool{}
	for r in cfg.routines {
		if r.id > 0xFFFF || r.id in seen_rt {
			continue // reported by validate_content: the first entry of an id is served
		}
		seen_rt[r.id] = true
		for c in r.controls() {
			if c.answer.len <= max_rt {
				srv.declare_routine(u16(r.id), c.control, c.answer)
			}
		}
	}
}

// uds_nodes_doip builds the servers for a DoIP channel. A DoIP node has NO CAN identifiers —
// addressing is the channel's logical pair (tester_address/ecu_address) — so rx/tx are neither
// required nor meaningful here. Requiring them was why a DoIP ECU could not be given its own
// VIN or DIDs at all: structurally_ok() rejected every node that omitted ids it cannot have,
// and the built-in default server was served in its place.
//
// The ISO-TP size limits still apply to the CONTENT. DoIP could carry more (its length field
// is 32-bit), but keeping one bound means an ECU definition behaves the same on either
// carrier; widening it is a change to make when something actually needs it.
pub fn uds_nodes_doip(nodes []project.NodeCfg) []UdsNode {
	mut out := []UdsNode{}
	for ni, n in nodes {
		cfg := n.uds or { continue }
		if cfg.malformed.len > 0 || cfg.session > 0xFF {
			continue // reported by validate_uds_doip
		}
		out << UdsNode{
			src:    ni
			name:   n.name
			server: build_server(cfg, max_response_doip, max_dtcs_doip)
		}
	}
	return out
}

// validate_content reports the problems that belong to what an ECU SERVES, independent of how
// it is reached, for answers of at most `cap` bytes. Shared so a DoIP node is checked as
// thoroughly as a CAN one.
fn validate_content(name string, cfg project.UdsCfg, cap int, carrier string) []string {
	max_did := uds.did_value_max(cap)
	max_io := uds.io_value_max(cap)
	mut warns := []string{}
	for d in cfg.dids {
		if d.id > 0xFFFF {
			warns << 'uds on "${name}": DID 0x${d.id:X} is above the 16-bit range — ignored'
		}
	}
	if cfg.session > 0xFF {
		warns << 'uds on "${name}": session ${cfg.session} is not a byte'
	}
	mut seen_did := map[u32]bool{}
	for d in cfg.dids {
		if d.id in seen_did {
			// the map keeps the last, the panel and the file show both: which value the
			// wire serves would depend on YAML order
			warns << 'uds on "${name}": DID 0x${d.id:X} is defined more than once'
		}
		seen_did[d.id] = true
		if d.value_len() > max_did {
			// handle() prepends a 3-byte header; past the carrier's limit the transfer cannot
			// be sent and the send error is discarded, so the tester sees only a timeout
			warns << 'uds on "${name}": DID 0x${d.id:X} is ${d.value_len()} bytes — over the ${max_did}-byte ${carrier} limit'
		}
	}
	mut seen_io := map[u32]bool{}
	for x in cfg.io {
		if x.id > 0xFFFF {
			warns << 'uds on "${name}": IO DID 0x${x.id:X} is above the 16-bit range — ignored'
		} else if x.id == io_refused_vin {
			warns << 'uds on "${name}": IO DID 0xF190 is the VIN, which a DoIP entity announces — not IO-controlled, ignored'
		} else if x.size == 0 || x.size > u32(max_io) {
			warns << 'uds on "${name}": IO DID 0x${x.id:X} size ${x.size} is not 1..${max_io} bytes — ignored'
		} else if x.id in seen_io {
			warns << 'uds on "${name}": IO DID 0x${x.id:X} is declared more than once — the first is served'
		} else if x.id in seen_did {
			warns << 'uds on "${name}": IO DID 0x${x.id:X} is also listed under dids: — 0x22 reads the IO value'
		}
		seen_io[x.id] = true
	}
	max_rt := uds.routine_answer_max(cap)
	mut seen_rt := map[u32]bool{}
	for r in cfg.routines {
		if r.id > 0xFFFF {
			warns << 'uds on "${name}": routine 0x${r.id:X} is above the 16-bit range — ignored'
			continue
		}
		if r.id in seen_rt {
			warns << 'uds on "${name}": routine 0x${r.id:X} is declared more than once — the first is served'
		}
		seen_rt[r.id] = true
		cs := r.controls()
		if cs.len == 0 {
			warns << 'uds on "${name}": routine 0x${r.id:X} gives no start, stop or results — ignored'
		}
		for c in cs {
			if c.answer.len > max_rt {
				warns << 'uds on "${name}": routine 0x${r.id:X} ${['', 'start', 'stop', 'results'][c.control]} answers ${c.answer.len} bytes — over the ${max_rt}-byte ${carrier} limit, ignored'
			}
		}
	}
	for i, m in cfg.memory {
		if m.address_text != '' {
			continue // malformed: reported with the identifiers
		}
		if m.size == 0 || m.size > max_memory_range {
			warns << 'uds on "${name}": memory at 0x${m.address:X} size ${m.size} is not 1..${max_memory_range} bytes — ignored'
			continue
		}
		if m.address > max_u64 - u64(m.size) + 1 {
			warns << 'uds on "${name}": memory at 0x${m.address:X} size ${m.size} runs past the 64-bit address space — ignored'
			continue
		}
		for o in cfg.memory[..i] {
			if o.size > 0 && m.address < o.address + u64(o.size) && o.address < m.address + u64(m.size) {
				warns << 'uds on "${name}": memory at 0x${m.address:X} overlaps the range at 0x${o.address:X} — a request is served from one range only'
				break
			}
		}
	}
	return warns
}

// validate_uds_doip reports a DoIP channel's UDS problems. The id checks in validate_uds do
// not apply — there are no CAN identifiers here — but configuring them anyway is worth saying
// out loud: a block copied from a CAN ECU looks like it addresses something, and does not.
pub fn validate_uds_doip(nodes []project.NodeCfg) []string {
	mut warns := []string{}
	for n in nodes {
		cfg := n.uds or { continue }
		if cfg.rx != 0 || cfg.tx != 0 {
			warns << 'uds on "${n.name}": rx/tx are ignored on a DoIP channel — addressing is the channel\'s tester_address/ecu_address'
		}
		if cfg.functional != 0 {
			warns << 'uds on "${n.name}": functional is ignored on a DoIP channel — DoIP addresses functional requests by logical address'
		}
		if cfg.tx_dl != 0 {
			warns << 'uds on "${n.name}": tx_dl is ignored on a DoIP channel — a DoIP message is not cut into CAN frames'
		}
		for m in cfg.malformed {
			warns << 'uds on "${n.name}": ${m} is not valid — the node is not started'
		}
		warns << validate_content(n.name, cfg, max_response_doip, 'DoIP payload')
		mut usable_dtcs := 0
		for t in cfg.dtcs {
			if t.status > 0xFF {
				warns << 'uds on "${n.name}": DTC 0x${t.code:X} status ${t.status} is not a byte — ignored'
				continue
			}
			if t.code > 0xFFFFFF {
				warns << 'uds on "${n.name}": DTC 0x${t.code:X} is above the 24-bit range — ignored'
				continue
			}
			usable_dtcs++
		}
		if usable_dtcs > max_dtcs_doip {
			warns << 'uds on "${n.name}": ${usable_dtcs} DTCs exceed what one 0x19 response can carry over DoIP (max ${max_dtcs_doip}) — the extra are ignored'
		}
	}
	return warns
}

// max_dtcs is how many faults a 0x19 sub 0x02 response can carry: the header is 3 bytes and
// each record 4, against ISO-TP's maximum. Past it `send` refuses the transfer and the error is
// discarded, so the tester sees only a timeout.
pub const max_dtcs = (max_response - 3) / 4

// max_response is the longest answer one ISO-TP transfer carries (isotp.max_pdu; past 4095 bytes
// its First Frame gives the 32-bit length, which a tester reads only from ISO 15765-2:2016 on).
pub const max_response = isotp.max_pdu

// max_did_bytes is the largest DID value that fits one ISO-TP transfer: max_response less the
// three-byte positive-response header (0x62 + the two identifier bytes).
pub const max_did_bytes = max_response - uds.did_answer_header

// The DoIP equivalents. A diagnostic message is capped at doip.max_payload_len (64 KiB, which
// both ends enforce), of which 4 bytes are the source/target address pair and 3 the UDS
// positive-response header. Each carrier's own limit applies: another's drops configured data the
// selected carrier can carry, and reads answer NRC 0x31 for it.
pub const max_did_bytes_doip = max_response_doip - uds.did_answer_header

// max_response_doip is the longest answer one DoIP diagnostic message carries: the payload less
// the source/target address pair.
pub const max_response_doip = int(doip.max_payload_len) - 4

// max_dtcs_doip is how many faults one 0x19 sub 0x02 response can carry over DoIP: the header
// is 3 bytes and each record 4.
pub const max_dtcs_doip = (int(doip.max_payload_len) - 4 - 3) / 4

// can_id_max is the widest identifier CAN has. Above it SocketCAN masks on transmit while the
// software channel still matches on the unmasked value, so the ECU talks on a DIFFERENT valid
// id and hears nothing.
const can_id_max = u32(0x1FFFFFFF)

// structurally_ok is the single definition of "this pair can be opened at all", used both to
// decide what starts and to keep rejected configurations from reserving ids.
fn structurally_ok(cfg project.UdsCfg) bool {
	if cfg.malformed.len > 0 || cfg.session > 0xFF {
		return false // an id that was silently repaired, or a session that is not a byte
	}
	if cfg.rx == 0 || cfg.tx == 0 || cfg.rx == cfg.tx {
		return false
	}
	if cfg.rx > can_id_max || cfg.tx > can_id_max {
		return false
	}
	if (cfg.rx > 0x7FF) != (cfg.tx > 0x7FF) {
		return false // ISO-TP opens ONE format for the pair
	}
	return true
}

// UdsAddr is a target's identity without its content — names and addresses only.
pub struct UdsAddr {
pub:
	name string
	rx   u32
	tx   u32
	ext  bool
}

// uds_addrs is uds_nodes without the servers.
//
// The Diagnostics panel needs only names and addresses, and it asks every rendered frame.
// Going through uds_nodes there cloned every DID value and rebuilt every DTC table at frame
// rate — with 4092-byte values accepted, that is continuous allocation for data the panel
// never looks at.
pub fn uds_addrs(nodes []project.NodeCfg) []UdsAddr {
	mut out := []UdsAddr{}
	mut claimed := map[u64]bool{}
	for n in nodes {
		cfg := n.uds or { continue }
		if !structurally_ok(cfg) || cfg.rx in claimed || cfg.tx in claimed {
			continue
		}
		claimed[cfg.rx] = true
		claimed[cfg.tx] = true
		out << UdsAddr{
			name: n.name
			rx:   u32(cfg.rx)
			tx:   u32(cfg.tx)
			ext:  isotp.pair_ext(false, u32(cfg.rx), u32(cfg.tx))
		}
	}
	return out
}

// validate_uds reports diagnostic configurations that cannot work as written.
pub fn validate_uds(nodes []project.NodeCfg) []string {
	mut warns := []string{}
	mut by_rx := map[u64]string{}
	mut by_tx := map[u64]string{}
	mut by_tx_dup := map[u64]string{}
	for n in nodes {
		if c := n.uds {
			if c.tx != 0 {
				by_tx[c.tx] = n.name
			}
		}
	}
	for n in nodes {
		cfg := n.uds or { continue }
		if cfg.rx == 0 || cfg.tx == 0 {
			warns << 'uds on "${n.name}": rx and tx must both be set'
			continue
		}
		if cfg.rx == cfg.tx {
			// one ISO-TP channel cannot both listen and answer on a single id: the server
			// would receive its own responses and answer them
			warns << 'uds on "${n.name}": rx and tx are both 0x${cfg.rx:X}'
		}
		if cfg.rx > can_id_max || cfg.tx > can_id_max {
			// SocketCAN masks on send while the software channel matches unmasked, so the ECU
			// would transmit on a different valid id and never hear its tester
			warns << 'uds on "${n.name}": 0x${cfg.rx:X}/0x${cfg.tx:X} exceeds the 29-bit CAN id range'
		}
		if cfg.functional != 0 {
			ext := isotp.pair_ext(false, u32(cfg.rx), u32(cfg.tx))
			if !functional_usable(cfg.functional, ext, physical_ids(uds_nodes(nodes))) {
				why := if cfg.functional > can_id_max {
					'exceeds the 29-bit CAN id range'
				} else if (cfg.functional > 0x7FF) != ext {
					"is not in the frame format of the node's own pair"
				} else {
					"is a served ECU's physical id"
				}
				warns << 'uds on "${n.name}": functional id 0x${cfg.functional:X} ${why} — not answered'
			}
		}
		if (cfg.rx > 0x7FF) != (cfg.tx > 0x7FF) {
			// ISO-TP uses one frame format for the pair; a mixed pair cannot be honoured
			warns << 'uds on "${n.name}": rx 0x${cfg.rx:X} and tx 0x${cfg.tx:X} mix 11-bit and 29-bit addressing'
		}
		if cfg.tx_dl != 0 && !tx_dl_usable(cfg.tx_dl) {
			warns << 'uds on "${n.name}": tx_dl ${cfg.tx_dl} is not one of ${isotp.tx_dls.map(it.str()).join(', ')} — answers in 8-byte frames'
		}
		warns << validate_content(n.name, cfg, max_response, 'ISO-TP')
		for m in cfg.malformed {
			// a stripped character yields a different VALID id, so no range check can see it
			warns << 'uds on "${n.name}": ${m} is not valid — the node is not started'
		}
		for t in cfg.dtcs {
			if t.status > 0xFF {
				warns << 'uds on "${n.name}": DTC 0x${t.code:X} status ${t.status} is not a byte — ignored'
			}
			if t.code > 0xFFFFFF {
				// handle() writes the low three bytes, so 0x1123456 goes out as 0x123456 —
				// a different, possibly real, fault code
				warns << 'uds on "${n.name}": DTC 0x${t.code:X} is above the 24-bit range — ignored'
			}
		}
		mut usable_dtcs := 0
		for t in cfg.dtcs {
			if t.code <= 0xFFFFFF && t.status <= 0xFF {
				usable_dtcs++
			}
		}
		if usable_dtcs > max_dtcs {
			warns << 'uds on "${n.name}": ${usable_dtcs} DTCs exceed what one 0x19 response can carry (max ${max_dtcs}) — the extra are ignored'
		}
		if owner := by_tx[cfg.rx] {
			if owner != n.name { // rx == its OWN tx is the separate, already-reported case
				warns << 'uds on "${n.name}": request id 0x${cfg.rx:X} is "${owner}"\'s response id — it would consume that ECU\'s replies'
			}
		}
		if prev := by_tx_dup[cfg.tx] {
			if prev != n.name {
				// both ECUs answer on one id: a tester holding handles to both receives every
				// reply on both, and one ECU's response can be consumed as the other's result
				warns << 'uds on "${n.name}": response id 0x${cfg.tx:X} is also used by "${prev}"'
			}
		}
		by_tx_dup[cfg.tx] = n.name
		if prev := by_rx[cfg.rx] {
			// two servers listening on one id both answer, and the tester sees whichever
			// arrives first — a coin toss, not a configuration
			warns << 'uds on "${n.name}": request id 0x${cfg.rx:X} is already answered by "${prev}" — this server is not started'
		}
		by_rx[cfg.rx] = n.name
	}
	return warns
}

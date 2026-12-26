// described.v — a simulated ECU's diagnostic server taken from blobly_emb's description of that
// node (its ecu.toml, read by sysview), so it answers as that ECU does: its DIDs at their real
// sizes and values, their read and write gates, its `[uds] services` table, 0x27 at its levels
// with its key, its parameters within their ranges, its declared DTCs. Shared by the GUI and the
// headless runner, like the rest of this module's server building.
//
// THE LINK is the one the Diagnostics panel already uses to show a description for a target
// (sysview.System.node_for): the node addressed as the simulated server is — a CAN server's
// request and response ids (the bus its channel is named after settling a tie), a DoIP entity's
// logical address. Failing that, the one node bearing the simulated node's name. Without a link
// a server keeps what the project gives it, today's content.
module sim

import blobly.candb
import blobly.isotp
import math
import os
import blobly.project
import sync
import blobly.sysview
import blobly.transport
import blobly.uds

// Described is a simulated server built from a description, or why there is none.
pub struct Described {
pub:
	ok     bool
	node   string // the described node's name
	notes  []string
	server uds.Server
}

// describe builds the server for a simulated node reached as `t`, named `name` (the project's
// node name, '' for a channel's built-in server), whose project `uds:` block is `cfg` (none for
// the built-in server). `remote` = served over DoIP. A described node's DIDs and DTCs come from
// the description; the block's own `dids:` replace a value (or add an open, read-only DID) and
// its `dtcs:` set a status, so a project can still seed a fault.
pub fn describe(sys &sysview.System, t sysview.TargetAddr, name string, cfg ?project.UdsCfg, remote bool) Described {
	idx, why := link_node(sys, t, name)
	if idx < 0 {
		if sys.describes(t) {
			// several nodes are addressed so and the bus does not settle it: none is chosen, and
			// no name may choose one either — a description of the wrong ECU is worse than none
			return Described{
				notes: ['${if name != '' { name } else { 'the built-in server' }}: ${sys.node_for(t).why}; served from the project']
			}
		}
		return Described{
			notes: if why != '' { [why] } else { []string{} }
		}
	}
	n := sys.nodes[idx]
	if n.ecu_err != '' {
		return Described{
			node:  n.name
			notes: [
				if n.unreadable() {
					'${n.name}: its ecu.toml could not be read (${n.ecu_err}); served from the project'
				} else {
					'${n.name}: no ecu.toml describes it (declared in system.toml only); served from the project'
				},
			]
		}
	}
	if !n.desc.server {
		return Described{
			node:  n.name
			notes: ['${n.name} declares no diagnostic server; served from the project']
		}
	}
	mut spec, base_notes := n.desc.server_spec(remote)
	// what one answer may carry: one ISO-TP transfer, or a DoIP diagnostic message
	cap := if remote { max_response_doip } else { max_response }
	max_did := uds.did_value_max(cap)
	spec.max_response = cap
	mut notes := n.desc.errs.map('${it} (in its ecu.toml)')
	notes << base_notes
	mut srv := uds.server_from(spec)
	if c := cfg {
		for d in c.dids {
			if d.id <= 0xFFFF && d.value_len() <= max_did { // past that, validate_uds said so
				value := if d.bytes.len > 0 { d.bytes.clone() } else { d.text.bytes() }
				declared := spec.dids.filter(it.id == u16(d.id))
				if declared.len > 0 && declared[0].writable && declared[0].data.len != value.len {
					takes := if declared[0].data.len > uds.max_described_did {
						'0x2E takes no record (past the ${uds.max_described_did}-byte write limit)'
					} else {
						'0x2E takes ${declared[0].data.len}'
					}
					notes << 'DID 0x${d.id:04X}: the project gives it ${value.len} bytes where the description declares ${declared[0].data.len}; it reads the project\'s value and ${takes}'
				}
				srv.put_did(u16(d.id), value)
			}
		}
		declare_io_memory(mut srv, c, cap)
		if c.dtcs.len > 0 && spec.faults.len == 0 {
			notes << 'it has no fault memory (no [[fault]]), so 0x19 is not served and the `dtcs:` of the project are not'
		} else {
			max_dtc := if remote { max_dtcs_doip } else { max_dtcs }
			for x in c.dtcs {
				if x.code <= 0xFFFFFF && x.status <= 0xFF && srv.dtcs.len < max_dtc {
					srv.set_dtc_status(x.code, u8(x.status))
				}
			}
		}
	}
	return Described{
		ok:     true
		node:   n.name
		notes:  notes.map('${n.name}: ${it}')
		server: srv
	}
}

// describe_uds_nodes gives every server a description covers its described content, the live
// DIDs reading the simulation of the node on `iface`. `chans` is each peer's channel name (the
// bus a tie between two nodes of one address is settled by), by the peer's index as UdsNode.src,
// and `rows` every CAN row the project simulates on: an ECU may send a signal on another row
// (simulations_of).
// Returns what to tell the operator: which node each server answers as, and every note.
pub fn describe_uds_nodes(sys &sysview.System, mut nodes []UdsNode, peers []project.NodeCfg, chans []string, iface string, rows []FaultTarget) []string {
	mut out := []string{}
	for mut u in nodes {
		cfg := if u.src >= 0 && u.src < peers.len { peers[u.src].uds } else { none }
		d := describe(sys, sysview.TargetAddr{
			req: u.rx
			rsp: u.tx
			bus: chans[u.src] or { '' }
			ext: u.ext
		}, u.name, cfg, false)
		if d.ok {
			u.server = d.server
			u.described = d.node
			sims := simulations_of(sys, d.node, rows)
			wire_live(mut u.server, d.node, sim_node_key(iface, chans[u.src] or { '' }, u.name),
				sims)
			out << '${u.name}: diagnostics as described for ${d.node} (${os.file_name(sys.path)})'
			out << drop_unsendable_controls(mut u.server, sims).map('${u.name}: ${it}')
			out << live_gaps(u.server, u.name, sims).map('${u.name}: ${it}')
		}
		out << d.notes
	}
	return out
}

// describe_default is a channel's built-in server (on `rx`/`tx`): the node a description
// addresses so, or uds.default_server().
// Its live DIDs read the simulation of the described node, the one of its name on the channel first;
// `rows` is every CAN row the project simulates on.
pub fn describe_default(sys &sysview.System, chan_name string, iface string, rx u32, tx u32, rows []FaultTarget) Described {
	mut d := describe(sys, sysview.TargetAddr{ req: rx, rsp: tx, bus: chan_name }, '', none,
		false)
	if d.ok {
		mut srv := d.server
		sims := simulations_of(sys, d.node, rows)
		wire_live(mut srv, d.node, sim_node_key(iface, chan_name, d.node), sims)
		mut notes := ['${chan_name}: the built-in server answers as described for ${d.node} (${os.file_name(sys.path)})']
		notes << drop_unsendable_controls(mut srv, sims).map('${chan_name}: ${it}')
		notes << d.notes
		return Described{
			...d
			notes:  notes
			server: srv
		}
	}
	return Described{
		notes:  d.notes
		server: uds.default_server()
	}
}

// link_node is the described node a simulated server is (-1: none): by addressing, else — when no
// node is addressed so at all — by name, but never a node a CAN server is in another FORMAT from:
// node_for keeps an 11-bit and a 29-bit pair of one number apart, and so does the name, so a server
// on 11-bit 0x123/0x124 is not described as a node declared 29-bit on those ids (the Diagnostics
// panel, asking node_for, finds no node there either). Such a name is said, in the second value.
fn link_node(sys &sysview.System, t sysview.TargetAddr, name string) (int, string) {
	l := sys.node_for(t)
	if l.node >= 0 {
		return l.node, ''
	}
	if name == '' || sys.describes(t) {
		return -1, ''
	}
	named := only_named(sys, name)
	if named < 0 {
		return -1, ''
	}
	n := sys.nodes[named]
	req, rsp := n.can_ids()
	ext := isotp.pair_ext(t.ext, t.req, t.rsp)
	if !t.doip && (req != 0 || rsp != 0) && n.can_ext() != ext {
		return -1, '${name}: ${os.file_name(sys.path)} addresses ${n.name} on ${pair_width(n.can_ext())} ids 0x${req:X}/0x${rsp:X}, and this simulated server is on ${pair_width(ext)} ids 0x${t.req:X}/0x${t.rsp:X}; not described as it — served from the project'
	}
	return named, ''
}

// only_named is the one described node named `name`, -1 for none or several.
fn only_named(sys &sysview.System, name string) int {
	named := []int{len: sys.nodes.len, init: index}.filter(sys.nodes[it].name == name)
	return if named.len == 1 { named[0] } else { -1 }
}

// pair_width names a pair's format in a note
fn pair_width(ext bool) string {
	return if ext { '29-bit' } else { '11-bit' }
}

// SimNode is a simulated node: the one named `name` on the CAN row `row`.
struct SimNode {
	row  FaultTarget
	name string
}

// simulations_of is every simulated node of `rows` that is the described node `ecu`. A node's
// name does not say which ECU it is, since two rows may each simulate an "SUT": its `uds:` block
// does (link_node), and without one the block of the nodes of its name, else the described node of
// its name. A node whose namesakes are different ECUs is none of them.
fn simulations_of(sys &sysview.System, ecu string, rows []FaultTarget) []SimNode {
	mut namesakes := map[string][]int{}
	for t in rows {
		for n in t.nodes {
			i := linked_by_ids(sys, t, n) or { continue }
			if i !in namesakes[n.name] {
				namesakes[n.name] << i
			}
		}
	}
	mut out := []SimNode{}
	for t in rows {
		for n in t.nodes {
			i := linked_by_ids(sys, t, n) or {
				same := namesakes[n.name]
				match same.len {
					0 { only_named(sys, n.name) }
					1 { same[0] }
					else { -1 }
				}
			}
			if i >= 0 && sys.nodes[i].name == ecu {
				out << SimNode{
					row:  t
					name: n.name
				}
			}
		}
	}
	return out
}

// linked_by_ids is the described node the server of `n` on `t` answers as (-1: none), none when
// `n` configures no server that starts.
fn linked_by_ids(sys &sysview.System, t FaultTarget, n project.NodeCfg) ?int {
	cfg := n.uds or { return none }
	if !structurally_ok(cfg) {
		return none
	}
	req, rsp := u32(cfg.rx), u32(cfg.tx)
	i, _ := link_node(sys, sysview.TargetAddr{
		req: req
		rsp: rsp
		bus: t.channel
		ext: isotp.pair_ext(false, req, rsp)
	}, n.name)
	return i
}

// live_table is the simulated signal values a described server's live DIDs read: what the
// simulation loop of a wire last sent (publish_live) for the signals some described server asked
// for (want_live). Process-wide like the fault table, and for the same reason: the simulation and
// the diagnostic server run on different threads, reached through different call chains.
__global live_table = &LiveTable{}

pub struct LiveTable {
mut:
	mu   sync.RwMutex
	want map[string]bool      // by live_key
	vals map[string]Published // by live_key
}

// Published is the value a frame carried, and when that frame was sent (SimMessage.last_mono):
// a pass that sends nothing publishes the frames before it again.
struct Published {
	value uds.LiveValue
	sent  u64
}

// sim_node_key names a simulated node by wire, channel and name: node names are not unique across
// the channels of one wire.
fn sim_node_key(iface string, chan_name string, node string) string {
	return '${transport.destination_key(iface)}|${chan_name}|${node}'
}

// live_key names a signal of the simulated node `node_key` (sim_node_key).
fn live_key(node_key string, signal string) string {
	return '${node_key}|${signal}'
}

// want_live registers a simulated node's signal a described server reads, so the simulation
// publishes it.
fn want_live(node_key string, signal string) {
	live_table.mu.lock()
	live_table.want[live_key(node_key, signal)] = true
	live_table.mu.unlock()
}

// clear_live forgets every want and value, and every signal a tester controls: a new run registers
// its own.
pub fn clear_live() {
	set_values.end_controls()
	live_table.mu.lock()
	live_table.want.clear()
	live_table.vals.clear()
	live_table.mu.unlock()
}

// live_value is the value published of `signal` by the simulated nodes `nodes` (sim_node_key),
// one ECU's: what `own` sent, else what was sent last; none before any of them has sent it.
fn live_value(own string, nodes []string, signal string) ?uds.LiveValue {
	live_table.mu.rlock()
	defer {
		live_table.mu.runlock()
	}
	mut newest := Published{}
	for k in nodes {
		p := live_table.vals[live_key(k, signal)] or { continue }
		if k == own {
			return p.value
		}
		if p.sent > newest.sent {
			newest = p
		}
	}
	return if newest.sent > 0 { newest.value } else { none }
}

// publish_live records, for the signals a described server wants, the value the last frame
// due_frames sent of its message carried: a value set on the signal (setsignal.v), else its
// generator's, else the one read from that frame's payload — every signal of the message, so one
// let go of goes back to what the frame carries. A signal that frame did not carry (a multiplexed one off its page) keeps the
// value the last frame carrying it published; so does one a tester controls (0x2F) and nothing
// else drives, since what is published is the application's value and not the tester's.
pub fn publish_live(iface string, chan_name string, e &Engine) {
	live_table.mu.rlock()
	empty := live_table.want.len == 0
	live_table.mu.runlock()
	if empty {
		return
	}
	for ecu in e.ecus {
		node := sim_node_key(iface, chan_name, ecu.name)
		for m in ecu.messages {
			if m.last_n < 0 {
				continue // a response, or none handed out yet: no frame carries a generator's value
			}
			mut names := m.msg.signals.map(it.name)
			for g in m.signals {
				if g.name !in names {
					names << g.name
				}
			}
			for v in m.last_set {
				if !v.control && v.signal !in names {
					names << v.signal
				}
			}
			carried := m.msg.carried(m.last_data)
			for name in names {
				if !carried_last(m.msg, carried, name) {
					continue // not in the last frame: its live value stays what the last one carrying it said
				}
				k := live_key(node, name)
				live_table.mu.rlock()
				wanted := k in live_table.want
				live_table.mu.runlock()
				if !wanted || (m.last_set.any(it.control && it.signal == name)
					&& !driven_last(m, name)) {
					continue
				}
				v := last_sent_live(m, name)
				live_table.mu.lock()
				// another message of the node may have carried it since
				if m.last_mono >= live_table.vals[k].sent {
					live_table.vals[k] = Published{
						value: v
						sent:  m.last_mono
					}
				}
				live_table.mu.unlock()
			}
		}
	}
}

// carried_last is whether the last frame sent of `msg` carried `name`, by `carried`
// (msg.carried of that payload): a multiplexed signal only on its page, every signal only where
// the payload holds it. A name that is not a signal of the message (a generator's) is carried.
fn carried_last(msg candb.Message, carried []bool, name string) bool {
	for i, sig in msg.signals {
		if sig.name == name {
			return carried[i]
		}
	}
	return true
}

// driven_last is whether a value set on `name` or a generator gave it its value in the last frame
// sent of `m`.
fn driven_last(m SimMessage, name string) bool {
	return m.last_set.any(!it.control && it.signal == name) || m.signals.any(it.name == name)
}

// last_sent_live is the live value of `name` in the last frame sent of `m`: the value set on it,
// else its generator's, else the bits that frame's payload holds for it (a start value, or what
// an injected out_of_range put there), taken as they are so a wide integer keeps every bit.
fn last_sent_live(m SimMessage, name string) uds.LiveValue {
	sig := m.msg.signal_named(name) or { return live_rounded(last_sent_value(m, name, none)) }
	if !driven_last(m, name) && sig.is_scalar() && sig.fits(m.last_data.len) {
		return live_raw(sig, sig.raw_value(m.last_data))
	}
	return live_encoded(sig, last_sent_value(m, name, sig))
}

// last_sent_value is the physical value of `name` in the last frame sent of `m`: the value set on
// it, else its generator's, else what raw 0 decodes to in `sig`.
fn last_sent_value(m SimMessage, name string, sig ?candb.Signal) f64 {
	for v in m.last_set {
		if v.signal == name && !v.control {
			return v.value
		}
	}
	for s in m.signals {
		if s.name == name {
			return s.gen.value(m.last_t, m.last_n)
		}
	}
	if s := sig {
		return s.phys_from_raw(0)
	}
	return 0
}

// live_encoded is a physical value as `sig` encodes it: live_raw of its raw bits, held to the
// signal's width.
fn live_encoded(sig candb.Signal, phys f64) uds.LiveValue {
	return live_raw(sig, sig.raw_from_phys(phys))
}

// live_raw is the live value of `sig`'s raw bits: the integer itself at factor 1 and offset 0
// (a signed signal's two's complement read), else the physical value rounded to the nearest.
fn live_raw(sig candb.Signal, raw u64) uds.LiveValue {
	if sig.factor != 1 || sig.offset != 0 {
		return live_rounded(sig.phys_from_raw(raw))
	}
	if !sig.is_signed || sig.length <= 0 {
		return uds.LiveValue{
			bits: raw
		}
	}
	if sig.length < 64 && raw & (u64(1) << (sig.length - 1)) != 0 {
		return uds.live_int(i64(raw) - (i64(1) << sig.length)) // two's-complement negative
	}
	return uds.live_int(i64(raw))
}

// live_rounded is a physical value rounded to the nearest integer, held to the 64-bit ranges.
fn live_rounded(phys f64) uds.LiveValue {
	p := math.round(phys)
	if math.is_nan(p) {
		return uds.LiveValue{}
	}
	if p < 0 {
		return uds.live_int(if p <= -9.223372036854775808e18 { min_i64 } else { i64(p) })
	}
	return uds.LiveValue{
		bits: if p >= 1.8446744073709551616e19 { max_u64 } else { u64(p) }
	}
}

// wire_live points a described server's live DIDs, and the signals it lets a tester control, at
// `sims`, the simulated nodes that are its ECU `ecu` (simulations_of): a DID reads what the
// server's own node sends (`own`, its sim_node_key), else — an ECU on several buses is simulated
// on each, and a DoIP entity (`own` '') sends no frames itself — the value sent last on any.
fn wire_live(mut srv uds.Server, ecu string, own string, sims []SimNode) {
	live := srv.spec.dids.filter(it.source == .live)
	if live.len == 0 {
		return
	}
	mut nodes := if own != '' { [own] } else { []string{} }
	for n in sims {
		k := sim_node_key(n.row.iface, n.row.channel, n.name)
		if k !in nodes {
			nodes << k
		}
	}
	for d in live {
		for k in nodes {
			want_live(k, d.signal)
		}
	}
	srv.signal_value = fn [own, nodes] (signal string) ?uds.LiveValue {
		return live_value(own, nodes, signal)
	}
	srv.taken = &NodeControls{
		ecu:   ecu
		nodes: nodes
	}
}

// NodeControls is where the signals of a simulated ECU that testers take over stand for one of
// its servers (uds.SignalControls): in the table the simulation sends by (setsignal.v).
@[heap]
struct NodeControls {
	ecu   string
	nodes []string // the simulated nodes that are the ECU, by sim_node_key
}

pub fn (c &NodeControls) held(signal string) ?i64 {
	return set_values.held(c.ecu, signal)
}

pub fn (mut c NodeControls) hold(signal string, value i64) {
	set_values.hold(Control{
		ecu:    c.ecu
		signal: signal
		nodes:  c.nodes
		value:  value
		by:     voidptr(c)
	})
}

pub fn (mut c NodeControls) give_back(signal string, own bool) {
	set_values.give_back(c.ecu, signal, if own { voidptr(c) } else { unsafe { nil } })
}

// drop_unsendable_controls takes from `srv` each control of a signal that a frame of its ECU,
// simulated as `sims`, would not carry as a tester holds it, by the rule a script's set value is
// refused by (FaultTarget.takes) and the one the description's own database is held to
// (candb.Message.whole_value_refusal), on every row the ECU sends the signal on: 0x2F would answer
// that it holds a value no frame shows. A note for each.
fn drop_unsendable_controls(mut srv uds.Server, sims []SimNode) []string {
	mut kept := []uds.ControlSpec{}
	mut out := []string{}
	for c in srv.spec.controls {
		if why := unsendable(c, sims) {
			out << 'DID 0x${c.did:04X}: 0x2F does not control ${c.signal}: ${why}'
		} else {
			kept << c
		}
	}
	if out.len > 0 {
		srv.spec = uds.ServerSpec{
			...srv.spec
			controls: kept
		}
	}
	return out
}

// unsendable is why a frame of one of `sims` does not carry every value of control `c`, if one
// does not.
fn unsendable(c uds.ControlSpec, sims []SimNode) ?string {
	for n in sims {
		for m in n.row.db.messages_from(n.name) {
			sig := m.signal_named(c.signal) or { continue }
			for end in [c.lo, c.hi] {
				n.row.takes(n.name, m.name, c.signal, f64(end)) or { return err.msg() }
			}
			if why := m.whole_value_refusal(sig) {
				return '${why}, on ${n.row.channel}'
			}
		}
	}
	return none
}

// live_gaps: a note for each live DID of `srv` whose signal none of `sims`, the simulated nodes
// that are its ECU, generates — it reads zeros (the default of a signal a tester may control), or
// the start value the simulated `node` sends.
fn live_gaps(srv uds.Server, node string, sims []SimNode) []string {
	mut out := []string{}
	for d in srv.spec.dids {
		if d.source != .live {
			continue
		}
		if !sims.any(it.generates(d.signal)) {
			unsent := if srv.spec.controls.any(it.signal == d.signal) { 'its default' } else { 'zeros' }
			out << 'DID 0x${d.id:04X} reads ${d.signal}, which no simulated ${node} generates; it reads ${unsent}, or the start value a simulated ${node} sends'
		}
	}
	return out
}

fn (n SimNode) generates(signal string) bool {
	return n.row.nodes.any(it.name == n.name && it.signals.any(it.signal == signal))
}

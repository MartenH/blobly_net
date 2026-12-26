// sysview — the read-only SYSTEM model behind the System panel
// (docs/dbc_editor.md roadmap: viewer, deliberately NOT an editor). Parses a
// blobly_emb system.toml (buses, once-declared cross-node signals with their
// producers, nodes with their identity blocks) plus each node's ecu.toml
// (whose FB handlers' reads/writes derive the consumers), and computes what
// text is bad at seeing: the communication matrix and the per-bus id
// allocation with collisions. Validation stays in blobly_emb (ecucheck/
// syscheck) — this module only renders the truth it finds, GUI-free and
// independently testable.
module sysview

import os
import toml
import blobly.candb

pub struct SysBus {
pub mut:
	name    string
	kind    string = 'can' // the carrier: 'can' (DBC frames) or 'someip' (a service)
	iface   string
	fd      bool
	bitrate int
	dbc     string // as written (relative to the system.toml dir)
	nm_lo   u32    // NM peers range (0 = none)
	nm_hi   u32
	// the cluster's NM timeout, repeat-message time and message cycle (`nm = { timeout_ms,
	// repeat_ms, msg_cycle_ms }`); 0 = not stated
	nm_timeout_ms int
	nm_repeat_ms  int
	nm_cycle_ms   int
	subnet  string // a someip segment's network, "192.168.77.0/24"; its members give a `host`
	// a someip segment's service id and interface version, which its events carry (events.v)
	service     int
	version     int
	has_service bool // `service` is given (0 is a service id)
}

// bus_kinds: the carriers a bus may declare, as blobly_emb's sysmodel names them
const bus_kinds = ['can', 'someip']

// is_can: the bus carries CAN frames, so it has an id allocation and a DBC
pub fn (b SysBus) is_can() bool {
	return b.kind == 'can'
}

pub struct SysSignal {
pub mut:
	name      string
	producer  string // node name (from system.toml — the single writer)
	bus       string
	frame     string
	cycle_ms  int
	fields    []Field  // its value fields, in the file's order
	consumers []string // node names whose ecu.toml FBs read it (derived)
}

// no_ecu is the `ecu_err` of a node declared with no ecu.toml: a tester knows nothing of what it
// serves, as of a node whose ecu.toml cannot be read, but nothing failed.
pub const no_ecu = 'no ecu.toml: declared in system.toml only'

pub struct SysNode {
pub mut:
	name     string
	ecu      string // path as written
	buses    []string
	nm       u32 // NM node offset within the cluster (0 = none)
	diag_req u32
	diag_rsp u32
	// the diag ids are 29-bit (`ext = true`, or normal fixed addressing: addressing.v)
	diag_ext bool
	// non-empty: its diag was given and could not be read (addressing.v, said in errs) — it then
	// addresses nothing, and its ecu.toml's [isotp] pair does not stand in for it
	diag_err string
	doip     u32 // its DoIP entity's logical address (`doip = { logical = ... }`); 0 = none
	testers  []u16  // who may activate routing at that entity (`doip = { testers = [...] }`)
	address  string // its network address (`endpoint = { address = ... }`, or its `host` on its segment's subnet); '' = none
	host     i64    // `endpoint = { host = 50 }`: resolved into address by resolve_hosts
	has_host bool   // the endpoint gives `host` (any value): its address is derived, '' when it cannot be
	// the endpoint says `someip = false`: on its segment by address, speaking no SOME/IP there
	no_someip bool
	trace    int
	reads    []string // signal names its FB handlers read (from its ecu.toml)
	writes   []string // signal names its FB handlers write
	ecu_err  string   // non-empty: its ecu.toml could not be read/parsed
	desc     EcuDesc  // its diagnostic description (faults, DIDs, parameters)
	manifest NodeManifest // its trace manifest, beside its ecu.toml (manifests.v)
	odx      string   // `<source>#<variant>` for a node a project row describes by ODX (odxnodes.v)
	// the wires (transport.destination_key) of the rows describing it by ODX: it is reached on a
	// row of its bus's name on one of them only; empty for a system.toml node
	wires []string
}

// unreadable is whether the node's description failed to load: an ecu.toml or ODX it names that
// cannot be read, never a node declared with none.
pub fn (n &SysNode) unreadable() bool {
	return n.ecu_err != '' && n.ecu_err != no_ecu
}

// IdUse is one allocated identifier on a bus, for the allocation table.
pub struct IdUse {
pub mut:
	id    u32
	ext   bool   // frame kind is part of CAN identity (std/ext share numbers)
	kind  string // 'frame' | 'nm' | 'diag-req' | 'diag-rsp'
	owner string // frame name or node name
}

pub struct System {
pub mut:
	path    string
	buses   []SysBus
	signals []SysSignal
	events  []SysEvent // the SOME/IP segments' events (events.v)
	nodes   []SysNode
	errs    []string // load-time problems worth showing (missing DBC etc.)
	// precomputed at load (id_allocation parses the bus DBC — a per-frame
	// GUI must never re-read files): bus -> sorted allocation / collision
	// keys (id | ext<<32 — the frame KIND is part of identity)
	// every file the model was read from, stamped as it was read (sources.v): what decides
	// whether the model, and anything derived from it, is still current
	sources []Source
	alloc   map[string][]IdUse
	cols  map[string][]u64
	// bus -> the identities whose sender the model names (heard.v), precomputed with the allocation
	talk map[string][]Speaker
}

fn tstr(m map[string]toml.Any, key string) string {
	if v := m[key] {
		if v is string {
			return v
		}
	}
	return ''
}

fn tint(m map[string]toml.Any, key string) i64 {
	if v := m[key] {
		if v is i64 {
			return v
		}
	}
	return 0
}

fn tarr(doc toml.Doc, key string) []toml.Any {
	if v := doc.value_opt(key) {
		return v.array()
	}
	return []toml.Any{}
}

// load parses a system.toml and every reachable node ecu.toml, deriving the
// consumer sets. Missing/broken pieces degrade into errs/ecu_err — a viewer
// shows what it can, it never refuses the whole system for one bad file.
pub fn load(path string) !System {
	top, text := read_source(path)
	doc := toml.parse_text(text or { return error('cannot read ${path}') })!
	base := os.dir(path)
	mut sys := System{
		path:    path
		sources: [top]
	}

	if bv := doc.value_opt('bus') {
		for bname, bcfg in bv.as_map() {
			bm := bcfg.as_map()
			mut b := SysBus{
				name:    bname
				iface:   tstr(bm, 'interface')
				bitrate: int(tint(bm, 'bitrate'))
				dbc:     tstr(bm, 'dbc')
				subnet:  tstr(bm, 'subnet')
				service: int(tint(bm, 'service'))
				version: int(tint(bm, 'version'))

				has_service: 'service' in bm
			}
			// an absent kind is CAN; anything but the two carriers is said, never read as either
			if kv := bm['kind'] {
				b.kind = if kv is string { kv } else { kv.to_toml() }
				if b.kind !in bus_kinds {
					sys.errs << 'bus ${bname}: unknown kind "${b.kind}" — the carrier is "can" or "someip"'
				}
			}
			if v := bm['fd'] {
				if v is bool {
					b.fd = v
				}
			}
			if nmv := bm['nm'] {
				nmm := nmv.as_map()
				if pv := nmm['peers'] {
					pa := pv.array()
					if pa.len == 2 {
						b.nm_lo = u32(pa[0].int())
						b.nm_hi = u32(pa[1].int())
					}
				}
				b.nm_timeout_ms = int(tint(nmm, 'timeout_ms'))
				b.nm_repeat_ms = int(tint(nmm, 'repeat_ms'))
				b.nm_cycle_ms = int(tint(nmm, 'msg_cycle_ms'))
			}
			sys.buses << b
		}
	}

	for sg in tarr(doc, 'signal') {
		sm := sg.as_map()
		sys.signals << SysSignal{
			name:     tstr(sm, 'name')
			producer: tstr(sm, 'producer')
			bus:      tstr(sm, 'bus')
			frame:    tstr(sm, 'frame')
			cycle_ms: int(tint(sm, 'cycle_ms'))
			fields:   fields_of(sm)
		}
	}
	mut sig_fields := map[string][]Field{}
	for sg in sys.signals {
		sig_fields[sg.name] = sg.fields
	}

	for nd in tarr(doc, 'node') {
		nm := nd.as_map()
		mut n := SysNode{
			name:  tstr(nm, 'name')
			ecu:   tstr(nm, 'ecu')
			nm:    u32(tint(nm, 'nm'))
			trace: int(tint(nm, 'trace'))
		}
		if bv := nm['buses'] {
			for b in bv.array() {
				n.buses << b.string()
			}
		}
		if dv := nm['diag'] {
			a := addressing_of(dv.as_map(), 'req', 'rsp')
			n.diag_req, n.diag_rsp, n.diag_ext = a.req, a.rsp, a.ext
			for e in a.errs {
				sys.errs << 'node ${n.name}: diag ${e}'
			}
			if a.unreadable {
				n.diag_err = a.errs.join('; ')
			}
		}
		mut node_bench_key := ?bool(none)
		if dv := nm['doip'] {
			dm := dv.as_map()
			n.doip = u32(tint(dm, 'logical'))
			if b := dm['allow_bench_key'] {
				node_bench_key = b is bool && b
			}
			if tv := dm['testers'] {
				for x in tv.array() {
					if x is i64 && x >= 0 && x <= 0xFFFF {
						n.testers << u16(x)
					}
				}
			}
		}
		if ev := nm['endpoint'] {
			n.address = tstr(ev.as_map(), 'address')
			if hv := ev.as_map()['host'] {
				n.has_host = true
				n.host = if hv is i64 { hv } else { -1 } // not an integer: refused as no host
			}
			if sv := ev.as_map()['someip'] {
				n.no_someip = sv is bool && !sv
			}
		}
		// a node system.toml declares and nothing here builds: not described, and no failure; an
		// `ecu` that is not a path is a mistake, and said
		if n.ecu == '' {
			if 'ecu' in nm {
				n.ecu_err = 'node ${n.name}: ecu is not a path'
				sys.errs << n.ecu_err
			} else {
				n.ecu_err = no_ecu
			}
			sys.nodes << n
			continue
		}
		// the node's internals: reads/writes across every FB handler
		epath := os.join_path(base, n.ecu)
		esrc, etext := read_source(epath)
		sys.sources << esrc // a missing one too: its appearing is a change
		// unwrapped once, before the chain: V3 narrows `etext` after the none check and refuses
		// an or-block on it, while the older compiler does not narrow — this reads the same on both
		ecu_text := etext or { '' }
		// beside its ecu.toml
		mpath := manifest_path(epath)
		msrc, mtext := read_source(mpath)
		sys.sources << msrc // a missing one too: a build writing it is a change
		n.manifest = read_manifest(mpath, mtext, n.name)
		if etext == none {
			n.ecu_err = 'cannot read ${epath}'
		} else if ndoc := toml.parse_text(ecu_text) {
			n.desc = parse_ecu_desc(ndoc, sig_fields)
			if b := node_bench_key {
				n.desc.allow_bench_key = b // the system's, which sysgen lowers into [doip]
			}
			for fb in tarr(ndoc, 'fb') {
				fm := fb.as_map()
				if hv := fm['handler'] {
					for h in hv.array() {
						hm := h.as_map()
						if rv := hm['reads'] {
							for r in rv.array() {
								if r.string() !in n.reads {
									n.reads << r.string()
								}
							}
						}
						if wv := hm['writes'] {
							for w in wv.array() {
								if w.string() !in n.writes {
									n.writes << w.string()
								}
							}
						}
					}
				}
			}
		} else {
			n.ecu_err = '${err}'
		}
		sys.nodes << n
	}
	sys.resolve_hosts(os.getenv(subnet_env))

	// derive consumers: a node reading a cross-node signal consumes it
	for i, sg in sys.signals {
		for n in sys.nodes {
			if sg.name in n.reads && n.name != sg.producer {
				sys.signals[i].consumers << n.name
			}
		}
	}
	sys.read_events(doc)
	// precompute the id tables ONCE — the panel renders every frame
	for b in sys.buses {
		alloc, senders := sys.compute_allocation(b.name)
		sys.alloc[b.name] = alloc
		sys.cols[b.name] = compute_collisions(alloc)
		sys.talk[b.name] = sys.compute_speakers(b.name, alloc, senders)
	}
	return sys
}

// id_allocation returns the precomputed allocation for `bus` (load-time —
// the panel calls this per rendered frame and must not touch the filesystem).
pub fn (sys System) id_allocation(bus string) []IdUse {
	return sys.alloc[bus] or { []IdUse{} }
}

// collision_count returns how many (id, kind) identities collide on `bus`.
pub fn (sys System) collision_count(bus string) int {
	return (sys.cols[bus] or { []u64{} }).len
}

// is_collision reports whether this exact (id, kind) identity is allocated
// more than once on `bus` — a std/ext numeric twin of a colliding pair is NOT
// itself in collision.
pub fn (sys System) is_collision(bus string, id u32, ext bool) bool {
	key := u64(id) | (u64(if ext { 1 } else { 0 }) << 32)
	return key in (sys.cols[bus] or { []u64{} })
}

// compute_allocation is the allocation of `bus`, and beside it each DBC frame identity's
// transmitters (Message.senders, every message defining it), which the speakers are read from
// without loading the DBC twice.
fn (mut sys System) compute_allocation(bus string) ([]IdUse, map[u64][]string) {
	mut out := []IdUse{}
	mut senders := map[u64][]string{}
	mut b := SysBus{}
	for sb in sys.buses {
		if sb.name == bus {
			b = sb
		}
	}
	// only a CAN bus has arbitration ids to allocate; a someip segment's contract is its service
	if !b.is_can() {
		return out, senders
	}
	if b.dbc == '' {
		sys.errs << 'bus ${bus}: no dbc declared — frame ids absent from the allocation'
	} else {
		dbp := os.join_path(os.dir(sys.path), b.dbc)
		if db := candb.load_dbc_file(dbp) {
			for m in db.messages {
				out << IdUse{
					id:    m.id
					ext:   m.ext
					kind:  'frame'
					owner: m.name
				}
				k := heard_key(0, m.id, m.ext)
				mut tx := senders[k] or { []string{} }
				for n in m.senders() {
					if n !in tx {
						tx << n
					}
				}
				senders[k] = tx
			}
			sys.resolve_controls(bus, db)
		} else {
			// an omitted DBC would make the table LOOK valid while missing
			// every frame id — surface it instead
			sys.errs << 'bus ${bus}: DBC ${b.dbc} not loaded (${err}) — frame ids missing from the allocation'
		}
	}
	for n in sys.nodes {
		if bus !in n.buses {
			continue
		}
		// configured ids above 0x7FF are 29-bit extended by convention (the
		// GUI's trace_ext rule) — the kind is part of collision identity
		if b.nm_lo != 0 && n.nm != 0 {
			nid := b.nm_lo + n.nm
			out << IdUse{
				id:    nid
				ext:   nid > 0x7FF
				kind:  'nm'
				owner: n.name
			}
		}
		// the ids a tester addresses it by — the ONE rule node_for and can_targets use too, so a
		// node addressed by its own [isotp] pair has those ids allocated, collisions and all — in
		// the format the node declares (can_ext): a 29-bit id is another frame than the 11-bit one
		req, rsp := n.can_ids()
		ext := n.can_ext()
		if req != 0 {
			out << IdUse{
				id:    req
				ext:   ext
				kind:  'diag-req'
				owner: n.name
			}
		}
		if rsp != 0 {
			out << IdUse{
				id:    rsp
				ext:   ext
				kind:  'diag-rsp'
				owner: n.name
			}
		}
	}
	out.sort_with_compare(fn (a &IdUse, x &IdUse) int {
		if a.id != x.id {
			return if a.id < x.id { -1 } else { 1 }
		}
		if a.ext != x.ext {
			return if !a.ext { -1 } else { 1 }
		}
		return a.owner.compare(x.owner)
	})
	return out, senders
}

// compute_collisions: (id, kind) identities allocated more than once — the
// kind stays IN the key all the way to the highlight, so a std/ext numeric
// twin of a colliding pair is never flagged itself.
fn compute_collisions(alloc []IdUse) []u64 {
	mut seen := map[u64]int{}
	for a in alloc {
		key := u64(a.id) | (u64(if a.ext { 1 } else { 0 }) << 32)
		seen[key]++
	}
	mut out := []u64{}
	for key, c in seen {
		if c > 1 {
			out << key
		}
	}
	out.sort()
	return out
}

// matrix_cell renders a signal×node cell: 'P' producer, 'C' consumer,
// 'W' local writer that is NOT the declared producer (suspicious), '' none.
pub fn (sys System) matrix_cell(sig SysSignal, node SysNode) string {
	if node.name == sig.producer {
		return 'P'
	}
	if sig.name in node.writes {
		return 'W' // writes it but is not the declared producer — suspicious
	}
	if node.name in sig.consumers {
		return 'C'
	}
	return ''
}

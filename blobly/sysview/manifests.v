module sysview

import os
import toml
import blobly.telem

// manifests.v — where a node's flight recorder and shell are reached. Its ecu.toml says whether it
// has them (`[trace]`, `[shell]`), on which of its own controllers (`can0`) and at which ids it binds
// literally; the manifest loom2v writes into `gen/` beside it says the ids it was built with, and
// names the handlers, threads and cores a dump records. So a node is reached on the project channel
// named after the system bus that controller is — the rule the diagnostic server is reached by
// (`diag_bus`) — and no `manifest:` key on a row is needed to find it; where its manifest was not
// generated here (a board flashed from elsewhere), the ecu.toml's ids still reach it.

// ModuleDecl is a node's `[trace]` or `[shell]` table, as loom2v reads it.
pub struct ModuleDecl {
pub:
	on  bool   // declared, and not `enabled = false`
	bus string // the node's own controller ('can0', 'eth0'): the table's `bus`, else [telemetry]'s
	// endpoints bound to a literal id; one left out takes loom2v's default
	ids map[string]u32
	// endpoints bound to a DBC message name: their id is in the manifest only
	named  []string
	method u32 // [shell] method: a shell over SOME/IP
	// ids loom2v refuses, each said once: an endpoint bound to one reaches nothing
	errs []string
}

// module_decl reads table `blk` of an ecu.toml (blobly_emb ecumodel's `module_bus` for its bus);
// a literal id past `max` (loom2v's bound for the table) is refused.
fn module_decl(doc toml.Doc, blk string, endpoints []string, max u32) ModuleDecl {
	v := doc.value_opt(blk) or { return ModuleDecl{} }
	m := v.as_map()
	mut bus := tstr(m, 'bus')
	if bus == '' {
		if tv := doc.value_opt('telemetry') {
			bus = tstr(tv.as_map(), 'bus')
		}
	}
	mut ids := map[string]u32{}
	mut named := []string{}
	mut errs := []string{}
	for e in endpoints {
		if b := m[e] {
			if b is i64 {
				if b < 0 || b > i64(max) {
					errs << '[${blk}] ${e} = ${b}: not an id loom2v takes (0..0x${max:X}); not read'
				} else {
					ids[e] = u32(b)
				}
			} else if b is string {
				named << e
			}
		}
	}
	off := if e := m['enabled'] { e is bool && !e } else { false }
	return ModuleDecl{
		on:     !off
		bus:    bus
		ids:    ids
		named:  named
		method: u32(tint(m, 'method'))
		errs:   errs
	}
}

// trace_id_max is the largest id a `[trace]` endpoint takes: loom2v refuses an extended one, the
// trace runners speaking standard frames. shell_id_max a `[shell]` one's: any CAN id.
pub const trace_id_max = u32(0x7FF)
pub const shell_id_max = u32(0x1FFFFFFF)

// trace_frames: the ids a `[trace]` binds, loom2v's defaults for the rest.
pub fn (d ModuleDecl) trace_frames() telem.TraceFrames {
	return telem.TraceFrames{
		cmd:     d.ids['cmd'] or { 0 }
		rsp:     d.ids['rsp'] or { 0 }
		record:  d.ids['record'] or { 0 }
		dump_fc: d.ids['dump_fc'] or { 0 }
		bus:     d.bus
	}.or_defaults()
}

// shell_frames: the ids a `[shell]` binds, loom2v's defaults for the rest.
pub fn (d ModuleDecl) shell_frames() telem.ShellFrames {
	return telem.ShellFrames{
		input: d.ids['in'] or { 0 }
		fc:    d.ids['fc'] or { 0 }
		out:   d.ids['out'] or { 0 }
		bus:   d.bus
	}.or_defaults()
}

// NodeManifest is the trace manifest beside a node's ecu.toml, as `load` read it.
pub struct NodeManifest {
pub:
	path  string         // where it was looked for
	found bool           // it is there and is this node's
	m     telem.Manifest // what it says (found)
	err   string         // it is there and could not be read, or names another node
	// it names another node: two nodes' ecu.toml share one folder, so it is that node's, and says
	// nothing of this one
	foreign bool
}

// manifest_path is where loom2v writes a node's manifest: `gen/trace-manifest.csv` beside its
// ecu.toml.
pub fn manifest_path(ecu_path string) string {
	return os.join_path(os.dir(ecu_path), 'gen', 'trace-manifest.csv')
}

// read_manifest reads the manifest at `path` as node `name`'s. One generated for another node (two
// nodes' ecu.toml in one folder share one `gen/`) is not this node's; a missing one is no error.
fn read_manifest(path string, text ?string, name string) NodeManifest {
	t := text or {
		if os.exists(path) {
			return NodeManifest{
				path: path
				err:  '${path} cannot be read'
			}
		}
		return NodeManifest{
			path: path
		}
	}
	// whose it is first, from its header: another node's says nothing of this one, read or not
	owner := telem.generated_by(t)
	if owner != '' && owner != name {
		return NodeManifest{
			path:    path
			err:     '${path} was generated for ${owner}, not ${name}'
			foreign: true
		}
	}
	m := telem.parse_manifest(t) or {
		return NodeManifest{
			path: path
			err:  '${path}: ${err}'
		}
	}
	return NodeManifest{
		path:  path
		found: true
		m:     m
	}
}

// bus_of_local is the system CAN bus a node's own controller name `local` is: `can0` on a node with
// one bus, the system bus's `interface` on a node with several (blobly_emb sysmodel's
// `local_can_iface`, as `diag_bus` reads `[isotp] bus`). An empty name is the node's only CAN bus.
// none when no CAN bus the node is declared on is that controller.
pub fn (sys &System) bus_of_local(n &SysNode, local string) ?string {
	cans := n.buses.filter(fn [sys] (b string) bool {
		return sys.buses.any(it.name == b && it.kind == 'can')
	})
	if local == '' {
		return if cans.len == 1 { cans[0] } else { none }
	}
	for b in cans {
		for sb in sys.buses {
			if sb.name == b {
				own := if n.buses.len == 1 { 'can0' } else { sb.iface }
				if own == local {
					return b
				}
			}
		}
	}
	return none
}

// RowManifest is a project channel's own `manifest:`, as the front end read it.
pub struct RowManifest {
pub:
	chan  string
	iface string
	ref   string         // as the project spells it
	node  string         // who it describes: its node, else the folder it was generated into
	m     telem.Manifest // what it says (no `err`)
	err   string         // it could not be read: `<ref>: <why>`
}

// row_manifest is the channel's own manifest of `node`, read or not; an empty one (no `ref`) where
// the channel has none of it.
fn row_manifest(rows []RowManifest, node string, ch ChanRef) RowManifest {
	for rm in rows {
		if rm.node == node && rm.chan == ch.name && rm.iface == ch.iface {
			return rm
		}
	}
	return RowManifest{}
}

// IdSource is where a target's ids are from.
pub enum IdSource {
	own // the manifest beside its ecu.toml
	row // the channel's own `manifest:` of the node, its own manifest stating none
	ecu // its ecu.toml, loom2v's defaults for the rest
}

// FrameTarget is a node's trace recorder or CAN shell on one project channel.
pub struct FrameTarget {
pub:
	node  int
	bus   string // the system bus the frames are on
	iface string // the channel's interface
	// another channel bears the same name: the label must say which this is
	shared_name bool
	// the ids, from `source`
	frames telem.TraceFrames // a recorder
	shell  telem.ShellFrames // a shell
	source IdSource
	// endpoints the ecu.toml binds by DBC message name, with no manifest to say their id: the
	// default stands in for it
	guessed []string
	// the manifest a recorder's lanes are named from (`named`): its own, else the channel's
	m     telem.Manifest
	named bool
	// the channel's own manifest of the node: the one whose ids or names are used (`ref`), or one
	// that could not be read (`err`), which a front end says
	row RowManifest
}

// trace_targets: every node with a flight recorder — `[trace]` in its ecu.toml, or trace frames in
// its manifest — on each channel named after the bus its frames are on. Its ids are its manifest's,
// else those of the channel's own manifest of it (`rows`), else its ecu.toml's; its lanes are named
// by its manifest, else by the channel's.
pub fn (sys &System) trace_targets(chans []ChanRef, rows []RowManifest) []FrameTarget {
	mut out := []FrameTarget{}
	for i, n in sys.nodes {
		man := n.manifest.found && n.manifest.m.frames.cmd != 0
		if !n.desc.trace.on && !man {
			continue
		}
		f := if man { n.manifest.m.frames.or_defaults() } else { n.desc.trace.trace_frames() }
		local := if f.bus != '' { f.bus } else { n.desc.trace.bus }
		for t in sys.frames_on(i, local, chans) {
			rm := row_manifest(rows, n.name, ChanRef{t.bus, t.iface})
			read := rm.ref != '' && rm.err == ''
			if !man && read && rm.m.frames.cmd != 0 {
				out << FrameTarget{
					...t
					frames: rm.m.frames.or_defaults()
					source: .row
					m:      rm.m
					named:  true
					row:    rm
				}
			} else {
				// a legacy manifest of handlers alone names the lanes, its ids none
				by_row := !n.manifest.found && read
				out << FrameTarget{
					...t
					frames:  f
					source:  if man { IdSource.own } else { IdSource.ecu }
					guessed: if man { []string{} } else { n.desc.trace.named }
					m:       if by_row { rm.m } else { n.manifest.m }
					named:   n.manifest.found || by_row
					row:     rm
				}
			}
		}
	}
	return out
}

// shell_targets: every node with a CAN shell — `[shell]` in its ecu.toml with no SOME/IP method,
// or shell frames in its manifest — on each channel named after the bus its frames are on, its ids
// found as a recorder's are.
pub fn (sys &System) shell_targets(chans []ChanRef, rows []RowManifest) []FrameTarget {
	mut out := []FrameTarget{}
	for i, n in sys.nodes {
		man := n.manifest.found && n.manifest.m.shell.input != 0
		if !(n.desc.shell.on && n.desc.shell.method == 0) && !man {
			continue
		}
		f := if man { n.manifest.m.shell.or_defaults() } else { n.desc.shell.shell_frames() }
		local := if f.bus != '' { f.bus } else { n.desc.shell.bus }
		for t in sys.frames_on(i, local, chans) {
			rm := row_manifest(rows, n.name, ChanRef{t.bus, t.iface})
			if !man && rm.ref != '' && rm.err == '' && rm.m.shell.input != 0 {
				out << FrameTarget{
					...t
					shell:  rm.m.shell.or_defaults()
					source: .row
					row:    rm
				}
			} else {
				out << FrameTarget{
					...t
					shell:   f
					source:  if man { IdSource.own } else { IdSource.ecu }
					guessed: if man { []string{} } else { n.desc.shell.named }
					row:     rm
				}
			}
		}
	}
	return out
}

// frames_on: node `i`'s frames on its controller `local`, on each channel named after the system
// bus that controller is.
fn (sys &System) frames_on(i int, local string, chans []ChanRef) []FrameTarget {
	b := sys.bus_of_local(&sys.nodes[i], local) or { return [] }
	on := chans.filter(it.name == b)
	return on.map(FrameTarget{
		node:        i
		bus:         b
		iface:       it.iface
		shared_name: on.len > 1
	})
}

// EthShell is a node's shell over SOME/IP: the method its manifest names, at its address.
pub struct EthShell {
pub:
	node   int
	host   string // the node's network address (`endpoint`)
	ident  telem.SomeipIdent
	method u16
}

// eth_shells: every node whose manifest names an eth shell method (with the service identity it
// is dialled by) and whose address the model can state.
pub fn (sys &System) eth_shells() []EthShell {
	mut out := []EthShell{}
	for i, n in sys.nodes {
		m := n.manifest.m
		if n.manifest.found && m.shell_method != 0 && m.someip.service != 0 && n.address != '' {
			out << EthShell{
				node:   i
				host:   n.address
				ident:  m.someip
				method: m.shell_method
			}
		}
	}
	return out
}

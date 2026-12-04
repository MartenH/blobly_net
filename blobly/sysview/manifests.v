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
}

// module_decl reads table `blk` of an ecu.toml (blobly_emb ecumodel's `module_bus` for its bus).
fn module_decl(doc toml.Doc, blk string, endpoints []string) ModuleDecl {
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
	for e in endpoints {
		if b := m[e] {
			if b is i64 {
				ids[e] = u32(b)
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
	}
}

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

// FrameTarget is a node's trace recorder or CAN shell on one project channel.
pub struct FrameTarget {
pub:
	node  int
	bus   string // the system bus the frames are on
	iface string // the channel's interface
	// another channel bears the same name: the label must say which this is
	shared_name bool
	// the ids: its manifest's where that is the node's and states them, else its ecu.toml's
	frames telem.TraceFrames // a recorder
	shell  telem.ShellFrames // a shell
	// the ids are its manifest's (else the ecu.toml's)
	confirmed bool
	// endpoints the ecu.toml binds by DBC message name, with no manifest to say their id: the
	// default stands in for it
	guessed []string
}

// trace_targets: every node with a flight recorder — `[trace]` in its ecu.toml, or trace frames in
// its manifest — on each channel named after the bus its frames are on.
pub fn (sys &System) trace_targets(chans []ChanRef) []FrameTarget {
	mut out := []FrameTarget{}
	for i, n in sys.nodes {
		man := n.manifest.found && n.manifest.m.frames.cmd != 0
		if !n.desc.trace.on && !man {
			continue
		}
		f := if man { n.manifest.m.frames.or_defaults() } else { n.desc.trace.trace_frames() }
		local := if f.bus != '' { f.bus } else { n.desc.trace.bus }
		for t in sys.frames_on(i, local, chans) {
			out << FrameTarget{
				...t
				frames:    f
				confirmed: man
				guessed:   if man { []string{} } else { n.desc.trace.named }
			}
		}
	}
	return out
}

// shell_targets: every node with a CAN shell — `[shell]` in its ecu.toml with no SOME/IP method,
// or shell frames in its manifest — on each channel named after the bus its frames are on.
pub fn (sys &System) shell_targets(chans []ChanRef) []FrameTarget {
	mut out := []FrameTarget{}
	for i, n in sys.nodes {
		man := n.manifest.found && n.manifest.m.shell.input != 0
		if !(n.desc.shell.on && n.desc.shell.method == 0) && !man {
			continue
		}
		f := if man { n.manifest.m.shell.or_defaults() } else { n.desc.shell.shell_frames() }
		local := if f.bus != '' { f.bus } else { n.desc.shell.bus }
		for t in sys.frames_on(i, local, chans) {
			out << FrameTarget{
				...t
				shell:     f
				confirmed: man
				guessed:   if man { []string{} } else { n.desc.shell.named }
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

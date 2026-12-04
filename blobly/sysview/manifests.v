module sysview

import os
import blobly.telem

// manifests.v — what a node's trace manifest says about reaching it: loom2v writes the manifest
// into `gen/` beside the node's ecu.toml, and its trace frames and shell frames name the node's own
// controller they are on (`can0`). So a node with a trace recorder or a CAN shell is reached on the
// project channel named after the system bus that controller is — the rule the diagnostic server
// is reached by (`diag_bus`), and no `manifest:` key on a row is needed to find it.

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
		return NodeManifest{
			path: path
		}
	}
	m := telem.parse_manifest(t) or {
		return NodeManifest{
			path: path
			err:  '${path}: ${err}'
		}
	}
	if m.node != '' && m.node != name {
		return NodeManifest{
			path:    path
			err:     '${path} was generated for ${m.node}, not ${name}'
			foreign: true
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
}

// trace_targets: every node whose manifest declares trace frames, on each channel named after the
// bus those frames are on.
pub fn (sys &System) trace_targets(chans []ChanRef) []FrameTarget {
	mut out := []FrameTarget{}
	for i, n in sys.nodes {
		if n.manifest.found && n.manifest.m.frames.cmd != 0 {
			out << sys.frames_on(i, n.manifest.m.frames.bus, chans)
		}
	}
	return out
}

// shell_targets: every node whose manifest declares CAN shell frames, on each channel named after
// the bus those frames are on.
pub fn (sys &System) shell_targets(chans []ChanRef) []FrameTarget {
	mut out := []FrameTarget{}
	for i, n in sys.nodes {
		if n.manifest.found && n.manifest.m.shell.input != 0 {
			out << sys.frames_on(i, n.manifest.m.shell.bus, chans)
		}
	}
	return out
}

// manifests_built: whether any node on system bus `bus` has its manifest here. Where none has, the
// nodes' builds have not run in this checkout (flashed from elsewhere), and the model says nothing
// of what is on the bus; where one has, a node that declares no recorder or shell has none.
pub fn (sys &System) manifests_built(bus string) bool {
	return sys.nodes.any(bus in it.buses && it.manifest.found)
}

// unread_manifests: every node whose own manifest is there and could not be read, on each channel
// named after a CAN bus it is on — where its frames would be, had it been read.
pub fn (sys &System) unread_manifests(chans []ChanRef) []FrameTarget {
	mut out := []FrameTarget{}
	for i, n in sys.nodes {
		if n.manifest.err == '' || n.manifest.foreign {
			continue
		}
		for b in n.buses {
			if !sys.buses.any(it.name == b && it.kind == 'can') {
				continue
			}
			on := chans.filter(it.name == b)
			out << on.map(FrameTarget{
				node:        i
				bus:         b
				iface:       it.iface
				shared_name: on.len > 1
			})
		}
	}
	return out
}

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

// eth_shells: every node whose manifest names an eth shell method and whose address the model
// can state.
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

module main

import blobly.sysview
import blobly.telem
import blobly.transport
import vgui

// ToolTarget is one ECU a tool panel addresses — the Trace Chart's flight recorder, the Shell's
// shell: a node and where it is reached, on a CAN channel at the ids its manifest gives, or (a
// shell) at a SOME/IP endpoint. Each panel keeps its own selection, by `key`, over the list the
// system model and the project's `manifest:` rows give, drawn by the selector the Diagnostics
// panel has (`draw_tool_target`), so every panel that talks to an ECU says which one the same way.
struct ToolTarget {
	key   string // identity: the selection follows it when the list changes
	group string // the selector's heading: 'CAN · compute (cansub:e5a16adf/2)', 'SOME/IP · <host>'
	item  string // the selector's line under it: '<node>  <ids>'
	label string // the whole name, for a status or log line
	node  string // '' = whichever node answers the default ids
	chan  string // the channel's name ('' for a SOME/IP target)
	iface string // the channel's interface ('' for a SOME/IP target)
	wire  string // transport.destination_key(iface): what rx_loop matches a reply's wire by
	man   telem.Manifest
	named bool   // `man` is the node's: lanes and cores come from it
	note  string // said under the selector while chosen
	warn  bool   // `note` is a problem (a manifest that could not be read), said in amber
	// trace: the ids the commands and replies use (the manifest's, else the defaults)
	frames telem.TraceFrames
	cores  []int // the cores its manifest lists (empty: the one default core)
	// shell
	shell  telem.ShellFrames
	eth    bool // a shell over SOME/IP: `host`, `ident`, `method`
	host   string
	ident  telem.SomeipIdent
	method u16
}

// RowManifest is a project row's own `manifest:` as the rebuild read it: the node it describes is
// reached on that row, for a project the system model does not describe it in.
struct RowManifest {
	chan  string
	iface string
	ref   string
	node  string // who it describes: its node, else the folder it was generated into
	m     telem.Manifest
	err   string // it could not be read: `<ref>: <why>`
}

// cores_of is the cores a manifest's handlers run on, in order.
fn cores_of(m telem.Manifest) []int {
	mut cs := []int{}
	for h in m.handlers {
		if h.core !in cs {
			cs << h.core
		}
	}
	cs.sort()
	return cs
}

// can_trace_target is the recorder of `node` on a CAN channel, at the ids `m` gives (the defaults
// where it gives none, or `named` is false).
fn can_trace_target(node string, chan string, iface string, shared bool, m telem.Manifest, named bool, note string) ToolTarget {
	f := if named { m.frames.or_defaults() } else { telem.TraceFrames{}.or_defaults() }
	cores := if named { cores_of(m) } else { []int{} }
	where := chan_where(chan, iface) + if shared { ' — one of two channels named so' } else { '' }
	ids := '0x${f.cmd:03X}/0x${f.rsp:03X}'
	core_txt := if cores.len > 1 { ' · cores ' + cores.map(it.str()).join(' + ') } else { '' }
	who := if node == '' { 'whichever node answers' } else { node }
	return ToolTarget{
		key:    'trace|${node}|${chan}|${iface}'
		group:  'CAN · ${where}'
		item:   '${who}  ${ids}${core_txt}'
		label:  '${who} · CAN ${where}  (${ids})'
		node:   node
		chan:   chan
		iface:  iface
		wire:   transport.destination_key(iface)
		man:    if named { m } else { telem.Manifest{} }
		named:  named
		note:   note
		warn:   note != '' && node != ''
		frames: f
		cores:  cores
	}
}

// can_shell_target is the CAN shell of `node` on a channel, at the ids `m` gives.
fn can_shell_target(node string, chan string, iface string, shared bool, m telem.Manifest, named bool, note string) ToolTarget {
	sh := if named { m.shell.or_defaults() } else { telem.ShellFrames{}.or_defaults() }
	where := chan_where(chan, iface) + if shared { ' — one of two channels named so' } else { '' }
	ids := '0x${sh.input:03X}/0x${sh.out:03X}'
	who := if node == '' { 'whichever node answers' } else { node }
	return ToolTarget{
		key:   'shell|${node}|${chan}|${iface}'
		group: 'CAN · ${where}'
		item:  '${who}  ${ids}'
		label: '${who} · CAN ${where}  (${ids})'
		node:  node
		chan:  chan
		iface: iface
		wire:  transport.destination_key(iface)
		man:   if named { m } else { telem.Manifest{} }
		named: named
		note:  note
		warn:  note != '' && node != ''
		shell: sh
	}
}

// eth_shell_target is the shell of `node` over SOME/IP: method `method` of the service `ident`
// names, at `host` ('' = an address the operator types).
fn eth_shell_target(node string, host string, ident telem.SomeipIdent, method u16) ToolTarget {
	at := if host == '' { 'the address below' } else { '${host}:${ident.port}' }
	return ToolTarget{
		key:    'eth|${node}|${host}'
		group:  'SOME/IP · ${if host == '' { node } else { host }}'
		item:   '${node}  method 0x${method:X}'
		label:  '${node} · SOME/IP ${at}  (method 0x${method:X})'
		node:   node
		eth:    true
		host:   host
		ident:  ident
		method: method
	}
}

// tool_rows is the CAN channels a tool may reach a node on: the enabled monitored rows, as the
// Diagnostics panel's targets are, under the lock their flags are written under.
fn (app &App) tool_rows() []sysview.ChanRef {
	mut a := unsafe { app }
	mut rows := []sysview.ChanRef{}
	a.mu.lock()
	for c in a.chans {
		if c.monitorable() && c.kind == .can {
			rows << sysview.ChanRef{c.name, c.iface}
		}
	}
	a.mu.unlock()
	return rows
}

// on_rows is the row manifests of channels in `rows`: a manifest on a row that is not one is no
// way to reach its node.
fn (app &App) row_manifests_on(rows []sysview.ChanRef) []RowManifest {
	return app.row_mans.filter(fn [rows] (rm RowManifest) bool {
		return rows.any(it.name == rm.chan && it.iface == rm.iface)
	})
}

// trace_targets lists the flight recorders the Trace Chart can talk to: every node the system
// model gives a trace manifest, on the channel named after the bus its frames are on (and one
// whose manifest cannot be read, said so, on its CAN buses' channels); a row's own `manifest:` for
// a node the model does not give there; and, on a channel neither reaches anybody on and the model
// does not describe, whichever node answers the default ids.
fn (mut app App) trace_targets() []ToolTarget {
	app.sys_model_refresh()
	rows := app.tool_rows()
	mut out := []ToolTarget{}
	if app.diag_sys_ok {
		for t in app.diag_sys.trace_targets(rows) {
			n := app.diag_sys.nodes[t.node]
			out << can_trace_target(n.name, t.bus, t.iface, t.shared_name, n.manifest.m, true, '')
		}
		for t in app.diag_sys.unread_manifests(rows) {
			n := app.diag_sys.nodes[t.node]
			out << can_trace_target(n.name, t.bus, t.iface, t.shared_name, telem.Manifest{}, false,
				'${n.manifest.err} — not read, so the commands use the default ids and records decode without handler/thread names')
		}
	}
	for rm in app.row_manifests_on(rows) {
		// an eth image's manifest says nothing of a recorder on this row
		if rm.err == '' && rm.m.someip.service != 0 && rm.m.frames.cmd == 0 {
			continue
		}
		name := rm.node
		if out.any(it.node == name && it.chan == rm.chan && it.iface == rm.iface) {
			continue
		}
		note := if rm.err != '' {
			'manifest ${rm.err} — not read, so the commands use the default ids and records decode without handler/thread names'
		} else {
			''
		}
		out << can_trace_target(name, rm.chan, rm.iface, false, rm.m, rm.err == '', note)
	}
	for r in app.undescribed(rows) {
		if !out.any(it.chan == r.name && it.iface == r.iface) {
			out << can_trace_target('', r.name, r.iface, false, telem.Manifest{}, false,
				'no manifest describes a recorder on ${r.name}: the default ids, and records decode without handler/thread names')
		}
	}
	return grouped_tools(out)
}

// shell_targets lists the shells the Shell panel can talk to: every node the system model gives
// CAN shell frames, on the channel named after their bus (and one whose manifest cannot be read,
// said so, on its CAN buses' channels), and every node with a SOME/IP shell at its address; a
// row's own `manifest:` for a node the model does not give there; and, on a channel neither
// reaches anybody on and the model does not describe, whichever node answers the default ids.
fn (mut app App) shell_targets() []ToolTarget {
	app.sys_model_refresh()
	rows := app.tool_rows()
	mut out := []ToolTarget{}
	if app.diag_sys_ok {
		for t in app.diag_sys.shell_targets(rows) {
			n := app.diag_sys.nodes[t.node]
			out << can_shell_target(n.name, t.bus, t.iface, t.shared_name, n.manifest.m, true, '')
		}
		for t in app.diag_sys.unread_manifests(rows) {
			n := app.diag_sys.nodes[t.node]
			out << can_shell_target(n.name, t.bus, t.iface, t.shared_name, telem.Manifest{}, false,
				'${n.manifest.err} — not read, so the default shell ids are used')
		}
		for e in app.diag_sys.eth_shells() {
			out << eth_shell_target(app.diag_sys.nodes[e.node].name, e.host, e.ident, e.method)
		}
	}
	for rm in app.row_mans {
		name := rm.node
		if rm.err == '' && rm.m.someip.service != 0 && rm.m.shell.input == 0 {
			// an eth image: its shell, if it has one, needs no CAN row, at an address the
			// operator types; it says nothing of a shell on this row
			if rm.m.shell_method != 0 && !out.any(it.eth && it.node == name) {
				out << eth_shell_target(name, '', rm.m.someip, rm.m.shell_method)
			}
			continue
		}
		if !rows.any(it.name == rm.chan && it.iface == rm.iface)
			|| out.any(it.node == name && it.chan == rm.chan && it.iface == rm.iface) {
			continue
		}
		note := if rm.err != '' {
			'manifest ${rm.err} — not read, so the default shell ids are used'
		} else {
			''
		}
		out << can_shell_target(name, rm.chan, rm.iface, false, rm.m, rm.err == '', note)
	}
	for r in app.undescribed(rows) {
		if !out.any(it.chan == r.name && it.iface == r.iface) {
			out << can_shell_target('', r.name, r.iface, false, telem.Manifest{}, false,
				'no manifest describes a shell on ${r.name}: the default ids')
		}
	}
	return grouped_tools(out)
}

// undescribed is the channels in `rows` the system model says nothing about: not named after one
// of its buses, or after one no node has its manifest generated for here (`manifests_built`). On
// one it does describe, the model's nodes are who is there, and a node it gives no recorder or
// shell has none: guessing the default ids there would offer what times out.
fn (app &App) undescribed(rows []sysview.ChanRef) []sysview.ChanRef {
	if !app.diag_sys_ok {
		return rows
	}
	buses := app.diag_sys.buses.map(it.name)
	return rows.filter(it.name !in buses || !app.diag_sys.manifests_built(it.name))
}

// flash_targets lists where the Flash panel can program a node: every CAN shell `boot` can be sent
// to, and every other CAN channel, where the bootloader answering the ids the panel gives is
// flashed (a board already in its bootloader needs no shell).
fn (mut app App) flash_targets() []ToolTarget {
	mut out := app.shell_targets().filter(!it.eth)
	for r in app.tool_rows() {
		if !out.any(it.chan == r.name && it.iface == r.iface) {
			out << can_shell_target('', r.name, r.iface, false, telem.Manifest{}, false,
				'no node on ${r.name} is described with a shell: Enter boot mode sends `boot` to the default ids; Flash talks to whichever bootloader answers the ids below')
		}
	}
	return grouped_tools(out)
}

// trace_target_chosen is the Trace Chart's target as its selector would pick it, for a dump started
// with the panel not drawn (BLOBLY_TRACE_DUMP_FRAME).
fn (mut app App) trace_target_chosen() ?ToolTarget {
	ts := app.trace_targets()
	for t in ts {
		if t.key == app.trace_sel_key {
			return t
		}
	}
	return if ts.len > 0 { ts[0] } else { none }
}

// grouped_tools orders `ts` so each heading's targets are together, in the order the headings
// first appear (as `grouped` orders the Diagnostics panel's).
fn grouped_tools(ts []ToolTarget) []ToolTarget {
	mut heads := []string{}
	for t in ts {
		if t.group !in heads {
			heads << t.group
		}
	}
	mut out := []ToolTarget{cap: ts.len}
	for h in heads {
		out << ts.filter(it.group == h)
	}
	return out
}

// none_described is what a panel says with nothing to address: no node on its channels has `what`.
fn none_described(what string) string {
	return "none: no node on an enabled CAN channel is described with ${what} — a blobly_emb node's build declares it in the gen/trace-manifest.csv beside its ecu.toml, which the system model (system.toml beside the project) or a channel's `manifest:` points at"
}

// draw_tool_target is a panel's `target` selector — the Diagnostics panel's: the targets grouped
// under their channel, and what there is to say about the one chosen below it. It returns that
// target (ToolTarget{} when there is nothing to address) and the key to keep: the operator's pick,
// else `sel_key` unchanged — the target keyed so, followed by its key when the list changes, else
// the first while it is not listed, so a channel retired for a moment does not lose the choice.
// `held`: shown, not changeable (a dump in flight addresses it).
fn draw_tool_target(id string, targets []ToolTarget, sel_key string, none_text string, held bool) (ToolTarget, string) {
	mut sel := 0
	for i, t in targets {
		if t.key == sel_key {
			sel = i
			break
		}
	}
	mut key := sel_key
	vgui.align_text_to_frame_padding()
	vgui.text('target')
	vgui.same_line()
	if targets.len == 0 {
		vgui.text_dim_wrapped(none_text)
		return ToolTarget{}, key
	}
	if targets.len > 1 && !held {
		vgui.set_next_item_width(-1)
		picked := vgui.combo_grouped(id, targets[sel].label, targets.map(it.item), targets.map(it.group),
			sel)
		if picked != sel {
			sel = picked
			key = targets[sel].key
		}
	} else {
		vgui.text_dim(targets[sel].label)
	}
	t := targets[sel]
	if t.warn {
		vgui.text_colored_wrapped(230, 170, 70, t.note)
	} else if t.note != '' {
		vgui.text_dim_wrapped(t.note)
	}
	return t, key
}

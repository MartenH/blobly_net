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

// TraceKept is the Trace Chart's state of a target's recorder while another is shown.
struct TraceKept {
	core      int = -1
	recording bool
	status    string
	freeze    string
}

// cores_of is the cores a manifest's handlers run on, in order: those a trace command's core mask
// (16 bits) can address.
fn cores_of(m telem.Manifest) []int {
	mut cs := []int{}
	for h in m.handlers {
		if h.core >= 0 && h.core < 16 && h.core !in cs {
			cs << h.core
		}
	}
	cs.sort()
	return cs
}

// TargetOf is who a CAN target is and what is said of it, for the constructors below.
struct TargetOf {
	node   string // '' = whichever node answers the ids
	chan   string
	iface  string
	shared bool // another channel bears the same name
	m      telem.Manifest
	named  bool // `m` is the node's: lanes and cores come from it
	note   string
	warn   bool
}

fn (o TargetOf) where() string {
	return chan_where(o.chan, o.iface) + if o.shared {
		' — one of two channels named so'
	} else {
		''
	}
}

fn (o TargetOf) who() string {
	return if o.node == '' { 'whichever node answers' } else { o.node }
}

// can_trace_target is the recorder `o` names on a CAN channel, at ids `f`.
fn can_trace_target(o TargetOf, f telem.TraceFrames) ToolTarget {
	cores := if o.named { cores_of(o.m) } else { []int{} }
	ids := '0x${f.cmd:03X}/0x${f.rsp:03X}'
	core_txt := if cores.len > 1 { ' · cores ' + cores.map(it.str()).join(' + ') } else { '' }
	return ToolTarget{
		key:    'trace|${o.node}|${o.chan}|${o.iface}'
		group:  'CAN · ${o.where()}'
		item:   '${o.who()}  ${ids}${core_txt}'
		label:  '${o.who()} · CAN ${o.where()}  (${ids})'
		node:   o.node
		chan:   o.chan
		iface:  o.iface
		wire:   transport.destination_key(o.iface)
		man:    if o.named { o.m } else { telem.Manifest{} }
		named:  o.named
		note:   o.note
		warn:   o.warn
		frames: f
		cores:  cores
	}
}

// can_shell_target is the shell `o` names on a CAN channel, at ids `sh`.
fn can_shell_target(o TargetOf, sh telem.ShellFrames) ToolTarget {
	ids := '0x${sh.input:03X}/0x${sh.out:03X}'
	return ToolTarget{
		key:   'shell|${o.node}|${o.chan}|${o.iface}'
		group: 'CAN · ${o.where()}'
		item:  '${o.who()}  ${ids}'
		label: '${o.who()} · CAN ${o.where()}  (${ids})'
		node:  o.node
		chan:  o.chan
		iface: o.iface
		wire:  transport.destination_key(o.iface)
		named: o.named
		note:  o.note
		warn:  o.warn
		shell: sh
	}
}

// eth_shell_target is the shell of `node` over SOME/IP: method `method` of the service `ident`
// names, at `host` ('' = an address the operator types).
fn eth_shell_target(node string, host string, ident telem.SomeipIdent, method u16) ToolTarget {
	at := if host == '' { 'the address below' } else { '${host}:${ident.port}' }
	return ToolTarget{
		key:    'eth|${node}|${host}|${ident.service}:${ident.port}/${method}'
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

// same_eth_shell: `t` is the SOME/IP shell of that identity (a name is no identity: two manifests
// in one folder are named alike).
fn same_eth_shell(t ToolTarget, ident telem.SomeipIdent, method u16) bool {
	return t.eth && t.ident.service == ident.service && t.ident.port == ident.port
		&& t.method == method
}

// model_note is what is said of a node the system model gives as a target: where its ids come from
// where its own manifest does not state them (`t.source`), that a recorder's lanes (`lanes`) are
// numbered where no manifest names them, and a manifest beside its ecu.toml, or the channel's own
// of it, that could not be read — a warning.
fn model_note(n sysview.SysNode, t sysview.FrameTarget, lanes bool) (string, bool) {
	mut bad := []string{}
	own_err := n.manifest.err != '' && !n.manifest.foreign
	if own_err {
		bad << '${n.manifest.err} — not read'
	}
	if t.row.err != '' {
		bad << 'manifest ${t.row.err} — not read'
	}
	// where the ids are from: nothing to say where a manifest states them, unless a manifest
	// could not be read, when the channel's is what stands in
	src := match t.source {
		.own {
			''
		}
		.row {
			if bad.len > 0 { 'the ids of ${t.row.ref}' } else { '' }
		}
		.ecu {
			mut ids := 'the ids its ecu.toml gives'
			if t.guessed.len > 0 {
				ids += ", and loom2v's default for ${t.guessed.join(', ')}, which it binds by DBC name"
			}
			ids += if lanes && !t.named { '; lanes are numbered, not named' } else { '' }
			if n.manifest.found {
				'its manifest states none (an older build): ${ids}'
			} else if own_err {
				ids
			} else {
				'no manifest generated beside its ecu.toml (gen/trace-manifest.csv): ${ids}'
			}
		}
	}
	return [bad.join('; '), src].filter(it != '').join(': '), bad.len > 0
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

// row_manifests_on is the row manifests of channels in `rows`: a manifest on a row that is not one is no
// way to reach its node.
fn (app &App) row_manifests_on(rows []sysview.ChanRef) []sysview.RowManifest {
	return app.row_mans.filter(fn [rows] (rm sysview.RowManifest) bool {
		return rows.any(it.name == rm.chan && it.iface == rm.iface)
	})
}

// trace_targets lists the flight recorders the Trace Chart can talk to: every node the system
// model gives one (`[trace]` in its ecu.toml, or trace frames in its manifest), on the channel
// named after the bus its frames are on, at the ids its manifest states, else the channel's own
// `manifest:` of it, else its ecu.toml; a row's own `manifest:` for a node the model does not give
// there; and, on a channel neither reaches anybody on and the model does not describe, whichever
// node answers the default ids.
fn (mut app App) trace_targets() []ToolTarget {
	app.sys_model_refresh()
	rows := app.tool_rows()
	mut out := []ToolTarget{}
	if app.diag_sys_ok {
		for t in app.diag_sys.trace_targets(rows, app.row_mans) {
			n := app.diag_sys.nodes[t.node]
			note, warn := model_note(n, t, true)
			out << can_trace_target(TargetOf{
				node:   n.name
				chan:   t.bus
				iface:  t.iface
				shared: t.shared_name
				m:      t.m
				named:  t.named
				note:   note
				warn:   warn
			}, t.frames)
		}
	}
	for rm in app.row_manifests_on(rows) {
		// an eth image's manifest says nothing of a recorder on this row
		if rm.err == '' && rm.m.someip.service != 0 && rm.m.frames.cmd == 0 {
			continue
		}
		if out.any(it.node == rm.node && it.chan == rm.chan && it.iface == rm.iface) {
			continue
		}
		out << can_trace_target(TargetOf{
			node:  rm.node
			chan:  rm.chan
			iface: rm.iface
			m:     rm.m
			named: rm.err == ''
			note:  if rm.err != '' {
				'manifest ${rm.err} — not read, so the commands use the default ids and records decode without handler/thread names'
			} else {
				''
			}
			warn:  rm.err != ''
		}, rm.m.frames.or_defaults())
	}
	for r in app.undescribed(rows) {
		if !out.any(it.chan == r.name && it.iface == r.iface) {
			out << can_trace_target(TargetOf{
				chan:  r.name
				iface: r.iface
				note:  'no manifest describes a recorder on ${r.name}: the default ids, and records decode without handler/thread names'
			}, telem.TraceFrames{}.or_defaults())
		}
	}
	return grouped_tools(out)
}

// shell_targets lists the shells the Shell panel can talk to: every node the system model gives a
// CAN shell (`[shell]` in its ecu.toml, or shell frames in its manifest), on the channel named after
// the bus its frames are on (its ids as a recorder's are found), and every node with a SOME/IP
// shell at its address; a row's own
// `manifest:` for a node the model does not give there; and, on a channel neither reaches anybody
// on and the model does not describe, whichever node answers the default ids.
fn (mut app App) shell_targets() []ToolTarget {
	app.sys_model_refresh()
	rows := app.tool_rows()
	mut out := []ToolTarget{}
	if app.diag_sys_ok {
		for t in app.diag_sys.shell_targets(rows, app.row_mans) {
			n := app.diag_sys.nodes[t.node]
			note, warn := model_note(n, t, false)
			out << can_shell_target(TargetOf{
				node:   n.name
				chan:   t.bus
				iface:  t.iface
				shared: t.shared_name
				named:  n.manifest.found
				note:   note
				warn:   warn
			}, t.shell)
		}
		for e in app.diag_sys.eth_shells() {
			out << eth_shell_target(app.diag_sys.nodes[e.node].name, e.host, e.ident, e.method)
		}
	}
	for rm in app.row_mans {
		if rm.err == '' && rm.m.someip.service != 0 && rm.m.shell.input == 0 {
			// an eth image: its shell, if it has one, needs no CAN row, at an address the
			// operator types; it says nothing of a shell on this row
			if rm.m.shell_method != 0
				&& !out.any(same_eth_shell(it, rm.m.someip, rm.m.shell_method)) {
				out << eth_shell_target(rm.node, '', rm.m.someip, rm.m.shell_method)
			}
			continue
		}
		if !rows.any(it.name == rm.chan && it.iface == rm.iface)
			|| out.any(it.node == rm.node && it.chan == rm.chan && it.iface == rm.iface) {
			continue
		}
		out << can_shell_target(TargetOf{
			node:  rm.node
			chan:  rm.chan
			iface: rm.iface
			named: rm.err == ''
			note:  if rm.err != '' {
				'manifest ${rm.err} — not read, so the default shell ids are used'
			} else {
				''
			}
			warn:  rm.err != ''
		}, rm.m.shell.or_defaults())
	}
	for r in app.undescribed(rows) {
		if !out.any(it.chan == r.name && it.iface == r.iface) {
			out << can_shell_target(TargetOf{
				chan:  r.name
				iface: r.iface
				note:  'no manifest describes a shell on ${r.name}: the default ids'
			}, telem.ShellFrames{}.or_defaults())
		}
	}
	return grouped_tools(out)
}

// undescribed is the channels in `rows` the system model says nothing about: not named after one
// of its buses. On one it does describe, the model's nodes are who is there, and one its ecu.toml
// gives no recorder or shell has none: guessing the default ids there would offer what times out.
fn (app &App) undescribed(rows []sysview.ChanRef) []sysview.ChanRef {
	if !app.diag_sys_ok {
		return rows
	}
	buses := app.diag_sys.buses.map(it.name)
	return rows.filter(it.name !in buses)
}

// flash_targets lists where the Flash panel can program a node: every CAN shell `boot` can be sent
// to, and every other CAN channel, where the bootloader answering the ids the panel gives is
// flashed (a board already in its bootloader needs no shell).
fn (mut app App) flash_targets() []ToolTarget {
	mut out := app.shell_targets().filter(!it.eth)
	for r in app.tool_rows() {
		if !out.any(it.chan == r.name && it.iface == r.iface) {
			out << can_shell_target(TargetOf{
				chan:  r.name
				iface: r.iface
				note:  'no node on ${r.name} is described with a shell: Enter boot mode sends `boot` to the default ids; Flash talks to whichever bootloader answers the ids below'
			}, telem.ShellFrames{}.or_defaults())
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
// `hold`: the target an operation in flight addresses (a dump's replies are routed by it), shown
// and returned whatever the list holds now; ToolTarget{} while none is.
fn draw_tool_target(id string, targets []ToolTarget, sel_key string, none_text string, hold ToolTarget) (ToolTarget, string) {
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
	mut t := hold
	if hold.key != '' {
		vgui.text_dim(hold.label)
	} else if targets.len == 0 {
		vgui.text_dim_wrapped(none_text)
		return ToolTarget{}, key
	} else {
		if targets.len > 1 {
			vgui.set_next_item_width(-1)
			picked := vgui.combo_grouped(id, targets[sel].label, targets.map(it.item),
				targets.map(it.group), sel)
			if picked != sel {
				sel = picked
				key = targets[sel].key
			}
		} else {
			vgui.text_dim(targets[sel].label)
		}
		t = targets[sel]
	}
	if t.warn {
		vgui.text_colored_wrapped(230, 170, 70, t.note)
	} else if t.note != '' {
		vgui.text_dim_wrapped(t.note)
	}
	return t, key
}

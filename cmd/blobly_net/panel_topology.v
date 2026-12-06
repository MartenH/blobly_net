module main

import blobly.sysview
import vgui
import toporule

const topo_can = vgui.rgba(222, 160, 70, 255)
const topo_someip = vgui.rgba(86, 156, 214, 255)
const topo_err = vgui.rgba(205, 60, 60, 255)

// draw_topology draws the loaded system as a diagram: its buses as bars, its nodes as boxes above
// them with a dot on each bus a node is on. A press on a box selects that node below; the mouse
// over a box or a bus says what it is.
fn draw_topology(mut app App) {
	sc := app.prefs.ui_scale
	lh := vgui.text_h()
	mut bus_ix := map[string]int{}
	mut buses := []toporule.Bus{cap: app.sys.buses.len}
	for i, b in app.sys.buses {
		bus_ix[b.name] = i
		buses << toporule.Bus{
			name_w:   vgui.text_w(b.name)
			detail_w: vgui.text_w(bus_detail(b))
		}
	}
	mut nodes := []toporule.Node{cap: app.sys.nodes.len}
	mut sel := -1
	for i, n in app.sys.nodes {
		mut on := []int{}
		for name in n.buses {
			if bi := bus_ix[name] {
				on << bi
			}
		}
		nodes << toporule.Node{
			label_w: vgui.text_w(n.name)
			buses:   on
		}
		if n.name == app.sel_ecu {
			sel = i
		}
	}
	l := toporule.layout(buses, nodes, toporule.Metrics{
		line_h: lh
		pad:    8 * sc
		gap:    14 * sc
		min_w:  56 * sc
		lgap:   2 * sc
	})
	vgui.child_hscroll('##topo', l.h)
	c := vgui.canvas('##topo_canvas', l.w, l.h)
	rx, ry := c.mx - c.x, c.my - c.y
	hover_node := if c.hovered { l.node_at(rx, ry) } else { -1 }
	hover_bus := if c.hovered && hover_node < 0 { l.bus_at(rx, ry) } else { -1 }
	// on the press, so the box chosen is the one the button went down on
	if c.pressed && hover_node >= 0 {
		app.sel_ecu = app.sys.nodes[hover_node].name
		sel = hover_node
	}
	text := vgui.style_color(.text)
	dim := vgui.style_color(.text_dim)
	// the bars, thicker for the selected node's buses and the one under the mouse
	for i, b in app.sys.buses {
		y := c.y + l.bus_y[i]
		near := i == hover_bus || (sel >= 0 && i in l.drops[sel].dots)
		vgui.dl_line(c.x + l.bar_x0, y, c.x + l.bar_x1, y, bus_color(b), if near { 3.5 * sc } else { 2 * sc })
		vgui.dl_text(c.x + l.label_x, y - lh - l.lgap, text, b.name)
		vgui.dl_text(c.x + l.label_x, y + l.lgap, dim, bus_detail(b))
	}
	// each node's line down through the bars, a dot where it is on one
	for i, d in l.drops {
		if d.y1 <= d.y0 {
			continue
		}
		lit := i == sel || i == hover_node
		col := if lit { text } else { dim }
		thick := if lit { 2 * sc } else { 1.2 * sc }
		// broken where it crosses a bus it is not on
		mut y := d.y0
		for bi in d.crossings {
			vgui.dl_line(c.x + d.x, c.y + y, c.x + d.x, c.y + l.bus_y[bi] - 5 * sc, col, thick)
			y = l.bus_y[bi] + 5 * sc
		}
		vgui.dl_line(c.x + d.x, c.y + y, c.x + d.x, c.y + d.y1, col, thick)
		for bi in d.dots {
			vgui.dl_circle_filled(c.x + d.x, c.y + l.bus_y[bi], 4.5 * sc, bus_color(app.sys.buses[bi]))
		}
	}
	// the boxes, over their lines' tops
	for i, n in app.sys.nodes {
		r := l.boxes[i]
		fill := if i == sel {
			vgui.style_color(.header)
		} else if i == hover_node {
			vgui.style_color(.frame_hovered)
		} else {
			vgui.style_color(.frame)
		}
		edge := if n.ecu_err != '' {
			topo_err
		} else if i == sel {
			vgui.style_color(.accent)
		} else {
			vgui.style_color(.border)
		}
		x0, y0, x1, y1 := c.x + r.x0, c.y + r.y0, c.x + r.x1, c.y + r.y1
		vgui.dl_rect_filled(x0, y0, x1, y1, fill, 3 * sc)
		vgui.dl_rect(x0, y0, x1, y1, edge, 3 * sc, if i == sel { 2 * sc } else { 1 * sc })
		vgui.dl_text((x0 + x1 - nodes[i].label_w) / 2, (y0 + y1 - lh) / 2, text, n.name)
	}
	if hover_node >= 0 {
		vgui.tooltip(node_summary(app.sys.nodes[hover_node], hover_node == sel))
	} else if hover_bus >= 0 {
		vgui.tooltip(bus_summary(app.sys, app.sys.buses[hover_bus]))
	}
	vgui.child_end()
}

fn bus_color(b sysview.SysBus) u32 {
	return match b.kind {
		'can' { topo_can }
		'someip' { topo_someip }
		else { vgui.style_color(.text_dim) }
	}
}

// bus_detail is the line under a bus's name: its carrier and where it runs.
fn bus_detail(b sysview.SysBus) string {
	mut parts := []string{}
	match b.kind {
		'can' {
			parts << 'CAN'
			if b.iface != '' {
				parts << b.iface
			}
			if b.bitrate > 0 {
				parts << rate_text(b.bitrate)
			}
			if b.fd {
				parts << 'FD'
			}
		}
		'someip' {
			parts << 'SOME/IP'
			if b.subnet != '' {
				parts << b.subnet
			}
		}
		else {
			parts << b.kind
		}
	}
	return parts.join(' · ')
}

// node_summary is what the mouse over a node's box says about it.
fn node_summary(n sysview.SysNode, selected bool) string {
	mut lines := [n.name]
	lines << if n.buses.len > 0 { 'on ${n.buses.join(', ')}' } else { 'on no bus' }
	if n.address != '' {
		lines << 'address ${n.address}'
	}
	if n.doip != 0 {
		lines << 'DoIP logical address 0x${n.doip:04X}'
	}
	if n.diag_err == '' && (n.diag_req != 0 || n.diag_rsp != 0) {
		lines << 'diagnostics ${sysview.pair_text(n.diag_req, n.diag_rsp, n.diag_ext, ' → ')}'
	}
	if n.ecu_err != '' {
		lines << 'its ecu.toml cannot be read'
	}
	if !selected {
		lines << 'click to show it below'
	}
	return lines.join('\n')
}

// bus_summary is what the mouse over a bus says about it: what it is and who is on it.
fn bus_summary(s sysview.System, b sysview.SysBus) string {
	mut lines := ['${b.name}: ${bus_detail(b)}']
	if b.dbc != '' {
		lines << 'DBC ${b.dbc}'
	}
	if b.nm_lo != 0 || b.nm_hi != 0 {
		lines << 'NM frames 0x${b.nm_lo:X}..0x${b.nm_hi:X}'
	}
	mut on := []string{}
	for n in s.nodes {
		if b.name in n.buses {
			on << n.name
		}
	}
	lines << if on.len > 0 { 'nodes: ${on.join(', ')}' } else { 'no nodes' }
	return lines.join('\n')
}

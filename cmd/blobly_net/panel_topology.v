module main

import blobly.sysview
import vgui
import panerule
import toporule

const topo_can = vgui.rgba(222, 160, 70, 255)
const topo_someip = vgui.rgba(86, 156, 214, 255)
const topo_err = vgui.rgba(205, 60, 60, 255)
const topo_min_px = 2 // the smallest text size the topology zooms out to
const topo_text_px = 6 // below this text size the topology draws its boxes and lines alone
const topo_max_zoom = 4 // the largest zoom, times the panel's text size
const topo_unbounded = f32(1.0e9) // a fit with no limit on that side

// TopoLay is the topology laid out at one text size: the zoom is that size over the panel's.
struct TopoLay {
	l      toporule.Layout
	px     int
	k      f32   // what a measure at 100% is multiplied by: the UI scale and the zoom
	node_w []f32 // each node's label at px
}

fn topo_lay(s &sysview.System, px int, lh f32, sc f32) TopoLay {
	size := f32(px)
	k := sc * size / lh
	mut bus_ix := map[string]int{}
	mut buses := []toporule.Bus{cap: s.buses.len}
	for i, b in s.buses {
		bus_ix[b.name] = i
		buses << toporule.Bus{
			name_w:   vgui.text_w_at(b.name, size)
			detail_w: vgui.text_w_at(bus_detail(b), size)
		}
	}
	mut nodes := []toporule.Node{cap: s.nodes.len}
	mut node_w := []f32{cap: s.nodes.len}
	for n in s.nodes {
		mut on := []int{}
		for name in n.buses {
			if bi := bus_ix[name] {
				on << bi
			}
		}
		w := vgui.text_w_at(n.name, size)
		node_w << w
		nodes << toporule.Node{
			label_w: w
			buses:   on
		}
	}
	return TopoLay{
		l:      toporule.layout(buses, nodes, toporule.Metrics{
			line_h: size
			pad:    8 * k
			gap:    14 * k
			min_w:  56 * k
			lgap:   2 * k
		})
		px:     px
		k:      k
		node_w: node_w
	}
}

// draw_topology draws the loaded system as a diagram: each bus a bar with the nodes on it alone
// in a row above it, and the nodes on several buses in columns beside them, a dot on each bus a
// node is on. A press on a box selects that node below; the mouse over a box or a bus says what
// it is. Ctrl+wheel zooms around the mouse, a drag from anywhere but a box pans, and the bar
// under the view sets its height.
fn draw_topology(mut app App) {
	sc := app.prefs.ui_scale
	lh := vgui.text_h()
	base := int(lh + 0.5)
	pad_x, pad_y, bar := vgui.view_insets()
	// a size chosen at another UI scale, as the same zoom at this one
	if app.topo_px > 0 && app.topo_base > 0 && app.topo_base != base {
		app.topo_px = topo_clamp(int(f32(app.topo_px) * f32(base) / f32(app.topo_base) + 0.5),
			base)
		app.topo_base = base
	}
	// the view: as wide as the panel, as tall as the diagram unless dragged (or zoomed, which
	// keeps its height), the rest scrolled to
	vw := vgui.content_avail_w() - 2 * pad_x - 1
	topo_min := 80 * sc
	topo_max := vgui.content_avail_h() - vgui.frame_height() - 200 * sc
	mut t := TopoLay{}
	mut h := f32(0)
	if app.topo_px > 0 {
		t = topo_lay(&app.sys, app.topo_px, lh, sc)
		h, _ = panerule.drawn(app.sys_topo_h, (t.l.h + 2 * pad_y + 1) / sc, sc, topo_min,
			topo_max)
	} else if app.topo_px == 0 {
		// the largest size, no larger than 100%, at which the diagram is no wider than the view —
		// beside a scrollbar where the view is shorter than it
		t = topo_fit(&app.sys, topo_lay(&app.sys, base, lh, sc), lh, sc, vw, topo_unbounded)
		h, _ = panerule.drawn(app.sys_topo_h, (t.l.h + 2 * pad_y + 1) / sc, sc, topo_min,
			topo_max)
		if t.l.h > h - 2 * pad_y - 1 {
			t = topo_fit(&app.sys, t, lh, sc, vw - bar, topo_unbounded)
		}
	} else {
		// Fit: all of it in the view, no larger than 100%
		full := topo_lay(&app.sys, base, lh, sc)
		h, _ = panerule.drawn(app.sys_topo_h, (full.l.h + 2 * pad_y + 1) / sc, sc, topo_min,
			topo_max)
		t = topo_fit(&app.sys, full, lh, sc, vw, h - 2 * pad_y - 1)
	}
	l := t.l
	k := t.k
	// the zoom's controls, acted on once the view says where it is scrolled to
	mut want := 0
	mut fit := false
	if vgui.small_button('-##topo_out') {
		want = toporule.zoom_step(t.px, -1, topo_min_px, topo_max_zoom * base)
	}
	vgui.same_line()
	if vgui.small_button('+##topo_in') {
		want = toporule.zoom_step(t.px, 1, topo_min_px, topo_max_zoom * base)
	}
	vgui.same_line()
	if vgui.small_button('Fit##topo_fit') {
		fit = true
	}
	vgui.same_line()
	if vgui.small_button('100%##topo_100') {
		want = base
	}
	vgui.same_line()
	pct := '${t.px * 100 / base}%'
	vgui.text_dim(if app.topo_px < 0 { 'fit ${pct}' } else { pct } +
		'   Ctrl+wheel zooms · drag to pan')
	v := vgui.child_view('##topo', h, l.w, l.h, app.topo_scroll_x, app.topo_scroll_y)
	app.topo_scroll_x = -1
	if fit {
		app.topo_px = -1
		app.topo_scroll_x, app.topo_scroll_y = 0, 0
	} else if want > 0 {
		app.topo_zoom(t, want, base, lh, sc, v.sx + v.w / 2, v.sy + v.h / 2, v)
	}
	mut zoomed := fit || want > 0
	// the whole view takes the wheel and a drag, the blank beside a small diagram too
	c := vgui.canvas('##topo_canvas', max_f32(l.w, v.w), max_f32(l.h, v.h))
	rx, ry := c.mx - c.x, c.my - c.y
	hover_node := if c.hovered { l.node_at(rx, ry) } else { -1 }
	hover_bus := if c.hovered && hover_node < 0 { l.bus_at(rx, ry) } else { -1 }
	mut sel := -1
	for i, n in app.sys.nodes {
		if n.name == app.sel_ecu {
			sel = i
		}
	}
	// on the press, so the box chosen is the one the button went down on; a press anywhere else
	// begins a pan
	if c.pressed {
		app.topo_pan = hover_node < 0
		if hover_node >= 0 {
			app.sel_ecu = app.sys.nodes[hover_node].name
			sel = hover_node
		}
	}
	panning := c.active && app.topo_pan
	if panning {
		vgui.set_cursor(.move)
		// the press frame's movement came before the button went down
		if !c.pressed && (c.dx != 0 || c.dy != 0) {
			app.topo_scroll_x = max_f32(v.sx - c.dx, 0)
			app.topo_scroll_y = max_f32(v.sy - c.dy, 0)
		}
	} else if hover_node >= 0 {
		vgui.set_cursor(.hand)
	}
	if c.hovered && c.ctrl && c.wheel != 0 {
		app.topo_wheel += c.wheel
		steps := int(app.topo_wheel)
		if steps != 0 {
			app.topo_wheel -= f32(steps)
			app.topo_zoom(t, toporule.zoom_step(t.px, steps, topo_min_px, topo_max_zoom * base),
				base, lh, sc, rx, ry, v)
			zoomed = true
		}
	}
	// a zoom keeps the view the height it is for the session, rather than following the
	// content; only a drag of the bar under it is remembered across runs
	if zoomed && app.sys_topo_h <= 0 {
		app.sys_topo_h = h / sc
	}
	text := vgui.style_color(.text)
	dim := vgui.style_color(.text_dim)
	size := f32(t.px)
	labels := t.px >= topo_text_px
	// the bars, thicker for the selected node's buses and the one under the mouse
	for i, b in app.sys.buses {
		y := c.y + l.bus_y[i]
		bold := i == hover_bus || (sel >= 0 && i in l.drops[sel].dots)
		vgui.dl_line(c.x + l.bar_x0, y, c.x + l.bar_x1[i], y, bus_color(b), max_f32(if bold {
			3.5 * k
		} else {
			2 * k
		}, 1))
		if labels {
			vgui.dl_text_sized(c.x + l.label_x, y - l.line_h - l.lgap, size, text, b.name)
			vgui.dl_text_sized(c.x + l.label_x, y + l.lgap, size, dim, bus_detail(b))
		}
	}
	// each node's line down to its bars, a dot where it is on one
	for i, d in l.drops {
		if d.y1 <= d.y0 {
			continue
		}
		lit := i == sel || i == hover_node
		col := if lit { text } else { dim }
		thick := max_f32(if lit { 2 * k } else { 1.2 * k }, 1)
		// broken where it crosses a bar it is not on
		mut y := d.y0
		for bi in d.crossings {
			vgui.dl_line(c.x + d.x, c.y + y, c.x + d.x, c.y + l.bus_y[bi] - 5 * k, col, thick)
			y = l.bus_y[bi] + 5 * k
		}
		vgui.dl_line(c.x + d.x, c.y + y, c.x + d.x, c.y + d.y1, col, thick)
		for bi in d.dots {
			vgui.dl_circle_filled(c.x + d.x, c.y + l.bus_y[bi], max_f32(4.5 * k, 1.5),
				bus_color(app.sys.buses[bi]))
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
		edge := if n.unreadable() {
			topo_err
		} else if i == sel {
			vgui.style_color(.accent)
		} else {
			vgui.style_color(.border)
		}
		x0, y0, x1, y1 := c.x + r.x0, c.y + r.y0, c.x + r.x1, c.y + r.y1
		vgui.dl_rect_filled(x0, y0, x1, y1, fill, 3 * k)
		vgui.dl_rect(x0, y0, x1, y1, edge, 3 * k, max_f32(if i == sel { 2 * k } else { k }, 1))
		if labels {
			vgui.dl_text_sized((x0 + x1 - t.node_w[i]) / 2, (y0 + y1 - size) / 2, size, text,
				n.name)
		}
	}
	if !panning {
		if hover_node >= 0 {
			vgui.tooltip(node_summary(app.sys.nodes[hover_node], hover_node == sel))
		} else if hover_bus >= 0 {
			vgui.tooltip(bus_summary(app.sys, app.sys.buses[hover_bus]))
		}
	}
	vgui.child_end()
	moved := vgui.splitter_h('##topo_split', h, topo_min, topo_max)
	app.sys_topo_h = app.pane_moved('system_topo', app.sys_topo_h, h, moved, sc)
}

// topo_fit is the topology at the largest text size, no larger than `from`'s, at which it is no
// wider than `vw` and no taller than `vh`; else at the smallest. From the proportional size, a
// step either way until it holds, since text does not scale exactly with its size.
fn topo_fit(s &sysview.System, from TopoLay, lh f32, sc f32, vw f32, vh f32) TopoLay {
	fits := fn [vw, vh] (l toporule.Layout) bool {
		return l.w <= vw && l.h <= vh
	}
	if fits(from.l) || from.px <= topo_min_px {
		return from
	}
	r := if vw / from.l.w < vh / from.l.h { vw / from.l.w } else { vh / from.l.h }
	mut px := int(f32(from.px) * r)
	px = if px >= from.px { from.px - 1 } else if px < topo_min_px { topo_min_px } else { px }
	mut t := topo_lay(s, px, lh, sc)
	if fits(t.l) {
		for px + 1 < from.px {
			up := topo_lay(s, px + 1, lh, sc)
			if !fits(up.l) {
				break
			}
			px++
			t = up
		}
		return t
	}
	for px > topo_min_px {
		px--
		t = topo_lay(s, px, lh, sc)
		if fits(t.l) {
			break
		}
	}
	return t
}

// topo_clamp is a text size within the topology's zoom, the panel's at `base`.
fn topo_clamp(px int, base int) int {
	return if px < topo_min_px {
		topo_min_px
	} else if px > topo_max_zoom * base {
		topo_max_zoom * base
	} else {
		px
	}
}

// topo_zoom zooms the topology from the layout `from` to text size `to` — chosen with the
// panel's text at `base` — keeping the content at (ax, ay), canvas coordinates in `from`, where
// it is in the view. The layout at `to` is measured, since text does not scale with its size.
fn (mut app App) topo_zoom(from TopoLay, to int, base int, lh f32, sc f32, ax f32, ay f32, v vgui.View) {
	app.topo_px = to
	app.topo_base = base
	if to == from.px {
		return
	}
	nx, ny := from.l.carry(topo_lay(&app.sys, to, lh, sc).l, ax, ay)
	app.topo_scroll_x = max_f32(nx - (ax - v.sx), 0)
	app.topo_scroll_y = max_f32(ny - (ay - v.sy), 0)
}

fn max_f32(a f32, b f32) f32 {
	return if a > b { a } else { b }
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
	if n.unreadable() {
		lines << 'its description cannot be read'
	} else if n.ecu_err != '' {
		lines << 'declared in system.toml only'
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

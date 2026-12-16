// toporule is the System panel's topology diagram as geometry. Each bus is a band: a row of the
// nodes on that bus alone, left to right in the order given, over the bus's bar, each box with a
// short line down to a dot on it. A node on several buses (a gateway, a tester) has a column to
// the right of every band, its box in the row of its first bus and its line down through the bars
// to its last, a dot on each bus it is on and a break where it crosses a bar it is not on; two
// such nodes share a column where one's buses all lie below the other's. So the diagram is as
// tall as its buses and as wide as its busiest bus plus those columns: eighteen buses are
// eighteen bands, not one row of every node. A bar runs to its last box or dot. Pure: the caller
// measures the labels, scales the metrics by its zoom and draws; everything here is in canvas
// coordinates, (0, 0) the diagram's top-left.
module toporule

// Bus is a bus as the diagram labels it: its name above its bar and its detail below, in the
// column left of the boxes.
pub struct Bus {
pub:
	name_w   f32
	detail_w f32
}

// Node is a node as the diagram draws it: its label's width, and the buses it is on as indices
// into the buses (any other is not drawn).
pub struct Node {
pub:
	label_w f32
	buses   []int
}

// Metrics are the measures the diagram is built from, in px.
pub struct Metrics {
pub:
	line_h f32 // a line of text
	pad    f32 // inside a box, either side of its label; around the label column
	gap    f32 // between two boxes in a row
	min_w  f32 // the narrowest box
	lgap   f32 // between a bar and its labels: the name above it, the detail below
}

pub struct Rect {
pub:
	x0 f32
	y0 f32
	x1 f32
	y1 f32
}

// contains is whether (x, y) is inside the rectangle, its edges included.
pub fn (r Rect) contains(x f32, y f32) bool {
	return x >= r.x0 && x <= r.x1 && y >= r.y0 && y <= r.y1
}

// Drop is a node's line from the bottom of its box down to the last bus it is on, with a dot on
// each of its buses.
pub struct Drop {
pub:
	x    f32
	y0   f32   // the box's bottom
	y1   f32   // the last bus's bar; y0 for a node on no drawn bus: no line
	dots []int // the buses it is on, as indices, top to bottom
	// the bars it crosses and is not on, top to bottom: drawn with a break in the line there
	crossings []int
}

pub struct Layout {
pub:
	w       f32
	h       f32
	row     []int  // per node index: the bus whose band it is in, the bus count for the row of
	// nodes on no bus, -1 for a node in a column
	column  []int  // per node index: its column, -1 for a node in a band or on no bus
	boxes   []Rect // per node index
	drops   []Drop // per node index
	bus_y   []f32  // each bar's y
	bar_x0  f32    // every bar runs from here
	bar_x1  []f32  // each bar runs to here
	label_x f32    // where a bus's labels begin
	line_h  f32    // a bus's name sits a line and lgap above its bar, its detail below
	lgap    f32
	pitch   f32    // from one band to the next
}

// buses_of is the drawn buses a node is on, each once, top to bottom.
pub fn buses_of(n Node, n_buses int) []int {
	mut out := []int{}
	for b in n.buses {
		if b >= 0 && b < n_buses && b !in out {
			out << b
		}
	}
	out.sort()
	return out
}

// Span is a multi-bus node with its first and last bus, the keys its column is chosen by.
struct Span {
	node  int
	first int
	last  int
}

// span_order puts multi-bus nodes by their first bus, then the longest first, then in the order
// given.
fn span_order(a &Span, b &Span) int {
	if a.first != b.first {
		return a.first - b.first
	}
	if a.last != b.last {
		return b.last - a.last
	}
	return a.node - b.node
}

// layout places the buses and nodes.
pub fn layout(buses []Bus, nodes []Node, m Metrics) Layout {
	mut label_w := f32(0)
	for b in buses {
		label_w = max_f(label_w, max_f(b.name_w, b.detail_w))
	}
	label_x := m.pad
	gutter := if buses.len > 0 { label_x + label_w + 2 * m.pad } else { m.pad }
	box_h := 1.6 * m.line_h
	stub := 0.8 * m.line_h // from a band's boxes down to its bar
	// under a bar: its detail, then a gap before the next band's boxes
	pitch := box_h + stub + m.lgap + m.line_h + 0.5 * m.line_h
	mut bus_y := []f32{cap: buses.len}
	for i in 0 .. buses.len {
		bus_y << f32(i) * pitch + box_h + stub
	}
	on := nodes.map(buses_of(it, buses.len))
	mut boxes := []Rect{len: nodes.len}
	mut drops := []Drop{len: nodes.len}
	mut column := []int{len: nodes.len, init: -1}
	mut rows := []int{len: nodes.len, init: -1}
	box_w := fn [m] (n Node) f32 {
		return max_f(n.label_w + 2 * m.pad, m.min_w)
	}
	// the bands, and below them a row of the nodes on no bus
	none_y := f32(buses.len) * pitch
	mut row_x := []f32{len: buses.len + 1, init: gutter}
	mut bar_x1 := []f32{len: buses.len, init: gutter - m.pad + m.min_w}
	for i, n in nodes {
		if on[i].len > 1 {
			continue
		}
		row := if on[i].len == 1 { on[i][0] } else { buses.len }
		rows[i] = row
		y0 := if row < buses.len { f32(row) * pitch } else { none_y }
		x := row_x[row]
		w := box_w(n)
		boxes[i] = Rect{x, y0, x + w, y0 + box_h}
		row_x[row] = x + w + m.gap
		if row < buses.len {
			drops[i] = Drop{
				x:    x + w / 2
				y0:   y0 + box_h
				y1:   bus_y[row]
				dots: [row]
			}
			bar_x1[row] = max_f(bar_x1[row], x + w)
		} else {
			drops[i] = Drop{
				x:  x + w / 2
				y0: y0 + box_h
				y1: y0 + box_h
			}
		}
	}
	mut x := gutter
	for b in 0 .. buses.len {
		x = max_f(x, row_x[b])
	}
	// the multi-bus nodes by their first bus, the longest first; each in the first column whose
	// last node's buses all lie above its own
	mut spans := []Span{}
	for i in 0 .. nodes.len {
		if on[i].len > 1 {
			spans << Span{i, on[i][0], on[i].last()}
		}
	}
	spans.sort_with_compare(span_order)
	multi := spans.map(it.node)
	mut col_end := []int{} // per column: the last bus of its lowest node
	mut col_w := []f32{}
	for i in multi {
		mut c := 0
		for c < col_end.len && col_end[c] >= on[i][0] {
			c++
		}
		if c == col_end.len {
			col_end << on[i].last()
			col_w << box_w(nodes[i])
		} else {
			col_end[c] = on[i].last()
			col_w[c] = max_f(col_w[c], box_w(nodes[i]))
		}
		column[i] = c
	}
	mut col_x := []f32{cap: col_w.len}
	if col_w.len > 0 && x > gutter {
		x += m.gap
	}
	for w in col_w {
		col_x << x + w / 2
		x += w + m.gap
	}
	for i in multi {
		cx := col_x[column[i]]
		w := box_w(nodes[i])
		y0 := f32(on[i][0]) * pitch
		boxes[i] = Rect{cx - w / 2, y0, cx + w / 2, y0 + box_h}
		for b in on[i] {
			bar_x1[b] = max_f(bar_x1[b], cx + m.gap)
		}
	}
	// a line breaks only where a bar reaches it
	for i in multi {
		cx := col_x[column[i]]
		mut crossings := []int{}
		for b in on[i][0] + 1 .. on[i].last() {
			if b !in on[i] && bar_x1[b] > cx {
				crossings << b
			}
		}
		drops[i] = Drop{
			x:         cx
			y0:        boxes[i].y1
			y1:        bus_y[on[i].last()]
			dots:      on[i]
			crossings: crossings
		}
	}
	mut w := max_f(x - m.gap, row_x[buses.len] - m.gap)
	for e in bar_x1 {
		w = max_f(w, e)
	}
	mut h := if buses.len > 0 { bus_y.last() + m.lgap + m.line_h } else { f32(0) }
	if row_x[buses.len] > gutter {
		h = none_y + box_h
	}
	return Layout{
		w:       max_f(w, gutter) + m.pad
		h:       h + m.pad
		row:     rows
		column:  column
		boxes:   boxes
		drops:   drops
		bus_y:   bus_y
		bar_x0:  gutter - m.pad
		bar_x1:  bar_x1
		label_x: label_x
		line_h:  m.line_h
		lgap:    m.lgap
		pitch:   pitch
	}
}

// carry is where (x, y) on this layout is on `to`, a layout of the same buses and nodes at
// another size. Up and down the layout scales exactly; across it does not, since text does not
// scale exactly with its size, so x is carried piecewise between the places both layouts share
// along the band at y: the label column's edges, its boxes' edges, the columns' lines, the right
// edge.
pub fn (l Layout) carry(to Layout, x f32, y f32) (f32, f32) {
	ny := if l.pitch > 0 { y * to.pitch / l.pitch } else { y * to.h / l.h }
	mut band := if l.pitch > 0 { int(y / l.pitch) } else { 0 }
	band = if band < 0 { 0 } else if band > l.bus_y.len { l.bus_y.len } else { band }
	mut from := [f32(0), l.bar_x0]
	mut onto := [f32(0), to.bar_x0]
	for i, r in l.row {
		if r == band {
			from << l.boxes[i].x0
			from << l.boxes[i].x1
			onto << to.boxes[i].x0
			onto << to.boxes[i].x1
		}
	}
	// the columns left to right, a column's index being its place; their lines do not reach the
	// row of nodes on no bus, whose boxes may lie under them
	mut cols := 0
	for c in l.column {
		cols = if c + 1 > cols && band < l.bus_y.len { c + 1 } else { cols }
	}
	for c in 0 .. cols {
		i := l.column.index(c)
		from << l.drops[i].x
		onto << to.drops[i].x
	}
	from << l.w
	onto << to.w
	if x >= from.last() {
		return x - from.last() + onto.last(), ny
	}
	for j in 1 .. from.len {
		if x <= from[j] && from[j] > from[j - 1] {
			f := (x - from[j - 1]) / (from[j] - from[j - 1])
			return onto[j - 1] + f * (onto[j] - onto[j - 1]), ny
		}
	}
	return x, ny
}

// node_at is the node whose box holds (x, y), or -1.
pub fn (l Layout) node_at(x f32, y f32) int {
	for i, b in l.boxes {
		if b.contains(x, y) {
			return i
		}
	}
	return -1
}

// bus_at is the bus whose bar, or whose labels, hold (x, y), or -1.
pub fn (l Layout) bus_at(x f32, y f32) int {
	if x < l.label_x {
		return -1
	}
	// in the label column, the name above the bar and the detail below it; along the bar, near it
	half := if x < l.bar_x0 { l.line_h + l.lgap } else { 0.45 * l.line_h }
	for i, y0 in l.bus_y {
		if x <= l.bar_x1[i] && y >= y0 - half && y <= y0 + half {
			return i
		}
	}
	return -1
}

// zoom_step is the text size `steps` zoom steps from `px`: a step is a fifth larger or smaller,
// and at least a pixel, so a small size still moves; within [lo, hi].
pub fn zoom_step(px int, steps int, lo int, hi int) int {
	mut p := px
	for _ in 0 .. (if steps < 0 { -steps } else { steps }) {
		if steps > 0 {
			up := int(f32(p) * 1.2)
			p = if up > p + 1 { up } else { p + 1 }
		} else {
			q := f32(p) / 1.2
			mut down := int(q)
			if f32(down) < q {
				down++
			}
			p = if down < p - 1 { down } else { p - 1 }
		}
	}
	return if p < lo {
		lo
	} else if p > hi {
		hi
	} else {
		p
	}
}

fn max_f(a f32, b f32) f32 {
	return if a > b { a } else { b }
}

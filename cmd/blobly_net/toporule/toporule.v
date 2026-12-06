// toporule is the System panel's topology diagram as geometry: buses as horizontal bars, one
// below the other in the order the system declares them, the nodes as boxes in a row above them
// — those on the lower buses alone in a row below — and a line from each box through the bars
// with a dot where the node is on that bus. Pure: the caller measures the labels and draws;
// everything here is in canvas coordinates (0, 0 the diagram's top-left).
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
	gap    f32 // between two boxes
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

// Drop is a node's line and a dot on each of its buses: from a box above the bars down to the
// farthest bus it is on, or from the nearest bus down to a box below them.
pub struct Drop {
pub:
	x    f32
	y0   f32 // its top: the box above, or the nearest bus
	y1   f32 // its bottom: the farthest bus, or the box below; y0 for a node on no drawn bus
	dots []int // the buses it is on, as indices
	// the buses it crosses and is not on, top to bottom: drawn with a break in the line there
	crossings []int
}

pub struct Layout {
pub:
	w       f32
	h       f32
	order   []int  // the node indices, left to right: the row above, then the row below
	below   []bool // per node index: in the row below the bars
	boxes   []Rect // per node index
	drops   []Drop // per node index
	bus_y   []f32  // each bar's y
	bar_x0  f32    // the bars run from here
	bar_x1  f32    // to here
	label_x f32    // where a bus's labels begin
	line_h  f32    // a line of text: a bus's name sits that and lgap above its bar, its detail below
	lgap    f32
}

// order is the nodes left to right: each at the mean of its buses' rows, so a node joining two
// buses sits between their members; equal means in the order given, nodes on no bus last.
pub fn order(nodes []Node, n_buses int) []int {
	mut idx := []int{len: nodes.len, init: index}
	mut key := []f64{len: nodes.len}
	for i, n in nodes {
		mut sum := 0.0
		mut cnt := 0
		for b in n.buses {
			if b >= 0 && b < n_buses {
				sum += f64(b)
				cnt++
			}
		}
		key[i] = if cnt > 0 { sum / f64(cnt) } else { f64(n_buses) }
	}
	// insertion sort: stable, and a system is tens of nodes
	for i in 1 .. idx.len {
		v := idx[i]
		mut j := i - 1
		for j >= 0 && key[idx[j]] > key[v] {
			idx[j + 1] = idx[j]
			j--
		}
		idx[j + 1] = v
	}
	return idx
}

// is_below is whether a node hangs below the bars: every bus it is on in the lower half, so its
// line meets nothing above.
pub fn is_below(n Node, n_buses int) bool {
	mut lo := n_buses
	for b in n.buses {
		if b >= 0 && b < n_buses && b < lo {
			lo = b
		}
	}
	return lo < n_buses && f64(lo) > f64(n_buses - 1) / 2.0
}

struct Col {
mut:
	above int = -1
	below int = -1
}

// reach is the nearest (up) or farthest (down) bus a node is on; -1 for none.
fn reach(n Node, n_buses int, farthest bool) int {
	mut r := -1
	for b in n.buses {
		if b >= 0 && b < n_buses && (r < 0 || (farthest && b > r) || (!farthest && b < r)) {
			r = b
		}
	}
	return r
}

// layout places the buses and nodes. Each row keeps order's left-to-right; a box below shares a
// column with the box above where their lines cannot meet — the one above ends on a bus above
// the first the one below reaches.
pub fn layout(buses []Bus, nodes []Node, m Metrics) Layout {
	mut label_w := f32(0)
	for b in buses {
		label_w = max_f(label_w, max_f(b.name_w, b.detail_w))
	}
	label_x := m.pad
	gutter := if buses.len > 0 { label_x + label_w + 2 * m.pad } else { m.pad }
	box_h := m.line_h + 0.7 * m.line_h
	row := 2.6 * m.line_h // a bus's name above its bar and its detail below
	mut bus_y := []f32{cap: buses.len}
	for i in 0 .. buses.len {
		bus_y << box_h + 0.9 * row + f32(i) * row
	}
	below := []bool{len: nodes.len, init: is_below(nodes[index], buses.len)}
	mut up_ix := []int{}
	mut down_ix := []int{}
	for i in 0 .. nodes.len {
		if below[i] {
			down_ix << i
		} else {
			up_ix << i
		}
	}
	up := order(up_ix.map(nodes[it]), buses.len).map(up_ix[it])
	down := order(down_ix.map(nodes[it]), buses.len).map(down_ix[it])
	mut cols := []Col{len: up.len, init: Col{
		above: up[index]
	}}
	mut next := 0
	for i in down {
		first := reach(nodes[i], buses.len, false)
		mut placed := false
		for c in next .. cols.len {
			a := cols[c].above
			if cols[c].below < 0 && (a < 0 || reach(nodes[a], buses.len, true) < first) {
				cols[c].below = i
				next = c + 1
				placed = true
				break
			}
		}
		if !placed {
			cols << Col{
				below: i
			}
			next = cols.len
		}
	}
	last_bus := if buses.len > 0 { bus_y[buses.len - 1] } else { box_h }
	down_y0 := last_bus + 1.6 * m.line_h
	mut boxes := []Rect{len: nodes.len}
	mut drops := []Drop{len: nodes.len}
	mut x := gutter
	for k, col in cols {
		if k > 0 {
			x += m.gap
		}
		mut w := m.min_w
		for i in [col.above, col.below] {
			if i >= 0 {
				w = max_f(w, nodes[i].label_w + 2 * m.pad)
			}
		}
		for i in [col.above, col.below] {
			if i < 0 {
				continue
			}
			mut dots := []int{}
			for b in nodes[i].buses {
				if b >= 0 && b < buses.len && b !in dots {
					dots << b
				}
			}
			mut y0, mut y1 := box_h, box_h
			if below[i] {
				boxes[i] = Rect{x, down_y0, x + w, down_y0 + box_h}
				y0, y1 = bus_y[reach(nodes[i], buses.len, false)], down_y0
			} else {
				boxes[i] = Rect{x, 0, x + w, box_h}
				last := reach(nodes[i], buses.len, true)
				if last >= 0 {
					y1 = bus_y[last]
				}
			}
			mut crossings := []int{}
			for b, y in bus_y {
				if y > y0 && y < y1 && b !in dots {
					crossings << b
				}
			}
			drops[i] = Drop{x + w / 2, y0, y1, dots, crossings}
		}
		x += w
	}
	right := x + m.gap
	mut bottom := if buses.len > 0 { last_bus + 1.3 * m.line_h } else { box_h + m.pad }
	if down.len > 0 {
		bottom = down_y0 + box_h + m.lgap
	}
	mut ord := up.clone()
	ord << down
	return Layout{
		w:       right
		h:       bottom
		order:   ord
		below:   below
		boxes:   boxes
		drops:   drops
		bus_y:   bus_y
		bar_x0:  gutter - m.pad
		bar_x1:  right
		label_x: label_x
		line_h:  m.line_h
		lgap:    m.lgap
	}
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
	if x < l.label_x || x > l.bar_x1 {
		return -1
	}
	// in the label column, the name above the bar and the detail below it; along the bar, near it
	half := if x < l.bar_x0 { l.line_h + l.lgap } else { 0.45 * l.line_h }
	for i, y0 in l.bus_y {
		if y >= y0 - half && y <= y0 + half {
			return i
		}
	}
	return -1
}

fn max_f(a f32, b f32) f32 {
	return if a > b { a } else { b }
}

module toporule

const m = Metrics{
	line_h: 16
	pad:    8
	gap:    14
	min_w:  60
	lgap:   2
}

// system_full: compute, edge, tel; sysnode the gateway on all three
fn sample() ([]Bus, []Node) {
	buses := [Bus{56, 120}, Bus{32, 140}, Bus{24, 180}]
	nodes := [
		Node{56, [0, 1, 2]}, // sysnode
		Node{48, [0]}, // domain
		Node{48, [2, 0]}, // tester
		Node{48, [1]}, // zone_a
		Node{56, [1]}, // chassis
		Node{24, [2]}, // tcu
		Node{48, [2]}, // ota_gw
	]
	return buses, nodes
}

fn test_a_nodes_buses_once_each_top_to_bottom_and_only_those_drawn() {
	assert buses_of(Node{10, [2, 0, 2, 7, -1]}, 3) == [0, 2]
	assert buses_of(Node{10, []int{}}, 3) == []int{}
}

fn test_a_node_on_one_bus_sits_in_its_band_above_its_bar() {
	buses, nodes := sample()
	l := layout(buses, nodes, m)
	// domain over compute; zone_a then chassis over edge; tcu then ota_gw over tel
	for i, bus in [-1, 0, -1, 1, 1, 2, 2] {
		if bus < 0 {
			continue
		}
		b := l.boxes[i]
		assert l.column[i] == -1
		assert b.y1 < l.bus_y[bus]
		if bus > 0 {
			// below the bar above and its detail
			assert b.y0 > l.bus_y[bus - 1] + m.lgap + m.line_h
		}
		d := l.drops[i]
		assert d.y0 == b.y1 && d.y1 == l.bus_y[bus] && d.dots == [bus] && d.crossings.len == 0
	}
	// the same band's boxes left to right in the order given, one row
	assert l.boxes[3].y0 == l.boxes[4].y0
	assert l.boxes[4].x0 >= l.boxes[3].x1 + m.gap
	assert l.boxes[6].x0 >= l.boxes[5].x1 + m.gap
	// every band starts at the same x, clear of the widest label (180) and its padding
	assert l.boxes[1].x0 == l.boxes[3].x0 && l.boxes[3].x0 == l.boxes[5].x0
	assert l.boxes[1].x0 >= l.label_x + 180 + m.pad
	// a box takes its label and padding, and no less than the narrowest
	for i, n in nodes {
		w := l.boxes[i].x1 - l.boxes[i].x0
		assert w >= m.min_w && w >= n.label_w + 2 * m.pad
	}
}

fn test_a_node_on_several_buses_has_a_column_right_of_every_band() {
	buses, nodes := sample()
	l := layout(buses, nodes, m)
	mut band_x1 := f32(0)
	for i in [1, 3, 4, 5, 6] {
		band_x1 = if l.boxes[i].x1 > band_x1 { l.boxes[i].x1 } else { band_x1 }
	}
	// sysnode and tester both run from compute to tel, so two columns, in the order given
	assert l.column[0] == 0 && l.column[2] == 1
	assert l.boxes[0].x0 >= band_x1 + m.gap
	assert l.boxes[2].x0 >= l.boxes[0].x1 + m.gap
	// each box in the row of its first bus, its line down to its last with a dot on each
	assert l.boxes[0].y0 == l.boxes[1].y0 && l.boxes[2].y0 == l.boxes[1].y0
	assert l.drops[0].dots == [0, 1, 2] && l.drops[0].y1 == l.bus_y[2]
	assert l.drops[2].dots == [0, 2] && l.drops[2].y1 == l.bus_y[2]
	for i, d in l.drops {
		assert d.y0 == l.boxes[i].y1
		assert d.x == (l.boxes[i].x0 + l.boxes[i].x1) / 2
	}
}

fn test_a_line_breaks_where_it_crosses_a_bar_it_is_not_on() {
	buses, nodes := sample()
	l := layout(buses, nodes, m)
	// tester (compute and tel) passes edge, but edge's bar ends at sysnode's column, left of it
	assert l.bar_x1[1] < l.drops[2].x
	assert l.drops[2].crossings.len == 0
	assert l.drops[0].crossings.len == 0
	// once a node to its right is on edge, edge's bar reaches the tester's line and it breaks
	mut more := nodes.clone()
	more << Node{40, [1, 2]}
	l2 := layout(buses, more, m)
	assert l2.column[7] == 2
	assert l2.bar_x1[1] > l2.drops[2].x
	assert l2.drops[2].crossings == [1]
	// a node on the first and fourth of four buses, with the bars between reaching past it
	l4 := layout([Bus{10, 10}, Bus{10, 10}, Bus{10, 10}, Bus{10, 10}], [
		Node{10, [3, 0]},
		Node{10, [1, 2]},
		Node{10, [1, 3]},
	], m)
	assert l4.column[0] == 0
	assert l4.drops[0].crossings == [1, 2]
}

fn test_nodes_whose_buses_do_not_overlap_share_a_column() {
	five := []Bus{len: 5, init: Bus{10, 10}}
	// a on 0..1, b on 2..3: b's box goes in a's column below a's last bar
	l := layout(five, [Node{10, [0, 1]}, Node{10, [2, 3]}], m)
	assert l.column == [0, 0]
	assert l.drops[0].x == l.drops[1].x
	assert l.boxes[1].y0 > l.drops[0].y1
	// sharing a bus is overlapping: b's box would sit on a's line
	l2 := layout(five, [Node{10, [0, 1]}, Node{10, [1, 3]}], m)
	assert l2.column == [0, 1]
	// one long, two short beside it: the short ones share the second column
	l3 := layout(five, [Node{10, [3, 4]}, Node{10, [0, 4]}, Node{10, [0, 2]}], m)
	assert l3.column == [1, 0, 1]
	// a column is as wide as its widest node, each box centred in it
	l4 := layout(five, [Node{100, [0, 1]}, Node{10, [2, 3]}], m)
	assert l4.boxes[1].x0 > l4.boxes[0].x0 && l4.boxes[1].x1 < l4.boxes[0].x1
}

fn test_a_bar_runs_to_its_last_box_or_dot() {
	buses, nodes := sample()
	l := layout(buses, nodes, m)
	// compute and tel reach the tester's column, edge only sysnode's
	assert l.bar_x1[0] > l.drops[2].x && l.bar_x1[2] > l.drops[2].x
	assert l.bar_x1[1] > l.drops[0].x && l.bar_x1[1] < l.drops[2].x
	for i in 0 .. 3 {
		assert l.bar_x1[i] <= l.w
	}
	// a bus with nothing on it still gets a short bar
	e := layout([Bus{10, 10}, Bus{10, 10}], [Node{10, [0]}], m)
	assert e.bar_x1[1] >= e.bar_x0 + m.min_w
}

fn test_a_node_on_no_bus_goes_in_a_row_below_with_no_line() {
	buses := [Bus{10, 10}]
	nodes := [Node{10, []int{}}, Node{10, [0]}, Node{10, [7]}]
	l := layout(buses, nodes, m)
	for i in [0, 2] {
		assert l.column[i] == -1
		assert l.boxes[i].y0 > l.bus_y[0] + m.line_h
		assert l.drops[i].y1 == l.drops[i].y0 && l.drops[i].dots.len == 0
	}
	assert l.boxes[2].x0 >= l.boxes[0].x1 + m.gap
	assert l.h >= l.boxes[2].y1
}

fn test_bars_far_enough_apart_for_their_labels() {
	buses, nodes := sample()
	l := layout(buses, nodes, m)
	for i in 1 .. l.bus_y.len {
		// the detail under one bar, the name over the next, a band's boxes between
		assert l.bus_y[i] - l.bus_y[i - 1] >= 3 * m.line_h + 2 * m.lgap
	}
	assert l.h >= l.bus_y[2] + m.lgap + m.line_h
}

fn test_eighteen_buses_are_eighteen_bands() {
	buses := []Bus{len: 18, init: Bus{40, 120}}
	mut nodes := []Node{}
	// a gateway on all, a tester on the first and last, a controller per pair of buses,
	// and five nodes on each bus
	nodes << Node{56, []int{len: 18, init: index}}
	nodes << Node{48, [0, 17]}
	for b := 0; b < 18; b += 2 {
		nodes << Node{64, [b, b + 1]}
	}
	for b in 0 .. 18 {
		for _ in 0 .. 5 {
			nodes << Node{48, [b]}
		}
	}
	l := layout(buses, nodes, m)
	one := layout([Bus{40, 120}], [Node{48, [0]}], m)
	pitch := l.bus_y[1] - l.bus_y[0]
	assert l.bus_y.len == 18
	assert l.h < one.h + 17 * pitch + 1
	// three columns: the gateway, the tester, and the pair controllers sharing one
	mut cols := map[int]bool{}
	for c in l.column {
		if c >= 0 {
			cols[c] = true
		}
	}
	assert cols.len == 3
	// as wide as one band of five and three columns, not a row of all 101 nodes
	band := l.boxes[nodes.len - 1].x1 - l.bar_x0
	assert l.w < l.bar_x0 + band + 3 * (64 + 2 * m.pad + m.gap) + 2 * m.gap + m.pad
	// no two boxes overlap
	for i in 0 .. l.boxes.len {
		for j in i + 1 .. l.boxes.len {
			a, b := l.boxes[i], l.boxes[j]
			assert a.x1 <= b.x0 || b.x1 <= a.x0 || a.y1 <= b.y0 || b.y1 <= a.y0
		}
	}
}

fn test_the_mouse_finds_a_box_a_bar_or_a_bus_label() {
	buses, nodes := sample()
	l := layout(buses, nodes, m)
	b := l.boxes[3]
	assert l.node_at((b.x0 + b.x1) / 2, (b.y0 + b.y1) / 2) == 3
	assert l.node_at(b.x1 + m.gap / 2, (b.y0 + b.y1) / 2) == -1
	// on a bar, a little off it, and between two bars
	assert l.bus_at(l.bar_x1[1] - 1, l.bus_y[1] + 3) == 1
	assert l.bus_at(l.bar_x0 + 1, l.bus_y[2] - 3) == 2
	assert l.bus_at(l.bar_x0 + 1, (l.bus_y[0] + l.bus_y[1]) / 2) == -1
	// a bus's name above its bar and its detail below, in the label column, to their far edges
	assert l.bus_at(l.label_x + 2, l.bus_y[1] - m.line_h - m.lgap) == 1
	assert l.bus_at(l.label_x + 2, l.bus_y[1] + m.line_h + m.lgap) == 1
	// past a bar's end, though another bar runs further
	assert l.bus_at(l.bar_x1[1] + 1, l.bus_y[1]) == -1
	assert l.bus_at(l.bar_x1[1] + 1, l.bus_y[0]) == 0
}

fn test_no_buses_still_lays_out_the_boxes() {
	l := layout([]Bus{}, [Node{30, [0]}, Node{30, []int{}}], m)
	assert l.bus_y.len == 0
	assert l.h > l.boxes[0].y1
	assert l.w > l.boxes[1].x1
	assert l.node_at(l.boxes[1].x0 + 1, l.boxes[1].y0 + 1) == 1
	assert l.bus_at(l.bar_x0 + 1, 1) == -1
}

fn test_a_zoom_step_moves_a_fifth_and_at_least_a_pixel() {
	assert zoom_step(16, 1, 2, 64) == 19
	assert zoom_step(19, -1, 2, 64) == 16
	assert zoom_step(4, 1, 2, 64) == 5
	assert zoom_step(5, -1, 2, 64) == 4
	assert zoom_step(16, 3, 2, 64) == 26
	assert zoom_step(16, 0, 2, 64) == 16
	// within its bounds
	assert zoom_step(3, -3, 2, 64) == 2
	assert zoom_step(60, 2, 2, 64) == 64
}

fn test_a_place_is_carried_to_another_size_by_what_both_share() {
	buses, nodes := sample()
	small := layout(buses, nodes, m)
	// the same diagram at a larger size whose labels are not in proportion: text does not
	// scale exactly with its size
	k := f32(1.25)
	big_m := Metrics{m.line_h * k, m.pad * k, m.gap * k, m.min_w * k, m.lgap * k}
	big := layout(buses.map(Bus{it.name_w * k + 7, it.detail_w * k + 3}), nodes.map(Node{it.label_w * k + 11, it.buses}),
		big_m)
	// the middle of chassis's box is the middle of chassis's box
	b, nb := small.boxes[4], big.boxes[4]
	x, y := small.carry(big, (b.x0 + b.x1) / 2, (b.y0 + b.y1) / 2)
	assert about(x, (nb.x0 + nb.x1) / 2)
	assert about(y, (nb.y0 + nb.y1) / 2)
	// a point on the tester's line is on the tester's line, in any band it crosses
	for bus in 0 .. 3 {
		lx, _ := small.carry(big, small.drops[2].x, small.bus_y[bus])
		assert about(lx, big.drops[2].x)
	}
	// halfway along the label column is halfway along it; past the right edge, as far past it
	gx, _ := small.carry(big, small.bar_x0 / 2, small.bus_y[1])
	assert about(gx, big.bar_x0 / 2)
	ex, _ := small.carry(big, small.w + 5, 0)
	assert about(ex, big.w + 5)
	// a box in the row of nodes on no bus, wide enough to reach under the columns
	wide := Node{900, []int{}}
	lone := layout(buses, [nodes[2], wide], m)
	lone2 := layout(buses, [nodes[2], Node{1100, []int{}}], m)
	lb, lb2 := lone.boxes[1], lone2.boxes[1]
	assert lb.x1 > lone.drops[0].x
	wx, _ := lone.carry(lone2, (lb.x0 + lb.x1) / 2, (lb.y0 + lb.y1) / 2)
	assert about(wx, (lb2.x0 + lb2.x1) / 2)
	rx, _ := lone.carry(lone2, (lb.x1 + lone.w) / 2, (lb.y0 + lb.y1) / 2)
	assert about(rx, (lb2.x1 + lone2.w) / 2)
	// and back again
	bx, by := big.carry(small, x, y)
	assert about(bx, (b.x0 + b.x1) / 2)
	assert about(by, (b.y0 + b.y1) / 2)
}

fn about(a f32, b f32) bool {
	d := a - b
	return d < 0.01 && d > -0.01
}

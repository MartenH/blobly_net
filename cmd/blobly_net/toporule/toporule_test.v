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
		Node{48, [0, 2]}, // tester
		Node{48, [1]}, // zone_a
		Node{56, [1]}, // chassis
		Node{24, [2]}, // tcu
		Node{48, [2]}, // ota_gw
	]
	return buses, nodes
}

fn test_a_node_sits_at_the_mean_of_its_buses() {
	_, nodes := sample()
	// domain on compute first; sysnode, tester and the edge nodes at row 1 in the order given;
	// the tel nodes last
	assert order(nodes, 3) == [1, 0, 2, 3, 4, 5, 6]
}

fn test_a_node_on_no_bus_goes_last_and_drops_nothing() {
	buses := [Bus{10, 10}]
	nodes := [Node{10, []int{}}, Node{10, [0]}, Node{10, [7]}]
	l := layout(buses, nodes, m)
	assert l.order == [1, 0, 2]
	// a bus index outside the buses is not drawn
	assert l.drops[0].y1 == l.drops[0].y0
	assert l.drops[2].y1 == l.drops[2].y0
	assert l.drops[2].dots.len == 0
	assert l.drops[1].y1 == l.bus_y[0]
}

fn test_nodes_on_the_lower_buses_alone_hang_below() {
	buses, nodes := sample()
	l := layout(buses, nodes, m)
	// tcu and ota_gw are on tel alone; zone_a's edge is the middle bus, not the lower half
	assert l.below == [false, false, false, false, false, true, true]
	assert l.order == [1, 0, 2, 3, 4, 5, 6]
	// tcu under domain (whose line ends at compute), ota_gw under zone_a (edge): neither line
	// can meet the one above it; sysnode's and tester's reach tel, so nothing shares theirs
	assert l.boxes[5].x0 == l.boxes[1].x0
	assert l.boxes[6].x0 == l.boxes[3].x0
	assert l.boxes[5].y0 > l.bus_y[2]
	assert l.h >= l.boxes[6].y1
}

fn test_a_box_below_shares_no_column_whose_line_reaches_its_bus() {
	buses := [Bus{10, 10}, Bus{10, 10}, Bus{10, 10}]
	// above: d (compute) then a (compute and tel); below: b and c, both on tel alone
	nodes := [Node{10, [0, 2]}, Node{10, [2]}, Node{10, [2]}, Node{10, [0]}]
	l := layout(buses, nodes, m)
	assert l.below == [false, true, true, false]
	assert l.order == [3, 0, 1, 2]
	// b fits under d, whose line ends at compute; a's reaches tel, so c takes a column past it
	assert l.boxes[1].x0 == l.boxes[3].x0
	assert l.boxes[2].x0 > l.boxes[0].x1
}

fn test_two_buses_a_gateway_between_a_node_above_and_one_below() {
	buses := [Bus{10, 10}, Bus{10, 10}]
	nodes := [Node{10, [0, 1]}, Node{10, [0]}, Node{10, [1]}]
	l := layout(buses, nodes, m)
	assert l.below == [false, false, true]
	assert l.order == [1, 0, 2]
	// two columns: the edge node under the compute one
	assert l.boxes[2].x0 == l.boxes[1].x0
	assert l.boxes[0].x0 > l.boxes[1].x1
}

fn test_a_line_runs_from_its_box_to_its_farthest_bus_with_a_dot_on_each() {
	buses, nodes := sample()
	l := layout(buses, nodes, m)
	assert l.drops[0].dots == [0, 1, 2]
	assert l.drops[0].y0 == l.boxes[0].y1
	assert l.drops[0].y1 == l.bus_y[2]
	assert l.drops[2].dots == [0, 2]
	assert l.drops[2].y1 == l.bus_y[2]
	assert l.drops[1].y1 == l.bus_y[0]
	// a box below: up from its top to the first bus it is on
	assert l.drops[5].dots == [2]
	assert l.drops[5].y0 == l.bus_y[2]
	assert l.drops[5].y1 == l.boxes[5].y0
	for i, d in l.drops {
		assert d.y0 <= d.y1
		assert d.x == (l.boxes[i].x0 + l.boxes[i].x1) / 2
	}
}

fn test_a_line_breaks_where_it_crosses_a_bus_it_is_not_on() {
	buses, nodes := sample()
	l := layout(buses, nodes, m)
	// tester (compute and tel) crosses edge; sysnode is on all three; domain ends at compute
	assert l.drops[2].crossings == [1]
	assert l.drops[0].crossings.len == 0
	assert l.drops[1].crossings.len == 0
	// below: tcu runs from tel down to its box, crossing nothing
	assert l.drops[5].crossings.len == 0
	// a node on the first and fourth of four buses crosses the two between, top to bottom
	l4 := layout([Bus{10, 10}, Bus{10, 10}, Bus{10, 10}, Bus{10, 10}], [
		Node{10, [3, 0]},
	], m)
	assert l4.drops[0].crossings == [1, 2]
}

fn test_boxes_left_to_right_clear_of_the_labels_and_each_other() {
	buses, nodes := sample()
	l := layout(buses, nodes, m)
	for row in [false, true] {
		mut x := l.bar_x0
		for i in l.order {
			if l.below[i] != row {
				continue
			}
			b := l.boxes[i]
			assert b.x0 > x
			assert b.x1 - b.x0 >= m.min_w
			assert b.x1 - b.x0 >= nodes[i].label_w + 2 * m.pad
			x = b.x1
		}
	}
	// the widest label (180) and its padding fit left of the bars
	assert l.bar_x0 >= l.label_x + 180
	assert l.bar_x1 == l.w
}

fn test_bars_below_the_boxes_with_room_for_their_labels() {
	buses, nodes := sample()
	l := layout(buses, nodes, m)
	box_bottom := l.boxes[0].y1
	assert l.bus_y[0] - m.line_h > box_bottom
	for i in 1 .. l.bus_y.len {
		assert l.bus_y[i] - l.bus_y[i - 1] >= 2 * m.line_h + 4
	}
	assert l.h >= l.bus_y[2] + m.line_h
}

fn test_the_mouse_finds_a_box_a_bar_or_a_bus_label() {
	buses, nodes := sample()
	l := layout(buses, nodes, m)
	b := l.boxes[3]
	assert l.node_at((b.x0 + b.x1) / 2, (b.y0 + b.y1) / 2) == 3
	assert l.node_at(b.x1 + m.gap / 2, b.y1 / 2) == -1
	// on a bar, a little off it, and between two bars
	assert l.bus_at(l.bar_x1 - 1, l.bus_y[1] + 3) == 1
	assert l.bus_at(l.bar_x0 + 1, l.bus_y[2] - 3) == 2
	assert l.bus_at(l.bar_x1 - 1, (l.bus_y[0] + l.bus_y[1]) / 2) == -1
	// a bus's name above its bar and its detail below, in the label column, to their far edges
	assert l.bus_at(l.label_x + 2, l.bus_y[1] - m.line_h - m.lgap) == 1
	assert l.bus_at(l.label_x + 2, l.bus_y[1] + m.line_h + m.lgap) == 1
	// past the bars, and above the first
	assert l.bus_at(l.bar_x1 + 1, l.bus_y[0]) == -1
	assert l.bus_at(l.bar_x0 + 1, l.boxes[0].y1) == -1
}

fn test_no_buses_still_lays_out_the_boxes() {
	l := layout([]Bus{}, [Node{30, [0]}, Node{30, []int{}}], m)
	assert l.order == [0, 1]
	assert l.bus_y.len == 0
	assert l.h > l.boxes[0].y1
	assert l.node_at(l.boxes[1].x0 + 1, 1) == 1
	assert l.bus_at(l.bar_x0 + 1, 1) == -1
}

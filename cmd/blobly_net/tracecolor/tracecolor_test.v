module tracecolor

fn test_rgba_packs_as_imgui() {
	assert rgba(0x11, 0x22, 0x33, 0x44) == u32(0x44332211)
}

fn shown(order []string, own []u32) []u32 {
	mut out := []u32{}
	assign(order, own, mut out)
	return out
}

fn test_buses_take_the_palette_in_order_and_round_again() {
	order := []string{len: 9, init: 'B${index}'}
	out := shown(order, []u32{len: 9})
	assert out[..7] == bus_hues
	assert out[7] == bus_hues[0] && out[8] == bus_hues[1]
}

fn test_a_name_met_before_takes_its_colour() {
	out := shown(['CAN1', 'CAN2', 'CAN1', 'LIN1'], [u32(0), 0, 0, 0])
	assert out == [bus_hues[0], bus_hues[1], bus_hues[0], bus_hues[2]]
}

fn test_a_row_colour_is_its_own_and_the_palette_goes_round_it() {
	mine := from_rgb(0x123456)
	out := shown(['A', 'B', 'C'], [u32(0), mine, 0])
	assert out == [bus_hues[0], mine, bus_hues[1]]
	// a row that states a palette colour leaves it to itself
	taken := shown(['A', 'B', 'C'], [u32(0), bus_hues[0], 0])
	assert taken == [bus_hues[1], bus_hues[0], bus_hues[2]]
	// every one stated: the rest take the palette as it is
	mut all := bus_hues.clone()
	all << u32(0)
	order := []string{len: 8, init: 'B${index}'}
	assert shown(order, all)[7] == bus_hues[0]
}

fn test_the_own_colour_of_a_name_met_before_is_not_one() {
	out := shown(['A', 'B', 'B'], [u32(0), 0, bus_hues[0]])
	assert out == [bus_hues[0], bus_hues[1], bus_hues[1]]
}

fn test_rgb_round_trips() {
	c := from_rgb(0xE69F00)
	assert c == bus_hues[1]
	assert to_rgb(c) == u32(0xE69F00)
}

fn test_fade_runs_from_one_to_none() {
	assert fade(0) == 1
	assert fade(-5) == 1
	assert fade(500) == 0.5
	assert fade(fade_ms) == 0
	assert fade(5000) == 0
}

fn test_mix_ends_and_midpoint() {
	a := rgba(0, 0, 0, 255)
	b := rgba(200, 100, 50, 255)
	assert mix(a, b, 0) == a
	assert mix(a, b, 1) == b
	assert mix(a, b, -1) == a
	assert mix(a, b, 2) == b
	assert mix(a, b, 0.5) == rgba(100, 50, 25, 255)
}

fn test_now_follows_the_rows_clock() {
	// live: the clock; stopped or paused: the newest live row; a recording's row: its own newest
	assert now(true, false, 900, 800, 50) == 900
	assert now(false, false, 900, 800, 50) == 800
	assert now(true, true, 900, 800, 50) == 50
}

fn test_changes_note_and_fade() {
	mut c := Changes{}
	c.note([]u8{}, [u8(1), 2, 3], 100, true)
	// the first frame changed nothing
	for i in 0 .. 3 {
		assert c.weight(i, 100) == 0
	}
	c.note([u8(1), 2, 3], [u8(1), 9, 3, 4], 200, false)
	assert c.weight(0, 200) == 0
	assert c.weight(1, 200) == 1
	assert c.weight(2, 200) == 0
	// a byte the frame before did not have changed
	assert c.weight(3, 200) == 1
	// a later frame that does not touch byte 1 keeps its change time
	c.note([u8(1), 9, 3, 4], [u8(1), 9, 3, 4], 700, false)
	assert c.weight(1, 700) == 0.5
	assert c.weight(1, 1200) == 0
	// a new measurement forgets
	c.note([u8(1), 9, 3, 4], [u8(5), 5, 5, 5], 800, true)
	assert c.weight(1, 800) == 0
	assert c.weight(0, 800) == 0
}

fn test_changes_stop_at_the_width() {
	mut c := Changes{}
	prev := []u8{len: width + 8}
	cur := []u8{len: width + 8, init: 1}
	c.note(prev, cur, 10, false)
	assert c.weight(width - 1, 10) == 1
	assert c.weight(width, 10) == 0
	assert c.weight(-1, 10) == 0
}

fn test_wash_tints_ours_only() {
	assert wash(.bus) == none
	t := wash(.tester)?
	s := wash(.sim)?
	// the same hue, the tester's stronger
	assert t & 0xffffff == s & 0xffffff
	assert t >> 24 > s >> 24
}

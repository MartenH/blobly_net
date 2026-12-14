module project

fn test_a_color_is_hash_and_six_hex_digits() {
	assert parse_color('#E69F00', 'x')! == u32(0xE69F00)
	assert parse_color('#56b4e9', 'x')! == u32(0x56B4E9)
	for bad in ['E69F00', '#E69F0', '#E69F000', '#GG0000', 'orange', ''] {
		if _ := parse_color(bad, 'bus A') {
			assert false, bad
		} else {
			assert err.msg().starts_with('bus A: color:')
		}
	}
}

fn test_a_row_color_is_written_and_read_back() {
	mut p := Project{
		name:     'c'
		channels: [
			Channel{
				name:    'CAN1'
				adapter: 'inproc'
				address: 'CAN1'
				iface:   'inproc:CAN1'
				color:   0xD55E00
			},
			lin_row('L', '', 'inproc:L', 0, '', 'monitor', [], '', true),
		]
	}
	p.channels[1].color = 0x009E73
	y := p.to_yaml()
	assert y.contains('color: "#D55E00"')
	assert version_for(p) == 18
	q := parse(y)!
	assert q.channels[0].color? == u32(0xD55E00)
	assert q.channels[1].color? == u32(0x009E73)
	p.channels[0].color = none
	p.channels[1].color = none
	assert !p.to_yaml().contains('color:')
	assert version_for(p) < 18
}

fn test_a_row_color_that_is_not_one_is_refused() {
	y := 'project: { name: c, version: 18 }\nbuses:\n  - name: CAN1\n    adapter: inproc\n    address: CAN1\n    color: blue\n'
	if _ := parse(y) {
		assert false
	} else {
		assert err.msg().contains('color: "blue" is not #RRGGBB')
	}
}

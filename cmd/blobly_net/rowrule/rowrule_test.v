module rowrule

// two rows with one name, and a third row
const names = ['CAN1', 'CAN1', 'CAN2']

fn test_twin_rows_tick_their_nodes_apart() {
	assert sim_key(0, 'CAN1', 'vcan0', 'ECU') != sim_key(1, 'CAN1', 'vcan0', 'ECU')
	// the parts cannot spell each other's keys
	assert sim_key(0, 'a|b', 'c', 'd') != sim_key(0, 'a', 'b|c', 'd')
	assert sim_key(0, 'a', 'b:c', 'd') != sim_key(0, 'a', 'b', 'c|d')
	assert sim_key(1, 'x', 'y', 'z') != sim_key(11, 'x', 'y', 'z')
}

fn test_a_log_line_numbers_a_row_only_when_its_name_is_shared() {
	assert label(names, 0) == 'CAN1 (row 1)'
	assert label(names, 1) == 'CAN1 (row 2)'
	assert label(names, 2) == 'CAN2'
	assert label(names, 3) == ''
	// a row literally named like another's label: no two labels are one string
	lit := ['ECU', 'ECU', 'ECU (row 1)']
	assert label(lit, 0) == 'ECU (row 1) (row 1)'
	assert label(lit, 1) == 'ECU (row 2)'
	assert label(lit, 2) == 'ECU (row 1)'
}

fn test_a_chip_agrees_with_the_resolved_row() {
	// resolved to row 1: row 1's chip alone, though row 0 has its name and wire
	assert !chip_lit(0, 'vcan0', 1, 'vcan0')
	assert chip_lit(1, 'vcan0', 1, 'vcan0')
	assert !chip_lit(2, 'vcan1', 1, 'vcan0')
	// resolved to no row (`bus: CAN1` names both): both rows on the wire, nobody else
	assert chip_lit(0, 'vcan0', -1, 'vcan0')
	assert chip_lit(1, 'vcan0', -1, 'vcan0')
	assert !chip_lit(2, 'vcan1', -1, 'vcan0')
	// resolved to nothing at all: no chip
	assert !chip_lit(0, 'vcan0', -1, '')
}

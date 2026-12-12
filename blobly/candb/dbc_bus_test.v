module candb

const bus_dbc = 'BU_: A B
BO_ 256 M: 2 A
 SG_ X : 0|8@1+ (1,0) [0|255] "" B
BA_DEF_  "Baudrate" INT 0 1000000;
BA_DEF_  "BaudrateCANFD" INT 0 16000000;
BA_DEF_  "BusType" STRING ;
BA_DEF_DEF_  "Baudrate" 500000;
BA_DEF_DEF_  "BaudrateCANFD" 2000000;
BA_DEF_DEF_  "BusType" "CAN";
BA_ "Baudrate" 250000;
BA_ "BusType" "CAN FD";
'

// The bus's rates and type are the file's own records, else the attributes' defaults.
fn test_the_bus_attributes_are_read() {
	db := parse_dbc(bus_dbc)!
	assert db.bus.baudrate == 250000
	assert db.bus.fd_baudrate == 2000000, 'the default, where the file states none'
	assert db.bus.bus_type == 'CAN FD'
	assert db.bus.fd()
	assert db.read_notes == [] && db.unread == []
	// a file with none of them states nothing
	plain := parse_dbc('BU_: A\nBO_ 256 M: 2 A\n')!
	assert plain.bus == DbcBus{}
	assert !plain.bus.fd()
	classic := parse_dbc(bus_dbc.replace('BA_ "BusType" "CAN FD";', ''))!
	assert classic.bus.bus_type == 'CAN' && !classic.bus.fd()
}

// A rate that is not a number is said and not read; a record of the name at another scope is
// not the bus's.
fn test_a_rate_that_is_not_one_is_said() {
	db := parse_dbc(bus_dbc.replace('BA_ "Baudrate" 250000;', 'BA_ "Baudrate" fast;') +
		'BA_ "Baudrate" BU_ A 125000;\n')!
	assert db.bus.baudrate == 0
	assert db.read_notes == ['Baudrate fast is not a rate in bit/s; not read, and a Save drops it']
	assert db.unread == ['attribute "Baudrate" × 1']
	// an attribute of the name defined for nodes: its default is a node's, not the bus's
	node := parse_dbc('BU_: A\nBO_ 256 M: 2 A\nBA_DEF_ BU_ "Baudrate" INT 0 1000000;\nBA_DEF_DEF_ "Baudrate" 125000;\n')!
	assert node.bus.baudrate == 0
}

// A Save writes what was read, and its output reads back the same with nothing unread.
fn test_the_bus_attributes_survive_a_save() {
	db := parse_dbc(bus_dbc)!
	text := db.to_dbc()
	assert text.contains('BA_ "Baudrate" 250000;')
	assert text.contains('BA_ "BaudrateCANFD" 2000000;')
	assert text.contains('BA_ "BusType" "CAN FD";')
	back := parse_dbc(text)!
	assert back.bus == db.bus
	assert back.read_notes == [] && back.unread == []
	// a file stating none gets none written
	assert !parse_dbc('BU_: A\nBO_ 256 M: 2 A\n')!.to_dbc().contains('Baudrate')
}

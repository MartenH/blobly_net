module candb

const payload_dbc = 'BU_: A
BO_ 256 M: 4 A
 SG_ Mux M : 0|4@1+ (1,0) [0|15] "" A
 SG_ X m1 : 8|8@1+ (0.5,-10) [0|0] "deg" A
 SG_ Y m2 : 8|8@1- (1,0) [0|0] "" A
'

// X spelled Motorola: within one byte the same bits
const layout_same_byte = payload_dbc.replace('8|8@1+ (0.5', '15|8@0+ (0.5')

fn key_of_m(text string) !string {
	return parse_dbc(text)!.message_named('M') or { return error('no M') }.payload_key()
}

fn test_a_payload_key_moves_with_what_reads_the_payload_and_nothing_else() {
	was := key_of_m(payload_dbc)!
	// written to files: pinned, so no build reads another's as a changed database
	assert was == '9d216f0a03ecc7aa'
	for old, new in {
		'BO_ 256':    'BO_ 257'
		'M: 4':       'M: 5'
		'8|8@1+':     '16|8@1+'
		'0|4@1+':     '0|3@1+'
		'8|8@1-':     '11|8@0-'
		'8|8@1- ':    '8|8@1+ '
		'(0.5,-10)':  '(0.25,-10)'
		'(0.5,-10) ': '(0.5,-20) '
		'Y m2':       'Y m3'
		'Mux M':      'Mux'
		'SG_ X':      'SG_ Z'
	} {
		assert payload_dbc.contains(old), old
		assert key_of_m(payload_dbc.replace(old, new))! != was, '${old} -> ${new}'
	}
	for same in [
		payload_dbc.replace('"deg"', '"rad"').replace('[0|15]', '[0|9]'),
		payload_dbc + 'CM_ BO_ 256 "new words";\nVAL_ 256 Mux 1 "One" ;\n',
		payload_dbc + 'BO_ 300 Other: 8 A\n',
		layout_same_byte,
		'BU_: A\nBO_ 256 M: 4 A\n' + payload_dbc.split_into_lines()[2..].reverse().join('\n') + '\n',
	] {
		assert key_of_m(same)! == was, same
	}
}

fn test_a_j1939_message_is_its_group_whatever_its_priority() {
	m := Message{
		name:  'Faults'
		id:    0x18FECA00
		ext:   true
		dlc:   8
		j1939: true
	}
	hurried := Message{
		...m
		id: 0x0CFECA00
	}
	assert hurried.payload_key() == m.payload_key()
	assert Message{
		...m
		id: 0x18FECA01
	}.payload_key() != m.payload_key()
	// a 29-bit id the file does not declare J1939 is an id like any other
	assert Message{
		...m
		j1939: false
	}.payload_key() != Message{
		...hurried
		j1939: false
	}.payload_key()
}

fn test_a_message_can_tp_begins_to_carry_is_read_otherwise() {
	m := parse_dbc(payload_dbc)!.message_named('M')?
	carried := Message{
		...m
		tp: CanTp{
			carried: true
			fc_id:   0x300
		}
	}
	assert carried.payload_key() != m.payload_key()
}

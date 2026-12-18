module candb

import os

fn tp_demo() Database {
	return parse_dbc(os.read_file(os.join_path(@VMODROOT, 'dbc', 'cantp_demo.dbc')) or { panic(err) }) or {
		panic(err)
	}
}

fn tp_msg(db Database, name string) Message {
	for m in db.messages {
		if m.name == name {
			return m
		}
	}
	panic('no message ${name}')
}

// a message stating CanTpFcFrameId is carried, and the message it names answers it
fn test_a_carried_message_and_the_frame_that_answers_it() {
	db := tp_demo()
	assert db.read_notes == []
	st := tp_msg(db, 'Body_Status')
	assert st.tp.carried && st.tp.fc_id == 0x211 && !st.tp.fc_ext && !st.tp.answers
	fc := tp_msg(db, 'Body_Status_FC')
	assert fc.tp.answers && fc.tp.data_id == 0x210 && !fc.tp.data_ext && !fc.tp.carried
	assert !tp_msg(db, 'Body_Tick').tp.carried && !tp_msg(db, 'Body_Tick').tp.answers
	// a Flow Control id the file defines no message for: carried all the same
	short := tp_msg(db, 'Dash_Short')
	assert short.tp.carried && short.tp.fc_id == 0x241
}

// a message's own block size and STmin, else the file's default
fn test_block_size_and_stmin() {
	db := tp_demo()
	assert tp_msg(db, 'Ecu_Request_FC').tp.bs == 2 && tp_msg(db, 'Ecu_Request_FC').tp.stmin == 5
	assert tp_msg(db, 'Dash_Info_FC').tp.bs == 0 && tp_msg(db, 'Dash_Info_FC').tp.stmin == 2
	text := os.read_file(os.join_path(@VMODROOT, 'dbc', 'cantp_demo.dbc')) or { panic(err) }
	with := parse_dbc(text.replace('BA_DEF_DEF_ "CanTpBs" 0;', 'BA_DEF_DEF_ "CanTpBs" 255;')) or {
		panic(err)
	}
	assert tp_msg(with, 'Body_Status_FC').tp.bs == 255
	assert tp_msg(with, 'Body_Status').tp.bs == 255
	assert tp_msg(with, 'Ecu_Request_FC').tp.bs == 2
	assert tp_msg(with, 'Body_Tick').tp.bs == 255
}

// an extended Flow Control id is the DBC's raw id with bit 31; the default that is no id states
// nothing and is not said; any other number that is no id is said
fn test_flow_control_ids() {
	base := 'BU_: A B\nBO_ 2566844416 Long: 16 A\n SG_ S : 0|8@1+ (1,0) [0|255] "" B\nBO_ 2566844417 Long_FC: 8 B\n SG_ T : 0|8@1+ (1,0) [0|255] "" A\nBA_DEF_ BO_ "CanTpFcFrameId" HEX 0 2147483647;\nBA_DEF_DEF_ "CanTpFcFrameId" 2147483647;\n'
	db := parse_dbc(base + 'BA_ "CanTpFcFrameId" BO_ 2566844416 2566844417;\n') or { panic(err) }
	assert db.read_notes == []
	assert db.messages[0].tp.carried && db.messages[0].tp.fc_ext
	assert db.messages[0].tp.fc_id == 0x18FEF001
	assert db.messages[1].tp.answers && db.messages[1].tp.data_ext
	none_stated := parse_dbc(base + 'BA_ "CanTpFcFrameId" BO_ 2566844416 2147483647;\n') or {
		panic(err)
	}
	assert none_stated.read_notes == [] && !none_stated.messages[0].tp.carried
	bad := parse_dbc(base + 'BA_ "CanTpFcFrameId" BO_ 2566844416 4096;\n') or { panic(err) }
	assert bad.read_notes.len == 1 && bad.read_notes[0].contains('is not a CAN id')
	assert !bad.messages[0].tp.carried
	wide := parse_dbc(base + 'BA_ "CanTpFcFrameId" BO_ 2566844416 2566844417;\nBA_DEF_ BO_ "CanTpBs" INT 0 255;\nBA_ "CanTpBs" BO_ 2566844417 256;\n') or {
		panic(err)
	}
	assert wide.read_notes.len == 1 && wide.read_notes[0].contains('CanTpBs 256')
}

// two messages naming one Flow Control frame: it answers the first, and the second is said
fn test_one_flow_control_frame_named_twice() {
	text := 'BU_: A B\nBO_ 256 One: 16 A\nBO_ 257 Two: 16 A\nBO_ 258 Shared_FC: 8 B\nBA_DEF_ BO_ "CanTpFcFrameId" HEX 0 2147483647;\nBA_ "CanTpFcFrameId" BO_ 256 258;\nBA_ "CanTpFcFrameId" BO_ 257 258;\nBA_ "CanTpFcFrameId" BO_ 258 258;\n'
	db := parse_dbc(text) or { panic(err) }
	assert tp_msg(db, 'Shared_FC').tp.data_id == 0x100
	assert tp_msg(db, 'Two').tp.carried
	assert db.read_notes.len == 2
	assert db.read_notes[0].contains('Two') && db.read_notes[0].contains('Shared_FC')
	assert db.read_notes[1].contains('names the message itself')
}

// what the writer emits reads back as the same statements, with nothing unread
fn test_written_back() {
	db := tp_demo()
	again := parse_dbc(db.to_dbc()) or { panic(err) }
	// the declared range holds a 29-bit id as a DBC writes one, bit 31 set
	assert db.to_dbc().contains('BA_DEF_ BO_ "CanTpFcFrameId" HEX 0 4294967295;')
	assert again.read_notes == []
	assert again.unread == []
	for m in db.messages {
		assert tp_msg(again, m.name).tp == m.tp, m.name
	}
	// the file's default stays the default: no record for a message that has it
	text := os.read_file(os.join_path(@VMODROOT, 'dbc', 'cantp_demo.dbc')) or { panic(err) }
	with := parse_dbc(text.replace('BA_DEF_DEF_ "CanTpBs" 0;', 'BA_DEF_DEF_ "CanTpBs" 255;')) or {
		panic(err)
	}
	assert with.tp.bs == 255 && tp_msg(with, 'Body_Tick').tp.bs == 255
	assert with.to_dbc().contains('BA_DEF_DEF_ "CanTpBs" 255;')
	assert with.to_dbc().contains('BA_ "CanTpBs" BO_ 545 2;')
	assert !with.to_dbc().contains('BA_ "CanTpBs" BO_ 256 ')
	back := parse_dbc(with.to_dbc()) or { panic(err) }
	assert back.tp == with.tp
	for m in with.messages {
		assert tp_msg(back, m.name).tp == m.tp, m.name
	}
}

// A carried message and its Flow Control frame in two files of one bus are linked where the
// files are merged; and a default that is a CAN id is said, not read.
fn test_linked_across_merged_files() {
	data := parse_dbc('BU_: A\nBO_ 256 Long: 16 A\nBA_DEF_ BO_ "CanTpFcFrameId" HEX 0 4294967295;\nBA_ "CanTpFcFrameId" BO_ 256 257;\n') or {
		panic(err)
	}
	flow := parse_dbc('BU_: B\nBO_ 257 Long_FC: 8 B\nBA_DEF_ BO_ "CanTpBs" INT 0 255;\nBA_DEF_ BO_ "CanTpSTmin" INT 0 255;\nBA_DEF_DEF_ "CanTpBs" 2;\nBA_DEF_DEF_ "CanTpSTmin" 5;\n') or {
		panic(err)
	}
	assert !tp_msg(flow, 'Long_FC').tp.answers
	both := merge_dbs([data, flow])
	fc := tp_msg(both, 'Long_FC')
	assert fc.tp.answers && fc.tp.data_id == 256 && fc.tp.flow_only()
	// with the block size and STmin its own file gives it
	assert fc.tp.bs == 2 && fc.tp.stmin == 5
	odd := parse_dbc('BU_: A\nBO_ 256 Long: 16 A\nBA_DEF_ BO_ "CanTpFcFrameId" HEX 0 4294967295;\nBA_DEF_DEF_ "CanTpFcFrameId" 513;\n') or {
		panic(err)
	}
	assert !tp_msg(odd, 'Long').tp.carried
	assert odd.read_notes == [
		'BA_DEF_DEF_ CanTpFcFrameId 513 is a CAN id: one Flow Control frame for every message that states none is not read',
	]
}

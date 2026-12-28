module candb

import os

fn diag_of(db Database, name string) DiagMsg {
	for m in db.messages {
		if m.name == name {
			return m.diag
		}
	}
	panic('no message ${name}')
}

// Vector's attributes by index and by choice; a DiagConnection only where a message has its own
fn test_diagnostic_messages_are_read_and_written_back() {
	path := os.join_path(@VMODROOT, 'dbc', 'diag_demo.dbc')
	db := load_dbc_file(path)!
	assert db.read_notes == [] && db.unread.len == 0
	check := fn (db Database) {
		assert diag_of(db, 'Gateway_Door_Req') == DiagMsg{.request, 3}
		assert diag_of(db, 'Door_Gateway_Resp') == DiagMsg{.response, 3}
		assert diag_of(db, 'Gateway_Seat_Req') == DiagMsg{.request, -1}
		assert diag_of(db, 'Seat_Gateway_Resp') == DiagMsg{.response, -1}
		assert diag_of(db, 'Gateway_All_Req') == DiagMsg{.functional, -1}
		assert diag_of(db, 'Door_State') == DiagMsg{}
	}
	check(db)
	text := db.to_dbc()
	back := parse_dbc(text)!
	assert back.read_notes == [] && back.unread.len == 0
	check(back)
	assert back.to_dbc() == text
	// nothing declared where no message is diagnostics
	assert !parse_dbc('BU_: A\nBO_ 1 M: 8 A\n')!.to_dbc().contains('Diag')
}

// a default of Yes holds for every message that states nothing else
fn test_the_default_counts() {
	db := parse_dbc('BU_: A\nBO_ 1 M: 8 A\nBO_ 2 N: 8 A\nBA_DEF_ BO_ "DiagRequest" ENUM "No","Yes";\nBA_DEF_DEF_ "DiagRequest" "Yes";\nBA_ "DiagRequest" BO_ 2 0;\n')!
	assert diag_of(db, 'M').kind == .request && diag_of(db, 'N').kind == .none_
}

fn test_what_cannot_be_read_is_said() {
	base := 'BU_: A\nBO_ 1 M: 8 A\nBA_DEF_ BO_ "DiagRequest" ENUM "No","Yes";\nBA_DEF_ BO_ "DiagResponse" ENUM "No","Yes";\n'
	both := parse_dbc(base + 'BA_ "DiagRequest" BO_ 1 1;\nBA_ "DiagResponse" BO_ 1 1;\n')!
	assert diag_of(both, 'M').kind == .none_
	assert both.read_notes == ['M: DiagRequest and DiagResponse both say yes; read as neither']
	odd := parse_dbc(base + 'BA_ "DiagRequest" BO_ 1 7;\nBA_ "DiagConnection" BO_ 1 -2;\n')!
	assert diag_of(odd, 'M') == DiagMsg{}
	assert odd.read_notes.len == 2
}

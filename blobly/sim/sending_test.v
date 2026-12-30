module sim

import blobly.candb
import blobly.nm
import blobly.project

const sending_dbc = 'BU_: Body
BO_ 256 Door: 1 Body
 SG_ Level : 0|8@1+ (1,0) [0|255] "" X
BO_ 257 Event: 1 Body
 SG_ Value : 0|8@1+ (1,0) [0|255] "" X
BO_ 258 Quiet: 1 Body
 SG_ Q : 0|8@1+ (1,0) [0|255] "" X
BO_ 259 Late: 1 Body
 SG_ L : 0|8@1+ (1,0) [0|255] "" X
BA_DEF_ BO_ "GenMsgSendType" ENUM "cyclic","spontaneous","cyclicAndSpontaneous","NoMsgSendType";
BA_DEF_DEF_ "GenMsgCycleTime" 100;
BA_DEF_DEF_ "GenMsgSendType" "cyclic";
BA_ "GenMsgSendType" BO_ 257 1;
BA_ "GenMsgSendType" BO_ 258 3;
'

fn rows_by_name(rows []MessageRow) map[string]MessageRow {
	mut out := map[string]MessageRow{}
	for r in rows {
		out[r.name] = r
	}
	return out
}

fn test_a_row_says_what_sends_its_message() {
	db := candb.parse_dbc(sending_dbc)!
	rows := message_rows(db, project.NodeCfg{ name: 'Body' }, [])
	assert rows.map(it.name) == ['Door', 'Event', 'Quiet', 'Late']
	r := rows_by_name(rows)
	assert r['Door'].sending.on_its_own
	assert !r['Door'].sending.waits()
	assert r['Door'].sending.note() == ''
	assert r['Door'].sending.why() == ''
	// an event message: not on its own, and not never
	assert r['Event'].sending.waits()
	assert !r['Event'].sending.never()
	assert r['Event'].sending.note() == 'only on change'
	assert r['Quiet'].sending.never()
	assert r['Quiet'].sending.note() == 'never sent'
	// the rows waiting are the ones the node's note counts
	assert unsent_note(from_project(db, project.NodeCfg{ name: 'Body' })).contains('(Event, Quiet)')
	assert rows.filter(it.sending.waits()).map(it.name) == ['Event', 'Quiet']
}

fn test_a_generator_or_a_response_rule_makes_a_message_sent() {
	db := candb.parse_dbc(sending_dbc)!
	r := rows_by_name(message_rows(db, project.NodeCfg{
		name:      'Body'
		signals:   [project.GenCfg{
			signal: 'Value'
			typ:    'sine'
		}]
		responses: [project.ResponseCfg{
			request:  0x700
			response: 258
		}]
	}, []))
	assert r['Event'].sending.on_its_own
	assert r['Quiet'].sending.on_its_own
}

fn test_a_message_the_diagnostic_server_sends_is_not_the_simulations() {
	db := candb.parse_dbc(sending_dbc)!
	r := rows_by_name(message_rows(db, project.NodeCfg{
		name: 'Body'
		uds:  project.UdsCfg{
			rx: 0x700
			tx: 258
		}
	}, []))
	assert r['Quiet'].sending.served
	assert !r['Quiet'].sending.waits()
	assert !r['Quiet'].sending.never()
	assert r['Quiet'].sending.note() == 'diagnostic answer'
	assert r['Quiet'].fault_kinds() == []
	assert !r['Door'].sending.served
}

fn test_a_j1939_message_with_no_cycle_waits_for_a_request() {
	s := Sending{
		on_change:  true
		on_request: true
	}
	assert s.note() == 'only on change or on request'
	assert s.why().contains('Request')
	db := candb.parse_dbc('BU_: Ecu
BO_ 2566844672 Vin: 8 Ecu
 SG_ V : 0|8@1+ (1,0) [0|255] "" X
BA_DEF_ BO_ "VFrameFormat" ENUM "StandardCAN","ExtendedCAN","reserved","J1939PG";
BA_ "VFrameFormat" BO_ 2566844672 3;
')!
	r := message_rows(db, project.NodeCfg{ name: 'Ecu' }, [])
	assert r.len == 1
	assert r[0].sending.note() == 'only on request'
	assert !r[0].sending.never()
}

fn test_the_frame_a_node_announces_on_is_sent_and_takes_no_fault_but_the_tick() {
	db := candb.parse_dbc(sending_dbc)!
	ann := nm.Announce{
		node:     'Body'
		id:       258
		cycle_ms: 100
	}
	r := rows_by_name(message_rows(db, project.NodeCfg{ name: 'Body' }, [ann]))
	assert r['Quiet'].sending.on_its_own
	assert r['Quiet'].fault_kinds() == []
}

// the tick is the drop, so the menu does not offer it a second time
fn test_the_fault_menu_leaves_out_the_drop() {
	db := candb.parse_dbc('BU_: Body\nBO_ 256 M: 2 Body\n SG_ Lim : 0|8@1+ (1,0) [0|100] "" X\n SG_ Crc : 8|8@1+ (1,0) [0|255] "" X\n')!
	r := message_rows(db, project.NodeCfg{
		name:    'Body'
		protect: [project.ProtectCfg{
			message: 'M'
			crc:     'Crc'
			profile: 'sum8'
		}]
	}, [])
	assert r[0].offer.kinds == [FaultKind.none_, .drop, .bad_crc, .out_of_range]
	assert r[0].fault_kinds() == [FaultKind.bad_crc, .out_of_range]
}

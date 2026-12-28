module sim

import os
import blobly.candb
import blobly.project

fn door() project.NodeCfg {
	return project.NodeCfg{
		name: 'Door'
		uds:  project.UdsCfg{
			rx: 0x730
			tx: 0x738
		}
	}
}

fn diag_db() candb.Database {
	return candb.load_dbc_file(os.join_path(@VMODROOT, 'dbc', 'diag_demo.dbc')) or { panic(err) }
}

// The message a node's diagnostic server answers on is the server's to send: the engine has none
// of it, whatever cycle the database gives, and nothing is said of its never being sent.
fn test_a_server_s_answer_is_not_the_engine_s_to_send() {
	db := diag_db()
	assert from_project(db, door()).messages.map(it.msg.name) == ['Door_State']
	assert validate_cfg(db, door()) == []
	assert from_project(db, project.NodeCfg{ name: 'Door' }).messages.map(it.msg.name) == [
		'Door_State',
		'Door_Gateway_Resp',
	]
	// a malformed block is no server at all, and leaves the message with the engine
	broken := project.NodeCfg{
		name: 'Door'
		uds:  project.UdsCfg{
			rx: 0x738
			tx: 0x738
		}
	}
	assert from_project(db, broken).messages.len == 2
}

// so neither a fault nor a value set on it would reach the wire
fn test_a_server_s_answer_takes_no_fault_and_no_value() {
	db := diag_db()
	t := FaultTarget{
		channel: 'cabin'
		iface:   'inproc:served'
		nodes:   [door()]
		db:      db
	}
	t.arm('Door', 'Door_Gateway_Resp', 'drop', 0, '') or {
		assert err.msg().contains('diagnostic server of "Door"')
		t.set_signal('Door', 'Door_Gateway_Resp', 'Door_Gateway_Data', 1) or {
			assert err.msg().contains('diagnostic server of "Door"')
			t.arm('Door', 'Door_State', 'drop', 0, '')!
			clear_all()
			return
		}
	}
	assert false, 'not refused'
}

// Its frames are in the format the database states for the message, where the frame length allows.
fn test_answers_go_out_in_the_format_the_database_states() {
	row := project.Channel{
		adapter: 'virtual'
		address: 'served'
		fd:      true
	}
	mut db := diag_db()
	i := db.message_index(0x738, false) or { panic('no message') }
	mut node := uds_nodes([door()])[0]
	s, _ := node.isotp_settings(row, db)
	assert s.format == .wire
	db.messages[i].format = .classic
	classic, _ := node.isotp_settings(row, db)
	assert classic.format == .classic
	node = UdsNode{
		...node
		tx_dl: 64
	}
	long, _ := node.isotp_settings(row, db)
	assert long.format == .wire && long.tx_dl == 64
	db.messages[i].format = .fd
	fd, _ := node.isotp_settings(row, db)
	assert fd.format == .fd && fd.tx_dl == 64
	// a classic row answers in classic frames all the same, and says why where that is not asked
	short, why := node.isotp_settings(project.Channel{ ...row, fd: false }, db)
	assert short.format == .wire && short.tx_dl == 8 && why.contains('classic row')
}

// Long requests are read at the block size and STmin the database gives the node's Flow Control.
fn test_requests_are_read_as_the_database_s_flow_control_says() {
	row := project.Channel{
		adapter: 'virtual'
		address: 'served'
	}
	mut db := diag_db()
	i := db.message_index(0x738, false) or { panic('no message') }
	node := uds_nodes([door()])[0]
	db.messages[i].tp = candb.CanTp{
		answers: true
		data_id: 0x730
		bs:      4
		stmin:   0xF3
	}
	s, _ := node.isotp_settings(row, db)
	assert s.block_size == 4 && s.stmin == 0xF3
	// also where the row cannot carry the frames the node asks for
	long := UdsNode{
		...node
		tx_dl: 64
	}
	short, why := long.isotp_settings(row, db)
	assert why != '' && short.block_size == 4 && short.stmin == 0xF3
	// the Flow Control of another message is not the server's
	db.messages[i].tp.data_id = 0x731
	other, _ := node.isotp_settings(row, db)
	assert other.block_size == 0 && other.stmin == 0
}

// A frame that is another message's Flow Control is still the simulation's to answer with.
fn test_another_message_s_flow_control_stays_the_engine_s() {
	mut db := diag_db()
	i := db.message_index(0x738, false) or { panic('no message') }
	db.messages[i].tp = candb.CanTp{
		answers: true
		data_id: 0x735
	}
	assert !served_message(door(), db.messages[i])
	db.messages[i].tp.data_id = 0x730
	assert served_message(door(), db.messages[i])
}

// What the configuration asks of the server's message is not done, and said.
fn test_a_generator_on_a_server_s_answer_is_said() {
	cfg := project.NodeCfg{
		...door()
		signals: [project.GenCfg{
			signal: 'Door_Gateway_Data'
			typ:    'counter'
		}]
		protect: [project.ProtectCfg{
			message: 'Door_Gateway_Resp'
		}]
	}
	warns := validate_cfg(diag_db(), cfg).filter(it.contains('answers on (uds: tx)'))
	assert warns.len == 1, validate_cfg(diag_db(), cfg).str()
	assert warns[0].contains('the generator of Door_Gateway_Data, its protect: entry'), warns[0]
}

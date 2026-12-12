// The ECU under test, named once for the whole project (`project: under_test: [...]`, v15): every
// other node a CAN row's databases give a message to send is simulated on that row, with nothing
// listed per row. What a row adds this way is its `rest`, which `all_nodes` merges after the row's
// own `nodes:` and `simulate:`.
//
// A row's `rest` needs its databases, which reading a project file does not open, so it is set by
// whoever loads them (the headless run, the GUI's rebuild, sim_startup_check) through
// `derive_rest`. Nothing here opens a file.
module project

import blobly.candb
import blobly.transport

// db_senders lists the nodes that send a message of `db`, in the order its messages first name
// them.
pub fn db_senders(db candb.Database) []string {
	mut out := []string{}
	for m in db.messages {
		for s in m.senders() {
			if s !in out {
				out << s
			}
		}
	}
	return out
}

// rest_nodes is the rest bus of `db` for a project whose ECUs under test are `under_test`: every
// node that sends a message of it but those. None where no ECU is under test.
pub fn rest_nodes(db candb.Database, under_test []string) []string {
	if under_test.len == 0 {
		return []
	}
	return db_senders(db).filter(it !in under_test)
}

// derives_rest is whether row `i` takes the project's rest bus: a CAN row with databases, the
// first such on its wire in project order — enabled or not, as a row's own `simulate:` is its
// own — so two rows reading one wire do not each simulate it.
pub fn (p Project) derives_rest(i int) bool {
	if p.under_test.len == 0 || i < 0 || i >= p.channels.len {
		return false
	}
	row := p.channels[i]
	if row.kind() != .can || row.databases.len == 0 {
		return false
	}
	wire := transport.destination_key_for(row.adapter, row.iface)
	for j in 0 .. i {
		other := p.channels[j]
		if other.kind() == .can && other.databases.len > 0
			&& transport.destination_key_for(other.adapter, other.iface) == wire {
			return false
		}
	}
	return true
}

// derive_rest sets row `i`'s rest bus from `db`, the row's databases merged: `rest_nodes` where
// the row takes the project's rest bus (derives_rest), none otherwise.
pub fn (mut p Project) derive_rest(i int, db candb.Database) {
	if i < 0 || i >= p.channels.len {
		return
	}
	p.channels[i].rest = if p.derives_rest(i) { rest_nodes(db, p.under_test) } else { []string{} }
}

// under_test_conflicts names each ECU under test a row simulates all the same, by its own
// `simulate:` or `nodes:`: the row's word stands, and the ECU would talk beside its simulation.
fn under_test_conflicts(p Project) []string {
	mut out := []string{}
	for ch in p.channels {
		if !ch.kind().simulates() {
			continue
		}
		mut named := ch.simulate.clone()
		named << ch.nodes.map(it.name)
		for n in p.under_test {
			if n in named {
				out << '${ch.name}: ${n} is under test (under_test:) and simulated by this row all the same'
			}
		}
	}
	return out
}

// under_test_unknown names each ECU under test that sends no message of any of `dbs`, the
// databases of the rows the project's rest bus is derived for: a name nothing is left out for.
pub fn under_test_unknown(under_test []string, dbs []candb.Database) []string {
	mut known := []string{}
	for db in dbs {
		known << db_senders(db)
	}
	mut out := []string{}
	for n in under_test {
		if n !in known {
			out << 'under_test: ${n} sends no message of any row\'s databases, so nothing is left out for it'
		}
	}
	return out
}

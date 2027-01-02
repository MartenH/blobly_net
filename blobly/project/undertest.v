// The ECU under test, named once for the whole project (`project: under_test: [...]`, v15): every
// other node a CAN row's databases give a message to send is simulated on that row, with nothing
// listed per row. What a row adds this way is its `rest`, which `all_nodes` merges after the row's
// own `nodes:`. A `simulate:` list is a wire's own word for its rest bus, and nothing is added to
// it.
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

// wire_rows is the enabled CAN rows on row `i`'s wire, itself included, by index.
fn (p Project) wire_rows(i int) []int {
	wire := transport.destination_key_for(p.channels[i].adapter, p.channels[i].iface)
	mut out := []int{}
	for j, other in p.channels {
		if other.enabled && other.kind() == .can
			&& transport.destination_key_for(other.adapter, other.iface) == wire {
			out << j
		}
	}
	return out
}

// live_on_wire is the nodes the enabled CAN rows of row `i`'s wire simulate, each once (one
// switched off is not): a replay
// onto that wire says where it replays their recorded frames too.
pub fn (p Project) live_on_wire(i int) []string {
	if i < 0 || i >= p.channels.len {
		return []
	}
	mut out := []string{}
	for j in p.wire_rows(i) {
		for n in p.channels[j].live_nodes() {
			if n.name !in out {
				out << n.name
			}
		}
	}
	return out
}

// derives_rest is whether row `i` takes the project's rest bus: an enabled CAN row with
// databases, the first such on its wire in project order, so two rows reading one wire do not
// each simulate it. A wire takes none where an enabled row of it only listens (`listen_only`),
// replays a recording onto it (`mode: replay`), or states a `simulate:` list: nothing may be sent
// there, the recording is its rest bus, or the list is.
pub fn (p Project) derives_rest(i int) bool {
	if p.under_test.len == 0 || i < 0 || i >= p.channels.len {
		return false
	}
	row := p.channels[i]
	if !row.enabled || row.kind() != .can || row.databases.len == 0 {
		return false
	}
	for j in p.wire_rows(i) {
		other := p.channels[j]
		if other.listen_only || other.mode == .replay || other.simulate.len > 0
			|| (j < i && other.databases.len > 0) {
			return false
		}
	}
	return true
}

// rest_only is whether `name` is simulated on the row by the project's `under_test:` alone: in
// its rest bus, and not configured by its `nodes:`.
pub fn (ch Channel) rest_only(name string) bool {
	return name in ch.rest && !ch.nodes.any(it.name == name)
}

// derive_rest sets row `i`'s rest bus from `db`, the row's databases merged: `rest_nodes` where
// the row takes the project's rest bus (derives_rest), less the nodes another row of its wire
// configures itself (`nodes:`), which that row simulates; none otherwise.
pub fn (mut p Project) derive_rest(i int, db candb.Database) {
	if i < 0 || i >= p.channels.len {
		return
	}
	if !p.derives_rest(i) {
		p.channels[i].rest = []
		return
	}
	mut theirs := []string{}
	for j in p.wire_rows(i) {
		if j != i {
			theirs << p.channels[j].nodes.map(it.name)
		}
	}
	p.channels[i].rest = rest_nodes(db, p.under_test).filter(it !in theirs)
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

// under_test_notes is what the project's `under_test:` leaves to say once `dbs`, the databases of
// the rows a rest bus is derived for, are known: each ECU under test that sends no message of any
// of them, a name nothing is left out for; and each simulated node that sends messages an ECU
// under test sends too (several transmitters, a DBC's BO_TX_BU_), which go out beside the ECU's
// own, since a node is left out and not a message.
pub fn under_test_notes(under_test []string, dbs []candb.Database) []string {
	mut known := []string{}
	mut pairs := []string{} // "<simulated node> <ECU under test>", in the order first met
	mut shared := map[string][]string{} // the messages of each pair
	for db in dbs {
		for m in db.messages {
			senders := m.senders()
			real := senders.filter(it in under_test)
			for s in senders {
				if s !in known {
					known << s
				}
				if real.len > 0 && s !in under_test {
					pair := '${s} ${real[0]}'
					if pair !in shared {
						pairs << pair
					}
					shared[pair] << m.name
				}
			}
		}
	}
	mut out := []string{}
	for n in under_test {
		if n !in known {
			out << 'under_test: ${n} sends no message of the databases a rest bus is derived from, so nothing is left out for it'
		}
	}
	for pair in pairs {
		node, ecu := pair.split_once(' ') or { continue }
		msgs := shared[pair]
		more := if msgs.len > 1 { ' and ${msgs.len - 1} more' } else { '' }
		out << 'under_test: ${node} is simulated and sends ${msgs[0]}${more}, which ${ecu} sends too: sent beside the ECU\'s own'
	}
	return out
}

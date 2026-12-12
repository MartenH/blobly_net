// What picked databases say about their bus before a rest bus is created from them: the rows of
// the GUI's New rest bus dialog.
module restbus

import blobly.candb
import blobly.project

// BusFacts is one bus as its databases describe it.
pub struct BusFacts {
pub:
	name     string               // what `create` names the bus unless the plan names it
	rates    project.ClusterRates // what it is opened at
	messages int
	// the nodes that may be the ECU under test: those that send, then the others named
	ecus []string
	// the databases as loaded, which a BusPlan carries so `create` does not read them again
	loaded []candb.Loaded
}

// bus_facts reads a bus's databases.
pub fn bus_facts(databases []string) !BusFacts {
	if databases.len == 0 {
		return error('a bus needs a database')
	}
	mut loaded := []candb.Loaded{}
	for ref in databases {
		loaded << candb.open_database(ref) or { return error('${ref}: ${err.msg()}') }
	}
	dbs := loaded.map(it.db)
	db := candb.merge_dbs(dbs)
	mut ecus := project.db_senders(db)
	for n in db.nodes {
		if n !in ecus {
			ecus << n
		}
	}
	return BusFacts{
		name:     stem(databases[0])
		rates:    project.database_rates(dbs)
		messages: db.messages.len
		ecus:     ecus
		loaded:   loaded
	}
}

// database_refs is the databases one picked file gives: itself, or for an ARXML describing
// several CAN clusters a reference per cluster (`file.arxml#Cluster`), each a bus.
pub fn database_refs(path string) ![]string {
	file, cluster := candb.split_database_ref(path)
	if cluster != '' || !candb.is_arxml_path(file) {
		return [path]
	}
	a, _ := candb.load_arxml_content(file)!
	if a.clusters.len <= 1 {
		return [path]
	}
	return a.clusters.map('${file}#${it.bus}')
}

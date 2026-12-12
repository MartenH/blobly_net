module restbus

import blobly.candb

fn source_of(name string, ids []u32) Source {
	return Source{name, candb.Database{
		messages: ids.map(candb.Message{
			id:   it
			name: 'M${it}'
		})
	}}
}

fn bus_of(name string, ids []u32) BusIds {
	mut b := BusIds{
		bus: name
	}
	for id in ids {
		b.ids[wire_key(id, false)] = true
	}
	return b
}

fn test_a_bus_is_read_through_the_database_defining_most_of_its_ids() {
	sources := [source_of('a.dbc', [u32(1), 2, 3, 4]), source_of('b.dbc', [u32(3), 4, 5, 6, 7])]
	got := match_buses([bus_of('can0', [u32(1), 2, 3, 9]), bus_of('can1', [u32(4), 5, 6, 7])],
		sources)
	assert got[0].database == 0 && got[0].defined == 3 && got[0].ids == 4 && got[0].why == ''
	assert got[1].database == 1 && got[1].defined == 4
}

fn test_no_database_is_guessed_between_two_or_from_a_few_ids() {
	sources := [source_of('a.dbc', [u32(1), 2, 3]), source_of('b.dbc', [u32(1), 2, 3, 8])]
	tied := match_buses([bus_of('can0', [u32(1), 2, 3])], sources)[0]
	assert tied.database == -1
	assert tied.why == 'a.dbc and b.dbc define equally many of its ids (3 of 3)'
	few := match_buses([bus_of('can0', [u32(8), 20, 21, 22, 23])], sources)[0]
	assert few.database == -1
	assert few.why == 'the nearest database, b.dbc, defines 1 of its 5 ids'
	none_ := match_buses([bus_of('can0', [u32(40)])], sources)[0]
	assert none_.database == -1 && none_.why == 'no database defines an id it carries'
	// an 11-bit id is not the 29-bit one of the same number
	mut ext := BusIds{
		bus: 'can0'
	}
	ext.ids[wire_key(1, true)] = true
	assert match_buses([ext], sources)[0].database == -1
}

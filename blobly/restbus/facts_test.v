module restbus

import os

const facts_repo = os.join_path(os.dir(@FILE), '..', '..')

fn test_a_bus_is_described_by_its_databases() {
	f := bus_facts([os.join_path(facts_repo, 'dbc', 'nm_attrs.dbc')])!
	assert f.name == 'nm_attrs'
	assert f.rates.bitrate == 500000 && f.rates.no_baudrate && !f.rates.fd
	assert f.messages == 5
	assert f.ecus == ['Door', 'Seat', 'Body']
	// a plan carrying what was loaded is created without reading the file again: the reference
	// may name nothing by then
	c := create(Plan{
		under_test: ['Body']
		buses:      [BusPlan{
			databases: ['gone.dbc']
			loaded:    f.loaded
		}]
	}, '')!
	assert c.notes.first() == 'gone on inproc:gone (500000): simulates Door, Seat; Body left out'
	if _ := bus_facts(['nowhere.dbc']) {
		assert false, 'no such file'
	}
}

fn test_a_picked_file_is_a_bus_or_one_per_cluster() {
	dbc := os.join_path(facts_repo, 'dbc', 'nm_attrs.dbc')
	assert database_refs(dbc)! == [dbc]
	one := os.join_path(facts_repo, 'dbc', 'example.arxml')
	assert database_refs(one)! == [one]
	// dbc/example.arxml with its Body cluster copied as Chassis at 250k
	src := os.read_file(one)!
	at := src.index('        <CAN-CLUSTER>') or { panic('no cluster') }
	end := (src.index('</CAN-CLUSTER>') or { panic('no cluster end') }) + '</CAN-CLUSTER>'.len
	copy := src[at..end].replace_once('<SHORT-NAME>Body</SHORT-NAME>', '<SHORT-NAME>Chassis</SHORT-NAME>').replace_once('<BAUDRATE>500000</BAUDRATE>',
		'<BAUDRATE>250000</BAUDRATE>')
	two := os.join_path(os.vtmp_dir(), 'restbus_facts_${os.getpid()}.arxml')
	os.write_file(two, src[..end] + '\n' + copy + src[end..])!
	defer {
		os.rm(two) or {}
	}
	refs := database_refs(two)!
	assert refs == ['${two}#Body', '${two}#Chassis']
	assert refs.map(bus_facts([it])!.name) == ['Body', 'Chassis']
	assert bus_facts([refs[1]])!.rates.bitrate == 250000
	assert database_refs(refs[0])! == [refs[0]]
}

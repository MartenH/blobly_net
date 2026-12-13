module player

import blobly.candb
import blobly.canlog
import blobly.transport

fn test_an_id_range_reads_and_spells_itself() {
	assert parse_id_range('0x7E0')! == IdRange{0x7E0, 0x7E0}
	assert parse_id_range(' 2016 ')! == IdRange{2016, 2016}
	assert parse_id_range('0x18da0000-0x18DAFFFF')! == IdRange{0x18DA0000, 0x18DAFFFF}
	assert parse_id_range('0x1FFFFFFF')! == IdRange{0x1FFFFFFF, 0x1FFFFFFF}
	assert IdRange{0x7E0, 0x7E0}.str() == '0x7E0'
	assert IdRange{0x18DA0000, 0x18DAFFFF}.str() == '0x18DA0000-0x18DAFFFF'
	for bad in ['', '0x', 'ECU', '0x7G0', '12a', '0x20000000', '0x7E8-0x7E0', '1-2-3', '0x7E0-',
		'00000000001'] {
		if r := parse_id_range(bad) {
			assert false, '`${bad}` read as ${r}'
		}
	}
}

fn entry(t f64, id u32, ext bool, data []u8) canlog.LogEntry {
	return canlog.LogEntry{
		t_s:   t
		iface: 'can0'
		frame: transport.CanFrame{
			id:       id
			extended: ext
			data:     data
		}
	}
}

fn remote(t f64, id u32) canlog.LogEntry {
	return canlog.LogEntry{
		t_s:   t
		iface: 'can0'
		frame: transport.CanFrame{
			id:  id
			rtr: true
		}
	}
}

fn sut_db() candb.Database {
	return candb.parse_dbc('BU_: SUT Other
BO_ 256 Status: 8 Other
 SG_ S : 0|8@1+ (1,0) [0|255] "" SUT
BO_ 512 Own: 8 SUT
 SG_ O : 0|8@1+ (1,0) [0|255] "" Other
') or { panic(err) }
}

// A withheld id is left out whoever sends it — a defined message too —, counted on its own and
// named; a remote frame stays a remote request.
fn test_withheld_ids_are_left_out_and_counted() {
	entries := [
		entry(0.00, 0x100, false, [u8(1), 0, 0, 0, 0, 0, 0, 0]),
		entry(0.01, 0x200, false, [u8(2), 0, 0, 0, 0, 0, 0, 0]),
		entry(0.02, 0x7E0, false, [u8(0x02), 0x10, 0x03, 0, 0, 0, 0, 0]),
		entry(0.03, 0x7E8, false, [u8(0x06), 0x50, 0x03, 0, 0x32, 0x01, 0xF4, 0]),
		entry(0.04, 0x18DAF110, true, [u8(0x02), 0x3E, 0x80, 0, 0, 0, 0, 0]),
		entry(0.05, 0x100, false, [u8(3), 0, 0, 0, 0, 0, 0, 0]),
		remote(0.06, 0x7E0),
	]
	plan := build_multi(entries, [
		BusSpec{
			src:      'can0'
			dst:      'inproc:rest'
			db:       sut_db()
			exclude:  ['SUT']
			withhold: [IdRange{0x7E0, 0x7E8}, IdRange{0x18DA0000, 0x18DAFFFF}, IdRange{0x100, 0x100}]
		},
	])
	r := plan.buses[0].report
	assert r.withheld_by_id == 5, '${r}'
	assert r.withheld_ids == ['0x100', '0x7E0', '0x7E8', '0x18DAF110']
	assert r.withheld_excluded == 1 && r.remote == 1
	assert r.kept == 0 && r.withheld() == 7
	assert plan.sel.len == 0
	assert r.withheld_note() == '5 withheld by id (0x100, 0x7E0, 0x7E8, 0x18DAF110)'
	// none listed, nothing withheld by id and nothing said of it
	free := build_multi(entries, [BusSpec{
		src: 'can0'
		dst: 'inproc:rest'
		db:  sut_db()
	}]).buses[0].report
	assert free.withheld_by_id == 0 && free.withheld_note() == '' && free.kept == 6
}

// The census counts each id's frames, so what a list would withhold follows the list as it is
// edited.
fn test_the_census_counts_what_a_list_would_withhold() {
	log := canlog.from_entries([
		entry(0.00, 0x100, false, [u8(1)]),
		entry(0.01, 0x100, false, [u8(2)]),
		entry(0.02, 0x7E0, false, [u8(0x02), 0x10, 0x03]),
		entry(0.03, 0x7E8, false, [u8(0x02), 0x50, 0x03]),
		remote(0.04, 0x7E0),
	])
	cn := census_sel(&log, log.all(), sut_db())
	assert withheld_in(cn.ids, [IdRange{0x7E0, 0x7EF}]) == 2
	assert withheld_in(cn.ids, [IdRange{0x100, 0x100}, IdRange{0x7E8, 0x7E8}]) == 3
	assert withheld_in(cn.ids, []) == 0
	// of them, the ones the database does not define
	assert withheld_in(cn.unknown_by, [IdRange{0x7E0, 0x7EF}]) == 2 && cn.unknown == 2
	assert withheld_in(cn.unknown_by, [IdRange{0x100, 0x100}]) == 0
	assert cn.unattributed_by.len == 0
}

// A node simulated on the destination wire whose recorded frames replay too is counted and named;
// one with no frame replayed, or excluded, is not.
fn test_a_node_simulated_on_the_wire_and_replayed_is_said() {
	entries := [
		entry(0.00, 0x100, false, [u8(1), 0, 0, 0, 0, 0, 0, 0]),
		entry(0.01, 0x200, false, [u8(2), 0, 0, 0, 0, 0, 0, 0]),
		entry(0.02, 0x100, false, [u8(3), 0, 0, 0, 0, 0, 0, 0]),
	]
	plan := build_multi(entries, [
		BusSpec{
			src:  'can0'
			dst:  'inproc:rest'
			db:   sut_db()
			live: ['Gateway', 'Other', 'SUT']
		},
	])
	r := plan.buses[0].report
	assert r.live == [LiveReplayed{'Other', 2}, LiveReplayed{'SUT', 1}]
	assert r.kept == 3
	assert r.live_note() == 'Other (2 frames), SUT (1 frame) simulated on this wire and replayed too — add Other, SUT to `exclude:` to send them live only'
	ex := build_multi(entries, [
		BusSpec{
			src:     'can0'
			dst:     'inproc:rest'
			db:      sut_db()
			exclude: ['Other']
			live:    ['Other']
		},
	])
	assert ex.buses[0].report.live == []
	assert ex.buses[0].report.live_note() == ''
}

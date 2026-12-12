module restbus

import os
import blobly.candb
import blobly.canlog
import blobly.replay
import blobly.sim
import blobly.transport

// A bus of four nodes, SUT the ECU under test: one message per case the report tells apart.
const demo_dbc = 'VERSION ""

NS_ :

BS_:

BU_: SUT Left Right Idle

BO_ 256 Fast: 4 Left
 SG_ FastValue : 0|16@1+ (1,0) [0|65535] "" SUT

BO_ 257 Drift: 4 Left
 SG_ DriftValue : 0|16@1+ (1,0) [0|65535] "" SUT

BO_ 258 Once: 4 Left
 SG_ OnceValue : 0|16@1+ (1,0) [0|65535] "" SUT

BO_ 259 Unstated: 4 Right
 SG_ UnstatedValue : 0|16@1+ (1,0) [0|65535] "" SUT

BO_ 260 Event: 4 Right
 SG_ EventValue : 0|16@1+ (1,0) [0|65535] "" SUT

BO_ 261 Quiet: 4 Left
 SG_ QuietValue : 0|16@1+ (1,0) [0|65535] "" SUT

BO_ 512 Mine: 4 SUT
 SG_ MineValue : 0|16@1+ (1,0) [0|65535] "" Left

BO_ 513 Orphan: 4 Vector__XXX
 SG_ OrphanValue : 0|16@1+ (1,0) [0|65535] "" SUT

BO_ 514 Absent: 4 Idle
 SG_ AbsentValue : 0|16@1+ (1,0) [0|65535] "" SUT

BO_ 768 Guarded: 6 Right
 SG_ GuardedValue : 0|16@1+ (1,0) [0|65535] "" SUT
 SG_ GuardedCrc : 32|8@1+ (1,0) [0|255] "" SUT
 SG_ GuardedCounter : 40|4@1+ (1,0) [0|15] "" SUT

BO_ 769 Mislabelled: 6 Right
 SG_ MislabelledValue : 0|16@1+ (1,0) [0|65535] "" SUT
 SG_ MislabelledCrc : 32|8@1+ (1,0) [0|255] "" SUT
 SG_ MislabelledCounter : 40|4@1+ (1,0) [0|15] "" SUT

BO_ 770 Halved: 6 Right
 SG_ HalvedValue : 0|16@1+ (1,0) [0|65535] "" SUT
 SG_ HalvedCrc : 32|8@1+ (1,0) [0|255] "" SUT
 SG_ HalvedCounter : 40|4@1+ (1,0) [0|15] "" SUT

BO_ 771 Loose: 6 Right
 SG_ LooseValue : 0|16@1+ (1,0) [0|65535] "" SUT

BA_DEF_ BO_ "GenMsgCycleTime" INT 0 65535;
BA_DEF_ BO_ "GenMsgSendType" ENUM "Cyclic","OnChange";
BA_DEF_ BO_ "E2ECounterSignal" STRING;
BA_DEF_ BO_ "E2ECrcSignal" STRING;
BA_DEF_ BO_ "E2EProfile" STRING;
BA_DEF_ BO_ "E2EDataId" INT 0 65535;
BA_DEF_DEF_ "GenMsgCycleTime" 0;
BA_DEF_DEF_ "E2ECounterSignal" "";
BA_DEF_DEF_ "E2ECrcSignal" "";
BA_DEF_DEF_ "E2EProfile" "";
BA_DEF_DEF_ "E2EDataId" 0;
BA_ "GenMsgSendType" BO_ 260 1;
BA_ "GenMsgCycleTime" BO_ 256 10;
BA_ "GenMsgCycleTime" BO_ 257 100;
BA_ "GenMsgCycleTime" BO_ 258 1000;
BA_ "GenMsgCycleTime" BO_ 512 10;
BA_ "GenMsgCycleTime" BO_ 514 20;
BA_ "GenMsgCycleTime" BO_ 768 20;
BA_ "GenMsgCycleTime" BO_ 769 20;
BA_ "GenMsgCycleTime" BO_ 770 20;
BA_ "GenMsgCycleTime" BO_ 771 20;
BA_ "E2ECounterSignal" BO_ 768 "GuardedCounter";
BA_ "E2ECrcSignal" BO_ 768 "GuardedCrc";
BA_ "E2EProfile" BO_ 768 "P01";
BA_ "E2EDataId" BO_ 768 4676;
BA_ "E2ECounterSignal" BO_ 769 "MislabelledCounter";
BA_ "E2ECrcSignal" BO_ 769 "MislabelledCrc";
BA_ "E2EProfile" BO_ 769 "P01";
BA_ "E2EDataId" BO_ 769 100;
BA_ "E2ECounterSignal" BO_ 770 "HalvedCounter";
BA_ "E2ECrcSignal" BO_ 770 "HalvedCrc";
BA_ "E2EProfile" BO_ 770 "P01";
BA_ "E2EDataId" BO_ 770 200;
BA_ "E2EProfile" BO_ 771 "P01";
BA_ "E2EDataId" BO_ 771 300;
'

fn demo_db() candb.Database {
	return candb.parse_dbc(demo_dbc) or { panic(err) }
}

// Take collects a recording a message at a time; `log` is it in time order.
struct Take {
mut:
	es []canlog.LogEntry
}

fn (mut t Take) frame(bus string, at_s f64, id u32, data []u8) {
	t.es << canlog.LogEntry{
		t_s:   at_s
		iface: bus
		frame: transport.CanFrame{
			id:   id
			data: data
		}
	}
}

// every records `n` frames of `id` on `bus`, `ms` apart from 0.
fn (mut t Take) every(bus string, id u32, ms f64, n int) {
	for i in 0 .. n {
		t.frame(bus, f64(i) * ms / 1000, id, [u8(i), 0, 0, 0])
	}
}

// stamped records frames of message `name` protected as `as_db` declares it: `n` stamped `ms`
// apart, of which `keep` of 2 leaves every other one out, as a sender whose counter steps by two.
fn (mut t Take) stamped(bus string, as_db candb.Database, name string, n int, ms f64, keep int) {
	m := as_db.message_named(name) or { panic('no ${name}') }
	mut st := sim.E2eStamper{}
	for i in 0 .. n {
		mut data := m.template()
		data[0] = u8(i)
		st.stamp(m, mut data) or { panic(err) }
		if i % keep == 0 {
			t.frame(bus, f64(i) * ms / 1000, m.id, data)
		}
	}
}

fn (t Take) log() canlog.Log {
	mut es := t.es.clone()
	es.sort(a.t_s < b.t_s)
	return canlog.from_entries(es)
}

// demo_take is a second and a bit of the demo bus as `bus`.
fn demo_take(bus string) Take {
	mut t := Take{}
	t.every(bus, 256, 10, 120) // Fast: at its cycle
	t.every(bus, 257, 20, 60) // Drift: five times its cycle's rate
	t.every(bus, 258, 1000, 1) // Once
	t.every(bus, 259, 50, 24) // Unstated: no cycle in the database, periodic all the same
	for i, at in [0.01, 0.02, 0.4, 0.41, 0.42, 0.9, 1.1] {
		t.frame(bus, at, 260, [u8(i), 0, 0, 0]) // Event
	}
	t.every(bus, 512, 10, 120) // Mine
	t.every(bus, 513, 100, 12) // Orphan: nobody sends it by the database
	t.every(bus, 0x700, 100, 12) // not in the database
	db := demo_db()
	t.stamped(bus, db, 'Guarded', 60, 20, 1)
	// Mislabelled: the sender protects it under another Data ID than the database declares
	other := candb.parse_dbc(demo_dbc.replace('"E2EDataId" BO_ 769 100;', '"E2EDataId" BO_ 769 101;')) or {
		panic(err)
	}
	t.stamped(bus, other, 'Mislabelled', 60, 20, 1)
	t.stamped(bus, db, 'Halved', 120, 10, 2)
	t.every(bus, 771, 20, 60) // Loose: declared, with no counter or checksum signal named
	return t
}

fn meter_log(log canlog.Log, db candb.Database) BusReport {
	mut m := new_meter(db, ['SUT'])
	for i in 0 .. log.len() {
		m.add(log.frame(i), log.t_s(i))
	}
	return m.done('can0', '', 'demo.dbc')
}

fn stream(b BusReport, name string) Stream {
	for s in b.streams {
		if s.name == name {
			return s
		}
	}
	panic('no stream ${name}')
}

fn test_each_message_is_whose_the_database_says_and_fits_as_recorded() {
	b := meter_log(demo_take('can0').log(), demo_db())
	fast := stream(b, 'Fast')
	assert fast.owner == .others && fast.fit == .right && fast.frames == 120
	assert fast.cycle_ms == 10 && fast.senders == ['Left']
	drift := stream(b, 'Drift')
	assert drift.fit == .differs && drift.cycle_ms == 100
	assert drift.timing.period_ms > 19.9 && drift.timing.period_ms < 20.1
	assert stream(b, 'Once').fit == .unjudged
	assert stream(b, 'Unstated').fit == .periodic
	assert stream(b, 'Event').fit == .sporadic
	assert stream(b, 'Mine').owner == .ours
	assert stream(b, 'Orphan').owner == .unattributed
	unknown := b.streams.filter(it.owner == .unknown)
	assert unknown.len == 1 && unknown[0].id == 0x700 && unknown[0].name == ''
	assert b.frames == 120 + 60 + 1 + 24 + 7 + 120 + 12 + 12 + 60 + 60 + 60 + 60
	// by kind, then id
	assert b.streams.map(it.id) == [u32(256), 257, 258, 259, 260, 512, 513, 768, 769, 770, 771,
		0x700]
}

fn test_what_the_database_defines_and_the_recording_never_shows() {
	b := meter_log(demo_take('can0').log(), demo_db())
	assert b.missing.map(it.name) == ['Quiet', 'Absent']
	assert b.missing[1].cycle_ms == 20, 'the simulation sends Absent all the same'
	assert b.silent == ['Idle'], 'Left is heard through its other messages'
	t := b.tally()
	assert t.missing == 2 && t.extra == 1
}

fn test_declared_protection_is_read_against_the_recorded_frames() {
	b := meter_log(demo_take('can0').log(), demo_db())
	guarded := stream(b, 'Guarded').windows
	assert guarded.len == 1 && guarded[0].judged == 60 && guarded[0].as_declared()
	assert guarded[0].profile == 'autosar_p01'
	mislabelled := stream(b, 'Mislabelled').windows[0]
	assert mislabelled.bad_crc == 60 && mislabelled.reading() == .crc_off
	halved := stream(b, 'Halved').windows[0]
	assert halved.reading() == .counter_off
	assert halved.skipped == 59, 'every frame after the first skips one'
	loose := stream(b, 'Loose')
	assert loose.windows.len == 0 && loose.refused.len == 1
	assert loose.refused[0].at == 'Loose'
	assert loose.refused[0].why.contains('neither a counter nor a crc signal')
	p := b.tally().protection
	assert p.windows == 3 && p.as_declared == 1 && p.crc_off == 1 && p.counter_off == 1
	assert p.refused == 1 && p.short == 0
}

// A window whose counter and checksum never change, the checksum not the declaration's, is
// read as not populated; one frame of it says nothing, and a sender that computes the checksum
// and holds its counter still is a counter off.
fn test_a_window_whose_fields_never_change_is_not_populated() {
	mut t := Take{}
	for i in 0 .. 30 {
		t.frame('can0', f64(i) * 0.02, 768, [u8(i), 0, 0, 0, 0xFF, 0x0F])
	}
	b := meter_log(t.log(), demo_db())
	w := b.streams[0].windows[0]
	assert w.judged == 30 && w.moved == 0 && w.reading() == .unpopulated
	assert b.tally().protection.unpopulated == 1
	text := words(Report{
		source: 'demo.log'
		buses:  [b]
	}.lines(true))
	assert text.contains('stamped, and the recording never populates it 1')
	assert text.contains('[Guarded, autosar_p01]: over 30 frames its counter and checksum never change: not populated')
	mut one := Take{}
	one.frame('can0', 0, 768, [u8(1), 0, 0, 0, 0xFF, 0x0F])
	assert meter_log(one.log(), demo_db()).streams[0].windows[0].reading() != .unpopulated
	guarded := demo_db().message_named('Guarded') or { panic('no Guarded') }
	mut data := guarded.template()
	mut st := sim.E2eStamper{}
	st.stamp(guarded, mut data) or { panic(err) }
	mut held := Take{}
	for i in 0 .. 30 {
		held.frame('can0', f64(i) * 0.02, 768, data)
	}
	stuck := meter_log(held.log(), demo_db()).streams[0].windows[0]
	assert stuck.moved == 0 && stuck.bad_crc == 0 && stuck.reading() == .counter_off
}

fn test_a_frame_too_short_for_its_window_is_not_judged() {
	db := demo_db()
	mut t := Take{}
	t.every('can0', 768, 20, 5) // four bytes of Guarded's six
	w := stream(meter_log(t.log(), db), 'Guarded').windows[0]
	assert w.judged == 0 && w.short == 5 && w.reading() == .short
	assert meter_log(t.log(), db).tally().protection.short == 1
}

fn test_the_tally_counts_the_other_nodes_frames_by_fit() {
	t := meter_log(demo_take('can0').log(), demo_db()).tally()
	assert t.others.messages == 9 && t.others.frames == 120 + 60 + 1 + 24 + 7 + 4 * 60
	assert t.of(.right).messages == 5, 'Fast and the four protected ones'
	assert t.of(.right).frames == 120 + 4 * 60
	assert t.of(.differs).frames == 60 && t.of(.unjudged).messages == 1
	assert t.of(.periodic).frames == 24 && t.of(.sporadic).frames == 7
	assert t.ours.messages == 1 && t.ours.frames == 120
	assert t.unattributed.frames == 12 && t.unknown.frames == 12
}

fn test_a_message_recorded_as_a_j1939_transfer_was_recorded() {
	db := candb.load_dbc_file(os.join_path(repo, 'dbc', 'j1939_demo.dbc')) or { panic(err) }
	mut m := new_meter(db, ['Tester'])
	// BodyStatus, 20 bytes of parameter group 0xFF10, from address 0x21 as a BAM
	m.add(transport.CanFrame{
		id:       0x1CECFF21
		extended: true
		data:     [u8(0x20), 20, 0, 3, 0xFF, 0x10, 0xFF, 0x00]
	}, 0.0)
	for i in 1 .. 4 {
		m.add(transport.CanFrame{
			id:       0x1CEBFF21
			extended: true
			data:     [u8(i), 1, 2, 3, 4, 5, 6, 7]
		}, 0.05 * f64(i))
	}
	b := m.done('can0', '', 'j1939_demo.dbc')
	assert b.transfers == 4 && b.streams.len == 0
	assert 'BodyStatus' !in b.missing.map(it.name)
	assert 'Body' !in b.silent
}

fn test_a_transfers_frames_from_its_receiver_are_the_protocols_too() {
	db := candb.load_dbc_file(os.join_path(repo, 'dbc', 'j1939_demo.dbc')) or { panic(err) }
	mut m := new_meter(db, ['Tester'])
	// BodyStatus as a connection from 0x21 to 0x30: RTS, CTS, three packets, the acknowledgement
	tp := fn (id u32, data []u8) transport.CanFrame {
		return transport.CanFrame{
			id:       id
			extended: true
			data:     data
		}
	}
	m.add(tp(0x1CEC3021, [u8(0x10), 20, 0, 3, 0xFF, 0x10, 0xFF, 0x00]), 0.00)
	m.add(tp(0x1CEC2130, [u8(0x11), 3, 1, 0xFF, 0xFF, 0x10, 0xFF, 0x00]), 0.01)
	for i in 1 .. 4 {
		m.add(tp(0x1CEB3021, [u8(i), 1, 2, 3, 4, 5, 6, 7]), 0.01 + 0.01 * f64(i))
	}
	m.add(tp(0x1CEC2130, [u8(0x13), 20, 0, 3, 0xFF, 0x10, 0xFF, 0x00]), 0.05)
	b := m.done('can0', '', 'j1939_demo.dbc')
	assert b.transfers == 6 && b.streams.len == 0
	assert 'BodyStatus' !in b.missing.map(it.name)
}

// mixed_dbc: a J1939 database that also holds an ordinary 29-bit message, and one parameter
// group its node sends in two layouts.
const mixed_dbc = 'VERSION ""
BU_: SUT Truck Diag
BO_ 2564423713 Ordinary: 8 Diag
 SG_ Whole : 0|8@1+ (1,0) [0|255] "" SUT
BO_ 2566844672 Variant0: 8 Truck
 SG_ Wide : 0|16@1+ (1,0) [0|65535] "" SUT
BO_ 2566844673 Variant1: 8 Truck
 SG_ Narrow : 0|8@1+ (1,0) [0|255] "" SUT
BA_DEF_ BO_ "VFrameFormat" ENUM "StandardCAN","ExtendedCAN","reserved","J1939PG";
BA_DEF_ BO_ "GenMsgCycleTime" INT 0 65535;
BA_ "VFrameFormat" BO_ 2566844672 3;
BA_ "VFrameFormat" BO_ 2566844673 3;
BA_ "GenMsgCycleTime" BO_ 2566844672 100;
BA_ "GenMsgCycleTime" BO_ 2566844673 10;
'

fn test_a_parameter_group_names_a_message_only_where_the_database_declares_one_layout() {
	db := candb.parse_dbc(mixed_dbc) or { panic(err) }
	mut m := new_meter(db, ['SUT'])
	// a BAM from 0x21 announcing the group Ordinary's id computes to, which nothing declares
	m.add(transport.CanFrame{
		id:       0x1CECFF21
		extended: true
		data:     [u8(0x20), 20, 0, 3, 0xFF, 0x00, 0xDA, 0x00]
	}, 0.0)
	// the group of the two variants from a third address: Truck's, in a layout nobody can say
	for i in 0 .. 20 {
		m.add(transport.CanFrame{
			id:       0x18FEF102
			extended: true
			data:     []u8{len: 8}
		}, 0.1 + 0.01 * f64(i))
	}
	b := m.done('can0', '', 'mixed.dbc')
	assert 'Ordinary' in b.missing.map(it.name) && 'Diag' in b.silent
	assert b.streams.len == 1
	s := b.streams[0]
	assert s.owner == .others && s.by_pgn && s.senders == ['Truck']
	assert s.name == '' && s.cycle_ms == 0, 'read against neither variant'
}

fn test_a_window_is_allowed_one_frame_in_a_hundred_whichever_way() {
	assert WindowCheck{
		judged:  100
		bad_crc: 1
	}.as_declared()
	assert WindowCheck{
		judged:   100
		bad_crc:  1
		repeated: 1
		moved:    99
	}.reading() == .crc_off, 'one allowance, not one per kind'
	assert WindowCheck{
		judged:   100
		repeated: 1
		skipped:  2
		moved:    99
	}.reading() == .counter_off
	assert WindowCheck{
		judged:  100
		bad_crc: 100
	}.reading() == .unpopulated, 'neither field ever moved, and the checksum is not the declared one'
	assert WindowCheck{
		judged:   100
		repeated: 99
	}.reading() == .counter_off, 'a checksum that holds is computed: its counter stands still'
	assert WindowCheck{
		judged:  2
		short:   500
		bad_crc: 2
	}.reading() == .short, 'two frames long enough say little beside five hundred too short'
	assert WindowCheck{
		judged: 1
		short:  99
	}.reading() == .short, 'the frames too short for the window count'
}

fn test_a_j1939_bus_is_matched_and_read_by_parameter_group() {
	db := candb.load_dbc_file(os.join_path(repo, 'dbc', 'j1939_demo.dbc')) or { panic(err) }
	r := cover_file(os.join_path(samples, 'j1939-bam.log'), Options{
		under_test: ['Tester']
		sources:    [Source{'j1939_demo.dbc', db}]
	}) or { panic(err) }
	// the database spells EEC1 at one source address; the bus carries it from two, a transfer's
	// frames, a request and an address claim
	assert r.buses.len == 1 && r.unread.len == 0
	b := r.buses[0]
	eec1 := b.streams.filter(it.name == 'EEC1')
	assert eec1.map(it.id) == [u32(0x0CF00400), 0x0CF00421]
	assert eec1.map(it.by_pgn) == [false, true]
	assert b.tally().by_pgn.messages == 1
	assert b.transfers == 4
	text := words(r.lines(true))
	assert text.contains('1 message of them from a source address the database does not spell')
	assert text.contains('0x0CF00421 EEC1 (Engine, by its parameter group)')
}

fn test_an_nm_message_is_judged_against_the_cycle_its_sender_announces_on() {
	db := candb.load_dbc_file(os.join_path(os.dir(@FILE), '..', '..', 'dbc', 'nm_attrs.dbc')) or {
		panic(err)
	}
	mut m := new_meter(db, ['Body'])
	for i in 0 .. 30 {
		m.add(transport.CanFrame{ id: 0x18FF0010, extended: true, data: [u8(16)] }, f64(i) * 0.2)
	}
	door := stream(m.done('can0', '', 'nm_attrs.dbc'), 'NM_Door')
	assert door.cycle_ms == 200 && door.fit == .right
}

fn test_a_remote_frame_is_not_an_identity_a_bus_carries() {
	mut s := IdSink{}
	labels := canlog.Log{
		labels: ['can0']
	}
	s.row(&labels, canlog.Row{ id: 0x100, flags: 2 })
	s.row(&labels, canlog.Row{ id: 0x101 })
	assert s.by[0].ids.len == 1 && wire_key(0x101, false) in s.by[0].ids
}

fn test_a_remote_frame_is_nobodys_message() {
	mut m := new_meter(demo_db(), ['SUT'])
	m.add(transport.CanFrame{ id: 256, rtr: true }, 0.0)
	m.add(transport.CanFrame{ id: 256, data: [u8(1), 0, 0, 0] }, 0.01)
	b := m.done('can0', '', 'demo.dbc')
	assert b.remote == 1 && b.frames == 2
	assert stream(b, 'Fast').frames == 1
}

// words is the report's lines with each run of blanks as one, so a column's width is not asserted.
fn words(lines []string) string {
	return lines.map(it.fields().join(' ')).join('\n')
}

fn test_the_report_says_the_bus_in_words() {
	b := meter_log(demo_take('can0').log(), demo_db())
	r := Report{
		source:     'demo.log'
		under_test: ['SUT']
		buses:      [b]
	}
	text := words(r.lines(false))
	assert text.contains('can0 through demo.dbc: 1.2 s, 596 frames, 11 of 12 ids defined')
	assert text.contains('other nodes sent 9 messages, 452 frames')
	assert text.contains('sends at the recorded cycle 5 79.6 % of the frames')
	assert text.contains('never sends, and not periodic in the recording 1 1.5 % of the frames')
	assert text.contains('their protection: 4 windows declared')
	assert text.contains('stamped, and the recording reads otherwise 2 (checksum 1, counter 1)')
	assert text.contains('1 x it names neither a counter nor a crc signal')
	assert text.contains('the ECU under test sent 1 message, 120 frames')
	assert text.contains('1 id it does not define (12 frames), 1 message with no transmitter (12 frames)')
	assert text.contains('never recorded: 2 messages of other nodes, 1 of them sent by the simulation all the same')
	assert text.contains('nodes never heard: Idle')
	assert !text.contains('Drift'), 'no message is named without detail'
	detail := words(r.lines(true))
	assert detail.contains('0x101 Drift (Left): 100 ms in the database, 20.0 ms recorded (20.0 .. 20.0), 60 frames')
	assert detail.contains('0x104 Event (Right): 7 frames over 1.1 s, send type OnChange')
	assert detail.contains('0x301 Mislabelled (Right) [Mislabelled, autosar_p01]: of 60 frames, 60 checksums off, 0 counter steps off')
	assert detail.contains('Loose: it names neither a counter nor a crc signal')
	assert detail.contains('0x700: 12 frames')
	assert detail.contains('0x202 Absent (Idle), sent every 20 ms all the same')
}

fn two_buses() ([]Source, string) {
	// a second database for a second bus: other ids, another node under test's neighbour
	second := 'VERSION ""

NS_ :

BS_:

BU_: SUT Rear

BO_ 1024 RearFast: 4 Rear
 SG_ RearValue : 0|16@1+ (1,0) [0|65535] "" SUT

BO_ 1025 RearSlow: 4 Rear
 SG_ RearSlowValue : 0|16@1+ (1,0) [0|65535] "" SUT

BA_DEF_ BO_ "GenMsgCycleTime" INT 0 65535;
BA_DEF_DEF_ "GenMsgCycleTime" 0;
BA_ "GenMsgCycleTime" BO_ 1024 10;
'
	mut t := demo_take('can0')
	t.every('can1', 1024, 10, 100)
	t.every('can1', 1025, 100, 10)
	t.every('can2', 0x7F0, 100, 10) // a bus no database knows
	log := t.log()
	path := os.join_path(os.vtmp_dir(), 'restbus_cover_${os.getpid()}.log')
	mut lines := []string{}
	for i in 0 .. log.len() {
		lines << canlog.format_line(log.at(i))
	}
	os.write_file(path, lines.join('\n') + '\n') or { panic(err) }
	return [Source{'front.dbc', demo_db()}, Source{'rear.dbc', candb.parse_dbc(second) or {
		panic(err)
	}}], path
}

fn test_each_recorded_bus_is_read_through_the_database_of_its_ids() {
	sources, path := two_buses()
	defer {
		os.rm(path) or {}
	}
	r := cover_file(path, Options{
		under_test: ['SUT']
		sources:    sources
	}) or { panic(err) }
	assert r.buses.map('${it.bus}=${it.database}') == ['can0=front.dbc', 'can1=rear.dbc']
	assert r.unread.len == 1 && r.unread[0].bus == 'can2'
	assert r.unread[0].why == 'no database defines an id it carries'
	assert r.notes.len == 0
	rear := r.buses[1].tally()
	assert rear.of(.right).frames == 100 && rear.of(.periodic).frames == 10
	all := r.tally()
	assert all.others.messages == 11
	text := words(r.lines(false))
	assert text.contains('can2: read through no database')
	assert text.contains('all 2 buses read')
}

fn test_a_pin_decides_over_the_ids_and_a_bad_one_is_refused() {
	sources, path := two_buses()
	defer {
		os.rm(path) or {}
	}
	// can2 read through the rear database, though it defines none of its ids
	r := cover_file(path, Options{
		under_test: ['SUT', 'Nobody']
		sources:    sources
		pins:       [Pin{'can2', 1}]
	}) or { panic(err) }
	assert r.buses.map('${it.bus}=${it.database}') == ['can0=front.dbc', 'can1=rear.dbc',
		'can2=rear.dbc']
	assert r.buses[2].tally().unknown.frames == 10
	assert r.notes.len == 1 && r.notes[0].contains('names a node Nobody')
	if _ := cover_file(path, Options{
		sources: sources
		pins:    [Pin{'can9', 0}]
	}) {
		assert false, 'a pin naming no recorded bus'
	}
	if _ := cover_file(path, Options{
		sources: sources
		pins:    [Pin{'can1', 0}, Pin{'can1', 1}]
	}) {
		assert false, 'a bus pinned twice'
	}
	if _ := cover_file(path, Options{
		sources: sources
		pins:    [Pin{'can1', 2}]
	}) {
		assert false, 'a pin naming no database'
	}
	// a database nothing is read through is said
	one := cover_file(path, Options{
		under_test: ['SUT']
		sources:    [sources[0], sources[1], Source{'spare.dbc', candb.Database{}}]
	}) or { panic(err) }
	assert one.notes == ['spare.dbc: no recorded bus is read through it']
}

const repo = os.join_path(os.dir(@FILE), '..', '..')
const samples = os.join_path(repo, 'samples')

fn test_a_streamed_recording_reads_as_a_loaded_one() {
	for name in ['two_buses.mf4', 'both_dirs.mf4', 'demo.mf4'] {
		path := os.join_path(samples, name)
		log, buses := replay.load(path) or { panic(err) }
		// a database of the recording's own ids, every other one given a cycle
		mut text := 'VERSION ""\n\nNS_ :\n\nBS_:\n\nBU_: SUT Peer\n\n'
		mut cycles := 'BA_DEF_ BO_ "GenMsgCycleTime" INT 0 65535;\nBA_DEF_DEF_ "GenMsgCycleTime" 0;\n'
		mut seen := map[u64]bool{}
		for i in 0 .. log.len() {
			f := log.frame(i)
			k := wire_key(f.id, f.extended)
			if k in seen {
				continue
			}
			seen[k] = true
			id := if f.extended { f.id | 0x80000000 } else { f.id }
			text += 'BO_ ${id} M${seen.len}: 8 ${if seen.len % 3 == 0 { 'SUT' } else { 'Peer' }}\n\n'
			if seen.len % 2 == 0 {
				cycles += 'BA_ "GenMsgCycleTime" BO_ ${id} 100;\n'
			}
		}
		o := Options{
			under_test: ['SUT']
			sources:    [Source{'own.dbc', candb.parse_dbc(text + cycles) or { panic(err) }}]
		}
		streamed := cover_file_at(path, o, 0) or { panic(err) }
		loaded := cover_file_at(path, o, 1 << 20) or { panic(err) }
		assert streamed.buses.len == buses.len, name
		assert streamed.buses[0].frames == u64(buses[0].frames), name
		assert streamed.lines(true) == loaded.lines(true), name
	}
}

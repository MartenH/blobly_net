module restbus

import os
import blobly.candb
import blobly.canlog
import blobly.project
import blobly.sim
import blobly.transport

// A bus of three nodes, SUT the ECU under test: one message per case the extract tells apart.
const learn_dbc = 'VERSION ""

NS_ :

BS_:

BU_: SUT Cam Door

BO_ 512 LaneHeader: 2 Cam
 SG_ LaneCount : 0|4@1+ (1,0) [0|15] "" SUT
 SG_ Quality : 8|8@1+ (0.5,0) [0|100] "%" SUT

BO_ 513 DoorState: 3 Door
 SG_ Open : 0|1@1+ (1,0) [0|1] "" SUT
 SG_ Angle : 8|8@1- (1,0) [-90|90] "deg" SUT
 SG_ Mode : 16|4@1+ (1,0) [0|15] "" SUT

BO_ 514 Wheel: 2 Cam
 SG_ Speed : 0|16@1+ (0.01,0) [0|655.35] "km/h" SUT

BO_ 515 Burst: 1 Door
 SG_ Kind : 0|8@1+ (1,0) [0|255] "" SUT

BO_ 516 Mine: 1 SUT
 SG_ Wake : 0|8@1+ (1,0) [0|255] "" Cam

BO_ 517 Guarded: 6 Cam
 SG_ GuardedValue : 0|16@1+ (1,0) [0|65535] "" SUT
 SG_ GuardedCrc : 32|8@1+ (1,0) [0|255] "" SUT
 SG_ GuardedCounter : 40|4@1+ (1,0) [0|15] "" SUT

BO_ 518 Paged: 2 Door
 SG_ Page M : 0|8@1+ (1,0) [0|255] "" SUT
 SG_ OnZero m0 : 8|8@1+ (1,0) [0|255] "" SUT
 SG_ OnOne m1 : 8|8@1+ (1,0) [0|255] "" SUT

BA_DEF_ BO_ "GenMsgCycleTime" INT 0 65535;
BA_DEF_ SG_ "GenSigStartValue" INT 0 65535;
BA_DEF_ BO_ "E2ECounterSignal" STRING;
BA_DEF_ BO_ "E2ECrcSignal" STRING;
BA_DEF_ BO_ "E2EProfile" STRING;
BA_DEF_ BO_ "E2EDataId" INT 0 65535;
BA_DEF_DEF_ "GenMsgCycleTime" 0;
BA_DEF_DEF_ "GenSigStartValue" 0;
BA_DEF_DEF_ "E2ECounterSignal" "";
BA_DEF_DEF_ "E2ECrcSignal" "";
BA_DEF_DEF_ "E2EProfile" "";
BA_DEF_DEF_ "E2EDataId" 0;
BA_ "GenMsgCycleTime" BO_ 513 100;
BA_ "GenMsgCycleTime" BO_ 514 100;
BA_ "GenMsgCycleTime" BO_ 516 10;
BA_ "GenMsgCycleTime" BO_ 517 20;
BA_ "GenMsgCycleTime" BO_ 518 50;
BA_ "GenSigStartValue" SG_ 513 Mode 3;
BA_ "E2ECounterSignal" BO_ 517 "GuardedCounter";
BA_ "E2ECrcSignal" BO_ 517 "GuardedCrc";
BA_ "E2EProfile" BO_ 517 "P01";
BA_ "E2EDataId" BO_ 517 4676;
'

fn learn_db() candb.Database {
	return candb.parse_dbc(learn_dbc) or { panic(err) }
}

fn sig(name string) candb.Signal {
	for m in learn_db().messages {
		if s := m.signal_named(name) {
			return s
		}
	}
	panic('no signal ${name}')
}

fn test_a_signal_of_few_values_is_the_one_it_held_most() {
	s := sig('LaneCount')
	mut h := Held{}
	assert h.typical(s) == none
	for raw in [u64(2), 5, 5, 2, 2, 7] {
		h.saw(s, raw)
	}
	assert h.typical(s)? == 2
	// of two held as often, the first seen
	mut tie := Held{}
	for raw in [u64(9), 4, 4, 9] {
		tie.saw(s, raw)
	}
	assert tie.typical(s)? == 9
}

fn test_a_signal_that_moves_is_where_its_median_lies() {
	// 0.00 .. 99.99 km/h and a few far out: the median is about 50, the mean of its part of the
	// range (1024 raw values wide) what is said
	s := sig('Speed')
	mut h := Held{}
	for raw in 0 .. 10000 {
		h.saw(s, u64(raw))
	}
	for _ in 0 .. 50 {
		h.saw(s, 65000)
	}
	assert h.moving
	v := s.phys_from_raw(h.typical(s)?)
	assert v > 40.96 && v < 51.2
	// a signed signal's negative values lie below its positive ones
	a := sig('Angle')
	mut neg := Held{}
	for d in -60 .. -20 {
		neg.saw(a, u64(u8(i8(d))))
	}
	for d in 0 .. 10 {
		neg.saw(a, u64(d))
	}
	assert neg.moving
	t := a.phys_from_raw(neg.typical(a)?)
	assert t <= -32 && t > -40
}

fn test_a_moving_multiplexor_or_named_value_learns_none() {
	mut h := Held{}
	page := candb.Signal{
		name:           'Page'
		length:         8
		is_multiplexor: true
	}
	for raw in 0 .. 40 {
		h.saw(page, u64(raw))
	}
	assert h.moving && h.typical(page) == none
	state := candb.Signal{
		name:   'State'
		length: 8
		values: {
			u64(1): 'on'
		}
	}
	assert h.typical(state) == none
	// a plain number takes the middle of where it was
	level := h.typical(candb.Signal{
		name:   'Level'
		length: 8
	})?
	assert level >= 16 && level <= 19
}

fn test_a_recorded_period_is_the_round_cycle_it_lies_within_a_hundredth_of() {
	assert cycle_of(49.7) == 50 && cycle_of(9.96) == 10 && cycle_of(0.2) == 1
	assert cycle_of(502.5) == 500 && cycle_of(1002.1) == 1000 && cycle_of(4999.0) == 5000
	// not within a hundredth of a round number: as measured
	assert cycle_of(125.3) == 125 && cycle_of(203.0) == 203 && cycle_of(98.4) == 98
	assert cycle_of(1250.0) == 1250
}

// learnt_of is what a learning meter takes from `frames`, each [seconds, id, payload bytes...].
fn learnt_of(mut frames [][]f64) Learnt {
	frames.sort(a[0] < b[0])
	mut m := new_learning_meter(learn_db(), ['SUT'])
	for f in frames {
		m.add(transport.CanFrame{
			id:   u32(f[1])
			data: f[2..].map(u8(it))
		}, f[0])
	}
	return m.done('can0', '', 'learn.dbc').learnt
}

fn test_a_bus_teaches_the_cycles_and_values_its_database_does_not_state() {
	db := learn_db()
	mut frames := [][]f64{}
	// LaneHeader: no cycle in the database, every 50 ms; LaneCount 2 but for a while, Quality 87.5
	for i in 0 .. 40 {
		frames << [f64(i) * 0.05, 512, if i in [7, 8, 9] { 3 } else { 2 }, 175]
	}
	// DoorState: on its cycle; Open never set, Angle about -30, Mode at the database's start value
	for i in 0 .. 20 {
		frames << [f64(i) * 0.1, 513, 0, f64(u8(i8(-40 + i))), 3]
	}
	// Wheel: the database says 100 ms, it came every 20; Speed moves
	for i in 0 .. 100 {
		raw := 5000 + i * 3
		frames << [f64(i) * 0.02, 514, raw & 0xFF, raw >> 8]
	}
	// Burst: no cycle, and none in the recording
	for at in [0.01, 0.02, 0.4, 0.41, 0.42, 0.9, 1.7] {
		frames << [at, 515, 1]
	}
	// Mine: the ECU under test's
	for i in 0 .. 100 {
		frames << [f64(i) * 0.01, 516, 9]
	}
	// Guarded: its counter and checksum are stamped, not learned
	guarded := db.message_named('Guarded') or { panic('no Guarded') }
	mut st := sim.E2eStamper{}
	for i in 0 .. 50 {
		mut data := guarded.template()
		data[0] = 0x34
		data[1] = 0x12
		st.stamp(guarded, mut data) or { panic(err) }
		mut f := [f64(i) * 0.02, 517]
		f << data.map(f64(it))
		frames << f
	}
	// Paged: page 1 three times in four; each page's signal is read from its own frames
	for i in 0 .. 40 {
		page := if i % 4 == 0 { 0 } else { 1 }
		frames << [f64(i) * 0.05, 518, page, if page == 0 { 11 } else { 22 }]
	}
	got := learnt_of(mut frames)
	assert got.messages == [
		project.LearnedMsg{
			message:  'LaneHeader'
			cycle_ms: 50
			values:   [project.LearnedValue{'LaneCount', 2}, project.LearnedValue{'Quality', 87.5}]
		},
		project.LearnedMsg{
			message: 'DoorState'
			values:  [project.LearnedValue{'Angle', -31}]
		},
		project.LearnedMsg{
			message:  'Wheel'
			cycle_ms: 20
			values:   [project.LearnedValue{'Speed', 52.09}]
		},
		// on no cycle anywhere: the track's, its payloads the recorded ones
		project.LearnedMsg{
			message: 'Burst'
			track:   true
		},
		project.LearnedMsg{
			message: 'Guarded'
			values:  [project.LearnedValue{'GuardedValue', 0x1234}]
		},
		project.LearnedMsg{
			message: 'Paged'
			values:  [project.LearnedValue{'Page', 1}, project.LearnedValue{'OnZero', 11},
				project.LearnedValue{'OnOne', 22}]
		},
	]
	assert got.cycles == 1 && got.changed == 1 && got.values == 8
	assert got.tracked == [Tracked{515, false, 515, false}]
	// what was learned is a profile the project reads back, and puts onto the database
	profile := project.Learned{
		recording:  'drive.log'
		bus:        'can0'
		messages:   got.messages
		track_file: 'can0.log'
		track_s:    2
	}
	back, said := project.parse_learned(profile.to_yaml()) or { panic(err) }
	assert said == [] && back == profile
	assert profile.unapplied(db) == []
	lane := profile.apply(db).message_named('LaneHeader') or { panic('no LaneHeader') }
	assert lane.cyclic_period() == 50 && lane.initial(none) == [u8(2), 175]
}

// A window whose counter and checksum never change in the recording is one its sender does not
// populate: the profile names it and learns its fields as signals, and the database a row builds
// frames from then declares no protection for it.
fn test_a_window_never_populated_is_named_and_its_fields_are_learned() {
	db := learn_db()
	mut frames := [][]f64{}
	// Guarded on its cycle: its value moves, its checksum stays 0xFF and its counter 15
	for i in 0 .. 50 {
		frames << [f64(i) * 0.02, 517, f64(i), 0, 0, 0, 0xFF, 0x0F]
	}
	got := learnt_of(mut frames)
	assert got.windows == 1 && got.values == 3
	assert got.messages == [
		project.LearnedMsg{
			message:     'Guarded'
			values:      [project.LearnedValue{'GuardedValue', 25},
				project.LearnedValue{'GuardedCrc', 255}, project.LearnedValue{'GuardedCounter', 15}]
			unpopulated: ['Guarded']
		},
	]
	profile := project.Learned{
		bus:      'can0'
		messages: got.messages
	}
	back, said := project.parse_learned(profile.to_yaml()) or { panic(err) }
	assert said == [] && back == profile
	assert profile.unapplied(db) == []
	guarded := profile.apply(db).message_named('Guarded') or { panic('no Guarded') }
	assert sim.declared_e2e(guarded).len == 0, 'nothing stamps it'
	assert guarded.initial(none) == [u8(25), 0, 0, 0, 0xFF, 0x0F]
	plain := db.message_named('Guarded') or { panic('no Guarded') }
	assert sim.declared_e2e(plain).len == 1, 'the database itself still declares it'
	// one frame says nothing of whether a window moves: its fields are the simulation's to stamp
	mut once := [[0.0, 517, 1, 0, 0, 0, 0xFF, 0x0F]]
	for i in 0 .. 20 {
		once << [f64(i) * 0.1, 513, 0, 0, 3]
	}
	assert learnt_of(mut once).windows == 0
}

const groups_dbc = 'BU_: Ecu SUT
BO_ 291 EngineData: 8 Ecu
 SG_ Speed_CRC : 0|8@1+ (1,0) [0|255] "" SUT
 SG_ Speed_Counter : 8|4@1+ (1,0) [0|15] "" SUT
 SG_ Speed : 16|16@1+ (1,0) [0|65535] "" SUT
 SG_ Torque_CRC : 32|8@1+ (1,0) [0|255] "" SUT
 SG_ Torque_Counter : 40|4@1+ (1,0) [0|15] "" SUT
 SG_ Torque : 48|16@1+ (1,0) [0|65535] "" SUT
BA_ "E2ECrcSignal" SG_ 291 Speed_CRC "Speed_CRC";
BA_ "E2ECounterSignal" SG_ 291 Speed_CRC "Speed_Counter";
BA_ "E2EProfile" SG_ 291 Speed_CRC "P01";
BA_ "E2EDataId" SG_ 291 Speed_CRC 68;
BA_ "E2ECrcSignal" SG_ 291 Torque_CRC "Torque_CRC";
BA_ "E2ECounterSignal" SG_ 291 Torque_CRC "Torque_Counter";
BA_ "E2EProfile" SG_ 291 Torque_CRC "P01";
BA_ "E2EDataId" SG_ 291 Torque_CRC 69;
SIG_GROUP_ 291 SpeedGroup 1 : Speed_CRC Speed_Counter Speed;
SIG_GROUP_ 291 TorqueGroup 1 : Torque_CRC Torque_Counter Torque;
'

// Of two protected signal groups in one message, the one the recording never populated is named
// by its group, and the other stays the simulation's to stamp.
fn test_a_signal_group_never_populated_is_named_by_its_group() {
	db := candb.parse_dbc(groups_dbc) or { panic(err) }
	engine := db.messages[0]
	mut st := sim.E2eStamper{}
	mut m := new_learning_meter(db, ['SUT'])
	for i in 0 .. 40 {
		mut data := engine.template()
		st.stamp(engine, mut data) or { panic(err) }
		// the torque group as its sender leaves it: one checksum and one counter throughout
		data[4] = 0xFF
		data[5] = 0x0F
		m.add(transport.CanFrame{
			id:   291
			data: data
		}, f64(i) * 0.02)
	}
	got := m.done('can0', '', 'groups.dbc').learnt
	assert got.windows == 1 && got.messages.len == 1
	assert got.messages[0].unpopulated == ['TorqueGroup']
	assert got.messages[0].values == [project.LearnedValue{'Torque_CRC', 255},
		project.LearnedValue{'Torque_Counter', 15}]
	profile := project.Learned{
		messages: got.messages
	}
	assert profile.unapplied(db) == []
	left := sim.declared_e2e(profile.apply(db).messages[0])
	assert left.len == 1 && left[0].group == 'SpeedGroup'
}

// A message declaring the whole payload and, inside it, a signal group: the group's declaration
// is kept out by the payload's, and stays out when the payload's window is not populated.
fn test_an_unpopulated_window_lets_no_overlapping_declaration_in() {
	db := candb.parse_dbc(groups_dbc.replace('SIG_GROUP_ 291 SpeedGroup 1 : Speed_CRC Speed_Counter Speed;\n',
		'').replace(' SG_ 291 Speed_CRC ', ' BO_ 291 ')) or { panic(err) }
	engine := db.messages[0]
	whole := sim.declared_e2e(engine)
	assert whole.len == 1 && whole[0].group == '', 'the payload\'s window, the group\'s refused'
	named := fn [db, engine] (window string) []sim.E2e {
		profile := project.Learned{
			messages: [project.LearnedMsg{
				message:     'EngineData'
				unpopulated: [window]
			}]
		}
		assert profile.unapplied(db) == []
		return sim.declared_e2e(profile.apply(db).messages[0])
	}
	assert named('EngineData').len == 0
	// the group's own, named: the payload's window is still the one stamped
	assert named('TorqueGroup') == whole
}

fn test_a_message_on_a_period_only_in_a_burst_learns_no_cycle_and_is_the_tracks() {
	mut frames := [][]f64{}
	// Wheel on its cycle for ten seconds: the length of the bus's recording
	for i in 0 .. 100 {
		frames << [f64(i) * 0.1, 514, 0, 0]
	}
	// DoorState, 100 ms by the database: sixty frames 10 ms apart, once
	for i in 0 .. 60 {
		frames << [3.0 + f64(i) * 0.01, 513, 0, 0, 3]
	}
	// LaneHeader, no cycle: thirty frames a millisecond apart every half second
	for k in 0 .. 20 {
		for i in 0 .. 30 {
			frames << [f64(k) * 0.5 + f64(i) * 0.001, 512, 0, 0]
		}
	}
	got := learnt_of(mut frames)
	assert got.messages == [project.LearnedMsg{
		message: 'LaneHeader'
		track:   true
	}]
	assert got.cycles == 0 && got.changed == 0 && got.tracked.len == 1
}

// Two messages of one name, as two files of one bus may give, and a message with no signal.
const odd_dbc = 'VERSION ""

NS_ :

BS_:

BU_: SUT Cam

BO_ 768 Status: 1 Cam
 SG_ Level : 0|8@1+ (1,0) [0|255] "" SUT

BO_ 769 Status: 2 Cam
 SG_ Level : 0|8@1+ (1,0) [0|255] "" SUT
 SG_ Extra : 8|8@1+ (1,0) [0|255] "" SUT

BO_ 770 Heartbeat: 0 Cam

BO_ 770 Again: 1 Cam
 SG_ Level : 0|8@1+ (1,0) [0|255] "" SUT

BO_ 771 Wide: 8 Cam
 SG_ Serial : 0|64@1+ (1,0) [0|0] "" SUT
 SG_ Twice : 0|8@1+ (1,0) [0|255] "" SUT
 SG_ Twice : 8|8@1+ (1,0) [0|255] "" SUT

BO_ 772 Short: 1 Cam
 SG_ Inside : 0|8@1+ (1,0) [0|255] "" SUT
 SG_ Outside : 8|8@1+ (1,0) [0|255] "" SUT

BA_DEF_ BO_ "GenMsgCycleTime" INT 0 65535;
BA_DEF_DEF_ "GenMsgCycleTime" 0;
BA_ "GenMsgCycleTime" BO_ 771 100;
BA_ "GenMsgCycleTime" BO_ 772 100;
'

fn test_a_message_with_no_signal_learns_its_cycle_and_a_name_is_learned_once() {
	// what the profile holds is by name, and a number: one entry a name, and a value it can hold
	mut m := new_learning_meter(candb.parse_dbc(odd_dbc)!, ['SUT'])
	for i in 0 .. 40 {
		t := f64(i) * 0.1
		m.add(transport.CanFrame{ id: 768, data: [u8(5)] }, t)
		m.add(transport.CanFrame{ id: 769, data: [u8(6), 7] }, t + 0.001)
		m.add(transport.CanFrame{ id: 770 }, t + 0.002)
		// Serial past what the file's number holds; Twice named twice
		m.add(transport.CanFrame{ id: 771, data: [u8(1), 2, 0, 0, 0, 0, 0x20, 0] }, t + 0.003)
		// a frame longer than its message: Outside is no part of what is sent
		m.add(transport.CanFrame{ id: 772, data: [u8(3), 4] }, t + 0.004)
	}
	got := m.done('can0', '', 'odd.dbc').learnt
	assert got.messages == [
		project.LearnedMsg{
			message:  'Status'
			cycle_ms: 100
			values:   [project.LearnedValue{'Level', 5}]
		},
		project.LearnedMsg{
			message:  'Heartbeat'
			cycle_ms: 100
		},
		project.LearnedMsg{
			message: 'Wide'
			values:  [project.LearnedValue{'Twice', 1}]
		},
		project.LearnedMsg{
			message: 'Short'
			values:  [project.LearnedValue{'Inside', 3}]
		},
	]
	assert got.cycles == 2 && got.values == 3 && got.tracked.len == 0
}

fn test_a_meter_that_does_not_learn_holds_no_values() {
	mut m := new_meter(learn_db(), ['SUT'])
	for i in 0 .. 10 {
		m.add(transport.CanFrame{
			id:   512
			data: [u8(2), 175]
		}, f64(i) * 0.05)
	}
	assert m.done('can0', '', 'learn.dbc').learnt.messages.len == 0
}

// A second bus: everything on its cycle and at the database's start values.
const rear_dbc = 'VERSION ""

NS_ :

BS_:

BU_: SUT Rear

BO_ 1024 RearFast: 2 Rear
 SG_ RearValue : 0|16@1+ (1,0) [0|65535] "" SUT

BA_DEF_ BO_ "GenMsgCycleTime" INT 0 65535;
BA_DEF_DEF_ "GenMsgCycleTime" 0;
BA_ "GenMsgCycleTime" BO_ 1024 10;
'

// recorded is a scratch directory with the two databases and `drive.log`: the cabin bus as
// can1, the rear one as can2, and a bus no database knows as can3.
fn recorded(name string) string {
	dir := os.join_path(os.vtmp_dir(), 'restbus_learn_${name}_${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir) or { panic(err) }
	os.write_file(os.join_path(dir, 'cabin.dbc'), learn_dbc) or { panic(err) }
	os.write_file(os.join_path(dir, 'rear.dbc'), rear_dbc) or { panic(err) }
	mut es := []canlog.LogEntry{}
	for i in 0 .. 40 {
		es << canlog.LogEntry{
			t_s:   f64(i) * 0.05
			iface: 'can1'
			frame: transport.CanFrame{
				id:   512
				data: [u8(2), 175]
			}
		}
	}
	for i in 0 .. 20 {
		es << canlog.LogEntry{
			t_s:   f64(i) * 0.1
			iface: 'can1'
			frame: transport.CanFrame{
				id:   513
				data: [u8(0), 0, 3]
			}
		}
	}
	for i in 0 .. 200 {
		es << canlog.LogEntry{
			t_s:   f64(i) * 0.01
			iface: 'can2'
			frame: transport.CanFrame{
				id:   1024
				data: [u8(0), 0]
			}
		}
	}
	for i in 0 .. 20 {
		es << canlog.LogEntry{
			t_s:   f64(i) * 0.1
			iface: 'can3'
			frame: transport.CanFrame{
				id:   0x7F0
				data: [u8(1)]
			}
		}
	}
	es.sort(a.t_s < b.t_s)
	os.write_file(os.join_path(dir, 'drive.log'), es.map(canlog.format_line(it)).join('\n') + '\n') or {
		panic(err)
	}
	return dir
}

fn learning(dir string) Plan {
	return Plan{
		under_test: ['SUT']
		buses:      [BusPlan{
			databases: [os.join_path(dir, 'cabin.dbc')]
		}, BusPlan{
			databases: [os.join_path(dir, 'rear.dbc')]
		}]
		recording:  os.join_path(dir, 'drive.log')
	}
}

fn test_a_rest_bus_created_with_a_recording_gets_each_bus_its_profile() {
	dir := recorded('create')
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'bench.blobnet')
	c := create_file(path, learning(dir), false)!
	// the cabin bus learned a cycle and two values; the rear one nothing, and gets no file
	assert c.profiles.len == 1 && c.profiles[0].row == 0 && c.profiles[0].file == 'bench/cabin.yaml'
	assert c.project.channels.map(it.learned) == ['bench/cabin.yaml', '']
	assert c.notes[2..] == [
		'cabin: learned from recorded bus can1 (2.0 s, 60 frames): 1 cycle its databases do not state, 2 signal values, in bench/cabin.yaml',
		'rear: learned from recorded bus can2 (2.0 s, 200 frames): nothing its databases do not state',
		'recorded bus can3: read through no database: no database defines an id it carries',
		'cabin: its databases state no baudrate; set to 500000',
		'rear: its databases state no baudrate; set to 500000',
	]
	// the project names the file, and reads it back with nothing to say
	p := project.load(path)!
	assert p.version == 16 && p.notes == []
	assert p.channels[0].profile == project.Learned{
		recording: 'drive.log'
		bus:       'can1'
		messages:  [
			project.LearnedMsg{
				message:  'LaneHeader'
				cycle_ms: 50
				values:   [project.LearnedValue{'LaneCount', 2}, project.LearnedValue{'Quality', 87.5}]
			},
		]
	}
	assert p.channels[1].profile.messages.len == 0
	// a project file with no extension is not its own folder
	bare := create_file(os.join_path(dir, 'bare'), learning(dir), false)!
	assert bare.profiles.map(it.file) == ['bare_learned/cabin.yaml']
	assert os.is_file(os.join_path(dir, 'bare')) && os.is_dir(os.join_path(dir, 'bare_learned'))
	// an existing project or profile is kept unless told otherwise, and then nothing is written
	if _ := create_file(path, learning(dir), false) {
		assert false, 'the project file exists'
	}
	os.rm(path)!
	create_file(path, learning(dir), false) or {
		assert err.msg() == '${os.join_path(dir, 'bench/cabin.yaml')} exists; name another project file, or say to overwrite it'
		assert !os.exists(path)
		create_file(path, learning(dir), true)!
		assert os.exists(path)
		return
	}
	assert false, 'the profile exists'
}

// What the dialog does in two steps: the recording read with nothing written, then the files.
fn test_a_rest_bus_is_made_before_anything_is_written() {
	dir := recorded('two_steps')
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'bench.blobnet')
	c := create_at(path, learning(dir))!
	assert c.profiles.map(it.file) == ['bench/cabin.yaml']
	assert !os.exists(path) && !os.exists(os.join_path(dir, 'bench'))
	c.write(path, false)!
	assert os.is_file(path) && os.is_file(os.join_path(dir, 'bench', 'cabin.yaml'))
	// written again only when told to replace what is there
	if _ := c.write(path, false) {
		assert false, 'the project file exists'
	}
	c.write(path, true)!
	assert project.load(path)!.channels[0].profile.messages.len == 1
}

// StopAt answers a create's `stop`: true from its `at`th ask on (0: never).
struct StopAt {
	at int
mut:
	asks int
}

fn (mut s StopAt) stop() bool {
	s.asks++
	return s.at > 0 && s.asks >= s.at
}

// A create given up at any of its asks is refused `stopped` and writes nothing: each of the
// three readings of the recording asks at its first row, and the create once before it writes.
fn test_a_create_given_up_writes_nothing() {
	root := os.join_path(os.dir(@FILE), '..', '..')
	dir := os.join_path(os.vtmp_dir(), 'restbus_given_up_${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'bench.blobnet')
	plan := Plan{
		under_test: ['Body']
		buses:      [
			BusPlan{
				name:      'cabin'
				databases: [os.join_path(root, 'dbc', 'restbus_learned.dbc')]
			},
		]
	}
	recording := os.join_path(root, 'projects', 'restbus-learned', 'drive.log')
	for with_recording in [false, true] {
		asks := if with_recording { 4 } else { 1 }
		for at in 0 .. asks + 1 {
			os.rm(path) or {}
			os.rmdir_all(os.join_path(dir, 'bench')) or {}
			mut s := &StopAt{
				at: at
			}
			if _ := create_file(path, Plan{
				...plan
				recording: if with_recording { recording } else { '' }
				stop:      s.stop
			}, false)
			{
				// never stopped: every ask made, and the files written
				assert at == 0 && s.asks == asks
				assert os.is_file(path)
				assert os.is_file(os.join_path(dir, 'bench', 'cabin.log')) == with_recording
			} else {
				assert at > 0 && s.asks == at, err.msg()
				assert err.msg().ends_with('stopped'), err.msg()
				assert !os.exists(path) && !os.exists(os.join_path(dir, 'bench'))
			}
		}
	}
}

fn test_a_bus_learns_from_the_recorded_bus_its_plan_names() {
	dir := recorded('pin')
	defer {
		os.rmdir_all(dir) or {}
	}
	// the rear bus read from can1, whose ids its database does not define: nothing of its own
	mut plan := learning(dir)
	plan.buses[1].recorded = 'can1'
	c := create(plan, dir)!
	assert c.profiles.len == 0
	assert c.notes[2..5] == [
		'rear: learned from recorded bus can1 (2.0 s, 60 frames): nothing its databases do not state',
		'rear: recorded bus can2 reads through its databases too; not learned from',
		'recorded bus can3: read through no database: no database defines an id it carries',
	]
	assert 'cabin: no recorded bus is read through it' in c.notes
	// a recorded bus named with no recording to find it in
	mut unrecorded := learning(dir)
	unrecorded.recording = ''
	unrecorded.buses[0].recorded = 'can1'
	create(unrecorded, dir) or {
		assert err.msg() == 'cabin: recorded bus can1 is named and no recording is given'
	}
	// a recorded bus the recording does not have, and a recording that is not there
	plan.buses[1].recorded = 'can9'
	if _ := create(plan, dir) {
		assert false, 'no such recorded bus'
	}
	plan = learning(dir)
	plan.recording = os.join_path(dir, 'nowhere.log')
	create(plan, dir) or {
		assert err.msg().starts_with('${os.join_path(dir, 'nowhere.log')}: ')
		return
	}
	assert false, 'no such recording'
}

fn test_a_plan_names_its_recording_a_line_at_a_time() {
	plan := parse_plan('under_test=SUT\nbus=cabin||cabin.dbc\nrecorded=cabin|can1\nrecording=drive.mf4\n')!
	assert plan.recording == 'drive.mf4' && plan.buses[0].recorded == 'can1'
	if _ := parse_plan('bus=cabin||cabin.dbc\nrecorded=rear|can1\n') {
		assert false, 'no bus rear'
	}
	// a bus given no name is called after its first database
	unnamed := parse_plan('bus=||db/rear.dbc\nrecorded=rear|can2\n')!
	assert unnamed.buses[0].recorded == 'can2'
	assert bus_named(unnamed.buses, 'rear')! == 0
	bus_named(unnamed.buses, 'cabin') or { assert err.msg() == 'no bus cabin (buses: rear)' }
	// a bus's name as a file's, and two buses whose names are one file's get a file each
	assert file_stem('CAN 1/left') == 'CAN_1_left' && file_stem('cabin-2.a') == 'cabin-2.a'
	assert profile_file('bench', 'a/b', []) == 'bench/a_b.yaml'
	assert profile_file('bench', 'Bus', ['bench/bus.yaml']) == 'bench/Bus_2.yaml'
	assert profile_file('bench', 'a_b', ['bench/a_b.yaml', 'bench/a_b_2.yaml']) == 'bench/a_b_3.yaml'
	// every file a create may write, before anything is read
	three := Plan{
		buses: [BusPlan{
			name: 'Bus'
		}, BusPlan{
			name: 'bus'
		}, BusPlan{
			databases: ['dbs/rear.dbc']
		}]
	}
	assert three.learned_files('out/bench.blobnet') == ['bench/Bus.yaml', 'bench/Bus.log',
		'bench/bus_2.yaml', 'bench/bus_2.log', 'bench/rear.yaml', 'bench/rear.log']
}

fn test_the_example_s_learned_file_and_track_are_what_its_recording_gives() {
	root := os.join_path(os.dir(@FILE), '..', '..')
	c := create(Plan{
		under_test: ['Body']
		buses:      [
			BusPlan{
				name:      'cabin'
				iface:     'inproc:LEARNED_CABIN'
				databases: [os.join_path(root, 'dbc', 'restbus_learned.dbc')]
			},
		]
		recording:  os.join_path(root, 'projects', 'restbus-learned', 'drive.log')
	}, os.join_path(root, 'projects'))!
	assert c.profiles.len == 1
	committed := os.read_file(os.join_path(root, 'projects', 'restbus-learned', 'cabin.yaml'))!
	assert c.profiles[0].learned.to_yaml() == committed.replace('\r\n', '\n')
	track := os.read_file(os.join_path(root, 'projects', 'restbus-learned', 'cabin.log'))!
	assert c.profiles[0].track == track.replace('\r\n', '\n')
}

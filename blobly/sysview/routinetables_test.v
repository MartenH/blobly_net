module sysview

import os
import toml
import blobly.candb
import blobly.uds

fn described(text string) EcuDesc {
	return parse_ecu_desc(toml.parse_text(text) or { panic(err) }, {
		'Speed':  [Field{'kmh', 'u16'}]
		'Angle':  [Field{'deg', 'i16'}]
		'Lamp':   [Field{'on', 'bool'}]
		'Volts':  [Field{'v', 'f32'}]
		'Motion': [Field{'x', 'u8'}, Field{'y', 'u8'}]
	})
}

const zone_routines = '
[[routine]]
id = 0x0201
name = "ActuatorSelfTest"
start_in = 1
start_out = 2
timeout_ms = 10000

[[routine]]
id = 0x0202
name = "SensorCalibration"
mode = "async"
stop = true
results = true
results_out = 2
security = 1
'

// each [[routine]] is its controls by name, as a tester runs them, and what a simulated ECU serves
fn test_routine_tables_are_read() {
	d := described(zone_routines)
	assert d.errs == []string{}
	assert d.routines.map(it.name) == ['Start_ActuatorSelfTest', 'Start_SensorCalibration',
		'Stop_SensorCalibration', 'RequestResults_SensorCalibration']
	assert d.security_levels() == [1]
	start := d.routines[0]
	assert start.id == 0x0201 && start.control == uds.routine_start
	assert start.gate.sessions == ['extended'] && start.gate.level == 0
	assert start.option.size == 1 && start.answer.size == 3
	assert start.answer.texts([u8(2), 0x10, 0x20])! == ['done', '16', '32']
	assert d.routines[3].answer.texts([u8(1), 0, 7])! == ['running', '0', '7']
	assert d.routines[2].answer.size == 1 && d.routines[2].option.size == 0

	spec, notes := d.server_spec(false)
	assert spec.routines == [
		uds.RoutineSpec{
			id:        0x0201
			gate:      uds.GateSpec{uds.in_extended, 0}
			start_in:  1
			start_out: 2
		},
		uds.RoutineSpec{
			id:          0x0202
			gate:        uds.GateSpec{uds.in_extended, 1}
			async:       true
			stop:        true
			results:     true
			results_out: 2
		},
	]
	assert notes.filter(it.starts_with('0x31')).len == 1, notes.str()
}

// what loom2v refuses in a [[routine]] is said, and the table left out
fn test_a_routine_loom2v_refuses_is_said() {
	for entry, why in {
		'id = 0x0201':                                                  'not PascalCase'
		'id = 0x0201\nname = "self_test"':                              'not PascalCase'
		'name = "T"':                                                   'id missing'
		'id = 0x01FF\nname = "T"':                                      'id 0x01FF is outside'
		'id = 0xE000\nname = "T"':                                      'id 0xE000 is outside'
		'id = "0x0201"\nname = "T"':                                    'is not an integer'
		'id = 0x0201\nname = "T"\nmode = "later"':                      'neither "sync" nor "async"'
		'id = 0x0201\nname = "T"\nstart_in = 33':                       'start_in 33 is not 0..32'
		'id = 0x0201\nname = "T"\nresults_out = 1':                     'needs `results = true`'
		'id = 0x0201\nname = "T"\nstop = true':                         'needs `mode = "async"`'
		'id = 0x0201\nname = "T"\nstop = 1':                            'not true or false'
		'id = 0x0201\nname = "T"\nsessions = ["default"]':              'default session with no security'
		'id = 0x0201\nname = "T"\nsessions = ["programming"]':          'names "programming"'
		'id = 0x0201\nname = "T"\nsessions = "extended"':               'is not a list'
		'id = 0x0201\nname = "T"\nsessions = []':                       'sessions is empty'
		'id = 0x0201\nname = "T"\nsecurity = 9':                        'not a security level'
		'id = 0x0201\nname = "T"\nsessions = ["safety"]\nsecurity = 1': 'needs security level 1'
	} {
		d := described('[[routine]]\n${entry}\n\n[[routine]]\nid = 0x0300\nname = "Kept"\n')
		assert d.errs.len == 1 && d.errs[0].contains(why) && d.errs[0].ends_with('; not read'), '${entry}: ${d.errs}'
		assert d.routine_tables.map(it.name) == ['Kept']
	}
	twice := described(zone_routines + '[[routine]]\nid = 0x0202\nname = "Other"\n' +
		'[[routine]]\nid = 0x0203\nname = "ActuatorSelfTest"\n')
	assert twice.errs.len == 2 && twice.routine_tables.len == 2
}

// the [uds] services row narrows a routine's or a control's gate, and one it leaves no way through
// is refused
fn test_a_services_row_narrows_a_gate() {
	table := '[uds.services]\n"0x10" = {}\n"0x27" = {}\n'
	body := '\n[[routine]]\nid = 0x0201\nname = "T"\nsessions = ["extended", "safety"]\n' +
		'\n[[did]]\nid = 0xF1A0\nsignal = "Speed"\ncontrol = { parameters = ["freeze_current_state"], session = ["extended", "safety"] }\n'
	d := described(table + '"0x31" = { sessions = ["extended"], security = 2 }\n"0x2F" = {}\n' + body)
	assert d.errs == []string{}
	assert d.routine_tables[0].gate.sessions == ['extended'] && d.routine_tables[0].gate.level == 2
	assert d.dids[0].control.gate.sessions == ['extended'] // ISO's own rule: not the safety session
	none_ := described(table + body)
	assert none_.errs.len == 2 && none_.errs.all(it.contains('leaves out 0x')), none_.errs.str()
	assert none_.dids[0].control.params == 0 && none_.dids.len == 1 // the DID itself stands
	assert described(body.replace('control = { parameters = ["freeze_current_state"], session = ["extended", "safety"]',
		'control = { parameters = ["freeze_current_state"], session = ["safety"]')).errs.len == 1
	apart := described(table + '"0x31" = { sessions = ["programming"] }\n"0x2F" = { security = 1 }\n' +
		body.replace('control = {', 'control = { security = 2,'))
	assert apart.errs.len == 2, apart.errs.str()
	assert apart.errs[0].contains('shares none') && apart.errs[1].contains('one level is unlocked at a time')
}

fn control_of(did string) string {
	return '[[did]]\nid = 0xF1A0\n${did}\n'
}

fn test_a_control_is_read_with_its_types_range() {
	d := described(control_of('signal = "Angle"\ncontrol = { parameters = ["reset_to_default", "short_term_adjustment"], security = 3 }'))
	assert d.errs == []string{}
	c := d.dids[0].control
	assert c.params == 0x0B && c.gate.level == 3 && c.gate.sessions == ['extended']
	assert c.min == -32768 && c.max == 32767 && c.dflt == 0 && !c.resolved
	assert d.security_levels() == [3]
	spec, notes := d.server_spec(false)
	assert spec.controls.len == 1 && spec.controls[0].signal == 'Angle'
	assert spec.security_mask() == 0x04
	assert notes.any(it.contains('no message of the node')), notes.str()
}

fn test_a_control_loom2v_refuses_is_said_and_its_did_kept() {
	for entry, why in {
		'ascii = "x"\ncontrol = { parameters = ["freeze_current_state"] }':                             "only a live signal's DID"
		'signal = "Speed"\ncontrol = true':                                                             'is not a table'
		'signal = "Speed"\ncontrol = {}':                                                               'names no parameters'
		'signal = "Speed"\ncontrol = { parameters = ["return_control"] }':                              'no control parameter'
		'signal = "Speed"\ncontrol = { parameters = ["freeze_current_state"], session = ["default"] }': 'names "default"'
		'signal = "Volts"\ncontrol = { parameters = ["freeze_current_state"] }':                        'no single integer field'
		'signal = "Motion"\ncontrol = { parameters = ["freeze_current_state"] }':                       'no single integer field'
	} {
		d := described(control_of(entry))
		assert d.errs.any(it.starts_with('did 0xF1A0: control: ') && it.contains(why)), '${entry}: ${d.errs}'
		assert d.dids.len == 1 && d.dids[0].control.params == 0
	}
	freeze := 'signal = "Speed"\ncontrol = { parameters = ["freeze_current_state"] }'
	twice := described(control_of(freeze) + control_of(freeze).replace('F1A0', 'F1A1'))
	assert twice.errs.len == 1 && twice.errs[0].contains('has a control under another DID')
	assert twice.dids[0].control.params == 0x05 && twice.dids[1].control.params == 0
}

// a control takes the range and the default its message gives the signal: the DBC's [min|max]
// within what the field and the signal's bits hold, and its start value
fn test_a_control_takes_its_signals_dbc_range_and_start_value() {
	dir := os.join_path(os.vtmp_dir(), 'blobly_controls_${os.getpid()}')
	os.mkdir_all(dir) or { panic(err) }
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, 'system.toml'), '[bus.main]
interface = "can0"
dbc = "main.dbc"

[[signal]]
name = "Speed"
fields = { kmh = "u16" }
producer = "ecu"
bus = "main"

[[signal]]
name = "Angle"
fields = { deg = "i8" }
producer = "ecu"
bus = "main"

[[signal]]
name = "Lamp"
fields = { on = "bool" }
producer = "ecu"
bus = "main"

[[signal]]
name = "Huge"
fields = { v = "u8" }
producer = "ecu"
bus = "main"

[[signal]]
name = "Half"
fields = { v = "u8" }
producer = "ecu"
bus = "main"

[[signal]]
name = "Coarse"
fields = { v = "u8" }
producer = "ecu"
bus = "main"

[[signal]]
name = "Between"
fields = { v = "u8" }
producer = "ecu"
bus = "main"

[[signal]]
name = "Paged"
fields = { v = "u8" }
producer = "ecu"
bus = "main"

[[signal]]
name = "Page"
fields = { v = "u8" }
producer = "ecu"
bus = "main"

[[signal]]
name = "Stamped"
fields = { v = "u8" }
producer = "ecu"
bus = "main"

[[signal]]
name = "Apart"
fields = { v = "u8" }
producer = "ecu"
bus = "main"

[[signal]]
name = "Beyond"
fields = { v = "u8" }
producer = "ecu"
bus = "main"

[[signal]]
name = "Wide"
fields = { v = "u8" }
producer = "ecu"
bus = "main"

[[node]]
name = "ecu"
ecu = "ecu.toml"
buses = ["main"]
') or { panic(err) }
	all := 'control = { parameters = ["reset_to_default", "freeze_current_state", "short_term_adjustment"] }'
	mut ecu := ''
	for i, s in ['Speed', 'Angle', 'Lamp', 'Huge', 'Half', 'Coarse', 'Between', 'Paged', 'Page',
		'Stamped', 'Apart', 'Beyond', 'Wide'] {
		ecu += '[[did]]\nid = ${0xF1A0 + i}\nsignal = "${s}"\n${all}\n'
	}
	os.write_file(os.join_path(dir, 'ecu.toml'), ecu) or { panic(err) }
	os.write_file(os.join_path(dir, 'main.dbc'), 'VERSION ""
BU_: ecu other
BO_ 256 Drive: 8 ecu
 SG_ Speed : 0|16@1+ (0.1,0) [0|250] "km/h" other
 SG_ Angle : 16|12@1- (0.5,0) [0|0] "deg" other
 SG_ Lamp : 28|1@1+ (1,0) [0|1] "" other
 SG_ Huge : 32|16@1+ (1,0) [300|400] "" other
BO_ 258 Limits: 8 ecu
 SG_ Half : 0|8@1+ (0.5,0) [0|100.5] "" other
 SG_ Coarse : 8|8@1+ (2,0) [0|100] "" other
 SG_ Between : 16|8@1+ (0.5,0) [0|100] "" other
BO_ 259 Pages: 8 ecu
 SG_ Page M : 0|8@1+ (1,0) [0|3] "" other
 SG_ Paged m1 : 8|8@1+ (1,0) [0|100] "" other
BO_ 260 Again: 8 ecu
 SG_ Speed : 0|8@1+ (1,0) [0|240] "km/h" other
 SG_ Stamped : 8|8@1+ (1,0) [0|255] "" other
 SG_ Apart : 16|8@1+ (1,0) [0|10] "" other
BO_ 261 Last: 8 ecu
 SG_ Speed : 0|8@1+ (1,0) [100|200] "km/h" other
 SG_ Apart : 16|8@1+ (1,0) [20|30] "" other
BO_ 262 Short: 2 ecu
 SG_ Beyond : 8|16@1+ (1,0) [0|100] "" other
BO_ 263 Blob: 16 ecu
 SG_ Wide : 0|72@1+ (1,0) [0|100] "" other
BO_ 257 Other: 8 other
 SG_ Lamp : 0|1@1+ (1,0) [1|1] "" ecu
BA_DEF_ SG_ "GenSigStartValue" FLOAT 0 100000;
BA_DEF_DEF_ "GenSigStartValue" 0;
BA_ "GenSigStartValue" SG_ 256 Speed 1230;
BA_ "GenSigStartValue" SG_ 258 Between 3;
BA_ "GenSigStartValue" SG_ 260 Speed 110;
BA_ "GenSigStartValue" SG_ 261 Speed 120;
BA_ "GenSigStartValue" SG_ 261 Apart 25;
BA_DEF_ BO_ "E2ECrcSignal" STRING;
BA_DEF_ BO_ "E2EProfile" STRING;
BA_ "E2ECrcSignal" BO_ 260 "Stamped";
BA_ "E2EProfile" BO_ 260 "sum8";
') or { panic(err) }
	sys := load(os.join_path(dir, 'system.toml'))!
	d := sys.nodes[0].desc
	speed, angle, lamp := d.dids[0].control, d.dids[1].control, d.dids[2].control
	// what every message it is sent in carries, and the first one's start value
	assert speed.resolved && speed.min == 100 && speed.max == 200 && speed.dflt == 123
	assert angle.resolved && angle.min == -128 && angle.max == 127 && angle.dflt == 0
	assert lamp.resolved && lamp.min == 0 && lamp.max == 1 && lamp.dflt == 0
	// blobly_emb generates none of these, whose frames could not carry the value a tester is told
	for i, why in ['no u8 is in the DBC range [300.0|400.0] of Huge',
		'the DBC range of Half ends at 100.5, which is not a value of its u8 field',
		'factor 2.0 and offset 0.0 of Coarse do not carry every whole value',
		'Between starts at 1.5, which is not a value of its u8 field in 0..100',
		'Paged is multiplexed in the DBC', 'Page is a multiplexor in the DBC',
		'Stamped is stamped by the E2E protection of Again', 'no u8 is in the DBC range [20.0|30.0] of Apart',
		'Beyond lies past the 2-byte payload of Short',
		'Wide is 72 bits wide: a value is encoded into 1 .. 64'] {
		assert d.dids[3 + i].control.params == 0
		assert 'did 0x${0xF1A3 + i:04X}: control: ${why}; not read' in d.errs, d.errs.str()
	}
}

fn test_sent_range() {
	assert_range(candb.Signal{ length: 8, factor: -1, offset: 10 }, -245, 10)
	assert_range(candb.Signal{ length: 8, factor: 0.5, is_signed: true }, -64, 63.5)
	// the raw values inside the DBC's range, its ends taken as the decimals they are
	assert_range(candb.Signal{ length: 8, factor: 0.1, minimum: 0.3, maximum: 0.75 }, 3 * 0.1, 7 * 0.1)
	if _, _ := sent_range(candb.Signal{ length: 8, factor: 1, minimum: 300, maximum: 400 }) {
		assert false
	}
}

fn assert_range(s candb.Signal, lo f64, hi f64) {
	a, b := sent_range(s) or { panic('none') }
	assert a == lo && b == hi
}

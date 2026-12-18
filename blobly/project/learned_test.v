module project

import blobly.candb
import os

const learned_dbc = 'BU_: Body Door
BO_ 256 DoorState: 2 Door
 SG_ Open : 0|8@1+ (1,0) [0|255] "" Body
 SG_ Angle : 8|8@1- (0.5,-10) [-74|53.5] "deg" Body
BO_ 257 DoorEvent: 1 Door
 SG_ Pressed : 0|1@1+ (1,0) [0|1] "" Body
BO_ 258 DoorTick: 1 Door
 SG_ Beat : 0|8@1+ (1,0) [0|255] "" Body
BA_DEF_ BO_ "GenMsgSendType" ENUM "Cyclic","Event","NoMsgSendType";
BA_DEF_ BO_ "GenMsgCycleTime" INT 0 60000;
BA_DEF_ SG_ "GenSigStartValue" INT 0 255;
BA_DEF_DEF_ "GenMsgSendType" "Cyclic";
BA_DEF_DEF_ "GenMsgCycleTime" 0;
BA_DEF_DEF_ "GenSigStartValue" 0;
BA_ "GenMsgSendType" BO_ 257 1;
BA_ "GenMsgSendType" BO_ 258 2;
BA_ "GenMsgCycleTime" BO_ 258 100;
BA_ "GenSigStartValue" SG_ 256 Open 7;
'

const learned_yaml = 'source: { recording: drive.mf4, bus: can2 }
messages:
  - message: DoorState
    cycle_ms: 70
    values:
      Open: 3
      Angle: 12.5
  - message: DoorEvent
    cycle_ms: 500
  - message: DoorTick
    cycle_ms: 20
'

fn test_a_profile_reads_and_writes_back_as_itself() {
	l, notes := parse_learned(learned_yaml)!
	assert notes == []
	assert l.recording == 'drive.mf4' && l.bus == 'can2'
	assert l.messages.map(it.message) == ['DoorState', 'DoorEvent', 'DoorTick']
	assert l.messages[0].cycle_ms == 70
	assert l.messages[0].values == [LearnedValue{'Open', 3}, LearnedValue{'Angle', 12.5}]
	again, said := parse_learned(l.to_yaml())!
	assert said == [] && again == l
	// a value that needs every digit, names YAML would read otherwise, a message with nothing
	odd := Learned{
		recording: 'drive, day 2 [wet].mf4'
		bus:       '01'
		messages:  [
			LearnedMsg{
				message: 'No'
				values:  [LearnedValue{'null', 1.0 / 3.0}, LearnedValue{'Big', 1.25e20},
					LearnedValue{'Neg', -4}]
			},
			LearnedMsg{
				message: 'Bare'
			},
		]
	}
	back, _ := parse_learned(odd.to_yaml())!
	assert back == odd
	// empty: no messages
	none_, _ := parse_learned('')!
	assert none_.messages.len == 0
}

fn refusal(text string) string {
	parse_learned(text) or { return err.msg() }
	return ''
}

fn test_what_a_profile_cannot_say_is_refused_and_a_key_not_read_is_said() {
	assert refusal('messages:\n  - cycle_ms: 10\n') == 'a message entry names no message'
	assert refusal('messages:\n  - message: A\n  - message: A\n') == 'A is given twice'
	assert refusal('messages:\n  - message: A\n    cycle_ms: 0\n') == 'A: cycle_ms: 0 is not a whole number of milliseconds above 0'
	assert refusal('messages:\n  - message: A\n    cycle_ms: 12.5\n') == 'A: cycle_ms: 12.5 is not a whole number of milliseconds above 0'
	assert refusal('messages:\n  - message: A\n    cycle_ms: fast\n') == 'A: cycle_ms: fast is not a whole number of milliseconds above 0'
	assert refusal('messages:\n  - message: A\n    values: { S: high }\n') == 'A: S: high is not a number'
	assert refusal('messages:\n  - message: A\n    values: [1, 2]\n') == 'A: values: is not a mapping of signal to value'
	assert refusal('messages: 3\n') == 'messages: is not a list'
	assert refusal('- message: A\n') == 'the file is not a mapping of `source:` and `messages:`'
	assert refusal('source: drive.mf4\n') == 'source: is not a mapping of `recording:` and `bus:`'
	assert refusal('messages:\n  - message: A\n    values: { S: 1e309 }\n') == 'A: S: +inf is not a number'
	// a bare word YAML reads as a boolean is no name; quoted it is one
	assert refusal('messages:\n  - message: On\n') == "a message entry's name reads as true, not as text: quote it"
	quoted, _ := parse_learned('messages:\n  - message: "On"\n')!
	assert quoted.messages[0].message == 'On'
	// a key left empty states nothing
	bare, said := parse_learned('messages:\n  - message: A\n    cycle_ms:\n    values:\n')!
	assert said == [] && bare.messages == [LearnedMsg{
		message: 'A'
	}]
	_, notes := parse_learned('sauce: x\nsource: { recording: a, lane: 2 }\nmessages:\n  - message: A\n    cycle: 10\n')!
	assert notes == [
		'unknown key `sauce` in the profile (known: source, track, messages)',
		'unknown key `lane` in source (known: recording, bus)',
		'unknown key `cycle` in A (known: message, cycle_ms, unpopulated, track, values)',
	]
}

fn test_a_profile_puts_its_cycles_and_values_on_the_database() {
	db := candb.parse_dbc(learned_dbc)!
	l, _ := parse_learned(learned_yaml)!
	got := l.apply(db)
	state := got.message_named('DoorState')?
	// no cycle in the database: the learned one; the file's start value replaced, a signed scaled
	// one encoded
	assert db.message_named('DoorState')?.cyclic_period() == 0
	assert state.cyclic_period() == 70
	assert state.signal_named('Open')?.start()? == 3.0
	assert state.signal_named('Angle')?.start()? == 12.5
	assert state.initial(none) == [u8(3), 45]
	// sent on an event alone: on the cycle too, and still on a change
	event := got.message_named('DoorEvent')?
	assert db.message_named('DoorEvent')?.cyclic_period() == 0
	assert event.cyclic_period() == 500 && event.on_change()
	// by its send type not sent at all: sent on the cycle
	tick := got.message_named('DoorTick')?
	assert db.message_named('DoorTick')?.cyclic_period() == 0
	assert tick.cyclic_period() == 20
	// a profile naming nothing of the database leaves it as it is
	other, _ := parse_learned('messages:\n  - message: Elsewhere\n    cycle_ms: 10\n')!
	assert other.apply(db).messages == db.messages
	// a value past what the bits hold is held to them
	wide, _ := parse_learned('messages:\n  - message: DoorState\n    values: { Open: 999, Angle: -500 }\n')!
	clamped := wide.apply(db).message_named('DoorState')?
	assert clamped.signal_named('Open')?.start()? == 255.0
	assert clamped.signal_named('Angle')?.start()? == -74.0
}

const guarded_dbc = 'BU_: Body Door
BO_ 300 Guarded: 4 Door
 SG_ Level : 0|8@1+ (1,0) [0|255] "" Body
 SG_ GuardCrc : 16|8@1+ (1,0) [0|255] "" Body
 SG_ GuardCtr : 24|4@1+ (1,0) [0|15] "" Body
BA_DEF_ BO_ "E2ECounterSignal" STRING;
BA_DEF_ BO_ "E2ECrcSignal" STRING;
BA_DEF_ BO_ "E2EProfile" STRING;
BA_DEF_ BO_ "E2EDataId" INT 0 65535;
BA_DEF_DEF_ "E2ECounterSignal" "";
BA_DEF_DEF_ "E2ECrcSignal" "";
BA_DEF_DEF_ "E2EProfile" "";
BA_DEF_DEF_ "E2EDataId" 0;
BA_ "E2ECounterSignal" BO_ 300 "GuardCtr";
BA_ "E2ECrcSignal" BO_ 300 "GuardCrc";
BA_ "E2EProfile" BO_ 300 "P01";
BA_ "E2EDataId" BO_ 300 77;
'

// A window the profile says is not populated loses its declaration on the database the row
// builds frames from, and its counter and checksum start where the profile says.
fn test_a_window_a_profile_says_is_not_populated_is_not_declared() {
	db := candb.parse_dbc(guarded_dbc)!
	l, notes := parse_learned('messages:
  - message: Guarded
    unpopulated: [Guarded]
    values:
      GuardCrc: 255
      GuardCtr: 15
')!
	assert notes == [] && l.messages[0].unpopulated == ['Guarded']
	again, _ := parse_learned(l.to_yaml())!
	assert again == l
	assert l.unapplied(db) == []
	m := l.apply(db).message_named('Guarded') or { panic('no Guarded') }
	assert m.e2e.len == 0 && m.initial(none) == [u8(0), 0, 0xFF, 0x0F]
	assert db.messages[0].e2e.len == 1, 'the database itself keeps it'
	// a window the message does not declare is said, and one that is not a list refused
	other, _ := parse_learned('messages:\n  - message: Guarded\n    unpopulated: [Rear]\n')!
	assert other.unapplied(db) == ['Guarded declares no protected window Rear']
	assert other.apply(db).messages[0].e2e.len == 1
	assert refusal('messages:\n  - message: Guarded\n    unpopulated: { a: 1 }\n') == 'Guarded: unpopulated: is a list of names, not a mapping'
}

fn test_what_a_profile_names_and_the_database_lacks_is_said() {
	db := candb.parse_dbc(learned_dbc)!
	l, _ := parse_learned('messages:\n  - message: DoorState\n    values: { Open: 1, Ajar: 2, Lock: 3 }\n  - message: Gone\n  - message: Away\n')!
	assert l.unapplied(db) == [
		'the databases define no message Gone, Away',
		'DoorState has no signal Ajar, Lock',
	]
	// a signal the message's payload does not hold takes no value, and that is said
	short := candb.parse_dbc(learned_dbc.replace('BO_ 258 DoorTick: 1 Door\n SG_ Beat : 0|8', 'BO_ 258 DoorTick: 1 Door\n SG_ Beat : 8|8'))!
	beat, _ := parse_learned('messages:\n  - message: DoorTick\n    values: { Beat: 5 }\n')!
	assert beat.unapplied(short) == ['DoorTick: Beat lies past its payload']
	assert beat.apply(short).message_named('DoorTick')?.signal_named('Beat')?.start_raw == 0
	whole, _ := parse_learned(learned_yaml)!
	assert whole.unapplied(db) == []
}

fn test_a_row_reads_its_profile_where_the_project_is_and_writes_the_key_back() {
	dir := os.join_path(os.vtmp_dir(), 'learned_${os.getpid()}')
	os.mkdir_all(os.join_path(dir, 'restbus'))!
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, 'body.dbc'), learned_dbc)!
	os.write_file(os.join_path(dir, 'restbus', 'body.yaml'), learned_yaml)!
	text := 'project:\n  name: Bench\n  version: 16\nbuses:\n  - name: body\n    adapter: virtual\n    address: body\n    databases: [body.dbc]\n    learned: restbus/body.yaml\n  - name: gone\n    adapter: virtual\n    address: gone\n    learned: restbus/nowhere.yaml\n  - name: bad\n    adapter: virtual\n    address: bad\n    learned: body.dbc\n  - name: eth\n    adapter: doip\n    address: 127.0.0.1:13400\n    learned: restbus/body.yaml\n'
	p := parse_at(text, dir)!
	assert p.channels[0].learned == 'restbus/body.yaml'
	assert p.channels[0].profile.messages.len == 3
	assert p.notes.len == 3
	assert p.notes[0] == 'gone: learned: restbus/nowhere.yaml cannot be read; nothing learned is applied'
	assert p.notes[1].starts_with('bad: learned: body.dbc: ') && p.notes[1].ends_with('; nothing learned is applied')
	assert p.notes[2] == 'eth: learned: only a CAN bus takes one; restbus/body.yaml is not read'
	// a strict load refuses what of the profiles is not read
	assert p.strict_refusals() == p.notes
	// the row's database carries what was learned; a row with no profile its database as it is
	db := candb.parse_dbc(learned_dbc)!
	assert p.channels[0].row_db(db).message_named('DoorState')?.cyclic_period() == 70
	assert p.channels[1].row_db(db).messages == db.messages
	// the key is written back, under the schema that has it, and is a reference like a database
	assert version_for(p) == 16
	back := parse_at(p.to_yaml(), dir)!
	assert back.channels.map(it.learned) == ['restbus/body.yaml', 'restbus/nowhere.yaml', 'body.dbc',
		'restbus/body.yaml']
	assert back.channels[0].profile == p.channels[0].profile
	assert 'restbus/body.yaml' in p.references()
	mut moved := p
	was := moved.rebase_assets(dir, os.join_path(dir, 'restbus'))
	assert moved.channels[0].learned == 'body.yaml' && moved.channels[0].databases == ['../body.dbc']
	moved.restore_assets(was)
	assert moved.channels[0].learned == 'restbus/body.yaml'
}

// What a recording taught a message that crosses the bus by CAN TP was read from its transport
// frames: none of it is applied, the Flow Control frame's neither, and that is said.
fn test_a_profile_leaves_a_message_carried_by_can_tp_as_the_database_has_it() {
	db := candb.parse_dbc('BU_: A B\nBO_ 512 Long: 16 A\n SG_ S : 0|8@1+ (1,0) [0|255] "" B\nBO_ 513 Long_FC: 8 B\n SG_ T : 0|8@1+ (1,0) [0|255] "" A\nBO_ 514 Plain: 8 A\n SG_ P : 0|8@1+ (1,0) [0|255] "" B\nBA_DEF_ BO_ "CanTpFcFrameId" HEX 0 4294967295;\nBA_ "CanTpFcFrameId" BO_ 512 513;\n')!
	l, _ := parse_learned('track: { file: t.log, span_s: 10 }\nmessages:\n  - message: Long\n    track: true\n    values: { S: 16 }\n  - message: Long_FC\n    cycle_ms: 20\n    values: { T: 48 }\n  - message: Plain\n    cycle_ms: 50\n')!
	got := l.apply(db)
	assert got.message_named('Long')? == db.message_named('Long')?
	assert got.message_named('Long_FC')? == db.message_named('Long_FC')?
	assert got.message_named('Plain')?.cyclic_period() == 50
	assert l.unapplied(db) == [
		'Long, Long_FC cross the bus by CAN TP: what the recording taught them was read from transport frames and is not applied',
	]
}

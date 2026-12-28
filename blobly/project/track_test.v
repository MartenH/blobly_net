module project

import blobly.candb
import os

const track_dbc = 'BU_: Body Door
BO_ 256 DoorState: 2 Door
 SG_ Open : 0|8@1+ (1,0) [0|255] "" Body
BO_ 257 DoorEvent: 1 Door
 SG_ Pressed : 0|1@1+ (1,0) [0|1] "" Body
'

fn track_refusal(text string) string {
	parse_learned(text) or { return err.msg() }
	return ''
}

const tracked_yaml = 'source: { recording: drive.mf4, bus: can2 }
track: { file: body.log, span_s: 2.5 }
messages:
  - message: DoorEvent
    track: true
  - message: DoorState
    cycle_ms: 70
'

// out of order, with a remote frame, a frame of an untracked message and one at the span's end
const tracked_log = '(0.250000) can2 101#01
(0.010000) can2 101#00
(1.500000) can2 101#01
(1.000000) can2 100#0000
(2.500000) can2 101#00
(0.300000) can2 101#R1
'

fn test_a_profile_names_its_track_and_the_messages_sent_by_it() {
	l, notes := parse_learned(tracked_yaml)!
	assert notes == []
	assert l.track_file == 'body.log' && l.track_s == 2.5
	assert l.messages.map(it.track) == [true, false]
	again, said := parse_learned(l.to_yaml())!
	assert said == [] && again == l
	// the row's database marks the message as the track's to send; its cycle stays what it was
	db := candb.parse_dbc(track_dbc)!
	assert l.unapplied(db) == []
	row := l.apply(db)
	assert row.message_named('DoorEvent')?.by_track
	assert !row.message_named('DoorState')?.by_track
	assert !db.message_named('DoorEvent')?.by_track
	assert track_refusal('track: body.log\n') == 'track: is not a mapping of `file:` and `span_s:`'
	assert track_refusal('track: { span_s: 2 }\n') == 'track: names no file'
	assert track_refusal('track: { file: a.log, span_s: 0 }\n') == 'track: span_s: 0 is not a time above 0'
	assert track_refusal('track: { file: a.log, span_s: long }\n') == 'track: span_s: long is not a time above 0'
	assert track_refusal('track: { file: a.log, span_s: 2 }\nmessages:\n  - message: A\n    track: 3\n') == 'A: track: 3 is not true or false'
	assert track_refusal('messages:\n  - message: A\n    track: true\n') == 'A: track: the file names no `track:` to send it from'
	assert track_refusal('track: { file: a.log, span_s: 2 }\nmessages:\n  - message: A\n    cycle_ms: 10\n    track: true\n') == 'A: states a cycle_ms and track: true; the track sends it on no cycle'
	// false states nothing, with or without a track
	plain, _ := parse_learned('messages:\n  - message: A\n    track: false\n')!
	assert !plain.messages[0].track
}

fn test_a_track_is_its_frames_in_time_order_within_its_span() {
	t, past := track_of(tracked_log, 2.5)
	assert past == 1 && t.span_ms == 2500
	assert t.frames.map(it.at_ms) == [10.0, 250, 1000, 1500]
	assert t.frames.map(it.id) == [u32(0x101), 0x101, 0x100, 0x101]
	assert t.of(0x101, false).map(it.data) == [[u8(0)], [u8(1)], [u8(1)]]
	assert t.of(0x101, true).len == 0
	// a time that is no number is past the span like any other the span does not hold
	_, odd := track_of('(nan) b 101#02\n(-1.0) b 101#02\n(0.5) b 101#01\n', 1)
	assert odd == 2
	// frames of one time keep the file's order
	same, _ := track_of('(0.2) b 101#02\n(0.1) b 101#01\n(0.1) b 100#00\n(0.1) b 101#03\n', 1)
	assert same.frames.map(it.data[0]) == [u8(1), 0, 3, 2]
	assert track_path('/a/bench/body.yaml', 'body.log') == '/a/bench/body.log'
	assert track_path('/a/bench/body.yaml', '/tmp/t.log') == '/tmp/t.log'
}

fn test_a_row_reads_its_track_beside_its_learned_file() {
	dir := os.join_path(os.vtmp_dir(), 'track_${os.getpid()}')
	os.mkdir_all(os.join_path(dir, 'restbus'))!
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, 'body.dbc'), track_dbc)!
	os.write_file(os.join_path(dir, 'restbus', 'body.yaml'), tracked_yaml)!
	os.write_file(os.join_path(dir, 'restbus', 'body.log'), tracked_log)!
	os.write_file(os.join_path(dir, 'restbus', 'lost.yaml'), tracked_yaml.replace('body.log',
		'lost.log'))!
	text := 'project:\n  name: Bench\n  version: 16\nbuses:\n  - name: body\n    adapter: virtual\n    address: body\n    databases: [body.dbc]\n    learned: restbus/body.yaml\n  - name: lost\n    adapter: virtual\n    address: lost\n    databases: [body.dbc]\n    learned: restbus/lost.yaml\n'
	p := parse_at(text, dir)!
	assert p.channels[0].track.frames.len == 4 && p.channels[0].track.span_ms == 2500
	assert p.channels[1].track.frames.len == 0 && p.channels[1].profile.messages.len == 2
	assert p.notes == [
		'body: learned: the track body.log holds 1 frame past its span of 2.5 s, not sent',
		'lost: learned: the track lost.log cannot be read; its messages are not sent',
	]
	assert p.strict_refusals() == p.notes
	// what the track gives nothing to send of is said with what the profile gives nothing to apply to
	db := candb.parse_dbc(track_dbc)!
	assert p.channels[0].learned_notes(db) == [
		'body: learned: the track holds 1 frame of no tracked message, not sent',
	]
	assert p.channels[1].learned_notes(db) == [
		'lost: learned: the track holds no occurrence of DoorEvent',
	]
}

fn test_a_tracked_message_the_database_reads_otherwise_since_is_said() {
	was := candb.parse_dbc(track_dbc)!
	track, _ := track_of(tracked_log.replace('100#0000', '101#00'), 2.5)
	bare, _ := parse_learned(tracked_yaml)!
	l := bare.with_layouts(was, track)
	key := was.message_named('DoorEvent')?.payload_key()
	// only what the track sends as bytes: a value is learned by name, in physical units
	assert l.messages.map(it.layout) == [key, '']
	again, said := parse_learned(l.to_yaml())!
	assert said == [] && again == l
	ch := Channel{
		name:    'body'
		profile: l
		track:   track
	}
	assert ch.learned_notes(was) == []
	// the untracked message moved: nothing is sent wrong
	other := candb.parse_dbc(track_dbc.replace('Open : 0|8', 'Open : 8|8'))!
	assert ch.learned_notes(other) == []
	moved := candb.parse_dbc(track_dbc.replace('Pressed : 0|1', 'Pressed : 4|1'))!
	assert ch.learned_notes(moved) == [
		'body: learned: the databases have changed since the recording was read: DoorEvent is defined otherwise, and the track still sends the recorded bytes; create the rest bus from the recording again',
	]
	// under another id the track has nothing of it to send, and why is said
	renumbered := candb.parse_dbc(track_dbc.replace('BO_ 257', 'BO_ 300'))!
	assert ch.learned_notes(renumbered)[0] == 'body: learned: the databases have changed since the recording was read: DoorEvent is defined otherwise, and the track holds no occurrence of it as defined now; create the rest bus from the recording again'
	assert !ch.learned_notes(renumbered).any(it.ends_with('no occurrence of DoorEvent'))
	// of two messages of the name, the one the track holds is the one asked about
	twice := candb.merge_dbs([
		candb.parse_dbc('BO_ 512 DoorEvent: 1 Door\n SG_ Else : 0|8@1+ (1,0) [0|255] "" Body\n')!,
		was,
	])
	assert bare.with_layouts(twice, track).messages[0].layout == key
	assert ch.learned_notes(twice) == []
	// a file that does not say how the message was laid out is not judged
	assert Channel{
		...ch
		profile: bare
	}.learned_notes(moved) == []
	assert track_refusal('messages:\n  - message: A\n    layout: 1234567890123456\n') == 'A: layout: 1234567890123456 is not text: quote it'
}

// A J1939 database: Faults is 20 bytes to every node, on no cycle.
const haul_dbc = 'VERSION ""
BU_: SUT Truck
BO_ 2566844672 Status: 8 Truck
 SG_ Wide : 0|16@1+ (1,0) [0|65535] "" SUT
BO_ 2566834688 Faults: 20 Truck
 SG_ Lamp : 0|8@1+ (1,0) [0|255] "" SUT
BA_DEF_ BO_ "VFrameFormat" ENUM "StandardCAN","ExtendedCAN","reserved","J1939PG";
BA_DEF_DEF_ "VFrameFormat" "J1939PG";
'

// A transfer of Faults from 0x00 with a Status frame inside it, one of a group the database
// does not define, one whose second packet is missing, and a packet of no transfer.
const haul_log = '(0.100000) t 1CECFF00#20140003FFCAFE00
(0.150000) t 1CEBFF00#0140414243444546
(0.160000) t 18FEF100#0700000000000000
(0.200000) t 1CEBFF00#024748494A4B4C4D
(0.250000) t 1CEBFF00#034E4F50515253FF
(0.500000) t 1CECFF00#20090002FF11FF00
(0.500000) t 1CEBFF00#0101020304050607
(0.500000) t 1CEBFF00#020809FFFFFFFFFF
(0.800000) t 1CECFF00#20140003FFCAFE00
(0.800000) t 1CEBFF00#0140414243444546
(0.800000) t 1CEBFF00#034E4F50515253FF
(0.900000) t 1CEB1000#0101020304050607
'

fn test_a_transfer_in_a_track_is_its_message_on_a_j1939_row() {
	db := candb.parse_dbc(haul_dbc)!
	t, past := track_of(haul_log, 1)
	assert past == 0 && t.frames.len == 12
	whole, broken := t.rejoined(db)
	assert broken == 1
	// the message at its announcement, before the frame recorded inside the transfer; the group
	// the database does not define under the id a frame of it would carry; the packet of no
	// transfer as the frame it is
	assert whole.frames.map(it.id) == [u32(0x18FECA00), 0x18FEF100, 0x1CFF1100, 0x1CEB1000]
	assert whole.frames.map(it.at_ms) == [100.0, 160.0, 500.0, 900.0]
	// a transfer says where it went, here to every node
	assert whole.frames.map(it.to) == [0xFF, -1, 0xFF, -1]
	assert whole.frames[0].data == []u8{len: 20, init: u8(0x40 + index)}
	assert whole.frames[2].data == [u8(1), 2, 3, 4, 5, 6, 7, 8, 9]
	// a row whose databases declare no J1939 message sends its frames as they are
	plain, none_broken := t.rejoined(candb.parse_dbc(track_dbc)!)
	assert plain == t && none_broken == 0
	// said under the row: the transfer that is not whole, and what is no tracked message's — the
	// transfer of the other group and the packet of none
	ch := Channel{
		name:    'truck'
		track:   t
		profile: Learned{
			messages: [LearnedMsg{
				message: 'Faults'
				track:   true
			}, LearnedMsg{
				message: 'Status'
				track:   true
			}]
		}
	}
	assert ch.learned_notes(db) == [
		'truck: learned: the track holds 2 frames of no tracked message, not sent',
		'truck: learned: the track holds 1 transfer that is not whole, not sent',
	]
}

// A CAN TP transfer in a track — the frames on the id of a message its database carries by
// CAN TP — is one frame of that message, whole, where it began; a Flow Control frame is left
// out, and so is a transfer cut short, which is counted.
fn test_a_can_tp_transfer_in_a_track_is_its_message() {
	db := candb.parse_dbc('BU_: A B\nBO_ 560 List: 12 A\nBO_ 561 List_FC: 8 B\nBO_ 576 Tick: 2 A\nBA_DEF_ BO_ "CanTpFcFrameId" HEX 0 4294967295;\nBA_ "CanTpFcFrameId" BO_ 560 561;\n')!
	// the last line is a CAN-FD frame on the message's id: the message itself, as its file says
	t, _ := track_of('(0.100000) b 230#100C030102030405\n(0.101000) b 231#3000000000000000\n(0.102000) b 240#0102\n(0.103000) b 230#21060708090A0B00\n(0.500000) b 230#100C030102030405\n(0.900000) b 230#0411223344000000\n(0.950000) b 230##00011223344556677\n',
		2)
	whole, cut := t.rejoined(db)
	assert cut == 1
	assert whole.frames.map('${it.at_ms} ${it.id:x} ${it.data.hex()} ${it.tp}') == [
		'100.0 230 030102030405060708090a0b true',
		'102.0 240 0102 false',
		'900.0 230 11223344 true',
		'950.0 230 0011223344556677 false',
	]
	back, _ := track_of(whole.to_log('b'), 2)
	assert back.frames.last().fd && back.frames.last().data.len == 8
	// a database that carries nothing by CAN TP leaves the track as it is
	plain := candb.parse_dbc('BU_: A\nBO_ 560 List: 8 A\n')!
	same, none_cut := t.rejoined(plain)
	assert none_cut == 0 && same.frames.len == t.frames.len
}

fn test_of_several_databases_the_first_definition_of_an_identity_decides_what_is_carried() {
	carried := candb.parse_dbc('BU_: A B\nBO_ 560 List: 12 A\nBO_ 561 List_FC: 8 B\nBA_DEF_ BO_ "CanTpFcFrameId" HEX 0 4294967295;\nBA_ "CanTpFcFrameId" BO_ 560 561;\n')!
	plain := candb.parse_dbc('BU_: A\nBO_ 560 Short: 8 A\nBO_ 576 Tick: 2 A\n')!
	one := tp_rejoiner(carried, plain)
	assert one.carries(0x230, false) && !one.carries(0x240, false)
	// the file that names 0x230 first gives it eight bytes and no transport
	other := tp_rejoiner(plain, carried)
	assert other.idle()
	assert tp_rejoiner().idle()
}

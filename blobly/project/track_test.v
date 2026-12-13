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

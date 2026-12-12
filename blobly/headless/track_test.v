module headless

import os
import sync
import time
import blobly.transport

@[heap]
struct TrackSaid {
mut:
	mu    sync.Mutex
	lines []string
}

// A row whose learned file names a track sends the tracked message at the recorded occurrences,
// the span over again, and not on the cycle its database states.
fn test_a_rows_track_sends_its_messages_when_the_recording_did() {
	dir := os.join_path(os.temp_dir(), 'blobly_headless_track_${os.getpid()}')
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, 'body.dbc'), 'BU_: Sut Body
BO_ 256 Event: 2 Body
 SG_ Kind : 0|8@1+ (1,0) [0|255] "" Sut
 SG_ Arg : 8|8@1+ (1,0) [0|255] "" Sut
BO_ 258 Tick: 1 Body
 SG_ T : 0|8@1+ (1,0) [0|255] "" Sut
BA_DEF_ BO_ "GenMsgCycleTime" INT 0 60000;
BA_DEF_DEF_ "GenMsgCycleTime" 0;
BA_ "GenMsgCycleTime" BO_ 256 20;
BA_ "GenMsgCycleTime" BO_ 258 100;
')!
	os.write_file(os.join_path(dir, 'body.yaml'), 'track: { file: body.log, span_s: 0.4 }
messages:
  - message: Event
    track: true
')!
	os.write_file(os.join_path(dir, 'body.log'), '(0.050000) can1 100#0105
(0.150000) can1 100#0200
(0.200000) can1 102#07
')!
	path := os.join_path(dir, 'track.blobnet')
	os.write_file(path, 'project:
  name: track
  version: 16
  under_test: [Sut]
buses:
  - name: body
    adapter: virtual
    address: TRACK_HL
    databases: [body.dbc]
    learned: body.yaml
')!
	mut said := &TrackSaid{}
	note := fn [mut said] (s string) {
		said.mu.lock()
		said.lines << s
		said.mu.unlock()
	}
	o := Options{
		out: note
		err: note
	}
	proj := load(path, o)!
	mut bus := transport.open('inproc:TRACK_HL')!
	mut r := start(proj, path, o)!
	defer {
		r.stop()
		bus.close()
	}
	mut events := []string{}
	mut ticks := 0
	deadline := time.ticks() + 1000
	for time.ticks() < deadline {
		f := bus.recv(10) or { continue }
		if f.id == 0x100 {
			events << f.data.hex()
		} else if f.id == 0x102 {
			ticks++
		}
	}
	// two occurrences every 0.4 s: 4 to 6 in a second, where its declared 20 ms cycle would be 50
	assert events.len >= 4 && events.len <= 6, events.str()
	for i, e in events {
		assert e == if i % 2 == 0 { '0105' } else { '0200' }, events.str()
	}
	assert ticks >= 6, 'a message the track does not send keeps its cycle'
	said.mu.lock()
	lines := said.lines.clone()
	said.mu.unlock()
	assert lines.any(it.contains('body: learned: the track holds 1 frame of no tracked message, not sent')), lines.str()
}

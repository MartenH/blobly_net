module headless

import os
import sync
import time
import blobly.j1939
import blobly.transport

@[heap]
struct TrackSaid {
mut:
	mu    sync.Mutex
	lines []string
}

// A row whose learned file names a track sends the tracked message as the track holds it, the
// span over again, and not on the cycle its database states.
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
	r.wait_ready(5000)
	// the recorded payloads in the recorded order, which no cycle of the database would send
	mut events := []string{}
	mut ticks := 0
	deadline := time.ticks() + 10000
	for events.len < 5 && time.ticks() < deadline {
		f := bus.recv(10) or { continue }
		if f.id == 0x100 {
			events << f.data.hex()
		} else if f.id == 0x102 {
			ticks++
		}
	}
	assert events == ['0105', '0200', '0105', '0200', '0105']
	assert ticks > 0, 'a message the track does not send keeps its cycle'
	said.mu.lock()
	lines := said.lines.clone()
	said.mu.unlock()
	assert lines.any(it.contains('body: learned: the track holds 1 frame of no tracked message, not sent')), lines.str()
}

// A transfer in a row's track goes out as the message it carries: the node's BAM, which a
// listener on the bus rejoins into the recorded payload.
fn test_a_transfer_in_a_rows_track_is_sent_as_its_message() {
	dir := os.join_path(os.temp_dir(), 'blobly_headless_track_tp_${os.getpid()}')
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, 'truck.dbc'), 'VERSION ""
BU_: Sut Truck
BO_ 2566834688 Faults: 20 Truck
 SG_ Lamp : 0|8@1+ (1,0) [0|255] "" Sut
BA_DEF_ BO_ "VFrameFormat" ENUM "StandardCAN","ExtendedCAN","reserved","J1939PG";
BA_DEF_DEF_ "VFrameFormat" "J1939PG";
')!
	os.write_file(os.join_path(dir, 'truck.yaml'), 'track: { file: truck.log, span_s: 5 }
messages:
  - message: Faults
    track: true
')!
	os.write_file(os.join_path(dir, 'truck.log'), '(0.050000) t 1CECFF00#20140003FFCAFE00
(0.050000) t 1CEBFF00#0140414243444546
(0.050000) t 1CEBFF00#024748494A4B4C4D
(0.050000) t 1CEBFF00#034E4F50515253FF
')!
	path := os.join_path(dir, 'haul.blobnet')
	os.write_file(path, 'project:
  name: haul
  version: 16
  under_test: [Sut]
buses:
  - name: truck
    adapter: virtual
    address: TRACK_TP_HL
    databases: [truck.dbc]
    learned: truck.yaml
')!
	quiet := fn (s string) {}
	o := Options{
		out: quiet
		err: quiet
	}
	proj := load(path, o)!
	mut bus := transport.open('inproc:TRACK_TP_HL')!
	mut r := start(proj, path, o)!
	defer {
		r.stop()
		bus.close()
	}
	r.wait_ready(5000)
	mut tp := j1939.Reassembler{}
	mut done := []j1939.Assembled{}
	t0 := time.ticks()
	for done.len == 0 && time.ticks() - t0 < 4000 {
		f := bus.recv(10) or { continue }
		done << tp.feed(f, f64(time.ticks() - t0)).done
	}
	assert done.len == 1
	assert done[0].pgn == 0xFECA && done[0].sa == 0x00 && done[0].bam
	assert done[0].data == []u8{len: 20, init: u8(0x40 + index)}
}

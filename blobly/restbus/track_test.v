module restbus

import blobly.candb
import blobly.canlog
import blobly.j1939
import blobly.project
import blobly.replay
import blobly.transport
import os

// The cabin bus: Chime and Guarded come on no cycle (the database gives them none), DoorState
// on its own, Mine is the ECU under test's. The rear bus: one cyclic message.
const chime_dbc = 'VERSION ""
BU_: SUT Door
BO_ 768 Chime: 2 Door
 SG_ Tone : 0|8@1+ (1,0) [0|255] "" SUT
 SG_ Repeat : 8|8@1+ (1,0) [0|255] "" SUT
BO_ 769 DoorState: 1 Door
 SG_ Open : 0|1@1+ (1,0) [0|1] "" SUT
BO_ 770 Mine: 1 SUT
 SG_ Ask : 0|8@1+ (1,0) [0|255] "" Door
BA_DEF_ BO_ "GenMsgCycleTime" INT 0 65535;
BA_DEF_DEF_ "GenMsgCycleTime" 0;
BA_ "GenMsgCycleTime" BO_ 769 100;
'

const back_dbc = 'VERSION ""
BU_: SUT Tail
BO_ 1024 Lamp: 1 Tail
 SG_ On : 0|1@1+ (1,0) [0|1] "" SUT
BA_DEF_ BO_ "GenMsgCycleTime" INT 0 65535;
BA_DEF_DEF_ "GenMsgCycleTime" 0;
BA_ "GenMsgCycleTime" BO_ 1024 100;
'

// chimes is when the cabin bus carries Chime, and what in it.
const chimes = [[1.25, 1, 2], [1.26, 1, 1], [2.75, 3, 0], [3.0, 1, 2]]

// chimed writes the databases and a recording of the two buses to a folder of its own, and
// returns it: the rear bus (can2) from 0.5 s to 3.4 s, the cabin one (can1) from 1.0 s, with
// Chime at `chimes`, a remote frame of its id, and the ECU under test's Mine on no cycle too.
fn chimed(name string) string {
	dir := os.join_path(os.vtmp_dir(), 'restbus_track_${name}_${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir) or { panic(err) }
	os.write_file(os.join_path(dir, 'cabin.dbc'), chime_dbc) or { panic(err) }
	os.write_file(os.join_path(dir, 'rear.dbc'), back_dbc) or { panic(err) }
	mut es := []canlog.LogEntry{}
	for i in 0 .. 30 {
		es << canlog.LogEntry{
			t_s:   0.5 + f64(i) * 0.1
			iface: 'can2'
			frame: transport.CanFrame{
				id:   1024
				data: [u8(0)]
			}
		}
	}
	for i in 0 .. 20 {
		es << canlog.LogEntry{
			t_s:   1.0 + f64(i) * 0.1
			iface: 'can1'
			frame: transport.CanFrame{
				id:   769
				data: [u8(0)]
			}
		}
	}
	for c in chimes {
		es << canlog.LogEntry{
			t_s:   c[0]
			iface: 'can1'
			frame: transport.CanFrame{
				id:   768
				data: [u8(c[1]), u8(c[2])]
			}
		}
	}
	es << canlog.LogEntry{
		t_s:   2.0
		iface: 'can1'
		frame: transport.CanFrame{
			id:   768
			rtr:  true
			data: [u8(0), 0]
		}
	}
	for at in [1.1, 1.9, 2.05] {
		es << canlog.LogEntry{
			t_s:   at
			iface: 'can1'
			frame: transport.CanFrame{
				id:   770
				data: [u8(7)]
			}
		}
	}
	es.sort(a.t_s < b.t_s)
	os.write_file(os.join_path(dir, 'drive.log'), es.map(canlog.format_line(it)).join('\n') + '\n') or {
		panic(err)
	}
	return dir
}

fn chime_plan(dir string) Plan {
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

fn chime_sources(dir string) []Source {
	return [
		Source{'cabin', candb.load_dbc_file(os.join_path(dir, 'cabin.dbc')) or { panic(err) }},
		Source{'rear', candb.load_dbc_file(os.join_path(dir, 'rear.dbc')) or { panic(err) }},
	]
}

// near is whether two times in ms are one, to the microsecond a log line holds.
fn near(a f64, b f64) bool {
	return a - b < 0.002 && b - a < 0.002
}

fn test_the_frames_of_a_message_on_no_cycle_are_its_bus_s_track() {
	dir := chimed('cover')
	defer {
		os.rmdir_all(dir) or {}
	}
	r := cover_file(os.join_path(dir, 'drive.log'), Options{
		under_test: ['SUT']
		sources:    chime_sources(dir)
		learn:      true
	})!
	cabin := r.buses.filter(it.bus == 'can1')[0]
	rear := r.buses.filter(it.bus == 'can2')[0]
	// Chime is the track's; Mine, on no cycle too, is the ECU under test's and nobody's to send
	assert cabin.learnt.tracked == [Tracked{768, false, 768, false, false}]
	assert cabin.learnt.messages == [project.LearnedMsg{
		message: 'Chime'
		track:   true
	}]
	// its frames, each at its time from the recording's first frame on any bus read (0.5 s),
	// the remote frame of its id left out
	assert cabin.track.frames.len == chimes.len
	for i, c in chimes {
		f := cabin.track.frames[i]
		assert near(f.at_ms, (c[0] - 0.5) * 1000), '${f.at_ms}'
		assert f.id == 768 && !f.ext && f.data == [u8(c[1]), u8(c[2])]
	}
	// one span for every bus, past the last frame of any (3.4 s): the tracks loop in step
	assert cabin.track.span_ms == 2901 && rear.track.span_ms == 2901
	assert rear.learnt.tracked.len == 0 && rear.track.frames.len == 0
	// a bus's track takes so many frames and no more: where it is full the tracks of every bus
	// end, and the report says how much of the recording they hold
	cut := cover_file(os.join_path(dir, 'drive.log'), Options{
		under_test: ['SUT']
		sources:    chime_sources(dir)
		learn:      true
		track_cap:  3
	})!
	short := cut.buses.filter(it.bus == 'can1')[0]
	assert short.track.frames.len == 3 && short.track.span_ms == 2251
	assert near(cut.tracks_s * 1000, 2250) && r.tracks_s == 0
	assert short.learnt == cabin.learnt, 'what the bus learned is the whole recording\'s'
	assert tracked_words(2, 0, 3, 'bench/cabin.log', 2.31) == "2 messages that came on no cycle (3 frames in bench/cabin.log, the recording's first 2.3 s)"
	assert tracked_words(1, 0, 1, 'b.log', 0) == '1 message that came on no cycle (1 frame in b.log)'
	assert tracked_words(1, 2, 9, 'b.log', 0) == '1 message that came on no cycle and 2 that came as transfers (9 frames in b.log)'
	assert tracked_words(0, 1, 4, 'b.log', 0) == '1 message that came as transfers (4 frames in b.log)'
	// a report that does not learn holds none
	plain := cover_file(os.join_path(dir, 'drive.log'), Options{
		under_test: ['SUT']
		sources:    chime_sources(dir)
	})!
	assert plain.buses.all(it.track.frames.len == 0 && it.track.span_ms == 0)
}

fn test_a_created_rest_bus_gets_the_track_beside_its_profile() {
	dir := chimed('create')
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'bench.blobnet')
	c := create_at(path, chime_plan(dir))!
	assert c.profiles.len == 1
	assert c.profiles[0].file == 'bench/cabin.yaml' && c.profiles[0].track_file == 'bench/cabin.log'
	assert c.profiles[0].learned.track_file == 'cabin.log' && c.profiles[0].learned.track_s == 2.901
	assert c.profiles[0].track == '(0.750000) can1 300#0102
(0.760000) can1 300#0101
(2.250000) can1 300#0300
(2.500000) can1 300#0102
'
	assert 'cabin: learned from recorded bus can1 (2.0 s, 28 frames): 1 message that came on no cycle (4 frames in bench/cabin.log), in bench/cabin.yaml' in c.notes
	assert !os.exists(path) && !os.exists(os.join_path(dir, 'bench'))
	c.write(path, false)!
	// the project read back is the project made: the track's frames on the row, nothing to say
	p := project.load(path)!
	assert p.notes == []
	assert p.channels[0].track.frames.len == 4 && p.channels[0].track.span_ms == 2901
	assert p.channels[0].track == c.project.channels[0].track
	assert p.channels[1].track.frames.len == 0
	chime := p.channels[0].row_db(candb.load_dbc_file(os.join_path(dir, 'cabin.dbc'))!).message_named('Chime') or {
		panic('no Chime')
	}
	assert chime.by_track
	// a track in the way is kept unless told otherwise, and then nothing is written
	os.rm(path)!
	os.rm(os.join_path(dir, 'bench', 'cabin.yaml'))!
	os.write_file(os.join_path(dir, 'bench', 'cabin.log'), 'mine\n')!
	c.write(path, false) or {
		assert err.msg() == '${os.join_path(dir, 'bench/cabin.log')} exists; name another project file, or say to overwrite it'
		assert !os.exists(path) && !os.exists(os.join_path(dir, 'bench', 'cabin.yaml'))
		assert os.read_file(os.join_path(dir, 'bench', 'cabin.log'))! == 'mine\n'
		c.write(path, true)!
		assert os.read_file(os.join_path(dir, 'bench', 'cabin.log'))! == c.profiles[0].track
		return
	}
	assert false, 'the track exists'
}

// A J1939 database spells Status at source address 0x00; the bus carries it from 0x21 at
// another priority, on no cycle.
const truck_dbc = 'VERSION ""
BU_: SUT Truck
BO_ 2566844672 Status: 8 Truck
 SG_ Wide : 0|16@1+ (1,0) [0|65535] "" SUT
BA_DEF_ BO_ "VFrameFormat" ENUM "StandardCAN","ExtendedCAN","reserved","J1939PG";
BA_ "VFrameFormat" BO_ 2566844672 3;
'

// a bus that learned nothing keeps its file name, so the next one's files are named as
// learned_files said before anything was read
fn test_a_bus_s_files_are_named_as_learned_files_says() {
	dir := chimed('named')
	defer {
		os.rmdir_all(dir) or {}
	}
	plan := Plan{
		under_test: ['SUT']
		buses:      [BusPlan{
			name:      'Bus'
			databases: [os.join_path(dir, 'rear.dbc')]
		}, BusPlan{
			name:      'bus'
			databases: [os.join_path(dir, 'cabin.dbc')]
		}]
		recording:  os.join_path(dir, 'drive.log')
	}
	path := os.join_path(dir, 'bench.blobnet')
	c := create_at(path, plan)!
	assert plan.learned_files(path) == ['bench/Bus.yaml', 'bench/Bus.log', 'bench/bus_2.yaml',
		'bench/bus_2.log']
	assert c.profiles.len == 1
	assert c.profiles[0].file == 'bench/bus_2.yaml' && c.profiles[0].track_file == 'bench/bus_2.log'
}

fn test_a_message_recorded_under_another_identity_is_tracked_under_the_database_s() {
	dir := os.join_path(os.vtmp_dir(), 'restbus_track_pgn_${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	mut lines := []string{}
	for i, at in [0.2, 0.25, 1.4, 3.0] {
		lines << canlog.format_line(canlog.LogEntry{
			t_s:   at
			iface: 'can0'
			frame: transport.CanFrame{
				id:       0x0CFEF121
				extended: true
				data:     [u8(i), 0, 0, 0, 0, 0, 0, 0]
			}
		})
	}
	os.write_file(os.join_path(dir, 'truck.log'), lines.join('\n') + '\n')!
	r := cover_file(os.join_path(dir, 'truck.log'), Options{
		under_test: ['SUT']
		sources:    [Source{'truck', candb.parse_dbc(truck_dbc)!}]
		learn:      true
	})!
	b := r.buses[0]
	assert b.learnt.tracked == [Tracked{0x0CFEF121, true, 0x18FEF100, true, false}]
	assert b.track.frames.map(it.id) == [u32(0x18FEF100)].repeat(4)
	assert b.track.frames.all(it.ext) && b.track.frames.map(it.data[0]) == [u8(0), 1, 2, 3]
	// from the first frame, so the first lies at 0
	assert b.track.frames[0].at_ms == 0 && b.track.span_ms == 2801
}

// A J1939 database with two messages past 8 bytes and no cycle: Faults to every node, Config to
// the node at 0x2A.
const haul_dbc = 'VERSION ""
BU_: SUT Truck
BO_ 2566844672 Status: 8 Truck
 SG_ Wide : 0|16@1+ (1,0) [0|65535] "" SUT
BO_ 2566834688 Faults: 20 Truck
 SG_ Lamp : 0|8@1+ (1,0) [0|255] "" SUT
BO_ 2565810688 Config: 12 Truck
 SG_ Mode : 0|8@1+ (1,0) [0|255] "" SUT
BA_DEF_ BO_ "VFrameFormat" ENUM "StandardCAN","ExtendedCAN","reserved","J1939PG";
BA_DEF_DEF_ "VFrameFormat" "J1939PG";
'

// hauled writes the J1939 fixture and a recording of it: Faults as a BAM from 0x21 with a
// Status frame inside it, Config as a connection from 0x31 the node at 0x2A answers — late, so
// only its clear-to-send keeps the connection open until the packets — and a second BAM the
// recording ends inside.
fn hauled(name string) string {
	dir := os.join_path(os.vtmp_dir(), 'restbus_track_${name}_${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir) or { panic(err) }
	os.write_file(os.join_path(dir, 'truck.dbc'), haul_dbc) or { panic(err) }
	faults := []u8{len: 20, init: u8(0x40 + index)}
	config := []u8{len: 12, init: u8(0x80 + index)}
	bam := j1939.transfer_frames(transport.CanFrame{
		id:       j1939.compose(6, 0xFECA, 0xFF, 0x21)
		extended: true
		data:     faults
	}) or { panic(err) }
	conn := j1939.transfer_frames(transport.CanFrame{
		id:       j1939.compose(6, 0xEF00, 0x2A, 0x31)
		extended: true
		data:     config
	}) or { panic(err) }
	answer := j1939.compose(7, 0xEC00, 0x31, 0x2A)
	mut es := []canlog.LogEntry{}
	es << at_s(0.50, bam[0])
	es << at_s(0.52, transport.CanFrame{
		id:       0x0CFEF121
		extended: true
		data:     [u8(7), 0, 0, 0, 0, 0, 0, 0]
	})
	es << at_s(0.55, bam[1])
	es << at_s(0.60, bam[2])
	es << at_s(0.65, bam[3])
	es << at_s(1.00, conn[0])
	es << at_s(1.90, transport.CanFrame{
		id:       answer
		extended: true
		data:     [u8(17), 2, 1, 0xFF, 0xFF, 0x00, 0xEF, 0x00] // clear to send both packets
	})
	es << at_s(2.00, bam[0])
	es << at_s(2.10, bam[1])
	es << at_s(2.30, conn[1])
	es << at_s(2.31, conn[2])
	es << at_s(2.32, transport.CanFrame{
		id:       answer
		extended: true
		data:     [u8(19), 12, 0, 2, 0xFF, 0x00, 0xEF, 0x00] // end of message
	})
	os.write_file(os.join_path(dir, 'haul.log'), es.map(canlog.format_line(it)).join('\n') + '\n') or {
		panic(err)
	}
	return dir
}

fn at_s(t f64, f transport.CanFrame) canlog.LogEntry {
	return canlog.LogEntry{
		t_s:   t
		iface: 'can0'
		frame: transport.CanFrame{
			id:       f.id
			extended: f.extended
			data:     f.data
		}
	}
}

// A message past 8 bytes comes as a transfer: each whole one is in the track as a transfer of
// the database's message, at the time it was announced, and reads back as that message.
fn test_a_transfer_is_tracked_as_the_database_s_message() {
	dir := hauled('tp')
	defer {
		os.rmdir_all(dir) or {}
	}
	db := candb.load_dbc_file(os.join_path(dir, 'truck.dbc'))!
	r := cover_file(os.join_path(dir, 'haul.log'), Options{
		under_test: ['SUT']
		sources:    [Source{'truck', db}]
		learn:      true
	})!
	b := r.buses[0]
	assert b.learnt.messages.map(it.message) == ['Status', 'Faults', 'Config']
	assert b.learnt.messages.all(it.track && it.values.len == 0)
	assert b.learnt.carried == [Carried{0xFECA, 0x21, 0x18FECA00, true},
		Carried{0xEF00, 0x31, 0x18EF2A00, true}]
	// the BAM from the database's source address, the Status frame recorded inside it after it,
	// the connection's request and packets to the database's node; the cut BAM is not there
	assert b.track.frames.map(it.id) == [u32(0x1CECFF00), 0x1CEBFF00, 0x1CEBFF00, 0x1CEBFF00,
		0x18FEF100, 0x1CEC2A00, 0x1CEB2A00, 0x1CEB2A00]
	assert b.track.frames.map(int(it.at_ms + 0.5)) == [0, 0, 0, 0, 20, 500, 500, 500]
	whole, broken := b.track.rejoined(db)
	assert broken == 0
	assert whole.frames.map(it.id) == [u32(0x18FECA00), 0x18FEF100, 0x18EF2A00]
	assert whole.frames[0].data == []u8{len: 20, init: u8(0x40 + index)}
	assert whole.frames[2].data == []u8{len: 12, init: u8(0x80 + index)}
	// the rest bus made of it: the note, the file, and the project read back with nothing to say
	path := os.join_path(dir, 'bench.blobnet')
	c := create_at(path, Plan{
		under_test: ['SUT']
		buses:      [BusPlan{
			databases: [os.join_path(dir, 'truck.dbc')]
		}]
		recording:  os.join_path(dir, 'haul.log')
	})!
	assert 'truck: learned from recorded bus can0 (1.8 s, 12 frames): 1 message that came on no cycle and 2 that came as transfers (8 frames in bench/truck.log), in bench/truck.yaml' in c.notes
	c.write(path, false)!
	p := project.load(path)!
	assert p.notes == []
	assert p.channels[0].track == c.project.channels[0].track
	assert p.channels[0].track.frames.map(it.id) == b.track.frames.map(it.id)
	assert p.channels[0].learned_notes(db) == []
}

// A J1939 database whose Faults is 8 bytes, as a database gives a message that is longer only
// with several faults active; Config goes to the node at 0x2A; Hours states a cycle.
const mixed_dbc = 'VERSION ""
BU_: SUT Truck
BO_ 2566834688 Faults: 8 Truck
 SG_ Lamp : 0|8@1+ (1,0) [0|255] "" SUT
BO_ 2565810688 Config: 12 Truck
 SG_ Mode : 0|8@1+ (1,0) [0|255] "" SUT
BO_ 2566841600 Hours: 20 Truck
 SG_ Total : 0|32@1+ (1,0) [0|4294967295] "" SUT
BA_DEF_ BO_ "VFrameFormat" ENUM "StandardCAN","ExtendedCAN","reserved","J1939PG";
BA_DEF_ BO_ "GenMsgCycleTime" INT 0 65535;
BA_DEF_DEF_ "VFrameFormat" "J1939PG";
BA_DEF_DEF_ "GenMsgCycleTime" 0;
BA_ "GenMsgCycleTime" BO_ 2566841600 1000;
'

// A transfer is in the track as the recording had it: one of a message that also came as
// single frames beside them, a broadcast as a broadcast whatever node the database addresses
// the message to, and from the address that sent whole ones, not the one that announced most.
// A transfer of a message sent on a cycle is an occurrence its values are learned from.
fn test_a_transfer_is_tracked_as_it_was_recorded() {
	dir := os.join_path(os.vtmp_dir(), 'restbus_track_mixed_${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, 'truck.dbc'), mixed_dbc)!
	single := transport.CanFrame{
		id:       0x18FECA21
		extended: true
		data:     [u8(4), 0, 0, 0, 0, 0, 0, 0]
	}
	faults := j1939.transfer_frames(transport.CanFrame{
		id:       j1939.compose(6, 0xFECA, 0xFF, 0x21)
		extended: true
		data:     []u8{len: 20, init: u8(0x40 + index)}
	})!
	hours := j1939.transfer_frames(transport.CanFrame{
		id:       j1939.compose(6, 0xFEE5, 0xFF, 0x21)
		extended: true
		data:     []u8{len: 20, init: u8(index)}
	})!
	cut := j1939.transfer_frames(transport.CanFrame{
		id:       j1939.compose(6, 0xEF00, 0x2A, 0x31)
		extended: true
		data:     []u8{len: 12}
	})!
	config := j1939.transfer_frames(transport.CanFrame{
		id:       j1939.compose(6, 0xEF00, 0xFF, 0x32)
		extended: true
		data:     []u8{len: 12, init: u8(0x80 + index)}
	})!
	mut es := [at_s(0.10, single), at_s(0.20, cut[0]), at_s(0.25, single)]
	for k, f in faults {
		es << at_s(0.50 + 0.01 * k, f)
	}
	for k, f in hours {
		es << at_s(0.60 + 0.01 * k, f)
	}
	es << at_s(0.90, cut[0])
	for k, f in config {
		es << at_s(1.00 + 0.01 * k, f)
	}
	es << at_s(1.30, single)
	os.write_file(os.join_path(dir, 'haul.log'), es.map(canlog.format_line(it)).join('\n') + '\n')!
	db := candb.load_dbc_file(os.join_path(dir, 'truck.dbc'))!
	r := cover_file(os.join_path(dir, 'haul.log'), Options{
		under_test: ['SUT']
		sources:    [Source{'truck', db}]
		learn:      true
	})!
	b := r.buses[0]
	assert b.learnt.messages.map(it.message) == ['Faults', 'Config', 'Hours']
	assert b.learnt.messages.map(it.track) == [true, true, false]
	assert b.learnt.tracked == [Tracked{0x18FECA21, true, 0x18FECA00, true, false},
		Tracked{0x18EFFF32, true, 0x18EF2A00, true, false}]
	assert b.learnt.carried == [Carried{0xFECA, 0x21, 0x18FECA00, false},
		Carried{0xEF00, 0x32, 0x18EF2A00, true}]
	// Hours keeps the database's cycle and learns the value its transfer carried
	assert b.learnt.messages[2].values == [project.LearnedValue{'Total', 0x03020100}]
	bam := [u32(0x1CECFF00), 0x1CEBFF00, 0x1CEBFF00]
	mut ids := [u32(0x18FECA00), 0x18FECA00]
	ids << bam
	ids << u32(0x1CEBFF00)
	ids << bam
	ids << u32(0x18FECA00)
	assert b.track.frames.map(it.id) == ids
	whole, broken := b.track.rejoined(db)
	assert broken == 0
	assert whole.frames.map(it.id) == [u32(0x18FECA00), 0x18FECA00, 0x18FECA00, 0x18EF2A00, 0x18FECA00]
	assert whole.frames.map(it.data.len) == [8, 8, 20, 12, 8]
	assert whole.frames.map(it.to) == [-1, -1, 0xFF, 0xFF, -1]
	path := os.join_path(dir, 'bench.blobnet')
	c := create_at(path, Plan{
		under_test: ['SUT']
		buses:      [BusPlan{
			databases: [os.join_path(dir, 'truck.dbc')]
		}]
		recording:  os.join_path(dir, 'haul.log')
	})!
	assert 'truck: learned from recorded bus can0 (1.2 s, 16 frames): 1 signal value, 1 message that came on no cycle and 1 that came as transfers (10 frames in bench/truck.log), in bench/truck.yaml' in c.notes
}

// A J1939 database whose Trip is 20 bytes and states no cycle; Own is the ECU under test's.
const trip_dbc = 'VERSION ""
BU_: SUT Truck
BO_ 2566844928 Own: 8 SUT
 SG_ Level : 0|8@1+ (1,0) [0|255] "" Truck
BO_ 2566841856 Trip: 20 Truck
 SG_ Dist : 0|16@1+ (1,0) [0|65535] "" SUT
BA_DEF_ BO_ "VFrameFormat" ENUM "StandardCAN","ExtendedCAN","reserved","J1939PG";
BA_DEF_DEF_ "VFrameFormat" "J1939PG";
'

// A whole transfer is an occurrence of its message: one that came as transfers on a cycle
// learns the cycle and its values like a message of one frame, and is not the track's.
fn test_a_message_that_came_as_transfers_on_a_cycle_learns_like_any() {
	dir := os.join_path(os.vtmp_dir(), 'restbus_track_trip_${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, 'truck.dbc'), trip_dbc)!
	trip := j1939.transfer_frames(transport.CanFrame{
		id:       j1939.compose(6, 0xFEE6, 0xFF, 0x21)
		extended: true
		data:     []u8{len: 20, init: u8(index)}
	})!
	// a frame of the ECU's own, which the bus is matched to its database by
	mut es := [
		at_s(0.4, transport.CanFrame{
			id:       0x18FEF200
			extended: true
			data:     []u8{len: 8}
		}),
	]
	for n in 0 .. 8 {
		for k, f in trip {
			es << at_s(0.5 + n + 0.01 * k, f)
		}
	}
	os.write_file(os.join_path(dir, 'haul.log'), es.map(canlog.format_line(it)).join('\n') + '\n')!
	db := candb.load_dbc_file(os.join_path(dir, 'truck.dbc'))!
	r := cover_file(os.join_path(dir, 'haul.log'), Options{
		under_test: ['SUT']
		sources:    [Source{'truck', db}]
		learn:      true
	})!
	l := r.buses[0].learnt
	assert l.messages == [
		project.LearnedMsg{
			message:  'Trip'
			cycle_ms: 1000
			values:   [project.LearnedValue{'Dist', 0x0100}]
		},
	]
	assert l.cycles == 1 && l.tracked == [] && l.carried == []
	assert r.buses[0].track.frames == []
}

// A message that came as single frames and as transfers is one message of the track, whichever
// came first and whatever priority its single frames have: a transfer's frames carry the
// transport protocol's priority, not the message's.
fn test_a_message_s_frames_and_transfers_are_tracked_together_whatever_the_priority() {
	db := candb.parse_dbc(mixed_dbc)!
	single := transport.CanFrame{
		id:       0x0CFECA21
		extended: true
		data:     [u8(4), 0, 0, 0, 0, 0, 0, 0]
	}
	faults := j1939.transfer_frames(transport.CanFrame{
		id:       j1939.compose(6, 0xFECA, 0xFF, 0x21)
		extended: true
		data:     []u8{len: 20, init: u8(0x40 + index)}
	})!
	for transfer_first in [true, false] {
		dir := os.join_path(os.vtmp_dir(), 'restbus_track_prio_${os.getpid()}')
		os.rmdir_all(dir) or {}
		os.mkdir_all(dir)!
		defer {
			os.rmdir_all(dir) or {}
		}
		at := if transfer_first { [0.8, 1.3, 0.5, 1.6] } else { [0.2, 1.3, 0.5, 1.6] }
		mut es := [at_s(at[0], single), at_s(at[1], single)]
		for start in at[2..] {
			for k, f in faults {
				es << at_s(start + 0.01 * k, f)
			}
		}
		es.sort(a.t_s < b.t_s)
		os.write_file(os.join_path(dir, 'haul.log'), es.map(canlog.format_line(it)).join('\n') + '\n')!
		r := cover_file(os.join_path(dir, 'haul.log'), Options{
			under_test: ['SUT']
			sources:    [Source{'truck', db}]
			learn:      true
		})!
		b := r.buses[0]
		assert b.learnt.messages.map(it.message) == ['Faults']
		assert b.learnt.tracked == [Tracked{0x0CFECA21, true, 0x18FECA00, true, false}]
		assert b.learnt.carried == [Carried{0xFECA, 0x21, 0x18FECA00, false}]
		whole, broken := b.track.rejoined(db)
		assert broken == 0
		assert whole.frames.map(it.data.len).sorted() == [8, 8, 20, 20]
	}
	// single frames at two priorities are two identities, the track holding the one with the
	// most frames; the transfers are that one's too, though they were filed with the other.
	// Hours, sent on the database's cycle, came the same way with a transfer longer than the
	// database gives it: counted
	dir := os.join_path(os.vtmp_dir(), 'restbus_track_prio2_${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	mut es := [
		at_s(0.1, transport.CanFrame{
			...single
			id: 0x18FECA21
		}),
	]
	for k, f in faults {
		es << at_s(0.5 + 0.01 * k, f)
	}
	for at in [0.8, 1.3, 1.6] {
		es << at_s(at, single)
	}
	es << at_s(2.0, transport.CanFrame{
		...single
		id: 0x18FEE521
	})
	for k, f in j1939.transfer_frames(transport.CanFrame{
		id:       j1939.compose(6, 0xFEE5, 0xFF, 0x21)
		extended: true
		data:     []u8{len: 24}
	})! {
		es << at_s(2.1 + 0.01 * k, f)
	}
	for at in [2.3, 2.5, 2.7] {
		es << at_s(at, transport.CanFrame{
			...single
			id: 0x0CFEE521
		})
	}
	os.write_file(os.join_path(dir, 'haul.log'), es.map(canlog.format_line(it)).join('\n') + '\n')!
	r := cover_file(os.join_path(dir, 'haul.log'), Options{
		under_test: ['SUT']
		sources:    [Source{'truck', db}]
		learn:      true
	})!
	b := r.buses[0]
	assert b.learnt.tracked == [Tracked{0x0CFECA21, true, 0x18FECA00, true, false}]
	assert b.learnt.carried == [Carried{0xFECA, 0x21, 0x18FECA00, false}]
	assert b.learnt.misfits == 1
	whole, _ := b.track.rejoined(db)
	assert whole.frames.map(it.data.len) == [20, 8, 8, 8]
}

// The simulation sends a message from the database. One that came as transfers the database's
// message would not go out as — longer here — stays the track's though it came on a cycle,
// where the database gives it none; with a cycle there it is sent as the database says, and
// said.
fn test_a_transfer_the_database_would_not_send_is_the_track_s_or_said() {
	dir := os.join_path(os.vtmp_dir(), 'restbus_track_odd_${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, 'truck.dbc'), mixed_dbc + 'BO_ 2566844928 Own: 8 SUT\n SG_ Level : 0|8@1+ (1,0) [0|255] "" Truck\n')!
	faults := j1939.transfer_frames(transport.CanFrame{
		id:       j1939.compose(6, 0xFECA, 0xFF, 0x00)
		extended: true
		data:     []u8{len: 20, init: u8(0x40 + index)}
	})!
	hours := j1939.transfer_frames(transport.CanFrame{
		id:       j1939.compose(6, 0xFEE5, 0xFF, 0x00)
		extended: true
		data:     []u8{len: 24, init: u8(index)}
	})!
	// a frame of the ECU's own, which the bus is matched to its database by
	mut es := [
		at_s(0.4, transport.CanFrame{
			id:       0x18FEF200
			extended: true
			data:     []u8{len: 8}
		}),
	]
	for n in 0 .. 8 {
		for k, f in faults {
			es << at_s(0.5 + n + 0.01 * k, f)
		}
		for k, f in hours {
			es << at_s(0.7 + n + 0.01 * k, f)
		}
	}
	os.write_file(os.join_path(dir, 'haul.log'), es.map(canlog.format_line(it)).join('\n') + '\n')!
	c := create_at(os.join_path(dir, 'bench.blobnet'), Plan{
		under_test: ['SUT']
		buses:      [BusPlan{
			databases: [os.join_path(dir, 'truck.dbc')]
		}]
		recording:  os.join_path(dir, 'haul.log')
	})!
	l := c.project.channels[0].profile
	truck := candb.load_dbc_file(os.join_path(dir, 'truck.dbc'))!
	assert l.messages == [
		project.LearnedMsg{
			message: 'Faults'
			track:   true
			layout:  truck.message_named('Faults')?.payload_key()
		},
		project.LearnedMsg{
			message: 'Hours'
			values:  [project.LearnedValue{'Total', 0x03020100}]
		},
	]
	whole, broken := c.project.channels[0].track.rejoined(truck)
	assert broken == 0
	assert whole.frames.map(it.data.len) == []int{len: 8, init: 20}
	assert 'truck: 1 message came as transfers of another length, or to another address, than the database gives: sent as the database says' in c.notes
}

// A large recording is read as a stream: its tracks are the ones the loaded recording gives.
fn test_a_streamed_recording_s_tracks_are_a_loaded_one_s() {
	root := os.join_path(os.dir(@FILE), '..', '..')
	mut tracked := 0
	for name in ['two_buses.mf4', 'both_dirs.mf4', 'demo.mf4'] {
		path := os.join_path(root, 'samples', name)
		// a database of the recording's own ids, none given a cycle
		mut text := 'VERSION ""\n\nNS_ :\n\nBS_:\n\nBU_: SUT Peer\n\n'
		mut seen := map[u64]bool{}
		log, _ := replay.load(path)!
		for i in 0 .. log.len() {
			f := log.frame(i)
			k := wire_key(f.id, f.extended)
			if k in seen || f.rtr {
				continue
			}
			seen[k] = true
			id := if f.extended { f.id | 0x80000000 } else { f.id }
			text += 'BO_ ${id} M${seen.len}: 8 ${if seen.len % 3 == 0 { 'SUT' } else { 'Peer' }}\n\n'
		}
		o := Options{
			under_test: ['SUT']
			sources:    [Source{'own.dbc', candb.parse_dbc(text)!}]
			learn:      true
		}
		streamed := cover_file_at(path, o, 0)!
		loaded := cover_file_at(path, o, 1 << 20)!
		assert streamed.buses.map(it.track) == loaded.buses.map(it.track), name
		for b in streamed.buses {
			tracked += b.track.frames.len
		}
	}
	assert tracked > 0
}

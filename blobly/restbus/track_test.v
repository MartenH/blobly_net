module restbus

import blobly.candb
import blobly.canlog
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
	assert cabin.learnt.tracked == [Tracked{768, false, 768, false}]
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
	assert tracked_words(2, 3, 'bench/cabin.log', 2.31) == "2 messages that came on no cycle (3 frames in bench/cabin.log, the recording's first 2.3 s)"
	assert tracked_words(1, 1, 'b.log', 0) == '1 message that came on no cycle (1 frame in b.log)'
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
	assert b.learnt.tracked == [Tracked{0x0CFEF121, true, 0x18FEF100, true}]
	assert b.track.frames.map(it.id) == [u32(0x18FEF100)].repeat(4)
	assert b.track.frames.all(it.ext) && b.track.frames.map(it.data[0]) == [u8(0), 1, 2, 3]
	// from the first frame, so the first lies at 0
	assert b.track.frames[0].at_ms == 0 && b.track.span_ms == 2801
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

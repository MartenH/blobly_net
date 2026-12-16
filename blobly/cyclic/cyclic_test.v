module cyclic

import time
import blobly.candb
import blobly.j1939
import blobly.transport

// frames_within is what `rx` hears of id `id` for `ms`.
fn frames_within(mut rx transport.Bus, id u32, ms int) []transport.CanFrame {
	until := time.ticks() + ms
	mut out := []transport.CanFrame{}
	for time.ticks() < until {
		f := rx.recv(10) or { continue }
		if f.id == id {
			out << f
		}
	}
	return out
}

fn test_a_raw_sender_is_heard_at_its_period_and_takes_an_update() {
	mut rx := transport.open('inproc:CYC1')!
	defer {
		rx.close()
	}
	mut s := start(transport.open('inproc:CYC1')!, Spec{
		id:        0x123
		data:      [u8(1), 2]
		period_ms: 20
	}, Life{})!
	got := frames_within(mut rx, 0x123, 210)
	// a first frame at once, then one per 20 ms, never a burst: about 11 in 210 ms
	assert got.len >= 5 && got.len <= 12, '${got.len} frames'
	assert got[0].data == [u8(1), 2]
	s.set_data([u8(9)])!
	time.sleep(60 * time.millisecond)
	for {
		rx.recv(0) or { break } // what went out before the update
	}
	later := frames_within(mut rx, 0x123, 60)
	assert later.len > 0 && later.all(it.data == [u8(9)])
	assert s.stop()
	i := s.info()
	assert !i.running && i.sent >= 6 && i.failed == 0
	for {
		rx.recv(0) or { break } // what went out before the stop
	}
	// stopped: nothing more
	assert frames_within(mut rx, 0x123, 60).len == 0
}

fn test_a_period_change_applies_from_the_next_frame() {
	mut rx := transport.open('inproc:CYC2')!
	defer {
		rx.close()
	}
	mut s := start(transport.open('inproc:CYC2')!, Spec{
		id:        0x10
		period_ms: 1000
	}, Life{})!
	assert frames_within(mut rx, 0x10, 100).len == 1 // the first, at once
	s.set_period(10)!
	n := frames_within(mut rx, 0x10, 200).len
	assert n >= 5, '${n} frames at 10 ms'
	assert s.stop()
}

fn test_a_message_sender_encodes_its_values_and_stamps_its_e2e() {
	db := candb.parse_dbc('VERSION ""
BU_: A
BO_ 256 M: 8 A
 SG_ Speed : 0|16@1+ (0.5,0) [0|1000] "km/h" A
 SG_ Ctr : 16|4@1+ (1,0) [0|15] "" A
 SG_ Crc : 24|8@1+ (1,0) [0|255] "" A
BA_DEF_ BO_ "E2ECounterSignal" STRING ;
BA_DEF_ BO_ "E2ECrcSignal" STRING ;
BA_DEF_ BO_ "E2EProfile" STRING ;
BA_DEF_ BO_ "E2EDataId" INT 0 65535;
BA_ "E2ECounterSignal" BO_ 256 "Ctr";
BA_ "E2ECrcSignal" BO_ 256 "Crc";
BA_ "E2EProfile" BO_ 256 "P01";
BA_ "E2EDataId" BO_ 256 66;
')!
	m := db.message_named('M') or { panic('no M') }
	assert m.e2e_declared()
	mut rx := transport.open('inproc:CYC3')!
	defer {
		rx.close()
	}
	mut s := start(transport.open('inproc:CYC3')!, Spec{
		by_message: true
		message:    m
		values:     {
			'Speed': 50.0
		}
		period_ms:  10
	}, Life{})!
	got := frames_within(mut rx, 0x100, 80)
	assert got.len >= 3
	speed := m.signal_named('Speed') or { panic('') }
	ctr := m.signal_named('Ctr') or { panic('') }
	assert got.all(speed.physical(it.data) == 50.0)
	// its counter moves frame by frame, from 0
	assert ctr.physical(got[0].data) == 0 && ctr.physical(got[1].data) == 1
	s.set_values({
		'Speed': 12.5
	})!
	time.sleep(30 * time.millisecond)
	for {
		rx.recv(0) or { break }
	}
	assert frames_within(mut rx, 0x100, 40).all(speed.physical(it.data) == 12.5)
	s.set_values({
		'Nope': 1.0
	}) or { assert err.msg().contains('unknown signal "Nope"') }
	s.set_data([u8(1)]) or { assert err.msg().contains('takes signal values') }
	assert s.stop()
	// stopped, it takes no change
	s.set_period(999) or { assert err.msg() == stopped_note }
	assert s.info().period_ms == 10
}

fn test_a_spec_no_sender_could_send_is_refused() {
	for sp in [Spec{
		period_ms: 0
	}, Spec{
		period_ms: max_period_ms + 1
	}, Spec{
		period_ms: 10
		data:      []u8{len: 65}
	}, Spec{
		period_ms: 10
		data:      []u8{len: 9}
		format:    .classic
	}, Spec{
		period_ms: 10
		id:        0x800 // past an 11-bit id
	}, Spec{
		period_ms: 10
		id:        0x2000_0000 // past a 29-bit id
		ext:       true
	}] {
		start(transport.open('inproc:CYC4')!, sp, Life{}) or { continue }
		assert false, 'started ${sp}'
	}
}

fn test_a_value_for_a_signal_with_no_number_is_refused() {
	db := candb.parse_dbc('BO_ 1280 ConfigData: 24 A\n SG_ Mode : 0|8@1+ (1,0) [0|255] "" A\n SG_ Key : 8|128@1+ (1,0) [0|0] "" A\n')!
	m := db.message_named('ConfigData') or { panic('no ConfigData') }
	sp := Spec{
		by_message: true
		message:    m
		values:     {
			'Key': 1.0
		}
		period_ms:  10
	}
	sp.check() or {
		assert err.msg() == 'Key is 128 bits wide: a value is encoded into 1 .. 64'
		return
	}
	assert false, 'a value for Key was taken'
}

fn test_its_owner_ending_ends_it_and_is_told() {
	mut o := &Owner{
		running: true
	}
	mut s := start(transport.open('inproc:CYC5')!, Spec{
		period_ms: 5
	}, Life{
		running: fn [o] () bool {
			return o.running
		}
		ended:   fn [mut o] () {
			o.ended++
		}
	})!
	time.sleep(20 * time.millisecond)
	o.running = false
	assert s.wait_out(time.sys_mono_now() + 1_000_000_000)
	assert o.ended == 1
	assert !s.info().running
	// a stop after is answered at once
	assert s.stop()
	assert o.ended == 1
}

fn test_a_refused_send_is_counted_and_said() {
	// every send refused: counted, the last refusal kept, the sender going on
	mut s := start(&RefusingBus{}, Spec{
		period_ms: 5
	}, Life{})!
	time.sleep(40 * time.millisecond)
	i := s.info()
	assert i.running && i.failed >= 3 && i.sent == 0 && i.error == 'refused'
	assert s.stop()
}

fn test_stop_all_ends_every_sender_in_one_bound() {
	mut ss := []&Sender{}
	for _ in 0 .. 3 {
		ss << start(transport.open('inproc:CYC6')!, Spec{
			period_ms: 10
		}, Life{})!
	}
	t0 := time.ticks()
	assert stop_all(mut ss) == 0
	assert time.ticks() - t0 < 500
	assert ss.all(!it.info().running)
}

struct RefusingBus {}

fn (mut b RefusingBus) send(_ transport.CanFrame) ! {
	return error('refused')
}

fn (mut b RefusingBus) recv(_ int) !transport.CanFrame {
	return error('timeout')
}

fn (mut b RefusingBus) close() {}

fn (mut b RefusingBus) health() transport.BusHealth {
	return .unknown
}

fn (mut b RefusingBus) diagnostics() transport.BusDiagnostics {
	return transport.BusDiagnostics{}
}

fn (mut b RefusingBus) error_counters() transport.ErrorCounters {
	return transport.ErrorCounters{}
}

fn (mut b RefusingBus) reconcile_silence(_ bool) ! {}

@[heap]
struct Owner {
mut:
	running bool
	ended   int
}

fn test_a_message_sender_encodes_only_the_branch_its_switch_selects() {
	db := candb.parse_dbc('VERSION ""
BU_: A
BO_ 300 X: 2 A
 SG_ Mux M : 0|8@1+ (1,0) [0|255] "" A
 SG_ A m0 : 8|8@1+ (1,0) [0|255] "" A
 SG_ B m1 : 8|8@1+ (1,0) [0|255] "" A
')!
	m := db.message_named('X') or { panic('no X') }
	mut rx := transport.open('inproc:CYC7')!
	defer {
		rx.close()
	}
	mut s := start(transport.open('inproc:CYC7')!, Spec{
		by_message: true
		message:    m
		values:     {
			'Mux': 0.0
			'A':   5.0
		}
		period_ms:  10
	}, Life{})!
	s.set_values({
		'Mux': 1.0
		'B':   9.0
	})!
	s.set_values({
		'Mux': 0.0
	})!
	time.sleep(30 * time.millisecond)
	for {
		rx.recv(0) or { break }
	}
	got := frames_within(mut rx, 300, 40)
	assert got.len > 0 && got.all(it.data == [u8(0), 5]), '${got.map(it.data)}'
	assert s.stop()
}

// a message sender sends its message's declared format, its own `format` winning (#607, #608)
fn test_a_message_sender_sends_its_declared_or_stated_format() {
	mut db := candb.parse_dbc('BO_ 256 M: 12 A\n SG_ S : 0|8@1+ (1,0) [0|255] "" A\n')!
	db.messages[0].format = .fd
	m := db.messages[0]
	mut rx := transport.open('inproc:CYC_FMT')!
	defer {
		rx.close()
	}
	mut s := start(transport.open('inproc:CYC_FMT')!, Spec{
		by_message: true
		message:    m
		period_ms:  10
	}, Life{})!
	got := frames_within(mut rx, 0x100, 40)
	assert s.stop()
	assert got.len > 0 && got.all(it.fd && !it.brs)
	// what the first sender sent while it stopped is still queued: not the second one's
	for {
		rx.recv(0) or { break }
	}
	mut b := start(transport.open('inproc:CYC_FMT')!, Spec{
		by_message: true
		message:    m
		format:     .fd_brs
		period_ms:  10
	}, Life{})!
	brs := frames_within(mut rx, 0x100, 40)
	assert b.stop()
	assert brs.len > 0 && brs.all(it.fd && it.brs)
	// a 12-byte message stated classic is refused before it starts
	start(transport.open('inproc:CYC_FMT')!, Spec{
		by_message: true
		message:    m
		format:     .classic
		period_ms:  10
	}, Life{}) or {
		assert err.msg().contains('at most 8 bytes'), err.msg()
		return
	}
	assert false, 'a classic 12-byte message sender started'
}

// senders on one wire go out on their own periods through its one handle; one stopped is let go
// while the other goes on, and the wire's stop lets the rest go
fn test_senders_share_a_wire_and_leave_it_alone() {
	mut rx := transport.open('inproc:CYC8')!
	defer {
		rx.close()
	}
	mut w := new_wire('inproc:CYC8', fn (_ string) {})
	mut a := new_sender(Spec{
		id:        0x1
		period_ms: 10
	}, 'inproc:CYC8', '')!
	mut b := new_sender(Spec{
		id:        0x2
		period_ms: 30
	}, 'inproc:CYC8', '')!
	a.join(mut w)!
	b.join(mut w)!
	ended := chan transport.BusDiagnostics{cap: 1}
	spawn fn [mut w, ended] () {
		ended <- w.run(transport.open) or { panic(err) }
	}()
	w.wait_opened()!
	mut na, mut nb := 0, 0
	until := time.ticks() + 300
	for time.ticks() < until {
		f := rx.recv(10) or { continue }
		if f.id == 0x1 {
			na++
		} else if f.id == 0x2 {
			nb++
		}
	}
	assert na >= 20 && na <= 32, '${na} frames at 10 ms'
	assert nb >= 7 && nb <= 12, '${nb} frames at 30 ms'
	assert a.stop()
	for {
		rx.recv(0) or { break }
	}
	assert frames_within(mut rx, 0x1, 60).len == 0, 'a stopped sender went on'
	assert b.info().running
	w.ask_stop()
	_ := <-ended
	assert !b.info().running && b.is_out()
	// a stopped wire takes nothing more
	mut c := new_sender(Spec{
		period_ms: 10
	}, 'inproc:CYC8', '')!
	if _ := c.join(mut w) {
		assert false, 'a stopped wire took a sender'
	}
}

// StopsWire asks its wire to stop while it sends, as a stop arriving during a blocked write does
@[heap]
struct StopsWire {
mut:
	w      &Wire = unsafe { nil }
	served int
}

fn (mut e StopsWire) leaving() bool {
	return false
}

fn (mut e StopsWire) due(now u64) ?u64 {
	return now
}

fn (mut e StopsWire) serve(mut _ transport.Bus, _ u64) string {
	e.served++
	if e.w != unsafe { nil } {
		e.w.ask_stop()
	}
	return ''
}

fn (mut e StopsWire) quit(mut _ transport.Bus) {}

fn (mut e StopsWire) let_go(_ string) {}

// a stop asked while one entry sends starts no send of the entries after it in that pass
fn test_a_stop_during_a_send_starts_no_further_send() {
	mut w := new_wire('inproc:CYC9', fn (_ string) {})
	mut first := &StopsWire{
		w: w
	}
	mut second := &StopsWire{}
	w.add(first)!
	w.add(second)!
	w.run(transport.open)!
	assert first.served == 1
	assert second.served == 0, 'an entry was sent after the stop'
}

// A J1939 message past eight bytes is a BAM each period, which the listener rejoins whole; on a
// SocketCAN-clamped or vendor wire one 20-byte frame would have been cut or refused.
fn test_a_j1939_message_sender_sends_a_bam_each_period() {
	db := candb.load_dbc_file(@VMODROOT + '/dbc/j1939_demo.dbc')!
	msg := db.message_named('BodyStatus') or { panic('no BodyStatus') }
	mut rx := transport.open('inproc:CYC_BAM')!
	defer {
		rx.close()
	}
	mut s := start(transport.open('inproc:CYC_BAM')!, Spec{
		by_message: true
		message:    msg
		values:     {
			'Tail': 0x5A
		}
		period_ms:  1000
	}, Life{})!
	mut r := j1939.Reassembler{}
	mut done := []j1939.Assembled{}
	t0 := time.ticks()
	for done.len == 0 && time.ticks() - t0 < 1000 {
		f := rx.recv(10) or { continue }
		ev := r.feed(f, f64(time.ticks() - t0))
		assert ev.faults.len == 0
		done << ev.done
	}
	assert done.len == 1 && done[0].pgn == 0xFF10 && done[0].sa == 0x21
	assert done[0].data.len == 20 && done[0].data[19] == 0x5A
	assert s.stop()
	assert s.info().sent == 1 && s.info().failed == 0
}

// a message sender fills the bits no signal covers at its message's fill (the row's, through
// candb.Database.filled), each frame anew (#671)
fn test_a_message_sender_fills_the_uncovered_bits() {
	db := candb.parse_dbc('BO_ 291 Status: 3 A
 SG_ Mode : 0|4@1+ (1,0) [0|15] "" A
')!
	row := candb.Database{
		...db
		fill: u8(0xFF)
	}
	spec := Spec{
		by_message: true
		message:    row.filled(db.messages[0])
		values:     {
			'Mode': 5.0
		}
		period_ms:  10
	}
	assert encoded(spec)!.data == [u8(0xF5), 0xFF, 0xFF]
	assert encoded(Spec{ ...spec, message: db.messages[0] })!.data == [u8(5), 0, 0]
}

// a sender started on a bus of its own lets the bus go once stopped: V keeps what a closure passed
// to another function captures for as long as the process runs, so its wire's loop is handed the
// bus by the spawn alone (Wire.run_on), through no opener
fn test_a_stopped_sender_lets_its_own_bus_go() {
	$if !gcboehm ? {
		println('own bus retention: skipped, no Boehm heap in this build')
		return
	}
	mut other := transport.open('inproc:CYC_GONE')!
	defer {
		other.close()
	}
	// a bus with 1000 frames queued that nobody reads, sent on once
	mut one := fn [mut other] () {
		bus := transport.open('inproc:CYC_GONE') or { panic(err) }
		for i in 0 .. 1000 {
			other.send(transport.CanFrame{ id: u32(i), data: [u8(i), 1, 2, 3, 4, 5, 6, 7] }) or {
				panic(err)
			}
		}
		mut s := start(bus, Spec{
			id:        0x7FF
			data:      [u8(1)]
			period_ms: 1000
		}, Life{}) or { panic(err) }
		assert s.stop()
	}
	for _ in 0 .. 10 {
		one()
	}
	gc_collect()
	before := u64(gc_memory_use())
	for _ in 0 .. 100 {
		one()
	}
	time.sleep(20 * time.millisecond) // the last loops' threads out
	gc_collect()
	grown := i64(u64(gc_memory_use()) - before)
	println('100 senders on their own buses stopped: the heap in use grew ${grown / 1024} KiB')
	assert grown < 2 * 1024 * 1024, '100 stopped senders kept ${grown / 1024} KiB'
}

fn test_a_free_target_with_no_opener_is_refused() {
	mut host := Free{}
	host.start_cyclic(Target{
		iface: 'inproc:CYC_NOOPEN'
	}, Spec{
		id:        0x10
		period_ms: 1000
	}) or {
		assert err.msg() == 'inproc:CYC_NOOPEN: no opener for a bus of its own'
		return
	}
	assert false, 'a target with no opener was started'
}

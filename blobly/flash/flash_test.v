module flash

import blobly.isotp
import blobly.uds

// A fake blobly bootloader on the in-process bus, doing the two things a real one does that the
// flasher's old request loop could not take: it answers the erase with responsePending (0x78)
// before its result, and it lets a late copy of block 1's answer (a CAN retransmission) arrive
// while block 2's is awaited. It records what it was sent, so the test can check the image.
struct FakeBoot {
mut:
	ch       isotp.Channel
	auth_nrc u8 // the NRC 0x29 01 is refused with (a boot with no key baked)
	got      []u8
	blocks   int
}

fn fake_boot(mut b FakeBoot, stop chan bool) {
	for {
		select {
			_ := <-stop {
				b.ch.close()
				return
			}
			else {}
		}
		req := b.ch.recv(200) or { continue } // one deadline per PDU: room for a 66-byte block
		match req[0] {
			0x10 {
				b.ch.send([u8(0x50), req[1], 0x00, 0x32, 0x01, 0xF4]) or {}
			}
			0x29 {
				b.ch.send([u8(0x7F), 0x29, b.auth_nrc]) or {}
			}
			0x31 {
				if req[3] == 0x00 { // erase: pending first
					b.ch.send([u8(0x7F), 0x31, 0x78]) or {}
				}
				b.ch.send([u8(0x71), 0x01, req[2], req[3], 0x00]) or {}
			}
			0x34 {
				b.ch.send([u8(0x74), 0x20, 0x00, 0x42]) or {} // 64-byte blocks
			}
			0x36 {
				b.blocks++
				b.got << req[2..]
				if req[1] == 2 {
					b.ch.send([u8(0x76), 0x01]) or {} // block 1's answer, late
				}
				b.ch.send([u8(0x76), req[1]]) or {}
			}
			0x37 {
				b.ch.send([u8(0x77)]) or {}
			}
			0x11 {
				b.ch.send([u8(0x51), req[1]]) or {}
			}
			else {
				b.ch.send([u8(0x7F), req[0], 0x11]) or {}
			}
		}
	}
}

struct Notes {
mut:
	lines []string
}

fn (mut n Notes) note(s string) {
	n.lines << s
}

fn (mut n Notes) block(_ int, _ int) ! {}

fn test_a_pending_erase_and_a_late_block_answer_do_not_derail_the_session() {
	mut boot := &FakeBoot{
		ch:       isotp.open_software('inproc:FLASH', 0x7E8, 0x7E0, false) or { panic(err) }
		auth_nrc: 0x11
	}
	stop := chan bool{cap: 1}
	t := spawn fake_boot(mut boot, stop)
	mut ch := isotp.Channel(isotp.open_software('inproc:FLASH', 0x7E0, 0x7E8, false) or {
		panic(err)
	})
	image := []u8{len: 200, init: u8(index)}
	mut notes := Notes{}
	program(mut ch, image, Opts{ auth_seed: []u8{len: 32} }, mut notes) or {
		stop <- true
		t.wait()
		ch.close()
		assert false, 'flash failed: ${err}'
		return
	}
	stop <- true
	t.wait() // the boot's record is read only after its thread has ended
	ch.close()
	assert notes.lines.any(it.contains('0x29 not required'))
	assert notes.lines.any(it.contains('image verified'))
	assert notes.lines.last() == 'ECU reset — done'
	// header + image, every byte once, in order: no block was answered by another's answer
	mut want := make_header(image, 1)
	want << image
	assert boot.got == want
	assert boot.blocks == (want.len + 63) / 64
}

fn test_a_secured_boot_refusing_the_challenge_stops_the_flash() {
	mut boot := &FakeBoot{
		ch:       isotp.open_software('inproc:FLASH2', 0x7E8, 0x7E0, false) or { panic(err) }
		auth_nrc: 0x31
	}
	stop := chan bool{cap: 1}
	t := spawn fake_boot(mut boot, stop)
	mut ch := isotp.Channel(isotp.open_software('inproc:FLASH2', 0x7E0, 0x7E8, false) or {
		panic(err)
	})
	mut notes := Notes{}
	mut msg := ''
	program(mut ch, []u8{len: 10}, Opts{ auth_seed: []u8{len: 32} }, mut notes) or {
		msg = err.msg()
	}
	stop <- true
	t.wait()
	ch.close()
	assert msg == 'request challenge: NRC 0x31', 'a refused challenge was flashed through'
	assert boot.blocks == 0
}

fn test_the_auth_seed_rule() {
	assert auth_seed(false, none, none)!.len == 0
	assert auth_seed(true, '11'.repeat(32), none)! == []u8{len: 32, init: 0x11}
	for args in [[true, true, true], [false, true, false], [true, false, false]] {
		seed := if args[1] { ?string('11'.repeat(32)) } else { ?string(none) }
		file := if args[2] { ?string('x.seed') } else { ?string(none) }
		if args[0] && !args[1] && !args[2] {
			continue
		}
		if _ := auth_seed(args[0], seed, file) {
			assert false, '${args}'
		}
	}
	if _ := auth_seed(true, ' ', none) {
		assert false, 'an empty seed'
	}
	if _ := auth_seed(true, '0x1234', none) {
		assert false, 'a malformed seed'
	}
}

fn test_progress_is_a_call_per_whole_percent_and_the_last_block() {
	mut p := Percent{}
	mut calls := 0
	for done in 1 .. 1001 {
		if _ := p.due(done, 1000) {
			calls++
		}
	}
	assert calls == 101, 'every whole percent from 0 to 100'
	mut q := Percent{}
	assert q.due(1, 3)? == 33
	assert q.due(3, 3)? == 100
}

fn test_the_simulated_bootloader_holds_the_session_to_its_order() {
	mut sim := start_boot_sim(isotp.open_software('inproc:BOOTSIM_ORDER', boot_tx, tester_tx, false)!)
	mut ch := isotp.open_software('inproc:BOOTSIM_ORDER', tester_tx, boot_tx, false)!
	defer {
		ch.close()
	}
	ask := fn [mut ch] (req []u8) []u8 {
		ch.send(req) or { panic(err) }
		return ch.recv(1000) or { panic(err) }
	}
	dl := [u8(0x34), 0x00, 0x44, 0x08, 0x02, 0, 0, 0, 0, 0, 2]
	erase := [u8(0x31), 0x01, 0xFF, 0x00, 0x08, 0x02, 0, 0, 0, 0, 0, 2]
	mut c := uds.new_client(ch)
	assert ask([u8(0x29), 0x01]) == [u8(0x7F), 0x29, 0x22], '0x29 outside the programming session'
	assert ask([u8(0x10), 0x02])[0] == 0x50
	assert ask([u8(0x29), 0x02]) == [u8(0x7F), 0x29, 0x24], 'a proof with no challenge'
	assert ask(dl) == [u8(0x7F), 0x34, 0x33], 'a download before 0x29'
	authenticate(mut c, tester_seed('')!, mut Notes{})!
	assert ask(dl) == [u8(0x7F), 0x34, 0x24], 'a download before an erase'
	assert ask([u8(0x36), 0x01, 0xAA]) == [u8(0x7F), 0x36, 0x24], 'a block with no download'
	assert ask([u8(0x31), 0x01, 0x02, 0x03]) == [u8(0x7F), 0x31, 0x31], 'a routine it does not have'
	assert ask([u8(0x31), 0x02, 0xFF, 0x00]) == [u8(0x7F), 0x31, 0x31], 'a sub-function other than start'
	assert ask(erase)[..5] == [u8(0x71), 0x01, 0xFF, 0x00, 0x00]
	assert ask(dl)[0] == 0x74
	assert ask([u8(0x36), 0x02, 0xAA]) == [u8(0x7F), 0x36, 0x73], 'a block out of sequence'
	assert ask([u8(0x36), 0x01, 0xAA]) == [u8(0x76), 0x01]
	assert ask([u8(0x36), 0x02, 0xBB, 0xCC]) == [u8(0x7F), 0x36, 0x31], 'past the size 0x34 asked for'
	assert ask([u8(0x31), 0x01, 0xFF, 0x01]) == [u8(0x7F), 0x31, 0x24], 'a check while a download is open'
	assert ask([u8(0x37)]) == [u8(0x77)]
	assert ask([u8(0x31), 0x01, 0xFF, 0x01])[4] == 1, 'a body that is no image fails the check'
	assert ask([u8(0x10), 0x02])[0] == 0x50
	assert ask(dl) == [u8(0x7F), 0x34, 0x33], 'a session change relocks'
	ch.send([u8(0x11), 0x81])!
	if got := ch.recv(200) {
		assert false, 'a suppressed reset answered ${got}'
	}
	rep := sim.stop()
	assert rep.authenticated && rep.blocks == 1 && rep.image == [u8(0xAA)] && rep.resets == 1
	assert rep.checks == 1 && !rep.verified
}

// the routine helper against the simulated bootloader's erase (FF00) and check (FF01): the
// result byte after the echo, and a refusal its NRC
fn test_the_routine_helper_runs_the_bootloaders_erase_and_check() {
	mut sim := start_boot_sim(isotp.open_software('inproc:BOOTSIM_ROUTINE', boot_tx, tester_tx, false)!)
	mut ch := isotp.open_software('inproc:BOOTSIM_ROUTINE', tester_tx, boot_tx, false)!
	defer {
		ch.close()
	}
	mut c := uds.new_client(ch)
	c.diagnostic_session(0x02)!
	if _ := c.routine(0xFF00, [u8(0x08), 0x02, 0, 0, 0, 0, 0, 2], uds.routine_start) {
		assert false, 'an erase before 0x29'
	} else {
		assert err is uds.NegativeResponse && (err as uds.NegativeResponse).nrc == 0x33, err.msg()
	}
	authenticate(mut c, tester_seed('')!, mut Notes{})!
	assert c.routine(0xFF00, [u8(0x08), 0x02, 0, 0, 0, 0, 0, 2], uds.routine_start)! == [u8(0x00)]
	assert c.routine(0xFF01, [], uds.routine_start)! == [u8(0x01)], 'a blank slot fails the check'
	if _ := c.routine(0xFF01, [], uds.routine_results) {
		assert false, 'a control the boot does not serve'
	} else {
		assert err is uds.NegativeResponse && (err as uds.NegativeResponse).nrc == 0x31, err.msg()
	}
	rep := sim.stop()
	assert rep.erases == 1 && rep.checks == 1 && !rep.verified
}

// a stopped simulated bootloader is let go with the image it was sent: V keeps what a closure
// captures for as long as the process runs, so its channel's stop captures a cell of its own
fn test_a_stopped_boot_sim_is_let_go() {
	$if !gcboehm ? {
		println('boot sim retention: skipped, no Boehm heap in this build')
		return
	}
	// a bootloader sent a 512 KB image, stopped (its report holds a copy)
	one := fn () {
		mut sim := start_boot_sim(isotp.open_software('inproc:BOOTSIM_GONE', boot_tx, tester_tx,
			false) or { panic(err) })
		sim.got = []u8{len: 512 * 1024, init: u8(index)}
		assert sim.stop().image.len == 512 * 1024
	}
	for _ in 0 .. 2 {
		one()
	}
	gc_collect()
	before := u64(gc_memory_use())
	for _ in 0 .. 20 {
		one()
	}
	gc_collect()
	grown := i64(u64(gc_memory_use()) - before)
	println('20 bootloaders stopped: the heap in use grew ${grown / 1024} KiB')
	// 20 kept would be their 20 MiB of images; the bound holds none of them
	assert grown < 4 * 1024 * 1024, '20 stopped bootloaders kept ${grown / 1024} KiB'
}

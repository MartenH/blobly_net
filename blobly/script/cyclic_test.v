module script

import time
import blobly.isotp
import blobly.transport
import blobly.uds

@[heap]
struct Said {
mut:
	lines []string
}

// A DoIP connection reopened in its slot (open_uds) keeps what the keep-alive of the one it
// replaces had not said: the next call on the slot says it.
fn test_a_reopened_connection_says_the_keep_alive_failure_of_the_one_it_replaced() {
	mut env := new_env([]ChanInfo{})!
	defer {
		env.close()
	}
	mut said := &Said{}
	env.on_output = fn [mut said] (s string) {
		said.lines << s
	}
	mut old := new_conn(UdsConn{
		ch:   isotp.UnopenedChannel{}
		cli:  uds.Client{}.on_heap()
		chan: 'DoIP1'
	})
	old.ka_said = 'keep-alive 3E 80 refused (NRC 0x11)'
	env.conns << old
	env.conns[0] = env.conns[0].succeeded_by(new_conn(UdsConn{
		ch:   isotp.UnopenedChannel{}
		cli:  uds.Client{}.on_heap()
		chan: 'DoIP1'
	}))
	env.conn(0) or { panic('no connection 0') }
	assert said.lines == ['DoIP1: keep-alive 3E 80 refused (NRC 0x11)']
	env.conn(0) or { panic('no connection 0') }
	assert said.lines.len == 1 // said once
}

// a connection that had a keep-alive is let go once closed: V keeps what a closure passed to
// another function captures for as long as the process runs, so the keep-alive holds its client
// through an object it lets go
fn test_a_closed_connection_that_had_a_keep_alive_is_let_go() {
	$if !gcboehm ? {
		println('keep-alive retention: skipped, no Boehm heap in this build')
		return
	}
	mut other := transport.open('inproc:KA_GONE') or { panic(err) }
	defer {
		other.close()
	}
	// a connection with 1000 frames queued on its channel that nobody reads
	mut one := fn [mut other] () {
		mut ch := isotp.open_software('inproc:KA_GONE', 0x7E0, 0x7E8, false) or { panic(err) }
		for i in 0 .. 1000 {
			other.send(transport.CanFrame{ id: 0x100 + u32(i), data: [u8(i), 1, 2, 3, 4, 5, 6, 7] }) or {
				panic(err)
			}
		}
		mut c := new_conn(UdsConn{
			ch:   ch
			cli:  uds.new_client(ch).on_heap()
			chan: 'CAN1'
		})
		c.keep_alive(uds.keepalive_min_ms) or { panic(err) }
		assert c.stop_keep_alive() == uds.keepalive_min_ms
		c.close_held()
	}
	for _ in 0 .. 5 {
		one()
	}
	gc_collect()
	before := u64(gc_memory_use())
	for _ in 0 .. 40 {
		one()
	}
	time.sleep(5 * time.millisecond)
	gc_collect()
	grown := i64(u64(gc_memory_use()) - before)
	println('40 connections with a keep-alive closed: the heap in use grew ${grown / 1024} KiB')
	assert grown < 1024 * 1024, '40 closed connections kept ${grown / 1024} KiB'
}

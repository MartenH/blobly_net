module udsconn

import net

// a loopback port nothing listens on: bound, read and let go
fn closed_port() int {
	mut ln := net.listen_tcp(.ip, '127.0.0.1:0') or { panic(err) }
	p := (ln.addr() or { panic(err) }).port() or { panic(err) }
	ln.close() or {}
	return int(p)
}

// A DoIP open keeps nothing once it returns: bb_uds_open, Lua's uds.open and its reconnect each
// open one, and V keeps what a closure passed to another function captures for as long as the
// process runs.
fn test_a_doip_open_keeps_nothing_once_returned() {
	$if !gcboehm ? {
		println('DoIP open retention: skipped, no Boehm heap in this build')
		return
	}
	car := Carrier{
		kind:   .doip
		host:   '127.0.0.1'
		port:   closed_port()
		tester: 0x0E80
		ecu:    0x1000
	}
	// the first opens grow what stays (the resolver's and the error paths' tables)
	for _ in 0 .. 50 {
		open_doip(car) or { continue }
		assert false, 'a port nothing listens on was opened'
	}
	gc_collect()
	before := u64(gc_memory_use())
	// opens refused at the connect, each through the whole open
	for _ in 0 .. 4000 {
		open_doip(car) or { continue }
	}
	gc_collect()
	grown := i64(u64(gc_memory_use()) - before)
	println('4000 refused DoIP opens: the heap in use grew ${grown / 1024} KiB')
	assert grown < 64 * 1024, '4000 refused DoIP opens kept ${grown / 1024} KiB'
}

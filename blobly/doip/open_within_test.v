module doip

import net
import time

// a listener on an OS-assigned loopback port that accepts one connection and hands it to `serve`
fn entity_on(serve fn (mut c net.TcpConn)) !(&net.TcpListener, int) {
	mut ln := net.listen_tcp(.ip, '127.0.0.1:0')!
	lp := (ln.addr()!).port()!
	spawn fn (mut ln net.TcpListener, serve fn (mut c net.TcpConn)) {
		mut c := ln.accept() or { return }
		serve(mut c)
		c.close() or {}
	}(mut ln, serve)
	return ln, int(lp)
}

// reads the routing activation request and never answers it
fn silent_entity(mut c net.TcpConn) {
	_ := read_message(mut c, 3000) or { return }
	time.sleep(1500 * time.millisecond)
}

// answers the routing activation and then nothing
fn activating_entity(mut c net.TcpConn) {
	_ := read_message(mut c, 3000) or { return }
	c.write(routing_activation_response(0x0E80, 0x1000, ra_success)) or { return }
	_ := read_message(mut c, 1500) or { Message{} }
}

// begins the routing activation answer and stalls inside it
fn stalling_entity(mut c net.TcpConn) {
	_ := read_message(mut c, 3000) or { return }
	c.write(routing_activation_response(0x0E80, 0x1000, ra_success)[..4]) or { return }
	time.sleep(1500 * time.millisecond)
}

// An open's deadline ends the routing activation wait as a stop does, well before the wait's own
// two seconds, with no stop given.
fn test_an_open_ends_at_its_deadline_in_the_routing_activation() {
	mut ln, ep := entity_on(silent_entity)!
	defer {
		ln.close() or {}
	}
	sw := time.new_stopwatch()
	mut why := 'opened'
	open_doip_within('127.0.0.1', ep, 0x0E80, 0x1000, unsafe { nil }, time.ticks() + 150) or {
		why = err.msg()
	}
	took := sw.elapsed().milliseconds()
	assert why == stopped_note, why
	assert took >= 140 && took < 1000, 'took ${took} ms'
}

// ...and inside a message that began and stalled
fn test_an_open_ends_at_its_deadline_inside_a_stalled_answer() {
	mut ln, ep := entity_on(stalling_entity)!
	defer {
		ln.close() or {}
	}
	sw := time.new_stopwatch()
	mut why := 'opened'
	open_doip_within('127.0.0.1', ep, 0x0E80, 0x1000, unsafe { nil }, time.ticks() + 150) or {
		why = err.msg()
	}
	took := sw.elapsed().milliseconds()
	assert why == stopped_note, why
	assert took >= 140 && took < 1000, 'took ${took} ms'
}

// A connection opened within its deadline keeps no deadline: a receive after it passed waits its
// own timeout and says so, and the client has no stop.
fn test_an_opened_connection_keeps_no_deadline() {
	mut ln, ep := entity_on(activating_entity)!
	defer {
		ln.close() or {}
	}
	mut c := open_doip_within('127.0.0.1', ep, 0x0E80, 0x1000, unsafe { nil }, time.ticks() + 100)!
	defer {
		c.close()
	}
	assert c.until == 0
	assert c.stop_requested == unsafe { nil }
	time.sleep(150 * time.millisecond)
	if _ := c.recv(60) {
		assert false, 'nothing was sent, so nothing can be received'
	} else {
		assert err.msg() == 'DoIP recv timeout', err.msg()
	}
}

// A deadline passed before the connect ends the open as a stop.
fn test_an_open_past_its_deadline_is_stopped() {
	mut ln, ep := entity_on(activating_entity)!
	defer {
		ln.close() or {}
	}
	mut why := 'opened'
	open_doip_within('127.0.0.1', ep, 0x0E80, 0x1000, unsafe { nil }, time.ticks() - 1) or {
		why = err.msg()
	}
	assert why == stopped_note, why
}

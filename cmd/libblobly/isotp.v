// isotp.v — bb.h's raw ISO-TP calls: whole messages on a CAN row's request / response id pair
// through the engine's software ISO-TP, the channel a UDS handle rides, opened by blobly/udsconn's
// rule and with no UDS on top. Handles as uds.v's: a table under bb_mu, deleted on close, counted
// while a call is inside, a close ending the wait in progress (the channel's stop_requested).
module main

import sync.stdatomic
import time
import blobly.isotp
import blobly.transport
import blobly.udsconn

@[heap]
struct IsotpHandle {
mut:
	ch    &isotp.SoftChannel
	users i64
	// `closing`: bb_isotp_close has begun; the channel's stop_requested captures this alone (Halt)
	halt &Halt = &Halt{}
	data []u8 // the last message received, for bb_isotp_data
}

__global (
	bb_isotp      map[int]&IsotpHandle
	bb_isotp_next int
)

@[export: 'bb_isotp_open']
pub fn bb_isotp_open(r i32, tx i64, rx i64, out &C.bb_uds_target) i32 {
	if isnil(bb_run) {
		return fail(bb_err_state, 'not started: an ISO-TP channel opens on a row of the run')
	}
	ch := row(r) or { return fail(bb_err, 'no channel ${r}') }
	ask := udsconn.Ask{
		what:   'isotp'
		has_tx: true
		tx:     tx
		has_rx: true
		rx:     rx
	}
	t := udsconn.resolve_isotp(ask, ch.name, udsconn.carrier_of(ch)) or { return fail(bb_err, err.msg()) }
	mut c := udsconn.open_isotp(t, ch.name, ch.iface_with_bitrate(), fn (iface string, _ string) !transport.Bus {
		return transport.open(iface)
	}) or { return fail(bb_err, err.msg()) }
	mut hd := &IsotpHandle{
		ch: c
	}
	halt := hd.halt
	c.stop_requested = fn [halt] () bool {
		return stdatomic.load_i64(&halt.closing) != 0
	}
	bb_mu.lock()
	h := bb_isotp_next
	bb_isotp_next++
	bb_isotp[h] = hd
	bb_mu.unlock()
	if !isnil(out) {
		unsafe {
			out.tx = t.tx
			out.rx = t.rx
			out.ext = u8(t.ext)
		}
	}
	ok()
	return i32(h)
}

// isotp_enter is the open handle `h` for one call, counted in use until its `leave`. A handle
// closed is refused: the thread's error set, and the call's answer the error's code.
fn isotp_enter(h i32) !&IsotpHandle {
	bb_mu.lock()
	mut hd := bb_isotp[int(h)] or {
		bb_mu.unlock()
		return call_refused(fail(bb_err_handle, 'no open ISO-TP handle ${h}'))
	}
	stdatomic.add_i64(&hd.users, 1)
	bb_mu.unlock()
	if stdatomic.load_i64(&hd.halt.closing) != 0 {
		hd.leave()
		return call_refused(fail(bb_err_handle, 'the ISO-TP handle was closed'))
	}
	return hd
}

fn (mut hd IsotpHandle) leave() {
	stdatomic.add_i64(&hd.users, -1)
}

// isotp_failed is bb.h's code for the way a send (`sending`) or receive on `hd` failed
// (isotp.SoftChannel.ending_of).
fn isotp_failed(hd &IsotpHandle, err IError, sending bool) i32 {
	return match hd.ch.ending_of(err, sending) {
		.waited_out {
			fail(bb_err_timeout, if sending {
				'ISO-TP send on 0x${hd.ch.tx_id:X}: no Flow Control from the receiver (${err.msg()})'
			} else {
				'ISO-TP receive on 0x${hd.ch.rx_id:X}: no whole message in time (${err.msg()})'
			})
		}
		.refused {
			fail(bb_err, err.msg())
		}
		.abandoned {
			fail(bb_err_handle, 'the ISO-TP handle was closed')
		}
		.failed {
			fail(bb_err_carrier, err.msg())
		}
	}
}

// settings_in is an ISO-TP channel's settings as bb.h states them (isotp.settings_with), `format`
// an enum bb_format.
fn settings_in(padding i32, block_size i32, stmin_ms f64, tx_dl i32, format i32) !isotp.Settings {
	return isotp.settings_with(i64(padding), i64(block_size), stmin_ms, i64(tx_dl), format_of(int(format))!)
}

// bb_isotp_check_settings: whether the settings would be taken, asked of no handle and no row.
@[export: 'bb_isotp_check_settings']
pub fn bb_isotp_check_settings(padding i32, block_size i32, stmin_ms f64, tx_dl i32, format i32) i32 {
	settings_in(padding, block_size, stmin_ms, tx_dl, format) or { return fail(bb_err, err.msg()) }
	return ok()
}

// bb_isotp_set_settings: a raw handle's padding, Flow Control, TX_DL and frame format, from the next
// frame on; a TX_DL above 8 refused on a classic row unless the format is FD.
@[export: 'bb_isotp_set_settings']
pub fn bb_isotp_set_settings(h i32, padding i32, block_size i32, stmin_ms f64, tx_dl i32, format i32) i32 {
	s := settings_in(padding, block_size, stmin_ms, tx_dl, format) or { return fail(bb_err, err.msg()) }
	mut hd := isotp_enter(h) or { return i32(err.code()) }
	defer {
		hd.leave()
	}
	hd.ch.state(s) or { return fail(bb_err, err.msg()) }
	return ok()
}

@[export: 'bb_isotp_send']
pub fn bb_isotp_send(h i32, data &u8, n i32) i32 {
	mut hd := isotp_enter(h) or { return i32(err.code()) }
	defer {
		hd.leave()
	}
	msg := bytes_in('isotp send', data, n) or { return fail(bb_err, err.msg()) }
	hd.ch.send(msg) or { return isotp_failed(hd, err, true) }
	return ok()
}

@[export: 'bb_isotp_recv']
pub fn bb_isotp_recv(h i32, timeout_ms i32, buf &u8, cap i32) i32 {
	mut hd := isotp_enter(h) or { return i32(err.code()) }
	defer {
		hd.leave()
	}
	if timeout_ms < 0 {
		return fail(bb_err, 'isotp recv: a wait of ${timeout_ms} ms; 0 looks, more waits')
	}
	out_buf(buf, cap) or { return fail(bb_err, 'isotp recv: ${err}') }
	hd.data = []u8{}
	msg := hd.ch.recv(int(timeout_ms)) or { return isotp_failed(hd, err, false) }
	hd.data = msg
	return put_bytes(msg, buf, cap)
}

@[export: 'bb_isotp_data']
pub fn bb_isotp_data(h i32, buf &u8, cap i32) i32 {
	mut hd := isotp_enter(h) or { return i32(err.code()) }
	defer {
		hd.leave()
	}
	return put_bytes(hd.data, buf, cap)
}

// bb_isotp_close: out of the table at once; closed once the call inside it has left, which its
// `closing` ends within a stop poll (20 ms).
@[export: 'bb_isotp_close']
pub fn bb_isotp_close(h i32) i32 {
	bb_mu.lock()
	mut hd := bb_isotp[int(h)] or {
		bb_mu.unlock()
		return fail(bb_err_handle, 'no open ISO-TP handle ${h}')
	}
	bb_isotp.delete(int(h))
	bb_mu.unlock()
	stdatomic.store_i64(&hd.halt.closing, 1)
	for stdatomic.load_i64(&hd.users) > 0 {
		time.sleep(time.millisecond)
	}
	hd.ch.close()
	return ok()
}

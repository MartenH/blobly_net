module transport

import time

// open_stopped_note is the error a stoppable open ends with when its stop was requested.
pub const open_stopped_note = 'open abandoned: stop requested'

// open_stop_poll_ms is how often a stoppable open asks its stop: the bound on how long it
// outlives one.
pub const open_stop_poll_ms = 20

// Opened is an open's outcome, carried back from the thread that made it.
struct Opened {
	bus ?Bus
	err string
}

// Opening is an open a stop may end: `open` runs on a thread of its own and the wait for it asks
// `stopped`. The Opening holds what both need, so the wait keeps nothing once the open is over.
pub interface Opening {
	open() !Bus
	stopped() bool
}

// open_stoppable runs `o.open()` and returns its bus. The open runs on its own thread — an open
// can block for seconds with no slice to ask a stop in (a CANsub open, or a wire's second opener
// waiting on the first, #211) — and the wait for it asks `o.stopped()` every `open_stop_poll_ms`;
// an open left behind CLOSES its bus when it lands, so a late success is not a leaked handle on a
// wire.
pub fn open_stoppable(o Opening) !Bus {
	done := chan Opened{cap: 1}
	spawn open_by(o, done)
	return await_open(done, o)
}

// open_iface_stoppable is open_stoppable of `open(iface)`, stopped once `stop` answers true;
// unstoppable (`stop` nil), it is the open itself.
pub fn open_iface_stoppable(iface string, stop fn () bool) !Bus {
	if stop == unsafe { nil } {
		return open(iface)
	}
	return open_stoppable(&IfaceOpening{
		iface: iface
		stop:  stop
	})
}

// IfaceOpening is open_iface_stoppable's open: `iface`, stopped when `stop` says.
struct IfaceOpening {
	iface string
	stop  fn () bool @[required]
}

fn (o &IfaceOpening) open() !Bus {
	return open(o.iface)
}

fn (o &IfaceOpening) stopped() bool {
	return o.stop()
}

fn open_by(o Opening, done chan Opened) {
	b := o.open() or {
		done <- Opened{
			err: err.str()
		}
		return
	}
	done <- Opened{
		bus: b
	}
}

// await_open waits for the open that reports to `done`, asking `o.stopped()` every
// open_stop_poll_ms; an open it stops waiting for is closed when it lands.
fn await_open(done chan Opened, o Opening) !Bus {
	for {
		if o.stopped() {
			spawn close_late(done)
			return error(open_stopped_note)
		}
		select {
			got := <-done {
				if b := got.bus {
					return b
				}
				return error(got.err)
			}
			open_stop_poll_ms * time.millisecond {}
		}
	}
	return error(open_stopped_note)
}

// close_late closes the bus an open left behind delivers, if it opened one.
fn close_late(done chan Opened) {
	o := <-done
	if b := o.bus {
		mut late := b
		late.close()
	}
}

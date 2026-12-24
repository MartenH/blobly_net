module headless

import sync
import time
import blobly.project
import blobly.transport

// silence.v — a wire whose controller does not do what its row's listen-only mark asks
// (transport.wire_silence_fault), said on the run's `err` sink in the line the GUI's Log gives it.
// The runner has no Buses row to show NOT SILENT on, so without it a listen-only row whose
// SocketCAN controller goes on acknowledging said nothing.
//
// It opens no bus: a fault is recorded when any handle of the process on the wire opens, sends or
// receives, a script's or a host's included, and a row nobody opens has none to say.

// silence_look_ms is how often the wires are looked at: a map lookup each, no driver call, and
// short enough that the line comes beside what the script was doing. A handle opened and closed
// between two looks leaves its fault to the next (transport.take_silence_fault).
const silence_look_ms = 50

// SilenceWatch is the enabled CAN wires of a run and the fault last said of each. A look comes
// from the run's silence_loop and from stop, so it is taken under `mu`.
@[heap]
struct SilenceWatch {
mut:
	mu    sync.Mutex
	wires []WatchedWire
}

struct WatchedWire {
	iface string
mut:
	said ?transport.SilenceFault
}

// silence_watch_of watches every wire an enabled CAN row is on, once however many rows share it.
fn silence_watch_of(chs []project.Channel) &SilenceWatch {
	mut w := &SilenceWatch{}
	mut seen := map[string]bool{}
	for ch in chs {
		if !ch.enabled || ch.kind() != .can {
			continue
		}
		k := transport.wire_key(ch.iface)
		if k in seen {
			continue
		}
		seen[k] = true
		transport.take_silence_fault(ch.iface) or {} // one an earlier run left is not this run's
		w.wires << WatchedWire{
			iface: ch.iface
		}
	}
	return w
}

// look is a line per wire whose fault changed since the last look. A fault that is gone is said
// only where the controller was seen to agree: one forgotten because the wire's last handle closed
// (transport.forget_wire_silence) was not put right, and the same fault at the next open is not
// said again.
fn (mut w SilenceWatch) look() []string {
	w.mu.lock()
	defer {
		w.mu.unlock()
	}
	mut lines := []string{}
	for i in 0 .. w.wires.len {
		iface := w.wires[i].iface
		said := w.wires[i].said
		now := transport.take_silence_fault(iface)
		if now == none {
			was := said or { continue }
			applied := transport.wire_silence_applied(iface) or { continue }
			if applied != was.want {
				continue
			}
		}
		if line := transport.silence_fault_change(iface, said, now) {
			lines << line
			w.wires[i].said = now
		}
	}
	return lines
}

// say_silence says what changed since the last look.
fn (mut r Run) say_silence() {
	for line in r.silence.look() {
		r.say(line)
	}
}

// silence_loop looks until the run stops; stop takes the last look.
fn (mut r Run) silence_loop() {
	defer {
		r.done()
	}
	for r.ctl.running {
		r.say_silence()
		time.sleep(silence_look_ms * time.millisecond)
	}
}

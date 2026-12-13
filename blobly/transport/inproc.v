// inproc — a driver-free in-process virtual CAN bus.
//
// The default medium for simulation: simulated ECUs and the tester attach to a
// named in-memory bus and exchange frames with NO kernel device, NO sockets, NO
// drivers — so it runs identically on Linux/Windows/macOS and inside one process.
// It implements the same `Bus` interface as SocketCAN/udpbus, so it's a drop-in:
// `transport.open('inproc:CAN1')` joins the named bus.
//
// Semantics mirror a real bus: every participant on a name sees every other
// participant's frames (broadcast), but NOT its own (no self-loopback). A
// process-global registry (one shared struct) maps bus names to hubs so that
// independent open_inproc() calls anywhere in the process find the same medium.
// Requires `-enable-globals` (V's idiom for process-global state).
module transport

import sync
import sync.stdatomic
import time

const inproc_queue_cap = 8192 // per-subscriber buffered frames before overflow drops
const inproc_closed = 'bus is closed' // recv on a closed bus: an end, not a quiet wire

// InprocHub is one named medium: the set of buses currently attached to it.
struct InprocHub {
mut:
	subs []&InprocBus
	// held for a frame's whole fan-out, so every subscriber is given the frames in one order
	order &sync.Mutex = sync.new_mutex()
}

// InprocRegistry is the single process-global: name -> hub, plus a monotonic id
// source so each bus can filter its own echoes without rand collisions.
struct InprocRegistry {
mut:
	hubs    map[string]&InprocHub
	next_id u32
}

__global (
	inproc_reg shared InprocRegistry
)

pub struct InprocBus {
mut:
	name  string
	id    u32
	queue chan CanFrame
	// posted for frames queued and once at the close, so a receive waits for a frame with a
	// timeout without a `select`, which allocates its case arrays on every call
	ready sync.Semaphore
	// frames queued and not yet posted for: a send queues its frame for every subscriber before
	// it posts any of them (send)
	unposted &stdatomic.AtomicVal[u64] = stdatomic.new_atomic(u64(0))
	// a handle that sends and is no subscriber (open_inproc_sender): its queue holds nothing
	sends_only bool
	// Frames a sender dropped because THIS subscriber's queue was full -- the in-process bus's
	// only loss, counted on the sender's thread and read on the subscriber's (#213).
	dropped u64
	// what recv pops into: the pinned V moves a local that `try_pop` writes into onto the heap,
	// one allocation per frame (docs/known_issues.md)
	rx CanFrame
}

// open_inproc_sender is a handle on the named bus that sends and never receives: not one of the
// hub's subscribers, so no frame is queued for it.
pub fn open_inproc_sender(name string) &InprocBus {
	mut bus := &InprocBus{
		name:       name
		queue:      chan CanFrame{}
		sends_only: true
	}
	bus.ready.init(0)
	lock inproc_reg {
		inproc_reg.next_id++
		bus.id = inproc_reg.next_id
	}
	return bus
}

// parse_inproc_iface recognises `inproc` or `inproc:NAME` (default name 'CAN').
// Returns none for anything else, so open() can dispatch.
fn parse_inproc_iface(iface string) ?string {
	if iface == 'inproc' {
		return 'CAN'
	}
	if iface.starts_with('inproc:') {
		name := iface[7..]
		return if name.len > 0 { name } else { 'CAN' }
	}
	return none
}

// open_inproc attaches to the named in-process bus, creating it on first use.
pub fn open_inproc(name string) !&InprocBus {
	mut bus := &InprocBus{
		name:  name
		queue: chan CanFrame{cap: inproc_queue_cap}
	}
	bus.ready.init(0)
	lock inproc_reg {
		inproc_reg.next_id++
		bus.id = inproc_reg.next_id
		if mut hub := inproc_reg.hubs[name] {
			hub.subs << bus
		} else {
			inproc_reg.hubs[name] = &InprocHub{
				subs: [bus]
			}
		}
	}
	return bus
}

// send broadcasts the frame to every other bus on the same name. A full
// subscriber queue drops the frame (bus overload) rather than blocking the sender.
pub fn (mut b InprocBus) send(frame CanFrame) ! {
	// A FRAME NO CONTROLLER COULD SEND is refused here too, not only on hardware. This bus is what
	// every headless test and the whole simulation run on, so carrying an `rtr` FD frame, a classic
	// frame with `brs`, or an id too wide for the width it declares makes the simulation a model of
	// something that cannot happen — and a test that passes here and fails on a bench (codex round
	// 2 on #204). So is a payload no frame carries; an FD payload of a length a DLC cannot express
	// is padded, which is what a controller genuinely does. See frame_rules.v and clamps_to_classic.
	if why := software_frame_refusal(frame) {
		return not_written('inproc: ${why}')
	}
	// Padded like every other backend: an in-process bus that carried a 9-byte FD payload
	// verbatim would make a headless test pass where hardware pads to 12, which is the one
	// thing the default transport must never do.
	mut f := if frame.fd {
		CanFrame{
			...frame
			data: fd_pad(frame.data)
		}
	} else {
		frame
	}
	// A STAMP FROM ANOTHER BUS IS NOT THIS ONE'S. This bus hands the sender's own struct to its
	// subscribers, so a frame received off vcan0 and forwarded here would arrive still claiming the
	// kernel read it — a SocketCAN time for a frame this bus never timed. An in-process bus has no
	// clock of its own, so every frame it delivers says so (#149).
	f.hw_ns = 0
	f.hw_domain = ''
	f.placed_ns = 0
	// UNDER the registry's read lock, and through try_push: a non-blocking push either lands
	// the frame or reports the queue full, so nothing here waits on a subscriber while holding
	// the lock — which is what lets the fan-out skip the target list a send used to build first. That
	// list, and the `select` per target it was walked with (V builds its case arrays per
	// statement), were ~1.2 KB of garbage per frame, on the thread whose collections are the
	// replay stutter (#299's follow-up). Same outcome per subscriber: delivered, or dropped and
	// counted for the one that fell behind (codex round 10 on #231).
	// The frame is queued for every subscriber under the hub's lock, as a wire puts it in front of
	// every node at once: a subscriber that takes it at once and answers cannot queue the answer
	// for a third one ahead of the frame it answers. So a send waits for another sender's pushes on
	// the same hub, holding the registry's read lock. A post claims every frame queued since the
	// last one, so a full queue is never posted for.
	rlock inproc_reg {
		if hub := inproc_reg.hubs[b.name] {
			mut order := unsafe { hub.order }
			order.lock()
			for s in hub.subs {
				if s.id == b.id {
					continue
				}
				mut t := unsafe { s }
				if t.queue.try_push(f) == .success {
					t.unposted.add(1)
				} else {
					stdatomic.add_u64(&t.dropped, 1)
				}
			}
			order.unlock()
			for s in hub.subs {
				if s.id == b.id {
					continue
				}
				mut t := unsafe { s }
				if t.unposted.swap(0) > 0 {
					t.ready.post()
				}
			}
		}
	}
}

// recv returns the next frame from another participant within timeout_ms
// (timeout_ms < 0 blocks indefinitely), or error('timeout') — or, once the bus is closed and its
// queue drained, error('bus is closed') at once, so a closed bus never answers a retry-on-timeout
// loop with a wait it does not do: a spin (#401). A frame queued is taken without waiting; else
// the wait is on `ready`, every post of which a frame taken, or the close, answers — one posted
// for a frame another receive already took is a wake-up that finds the queue empty and waits on.
pub fn (mut b InprocBus) recv(timeout_ms int) !CanFrame {
	if b.sends_only {
		// typed as the carrier's end, so a loop that drains until it is gone ends
		return carrier_gone('inproc:${b.name}: opened for sending only')
	}
	if timeout_ms < 0 {
		frame := <-b.queue or { return carrier_gone(inproc_closed) }
		b.ready.try_wait()
		return frame
	}
	deadline := time.sys_mono_now() + u64(timeout_ms) * u64(time.millisecond)
	for {
		match b.queue.try_pop(mut b.rx) {
			.success {
				b.ready.try_wait()
				return b.rx
			}
			.closed {
				return carrier_gone(inproc_closed)
			}
			.not_ready {}
		}
		now := time.sys_mono_now()
		if now >= deadline {
			return timed_out
		}
		b.ready.timed_wait(i64(deadline - now))
	}
	return timed_out
}

// health: an in-process broadcast has no error counters — nothing to report, honestly.
pub fn (mut b InprocBus) health() BusHealth {
	return .unknown
}

// diagnostics: frames senders dropped because this subscriber's queue was full (#213).
pub fn (mut b InprocBus) diagnostics() BusDiagnostics {
	return BusDiagnostics{
		dropped: stdatomic.load_u64(&b.dropped)
	}
}

// error_counters: no controller, so nothing to count.
pub fn (mut b InprocBus) error_counters() ErrorCounters {
	return ErrorCounters{}
}

// reconcile_silence — nothing to reconcile: this bus has no controller, so it generates no
// acknowledgement and `SilentBus` refusing its sends is the whole of listen-only here.
pub fn (mut b InprocBus) reconcile_silence(want bool) ! {
	{}
}

pub fn (mut b InprocBus) close() {
	lock inproc_reg {
		if mut hub := inproc_reg.hubs[b.name] {
			hub.subs = hub.subs.filter(it.id != b.id)
		}
	}
	b.queue.close()
	b.ready.post()
}

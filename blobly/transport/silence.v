module transport

import sync

// silence.v — what each WIRE's transceiver was last told, who tells it, and in what order.
//
// WHY THIS IS NOT A FIELD ON THE BUS. Listen-only at the transceiver is a property of the
// CONTROLLER, not of a handle: `canSetBusOutputControl` and `CAN_SetValue(PCAN_LISTEN_ONLY)` both
// configure the channel, and every handle open on that wire sees the result. Remembering it per
// bus therefore gets two things wrong at once, in opposite directions:
//
//   - TOO MANY WRITES. The app opens each wire several times per Start (a reader, transmit taps,
//     a diagnostics bus), and on Kvaser a mode change must be bracketed by canBusOff/canBusOn —
//     so one operator tick became one bus bounce per handle, each of them dropping traffic, to
//     apply a setting the first one had already applied.
//   - TOO FEW. A handle that is only ever SENT on never reaches its own reconcile, so on a wire
//     with no reader nothing would notice a mark being lifted and the controller stayed silent
//     while `send` reported success.
//
// Keyed by wire and consulted by every entry point instead, both stop being possible.
//
// EMPTY AT PROCESS START, AND THAT IS LOAD-BEARING. The controller's mode outlives the process
// that set it — Kvaser's `canClose` does not reset it (measured; PCAN's `CAN_Uninitialize` does) —
// so a run that ended while a wire was marked leaves the next one opening a channel that is
// already silent, with no mark to say so. An empty table means the first attempt on every wire
// ALWAYS reaches the driver, whatever the answer.
//
// AND WHAT THE DRIVER RESETS, THE TABLE MUST FORGET. The reverse of that case is just as wrong:
// PCAN's close DOES reset the mode, so a record surviving it would let the next open skip a write
// the controller needs, and hand back an acknowledging channel for a row that is still marked
// (codex round 1 on #219). `forget_wire_silence` is what a backend whose close resets the
// controller must call.

struct SilenceApplied {
mut:
	mu    sync.Mutex
	wires map[string]bool
	// One mutex per wire, so a transition can be held across the driver call without a
	// process-wide lock being held across I/O — see apply_silence.
	locks map[string]&sync.Mutex
	// Wires whose controller REFUSED the mode the policy asks for — see wire_silence_fault.
	faults map[string]SilenceFault
	// The fault forget_wire_silence dropped from a wire, until take_silence_fault hands it out.
	dropped map[string]SilenceFault
}

// silence_applied is process-wide for the reason listen_tbl is: the side that decides and the
// sides that carry it out are several call chains apart, and a pointer threaded between them
// would have to reach every backend's open.
__global silence_applied = &SilenceApplied{}

// wire_silence_lock returns the mutex that serialises transitions on one wire, creating it on
// first use. The registry lock is held only for the lookup, never across the driver call.
fn wire_silence_lock(k string) &sync.Mutex {
	silence_applied.mu.lock()
	defer {
		silence_applied.mu.unlock()
	}
	if m := silence_applied.locks[k] {
		return m
	}
	m := sync.new_mutex()
	silence_applied.locks[k] = m
	return m
}

fn recorded_silence(k string) ?bool {
	silence_applied.mu.lock()
	defer {
		silence_applied.mu.unlock()
	}
	return silence_applied.wires[k] or { return none }
}

fn record_silence(k string, silent bool) {
	silence_applied.mu.lock()
	defer {
		silence_applied.mu.unlock()
	}
	silence_applied.wires[k] = silent
}

fn unrecord_silence(k string) {
	silence_applied.mu.lock()
	defer {
		silence_applied.mu.unlock()
	}
	silence_applied.wires.delete(k)
}

// apply_silence brings this wire's controller to `want`, calling `set` only when the wire is not
// already known to be there. `set` answers 0 for success, and anything else is reported as it is.
//
// SERIALISED PER WIRE, ACROSS THE DRIVER CALL, and that is the point of the second map. Publishing
// the requested state and then doing the I/O unlocked lets two opposite transitions finish in the
// wrong order: mark on, mark off again while the first write is still in flight, and the table
// ends up recording `true` while the `false` write is the one that actually landed last — after
// which every later attempt to silence the wire is suppressed as redundant, and the controller
// acknowledges indefinitely (codex round 1 on #219). Holding the wire's own lock makes the record
// and the controller agree by construction.
//
// It is deliberately NOT the process-wide lock: #211 was what holding one of those across I/O
// cost, and there is nothing to be gained by making two different wires wait for each other.
//
// A FAILURE MAKES THE WIRE UNKNOWN rather than restoring the previous value, because a refused
// reconfiguration leaves the controller in a state nobody measured. Unknown is the honest record
// and also the useful one: the next attempt writes instead of comparing against a guess.
pub fn apply_silence(iface string, want bool, set fn (bool) int) ! {
	apply_silence_explained(iface, want, set, generic_silence_reason)!
}

// apply_silence_explained is apply_silence with the backend's own reading of a refused status.
// One rule for every backend — the lock, the record, the fault — and one place a backend may
// differ: what a refusal MEANS.
pub fn apply_silence_explained(iface string, want bool, set fn (bool) int, explain fn (bool, int) SilenceReason) ! {
	apply_silence_impl(iface, want, set, explain, false)!
}

// apply_silence_probe is apply_silence_explained WITHOUT the recorded-state shortcut: the driver is
// asked even when the record says the wire is already where the policy wants it.
//
// For a backend whose controller can be changed behind our back — a CANsub is a REST device that
// another tool can reconfigure, or that reboots — and whose closure therefore reads the device
// before it writes. Called from that backend's poll thread, once per period: the record is what
// makes every OTHER caller free, and the probe is what keeps the record honest (codex round 1 on
// #223: with only the shortcut, the advertised periodic readback never happened once a mode was
// recorded, and an externally re-silenced or re-enabled controller went unnoticed indefinitely).
pub fn apply_silence_probe(iface string, want bool, set fn (bool) int, explain fn (bool, int) SilenceReason) ! {
	apply_silence_impl(iface, want, set, explain, true)!
}

fn apply_silence_impl(iface string, want bool, set fn (bool) int, explain fn (bool, int) SilenceReason, probe bool) ! {
	k := wire_key(iface)
	mut wl := wire_silence_lock(k)
	wl.@lock()
	defer {
		wl.unlock()
	}
	if !probe {
		if have := recorded_silence(k) {
			if have == want {
				return
			}
		}
	}
	st := set(want)
	if st == silence_stale {
		return error('${iface}: listen-only was not applied — the bus is closed')
	}
	if st == silence_not_attempted {
		// A FAULT ABOUT THE OTHER DIRECTION DOES NOT SURVIVE A REQUEST FOR THIS ONE, even one the
		// device could not be asked about: the request it was about is gone. Left standing, a
		// refused tick went on showing NOT SILENT after the row was unticked for as long as the
		// device stayed unreachable (codex round 10 on #223). The applied record is kept — that
		// is about the controller, which did not change because we could not ask it.
		if f := wire_silence_fault(iface) {
			if f.want != want {
				clear_silence_fault(k)
			}
		}
		// NOTHING NEW IS KNOWN, AND THE OLD RECORD STANDS. This used to forget the applied mode too,
		// on the reasoning that an unreachable device is an unknown one — and a CANsub whose REST
		// endpoint blinked while its WebSocket stayed healthy then had every sender re-run the
		// failed GET on the send path and refuse the frame: a health-side outage dropped all
		// experiment traffic (codex round 2 on #223). The controller did not change because we
		// could not ask it; the record says what was last applied, and the probe will re-ask.
		return error('${iface}: listen-only was not applied — the bus is closing or the device could not be reached')
	}
	if st != 0 {
		unrecord_silence(k)
		r := explain(want, st)
		record_silence_fault(k, SilenceFault{
			want:     want
			why:      r.why
			declared: r.declared
		})
		return error(r.why)
	}
	record_silence(k, want)
	clear_silence_fault(k)
}

fn record_silence_fault(k string, f SilenceFault) {
	silence_applied.mu.lock()
	defer {
		silence_applied.mu.unlock()
	}
	silence_applied.faults[k] = f
}

// drop_silence_fault is clear_silence_fault for a fault that ends with its wire and was not put
// right: kept aside for take_silence_fault.
fn drop_silence_fault(k string) {
	silence_applied.mu.lock()
	defer {
		silence_applied.mu.unlock()
	}
	if f := silence_applied.faults[k] {
		silence_applied.dropped[k] = f
	}
	silence_applied.faults.delete(k)
}

fn clear_silence_fault(k string) {
	silence_applied.mu.lock()
	defer {
		silence_applied.mu.unlock()
	}
	silence_applied.faults.delete(k)
}

// SilenceFault is a controller that would not do what its row asked.
//
// `want` IS PART OF IT, and leaving it out inverted the diagnosis. A refusal can be in EITHER
// direction: a wire being silenced whose controller keeps acknowledging, or a wire being
// transmit-enabled whose controller will not leave listen-only — and the second is not "still
// acknowledging", it is "nothing this wire sends reaches the bus". Reported as one message, the
// panel described every fault as the first kind and was exactly backwards for half of them
// (codex round 4 on #219).
pub struct SilenceFault {
pub:
	want bool   // what the row asked the controller for
	why  string // the driver's own words
	// DECLARED: the backend is saying "this is how the device works", not "a call failed". A
	// CANsub refusing PHY reconfiguration on a live channel is declared; a Kvaser
	// canSetBusOutputControl returning -13 is not. The distinction is what lets a bench tool
	// report a phase as not applicable for the first and as a failure for the second — without
	// it, any driver hiccup on PCAN or Kvaser would have read as a stated limitation
	// (code-review high on #223).
	declared bool
}

// SilenceReason is what a backend's `explain` returns for a refused driver status: the operator's
// sentence, and whether the refusal is the device's rule rather than a fault.
pub struct SilenceReason {
pub:
	why      string
	declared bool
}

// silence_stale is the status a `set` closure returns when the BUS it belongs to is no longer
// running: a thread of a closed run getting the lock late. Nothing is recorded and NOTHING IS
// CLEARED — the wire may belong to a newer generation now, whose faults are its own (codex round
// 11 on #223: an old CANsub probe finishing its readback after close() cleared the new run's
// other-direction fault on the same wire).
pub const silence_stale = -1_000_001

// silence_not_attempted is the status a `set` closure returns when it did NOT reach the driver —
// the bus is closing, or the device could not even be read. apply_silence records nothing for it
// and FORGETS nothing either: not a fault, because nothing was refused, and the last applied mode
// still stands, because the controller cannot have changed by our failing to ask it.
pub const silence_not_attempted = -1_000_000

fn generic_silence_reason(want bool, st int) SilenceReason {
	return SilenceReason{
		why: 'the controller would not be set ${silence_word(want)} (driver status ${st})'
	}
}

// wire_silence_fault reports that this wire's controller REFUSED the mode its row asks for, or
// `none` when it is doing what it was told.
//
// WHY A RECORD AND NOT JUST AN ERROR. The `open` path turns a refusal into a refusal to open, and
// `send` returns it to a caller who can act. Neither reaches the case that matters most: a PASSIVE
// listener never calls send, so on a wire that is only ever RECEIVED from, a mid-run failure to
// silence the controller had no way out at all — the reconcile is best-effort there on purpose,
// because a receive that fails takes the wire's reader down with it and health.v already settles
// that a degraded wire must be degraded and never removed (codex round 3 on #219).
//
// So the failure is recorded rather than discarded, and the Buses panel reads it beside the row.
// It is a FACT about the wire, in the same family as `last RX 45s`: the app said listen-only, the
// controller did not agree, and an operator watching a live vehicle needs to know which of those
// they are looking at. Cleared the moment a later attempt succeeds — every receive retries, so a
// transient refusal disappears on its own.
pub fn wire_silence_fault(iface string) ?SilenceFault {
	k := wire_key(iface)
	silence_applied.mu.lock()
	defer {
		silence_applied.mu.unlock()
	}
	return silence_applied.faults[k] or { return none }
}

// take_silence_fault is the fault standing on this wire, else the one that went with the wire's
// last handle since the last take: for a reader that looks now and then, which a handle opened and
// closed between two looks would otherwise pass by. The dropped one is handed out once.
pub fn take_silence_fault(iface string) ?SilenceFault {
	k := wire_key(iface)
	silence_applied.mu.lock()
	defer {
		silence_applied.mu.unlock()
	}
	dropped := silence_applied.dropped[k] or { SilenceFault{} }
	had := k in silence_applied.dropped
	silence_applied.dropped.delete(k)
	if f := silence_applied.faults[k] {
		return f
	}
	if had {
		return dropped
	}
	return none
}

// wire_silence_applied is the mode this wire's controller is recorded in (true listen-only), none
// where that is not known: never applied or read, refused, or forgotten with the wire's last
// handle. It tells a fault that was put right from one that went with its wire.
pub fn wire_silence_applied(iface string) ?bool {
	return recorded_silence(wire_key(iface))
}

// note_silence_applied records a mode this wire's controller was put into by something other than
// apply_silence — an OPEN that set it before the channel joined the bus.
//
// THAT ORDER IS A SAFETY PROPERTY, not an optimisation. Both drivers bring a channel onto the bus
// as part of opening it, so a mode applied afterwards leaves a window, however short, in which a
// row marked listen-only is an ACKNOWLEDGING node on somebody's live vehicle — at a bitrate that
// is a default nobody has confirmed, which is the very thing the silent-by-default rule exists to
// prevent (codex round 1 on #219). So the backends set the mode first and tell the table here.
pub fn note_silence_applied(iface string, silent bool) {
	k := wire_key(iface)
	mut wl := wire_silence_lock(k)
	wl.@lock()
	defer {
		wl.unlock()
	}
	record_silence(k, silent)
	clear_silence_fault(k)
}

// forget_wire_silence drops what this wire is recorded as, so the next attempt reaches the driver.
//
// For a backend whose CLOSE resets the controller — PCAN's `CAN_Uninitialize` does, Kvaser's
// `canClose` does not — because a record that outlives the state it describes is worse than none.
pub fn forget_wire_silence(iface string) {
	k := wire_key(iface)
	mut wl := wire_silence_lock(k)
	wl.@lock()
	defer {
		wl.unlock()
	}
	unrecord_silence(k)
	// AND THE FAULT WITH IT. A fault describes a CONTROLLER that would not do what its row asked;
	// once the driver has reset that controller there is no longer anything for it to describe, and
	// the Buses panel does not ask whether a row is running before it shows one. Left behind, a
	// stopped row went on displaying NOT SILENT about hardware nobody holds, until some later open
	// happened to succeed (codex round 8 on #219).
	drop_silence_fault(k)
}

// forget_silence_claims drops every record, so the next attempt on any wire reaches the driver.
//
// For tests, and for `cmd/silentcheck`, which uses it to make its "the last run ended while this
// wire was marked" phase mean what it says: the controller remembers and a fresh process does not,
// and within one process nothing else reproduces that.
pub fn forget_silence_claims() {
	silence_applied.mu.lock()
	defer {
		silence_applied.mu.unlock()
	}
	silence_applied.wires.clear()
	silence_applied.faults.clear()
	silence_applied.dropped.clear()
}

// silence_word is for messages: "listen-only"/"normal" is what an operator recognises, where
// `true` and `false` need the reader to remember which way round the flag runs.
fn silence_word(silent bool) string {
	return if silent { 'listen-only' } else { 'normal' }
}

// silence_fault_change is the Log's line for a wire whose silence fault changed between two looks,
// or none when nothing did: a new or different fault named with what the row asked, a cleared one
// saying the controller now agrees. The Buses row shows the standing fault; this narrates it, so a
// declared one (a SocketCAN controller set otherwise on its host, a CANsub that will not
// reconfigure a live channel) is said where an operator reads.
pub fn silence_fault_change(iface string, was ?SilenceFault, now ?SilenceFault) ?string {
	if f := now {
		if w := was {
			if w == f {
				return none
			}
		}
		asked := if f.want { 'marked listen-only' } else { 'transmit-enabled' }
		return '${iface}: ${asked}, but ${f.why}'
	}
	if w := was {
		return '${iface}: the controller now agrees with the row (${silence_word(w.want)})'
	}
	return none
}

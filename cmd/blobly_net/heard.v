module main

import blobly.sysview
import blobly.transport

// heard.v — each node's last frame or datagram this run, for the System panel: what the buses
// carried that the model names a node for (sysview.Ear), never anything this process sent. It
// states when a node was last heard and makes no judgement about a silence (stale.v's rule).

// Heard is a node's last frame or datagram: when (host ms since the run's start), what, and on
// which bus or row.
struct Heard {
	t_ms f64
	what string
	via  string
}

// ear_wires is what the run reads, for sysview.ear: each CAN row by its wire and name, and whether
// a SOME/IP row listens. A wire under both its spellings, as build_wire_dbs keys it: the
// adapter-aware one and the one a live row's frames are filed under (destination_key of the
// interface), which differ for a vendor adapter where its driver is not. A row by the project's
// enabled bit, what Start opens: the runtime one a previous run's reader may still be retiring.
// Caller holds app.mu or is the GUI thread while stopped.
fn (app &App) ear_wires() ([]sysview.EarWire, bool) {
	mut out := []sysview.EarWire{}
	mut someip := false
	for ci, c in app.chans {
		on := if ci < app.proj.channels.len { app.proj.channels[ci].enabled } else { c.enabled }
		if !on {
			continue
		}
		match c.kind {
			.can {
				cfg := transport.destination_key_for(c.adapter, c.iface)
				live := transport.destination_key(c.iface)
				out << sysview.EarWire{
					wire: cfg
					row:  c.name
				}
				if live != cfg {
					out << sysview.EarWire{
						wire: live
						row:  c.name
					}
				}
			}
			.someip {
				someip = true
			}
			.doip, .lin {}
		}
	}
	return out, someip
}

// heard_publish_locked installs a run's ear and events and forgets what the previous run heard.
// Caller holds app.mu.
fn (mut app App) heard_publish_locked(e sysview.Ear, events sysview.EventTable) {
	app.ear = e
	app.events = events
	app.heard = map[string]Heard{}
	app.event_seen = map[string]EventSeen{}
	app.heard_at = -1
}

// heard_follow_model gives a running run the ear and the events of a system model loaded mid-run,
// so the names the panel draws and the names the RX loops record are one model's; which nodes were
// heard stays. What was heard of the other model's events goes, in a stopped run too: one id may be
// another event in this model. GUI thread.
fn (mut app App) heard_follow_model(sys &sysview.System) {
	app.mu.lock()
	app.event_seen = map[string]EventSeen{}
	app.heard_at = -1
	if app.running {
		wires, someip := app.ear_wires()
		app.ear = sys.ear(wires, someip)
		app.events = sys.event_table()
	}
	app.mu.unlock()
}

// heard_snapshot is the panel's copy of what was heard, who could be and who is simulated, taken
// under app.mu at most four times a second rather than every frame. GUI thread.
fn (mut app App) heard_snapshot(now_ms f64) {
	if app.heard_at >= 0 && now_ms - app.heard_at < heard_snap_ms {
		return
	}
	app.heard_at = now_ms
	app.mu.lock()
	app.heard_snap = app.heard.clone()
	app.heard_known = app.ear.known.clone()
	app.event_snap = app.event_seen.clone()
	app.mu.unlock()
	app.heard_sim = app.simulated_nodes()
}

const heard_snap_ms = 250.0

// heard_frame_locked notes a frame of `wire` the bus brought (not ours): from the RX loop, or
// once a refused send hands back an echo it had claimed (settle_echo_locked), which may be older
// than what the node was last heard by. Caller holds app.mu.
fn (mut app App) heard_frame_locked(wire string, f transport.CanFrame, t_ms f64) {
	if f.rtr {
		return
	}
	s := app.ear.frame(wire, f.id, f.extended) or { return }
	if prev := app.heard[s.node] {
		if prev.t_ms > t_ms {
			return
		}
	}
	app.heard[s.node] = Heard{
		t_ms: t_ms
		what: s.what
		via:  s.bus
	}
}

// heard_datagram_locked notes a SOME/IP datagram of `node` on row `row`: `what` its event's name,
// '' for a message the model declares no event for. Caller holds app.mu.
fn (mut app App) heard_datagram_locked(node string, what string, row string, t_ms f64) {
	app.heard[node] = Heard{
		t_ms: t_ms
		what: if what != '' { what } else { 'SOME/IP' }
		via:  row
	}
}

// simulated_nodes is the rest-bus nodes this run simulates (a simulated diagnostic server or DoIP
// entity is not one): on a project row that is enabled, with their tick in the Simulation panel
// on. Their frames are this process's, so never heard from the bus. GUI thread (app.sims and the
// ticks are written on it).
fn (app &App) simulated_nodes() map[string]bool {
	mut out := map[string]bool{}
	if !app.running {
		return out
	}
	for sc in app.sims {
		if sc.proj_idx < 0 || sc.proj_idx >= app.proj.channels.len
			|| !app.proj.channels[sc.proj_idx].enabled {
			continue
		}
		for n in sc.nodes {
			if app.sim_enabled[sim_key(sc.proj_idx, sc.pch, n.name)] or { true } {
				out[n.name] = true
			}
		}
	}
	return out
}

// heard_of is a node's entry of `heard`, none when it was not heard.
fn heard_of(heard map[string]Heard, node string) ?Heard {
	return heard[node] or { return none }
}

// heard_text is a node's line in the System panel: how long ago it was last heard and by what, or
// why there is nothing to say. `known` is whether anything the run reads would name it.
fn heard_text(h ?Heard, known bool, simulated bool, running bool, now_ms f64) string {
	if !running {
		return '— (not running)'
	}
	if v := h {
		return '${age_text(now_ms - v.t_ms)} ago — ${v.what} on ${v.via}'
	}
	if simulated {
		return '— simulated by this run, so its frames are ours'
	}
	if !known {
		return '— nothing the project reads names it'
	}
	return 'not since Start'
}

// heard_suffix is the node list's note beside a node's name: its silence once past the stale
// notice, that it was never heard, or that this run simulates it; nothing while it is heard, or
// the run is stopped.
fn heard_suffix(h ?Heard, known bool, simulated bool, running bool, now_ms f64) string {
	if !running {
		return ''
	}
	if v := h {
		age := now_ms - v.t_ms
		return if age > silence_notice_ms { age_text(age) } else { '' }
	}
	if simulated {
		return 'sim'
	}
	return if known { 'never' } else { '' }
}

// age_text is a duration of host ms as the panel says it: tenths of a second below ten seconds,
// whole seconds below two minutes, then minutes.
fn age_text(ms f64) string {
	s := if ms < 0 { 0.0 } else { ms / 1000.0 }
	if s < 10 {
		return '${s:.1f} s'
	}
	if s < 120 {
		return '${int(s)} s'
	}
	return '${int(s / 60)} min'
}

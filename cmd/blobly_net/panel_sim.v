module main

import blobly.nm
import blobly.sim
import blobly.transport
import vgui

// draw_sim lists the in-process simulation workload: each channel's simulated ECUs,
// expandable to their signal generators + request/response rules.
fn draw_sim(mut app App) {
	vis, op := vgui.begin_closable('Simulation', app.show_sim)
	app.show_sim = op
	if !vis {
		vgui.end()
		return
	}
	if app.sims.len == 0 {
		vgui.text_dim('no simulated ECUs in this project')
		vgui.end()
		return
	}
	vgui.text_dim_wrapped('tick an ECU, or a message of it, to send it; untick to stop it. Works while running.')
	// one line either way, so the first tick does not move the rows under the pointer
	if app.dirty {
		vgui.text_colored(230, 170, 70, '● modified — Ctrl+S saves the ticks with the project')
	} else {
		vgui.text_dim('the ticks are saved with the project')
	}
	// stopped, who announces NM is read as the next Start will: a node's announcement is a message
	// it sends, though the database gives it no cycle
	app.nm_follow(false)
	for sc in app.sims {
		// each bus is a collapsible group, collapsed by default (### keeps the id stable if the
		// label changes)
		// id by project row, not interface or name: two channels on one interface — or two rows
		// sharing a name too — collapsed into a single imgui id, so expanding one expanded the
		// other. Same substitution as sim_key, name and interface in it too so a deleted row's
		// open state does not pass to the row that takes its index. The label names the row
		// where its name is shared.
		hdr_bus := if sc.who != sc.pch.name { '${sc.iface}  ${sc.who}' } else { sc.iface }
		if !vgui.tree_node('${hdr_bus}   (${sc.nodes.len})###simbus_${sc.proj_idx}|${sc.pch.name}|${sc.iface}') {
			continue
		}
		// the nodes announcing on the wire's NM cluster, as the run (or the next Start) reads it:
		// on an announced frame only a drop takes effect
		mut wire_nm := ?nm.Config(none)
		app.mu.lock()
		if c := app.nm_cfg[transport.destination_key_for(sc.pch.adapter, sc.iface)] {
			wire_nm = c
		}
		app.mu.unlock()
		anns, _ := nm.announcements(wire_nm, sc.nodes)
		for node in sc.nodes {
			// the widgets' ids: sim_key, not '<iface>:<node>', because two channels can share an
			// interface string and a node name — and the row INDEX, because two rows may share
			// both (#575). The ticks are the project row's own (App.switch_off).
			key := sim_key(sc.proj_idx, sc.pch, node.name)
			off := app.proj.channels[sc.proj_idx].switched_off
			// a DoIP row's node is its diagnostics alone: the ECU's own tick switches them
			doip_node := sc.pch.kind() == .doip
			en := if doip_node { off.answers(node.name) } else { !off.node(node.name) }
			nen := vgui.checkbox('##simen_${key}', en)
			if nen != en {
				mut now := off.with_node(node.name, !nen)
				if doip_node && nen {
					now = now.with_uds(node.name, false)
				}
				app.switch_off(sc.proj_idx, now)
			}
			vgui.same_line()
			// A shorthand node (project `simulate:`, e.g. from "Simulate the rest") carries NO
			// explicit config by design — build_node derives its frames from the DBC by
			// transmitter name. Printing "0 sig / 0 resp" for it reads as "this ECU sends
			// nothing", which is wrong and alarming; say where its behaviour comes from.
			// Protection is worth its own word in the header. It is invisible on the wire until
			// the ECU rejects a frame, so "is this node protected?" must be answerable without
			// opening the project file.
			// ASCII only: fonts are loaded without expanded glyph ranges, and the fallback
			// ProggyClean is ASCII-only, so a shield or an arrow renders as a missing-glyph box.
			prot := if node.protect.len > 0 { '  [P${node.protect.len}]' } else { '' }
			has_uds := node.uds != none && sc.pch.kind() == .can
			diag := if node.uds != none && !has_uds { '  [UDS]' } else { '' }
			uds_on := !off.server(node.name)
			// Protection is orthogonal to BEHAVIOUR, in the label exactly as in from_project: a
			// protect-only node still transmits its DBC-derived frames, so calling it
			// "0 sig / 0 resp" recreates the "this ECU sends nothing" reading the line above
			// exists to avoid. The protection count is appended to whichever label applies.
			hdr := if node.signals.len == 0 && node.responses.len == 0 {
				'${node.name}  (frames derived from the DBC)${prot}${diag}###${key}'
			} else {
				'${node.name}  (${node.signals.len} sig / ${node.responses.len} resp)${prot}${diag}###${key}'
			}
			expanded := vgui.tree_node(hdr)
			if has_uds {
				vgui.same_line()
				vgui.begin_disabled(!nen)
				nuds := vgui.checkbox('UDS##simuds_${key}', uds_on)
				vgui.end_disabled()
				vgui.set_item_tooltip('Answers diagnostic requests. Untick to leave them unanswered; its other messages go on.')
				if nuds != uds_on {
					app.switch_off(sc.proj_idx, off.with_uds(node.name, !nuds))
				}
			}
			if expanded {
				for g in node.signals {
					vgui.text('    ${g.signal}: ${g.typ}')
				}
				for r in node.responses {
					vgui.text('    ${r.request} -> ${r.response}')
				}
				// Protection that matches nothing is applied nowhere while the count above still
				// claims it is on. Say so here, next to the claim.
				if u := node.uds {
					mut what := 'rx 0x${u.rx:X} / tx 0x${u.tx:X}'
					if u.dids.len > 0 {
						what += ', ${u.dids.len} DID(s)'
					}
					if u.dtcs.len > 0 {
						what += ', ${u.dtcs.len} DTC(s)'
					}
					vgui.text_wrapped('[UDS] diagnostic server: ${what}')
				}
				for w in sim.validate_cfg(sc.db, node) {
					vgui.text_dim_wrapped('! ${w}')
				}
				draw_sim_messages(mut app, sc.proj_idx, sc.iface, node.name, sim.message_rows(sc.db,
					node, anns), uds_on)
				for pr in node.protect {
					mut what := []string{}
					if pr.counter != '' {
						what << 'counter ${pr.counter}'
					}
					if pr.crc != '' {
						what << '${pr.profile} -> ${pr.crc}'
					}
					if id := pr.data_id {
						what << 'id 0x${id:02X}' // shown even when 0: an explicit zero id is
						// not the same as none, and telling them apart is the whole point when
						// you are staring at a checksum mismatch
					}
					vgui.text('    [P] ${pr.message}: ${what.join(', ')}')
				}
				vgui.tree_pop()
			}
		}
		vgui.tree_pop()
	}
	vgui.end()
}

// draw_sim_messages is a row per message of a simulated node: a tick that sends it or not, its
// name, a menu of the faults that take effect on it and, where the simulation does not send it on
// its own, the reason (its name is grey then); a fault that is on is named in the reason's place.
// A tick is the project's (`switched_off:`), and a fault the run's: a message a script drops
// (sim.fault) shows unticked too, and ticking it lifts that; a message has one fault at a time, and
// its tick clears it. `uds_on` is the node's UDS tick, which is what its diagnostic answer goes by.
fn draw_sim_messages(mut app App, pi int, iface string, node string, rows []sim.MessageRow, uds_on bool) {
	for r in rows {
		cur := sim.injected_fault(iface, node, r.name)
		// asked per message: a tick above this one in the same frame has moved it
		off := app.proj.channels[pi].switched_off.message(node, r.name)
		id := '${iface}_${node}_${r.name}'
		// a message nothing sends has nothing to switch, unless it is switched off already or a
		// script has put a fault on it
		fixed := r.sending.served || (r.sending.never() && !cur.active() && !off)
		sent := !off && cur.kind != .drop && !r.sending.never() && (uds_on || !r.sending.served)
		vgui.begin_disabled(fixed)
		nsent := vgui.checkbox('##simmsg_${id}', sent)
		vgui.end_disabled()
		if nsent != sent {
			if cur.active() {
				sim.inject(iface, node, r.name, sim.Fault{})
			}
			if off == nsent {
				app.switch_off(pi, app.proj.channels[pi].switched_off.with_message(node, r.name,
					!nsent))
			}
		}
		note := r.sending.note()
		vgui.same_line()
		if note == '' {
			vgui.text(r.name)
		} else {
			vgui.text_dim(r.name)
		}
		if !r.sending.never() && r.fault_kinds().len > 0 {
			vgui.same_line()
			draw_sim_faults(iface, node, r, cur, id, sent)
		}
		if cur.active() && cur.kind != .drop {
			vgui.same_line()
			vgui.text_colored(235, 150, 60, sim_fault_label(cur.kind, cur.signal))
		} else if note != '' {
			vgui.same_line()
			vgui.text_dim(note)
			vgui.set_item_tooltip(r.sending.why())
		}
	}
}

// draw_sim_faults is a message's fault menu behind its button. Closed to a
// message not sent, of which no other fault would reach the wire.
fn draw_sim_faults(iface string, node string, r sim.MessageRow, cur sim.Fault, id string, sent bool) {
	vgui.begin_disabled(!sent)
	if vgui.line_button('fault...##simfault_${id}') {
		vgui.open_popup('simfaults_${id}')
	}
	vgui.end_disabled()
	if !vgui.begin_popup('simfaults_${id}') {
		return
	}
	if vgui.menu_item_check('no fault', !cur.active()) && cur.active() {
		sim.inject(iface, node, r.name, sim.Fault{})
	}
	for k in r.fault_kinds() {
		sig := if k == .out_of_range { r.offer.oor_signal } else { '' }
		if vgui.menu_item_check(sim_fault_label(k, sig), cur.kind == k) && cur.kind != k {
			sim.inject(iface, node, r.name, sim.Fault{
				kind:   k
				signal: sig
			})
		}
	}
	vgui.end_popup()
}

fn sim_fault_label(k sim.FaultKind, signal string) string {
	return match k {
		.none_ { 'no fault' }
		.drop { 'drop' }
		.bad_crc { 'bad crc' }
		.freeze_ctr { 'freeze counter' }
		.out_of_range { 'out of range (${signal})' }
	}
}

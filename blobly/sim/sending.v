// What makes a simulated node send each of its messages: what the Simulation panel shows a
// message by, and what unsent_note counts by.
module sim

import blobly.candb
import blobly.nm
import blobly.project

// Sending is what makes a simulated node send one message.
pub struct Sending {
pub:
	served     bool // its diagnostic server sends it, when a tester asks (served_message)
	on_its_own bool // the simulation sends it unasked, or as the answer a rule or CAN TP gives
	on_change  bool // a changed value of a signal of it sends it (candb.Message.on_change)
	answer     bool // the database marks it a diagnostic answer (DiagResponse)
	on_request bool // a J1939 Request for its group does (SimMessage.on_request)
}

// waits is whether the node, simulated and left alone, never sends the message.
pub fn (s Sending) waits() bool {
	return !s.served && !s.on_its_own
}

// never is whether nothing at all makes the node send it.
pub fn (s Sending) never() bool {
	return s.waits() && !s.on_change && !s.on_request
}

// note is the few words that go beside the message's name, '' for one the simulation sends.
pub fn (s Sending) note() string {
	if s.served {
		return 'diagnostic answer'
	}
	if !s.waits() {
		return ''
	}
	mut by := []string{}
	if s.on_change {
		by << 'on change'
	}
	if s.on_request {
		by << 'on request'
	}
	return if by.len == 0 { 'never sent' } else { 'only ${by.join(' or ')}' }
}

// why is note's explanation, '' for a message the simulation sends.
pub fn (s Sending) why() string {
	if s.served {
		return "The node's diagnostic server sends it, when a tester asks. The simulation does not."
	}
	if !s.waits() {
		return ''
	}
	mut out := if s.answer {
		'The database marks it as a diagnostic answer, and the node has no diagnostic server to send it.'
	} else {
		'The database gives it no cycle to send it on.'
	}
	if s.on_change {
		out += ' It is sent when a generator or a value set by a script changes one of its signals.'
	}
	if s.on_request {
		out += ' It is sent when a J1939 Request (PGN 0xEA00) asks for its group.'
	}
	return out
}

// sent_unasked: the ECU sends `m` on its own, or as the answer a response rule or CAN TP gives.
fn (ecu SimEcu) sent_unasked(m SimMessage) bool {
	return m.sends() || m.msg.tp.flow_only()
		|| ecu.rules.any(it.resp_id == m.msg.id && it.resp_ext == m.msg.ext)
}

// MessageRow is one message of a simulated node as the Simulation panel lists it.
pub struct MessageRow {
pub:
	name    string
	sending Sending
	offer   FaultOffer
}

// message_rows is every message the database names `node` a sender of, in the file's order, with
// what sends it and the faults that take effect on it; `anns` the announcements of its wire.
pub fn message_rows(db candb.Database, node project.NodeCfg, anns []nm.Announce) []MessageRow {
	ecu := from_project(db, node)
	prot := protections(db, node)
	mut rows := []MessageRow{}
	for m in db.messages_from(node.name) {
		mut s := Sending{
			served: served_message(node, m)
		}
		for sm in ecu.messages {
			if sm.msg.id == m.id && sm.msg.ext == m.ext {
				s = Sending{
					on_its_own: ecu.sent_unasked(sm) || announced_frame(anns, node.name, m)
					answer:     m.diag.kind == .response
					on_change:  sm.msg.on_change()
					on_request: sm.on_request()
				}
				break
			}
		}
		rows << MessageRow{
			name:    m.name
			sending: s
			offer:   fault_offer(node, m, prot[m.name] or { []E2e{} }, anns)
		}
	}
	return rows
}

// fault_kinds is what the row's fault menu offers beside no fault. A dropped message is not among
// them: it is the row's tick.
pub fn (r MessageRow) fault_kinds() []FaultKind {
	return r.offer.kinds.filter(it !in [FaultKind.none_, .drop])
}

module sim

import blobly.sysview

// events.v — E2E on the SOME/IP events a system.toml declares (sysview.SysEvent), judged by the
// Verifier the CAN messages are: a counter per event and source, since two senders of one event
// each count for themselves.

// EventChecks is one listener's E2E state.
pub struct EventChecks {
mut:
	by map[string]EventCheck
}

struct EventCheck {
	event &sysview.SysEvent // whose declaration `v` was built from
mut:
	v &Verifier
}

// event_sources is how many event and source pairs one listener's counters are kept for. Past it
// they start over, a first message judged by its CRC alone: a datagram's source is whatever it
// says, so what a run may hear is not bounded by the system.
const event_sources = 256

// check judges a message that is event `e` (its refusal ''), from `from` ("host:port"); none for an
// event with no E2E. A repeat or a jump of the counter is judged against that source's last one.
// The event's timeout is not: a datagram is timed by when it was read, not by the network.
pub fn (mut c EventChecks) check(e &sysview.SysEvent, from string, payload []u8) ?Violation {
	if e.e2e == none {
		return none
	}
	key := '${e.message_id():08X} ${from}'
	mut ck := c.by[key] or { EventCheck{
		event: unsafe { nil }
		v:     unsafe { nil }
	} }
	// another declaration, from a model loaded since, is another check
	if isnil(ck.v) || voidptr(ck.event) != voidptr(e) {
		msg := e.e2e_message()?
		if c.by.len >= event_sources {
			c.by.clear()
		}
		v := new_verifier(msg, declared_e2e(msg))
		ck = EventCheck{
			event: unsafe { e }
			v:     &Verifier{
				...v
			}
		}
		c.by[key] = ck
	}
	return ck.v.check(payload)
}

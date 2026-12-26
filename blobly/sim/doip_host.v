// The UDS handler a hosted DoIP entity serves behind. Shared by the GUI and the headless
// runner: both had their own copy of the wire policy for a write to DID 0xF190, so a
// correction to accepted lengths or announcement handling in one would have made the same
// project behave differently depending on which side ran it.
module sim

import blobly.uds
import blobly.doip

// DoipHost is a hosted entity's mutable serving state: the doip.Host its entities serve behind.
// `entity` is the entity bound last (entity_for), whose announcement a VIN write moves.
pub struct DoipHost {
pub mut:
	server uds.Server
	entity &doip.DoipServer = unsafe { nil }
}

// entity_for is a new entity of identity `cfg` serving behind this host, which answers for it from
// then on (connection_ended).
pub fn (mut h DoipHost) entity_for(cfg doip.ServerCfg) &doip.DoipServer {
	h.entity = doip.new_hosted(cfg, mut h)
	return h.entity
}

// handle serves one physically addressed request (serve).
pub fn (mut h DoipHost) handle(req []u8) []u8 {
	return h.serve(req, false)
}

// handle_functional serves a request that arrived on the functional address (serve), through the
// server's own functional entry (uds.Server.handle_functional): one rule on CAN and DoIP for what
// a broadcast may not do, S3 kept either way.
pub fn (mut h DoipHost) handle_functional(req []u8) []u8 {
	return h.serve(req, true)
}

// serve answers a request either way it was addressed, keeping the entity's two identity surfaces
// in step. A functional 0x2E is served like a physical one (ISO 14229-1 does not restrict it, and
// blobly_emb's comm/uds dispatches it), so the F190 rule is applied here, on both paths.
//
// A write to DID 0xF190 changes the SERVED identity, so the ANNOUNCED one has to move with it
// or the entity spends the rest of the run advertising a VIN it no longer reports. A VIN of
// any other length than 17 is refused rather than accepted: vehicle_announcement zero-pads or
// truncates to 17 while the server would return it whole, which is the same split created at
// runtime instead of from configuration. A described server judges the write itself (its
// gates, then the declared size), and the announcement follows only a 17-byte VIN it accepted.
fn (mut h DoipHost) serve(req []u8, functional bool) []u8 {
	w := uds.written_did(req) or { return h.answer(req, functional) }
	if w.did != 0xF190 {
		return h.answer(req, functional)
	}
	if w.data.len != 17 && !h.server.described {
		return [u8(0x7F), uds.sid_write_data_by_identifier, 0x31] // requestOutOfRange
	}
	resp := h.answer(req, functional)
	if resp.len > 0 && resp[0] == 0x6E && w.data.len == 17 && h.entity != unsafe { nil } {
		h.entity.set_vin(w.data.bytestr())
	}
	return resp
}

fn (mut h DoipHost) answer(req []u8, functional bool) []u8 {
	return if functional { h.server.handle_functional(req) } else { h.server.handle(req) }
}

// connection_idle: the tester's connection is quiet, for the entity bound last (connection_ended) —
// the server's clock runs on, and S3 ends a session left alone.
pub fn (mut h DoipHost) connection_idle(entity &doip.DoipServer) {
	if voidptr(entity) == voidptr(h.entity) {
		h.server.idle()
	}
}

// connection_ended: an entity's tester connection ended — what the server kept for it (a seed or
// 0x29 challenge, an unlock, the session it opened) ends with it, as on the board (comm/diag
// remote_dropped), for the entity bound LAST: a host bound to a new entity (the GUI's watcher
// re-binds one host when its node is ticked off and on, and does not join the old entity's serving
// thread) ignores a late close from the one before, which would otherwise reset the new
// connection's session, challenge and unlock. The next connection authenticates for itself.
pub fn (mut h DoipHost) connection_ended(entity &doip.DoipServer) {
	if voidptr(entity) == voidptr(h.entity) {
		h.server.connection_dropped()
	}
}

// telem/cmd — the capture control protocol (blobly_emb/docs/telemetry.md "Control & read-out").
//
// Config-declared cmd/rsp (NOT UDS): the host sends a TraceCmd on cmd_id (0x7E2) to
// arm/stop/reset/dump; the target acks with a TraceRsp on rsp_id (0x7E3) and, on dump,
// streams its buffer out as Record frames (0x7E5). blobly_net builds the cmd here.
module telem

// TraceCmd opcodes (b0). Match blobly_emb/comm/trace/control.v.
pub const op_arm = u8(1) // (re)arm capture from empty
pub const op_start = u8(2) // begin capturing (alias of arm)
pub const op_stop = u8(3) // stop now (freeze/full at the current fill)
pub const op_reset = u8(4) // clear + re-arm
pub const op_set_push = u8(5) // configure the unsolicited push
pub const op_dump = u8(6) // stream the buffer out (as Record frames)
pub const op_status = u8(7) // just report state
pub const op_ident = u8(8) // report the manifest the image was generated with (node-wide)

// TraceRsp result codes (b1). Match blobly_emb/comm/trace/control.v.
pub const result_ok = u8(0)
pub const result_bad_opcode = u8(1) // an opcode the image does not know (op_ident: built before it)
pub const result_unsupported = u8(2) // known, not served (op_ident: the module was given no identity)

pub const filter_all = u16(0xFFFF) // handler_filter sentinel: all handlers

// TraceRsp state (b2's low nibble).
pub const state_idle = u8(0)
pub const state_capturing = u8(1)
pub const state_full = u8(2)
pub const state_frozen = u8(3)

// TraceRsp freeze cause (b2's high nibble) — why capture stopped, so a trigger-frozen dump is
// distinguishable from a manual stop. A cross-core propagated freeze reads as a trigger too.
pub const freeze_none = u8(0)
pub const freeze_stop = u8(1)
pub const freeze_trigger = u8(2)
// A oneshot that completed on its own (emb docs/telemetry.md; emb#271) — distinct from a host
// stop, which is what lets the target give a stop priority over an overrun racing it.
pub const freeze_full = u8(3)

// encode_trace_cmd builds the 8-byte TraceCmd payload:
// b0 opcode | b1 arg0 | b2-3 period_ms | b4-5 handler_filter | b6-7 core_mask (all LE).
// core_mask selects which cores the command addresses (bit i = core i); 0 = the receiving
// core (core 0), so a single-core target is addressed by the default 0.
pub fn encode_trace_cmd(opcode u8, handler_filter u16, core_mask u16) []u8 {
	return [
		opcode,
		u8(0), // arg0
		u8(0), // period_ms lo
		u8(0), // period_ms hi
		u8(handler_filter), // filter lo
		u8(handler_filter >> 8), // filter hi
		u8(core_mask), // core_mask lo
		u8(core_mask >> 8), // core_mask hi
	]
}

// TraceRsp is the decoded target ack (id 0x7E3):
// b0 opcode_echo | b1 result | b2 state(low nibble) + freeze cause(high nibble) | b3-4
// records_used | b5-6 capacity | b7 core.
pub struct TraceRsp {
pub:
	opcode_echo  u8
	result       u8 // 0 = ok
	state        u8
	cause        u8 // freeze cause (freeze_none/_stop/_trigger/_full)
	records_used u16
	capacity     u16
	core         u8
}

pub fn decode_trace_rsp(p []u8) TraceRsp {
	b2 := u8_at(p, 2)
	return TraceRsp{
		opcode_echo:  u8_at(p, 0)
		result:       u8_at(p, 1)
		state:        b2 & 0x0f
		cause:        b2 >> 4
		records_used: u16le(p, 3)
		capacity:     u16le(p, 5)
		core:         u8_at(p, 7)
	}
}

// IdentRsp is the target's answer to op_ident, on the rsp id like a TraceRsp but laid out for the
// node rather than a ring: b0 opcode_echo (8) | b1 result | b2-5 identity (u32 LE) | b6-7 handler
// rows (u16 LE). The identity is the image's manifest's `ident` row; the count is how many handler
// ids that manifest names. An image from before op_ident answers it result_bad_opcode with a
// TraceRsp's bytes, so nothing past b1 means anything unless result is result_ok.
pub struct IdentRsp {
pub:
	result   u8
	ident    u32
	handlers u16
}

// is_ident_rsp reports whether a frame on the rsp id answers op_ident (and so is not a TraceRsp).
pub fn is_ident_rsp(p []u8) bool {
	return p.len >= 8 && p[0] == op_ident
}

pub fn decode_ident_rsp(p []u8) IdentRsp {
	return IdentRsp{
		result:   u8_at(p, 1)
		ident:    u32(u8_at(p, 2)) | (u32(u8_at(p, 3)) << 8) | (u32(u8_at(p, 4)) << 16) | (u32(u8_at(p, 5)) << 24)
		handlers: u16le(p, 6)
	}
}

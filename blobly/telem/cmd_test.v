module telem

// A dump command for all handlers across cores 0+1: opcode 6, filter 0xFFFF, mask 0x0003.
fn test_encode_trace_cmd_dump() {
	c := encode_trace_cmd(op_dump, filter_all, 0x0003)
	assert c.len == 8
	assert c[0] == op_dump
	assert c[4] == 0xFF && c[5] == 0xFF // handler_filter = all
	assert c[6] == 0x03 && c[7] == 0x00 // core_mask = 0x0003 LE (cores 0 + 1)
}

fn test_encode_trace_cmd_filtered() {
	c := encode_trace_cmd(op_arm, 0x0102, 0)
	assert c[0] == op_arm
	assert c[4] == 0x02 && c[5] == 0x01 // 0x0102 LE
	assert c[6] == 0x00 && c[7] == 0x00 // mask 0 = the receiving core
}

// emb: a TraceRsp echoing op_status, ok, state=full, used=64, cap=64, core=0.
fn test_decode_trace_rsp() {
	// b0 echo | b1 result | b2 state | b3-4 used | b5-6 cap | b7 core
	r := decode_trace_rsp([op_status, 0, state_full, 64, 0, 64, 0, 0])
	assert r.opcode_echo == op_status
	assert r.result == 0
	assert r.state == state_full
	assert r.records_used == 64
	assert r.capacity == 64
	assert r.core == 0
	assert r.cause == freeze_none // no cause bits set in the high nibble

	// frozen by the trigger: b2 = state_frozen (low nibble) | freeze_trigger << 4 (high nibble)
	t := decode_trace_rsp([op_status, 0, state_frozen | (freeze_trigger << 4), 64, 0, 64, 0, 1])
	assert t.state == state_frozen
	assert t.cause == freeze_trigger
	assert t.core == 1
	// cause 3 = full: a oneshot that completed on its own (emb docs/telemetry.md, emb#271).
	// A LITERAL wire byte, not the constant: derived from freeze_full, a renumbering moves
	// both sides of the assertion together while emb and the DBC keep sending 3 — this is
	// the cross-repository golden vector (codex #301 r2).
	f := decode_trace_rsp([op_status, 0, 0x32, 32, 0, 32, 0, 0])
	assert f.state == state_full
	assert f.cause == freeze_full
	assert f.cause == 3
}

// The answer to op_ident — the cross-repository golden vector, the same bytes blobly_emb's
// comm/trace/ident_test.v pins: identity 0x1a2b3c4d, 33 handlers, ok.
fn test_decode_ident_rsp() {
	p := [u8(0x08), 0x00, 0x4d, 0x3c, 0x2b, 0x1a, 0x21, 0x00]
	assert is_ident_rsp(p)
	r := decode_ident_rsp(p)
	assert r.result == result_ok
	assert r.ident == 0x1a2b3c4d
	assert r.handlers == 33
	// a module given no identity: unsupported, the rest zero
	u := decode_ident_rsp([u8(0x08), 0x02, 0, 0, 0, 0, 0, 0])
	assert u.result == result_unsupported
	// an image from before op_ident answers bad_opcode in a TraceRsp's layout
	assert decode_ident_rsp([u8(0x08), 0x01, 0x03, 64, 0, 64, 0, 0]).result == result_bad_opcode
	// a TraceRsp is not an ident answer
	assert !is_ident_rsp([op_status, 0, state_full, 64, 0, 64, 0, 0])
	assert !is_ident_rsp([u8(0x08), 0x00])
}

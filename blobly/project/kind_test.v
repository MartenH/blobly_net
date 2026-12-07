module project

fn test_traced_kinds() {
	// what the trace shows: CAN and LIN frames, SOME/IP datagrams; DoIP is the Diagnostics panel's
	assert RowKind.can.traced()
	assert RowKind.lin.traced()
	assert RowKind.someip.traced()
	assert !RowKind.doip.traced()
}

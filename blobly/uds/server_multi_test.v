module uds

// A read of several DIDs is answered with those the server has, in the request's order.
fn test_several_dids_in_one_read() {
	mut s := default_server()
	s.dids = {
		u16(0x0110): [u8(1), 2]
		u16(0x0112): [u8(3)]
	}
	assert s.handle([u8(0x22), 1, 0x12, 1, 0x11, 1, 0x10]) == [u8(0x62), 1, 0x12, 3, 1, 0x10, 1,
		2]
	assert s.handle([u8(0x22), 1, 0x11, 1, 0x13]) == [u8(0x7F), 0x22, 0x31]
	assert s.handle([u8(0x22), 1, 0x11, 1, 0x10]) == [u8(0x7F), 0x22, 0x31]
	assert s.handle([u8(0x22), 1, 0x10, 1]) == [u8(0x7F), 0x22, 0x13]
}

// An answer longer than the carrier takes is refused, one of exactly its length sent.
fn test_an_answer_past_the_carrier() {
	mut s := default_server()
	s.dids = {
		u16(1): [u8(1), 2, 3]
		u16(2): [u8(4)]
	}
	s.spec.max_response = 9
	assert s.handle([u8(0x22), 0, 1, 0, 2]).len == 9
	s.spec.max_response = 8
	assert s.handle([u8(0x22), 0, 1, 0, 2]) == [u8(0x7F), 0x22, 0x14]
	assert s.handle([u8(0x22), 0, 1]).len == 6
}

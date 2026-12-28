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

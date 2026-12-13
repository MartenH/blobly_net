module transport

// open_sending is open for a caller that only ever sends on the bus — a transmit tap, a wire's
// generators: an in-process bus does not make it one of its subscribers, so it holds no queue of
// frames nobody will read (8192 of them, kept full, on every such handle). Any other bus is
// open's. Its receive answers at once that it cannot.
pub fn open_sending(iface string) !Bus {
	return silenced(iface, pinned_open(iface, open_raw_sending)!)
}

fn open_raw_sending(iface string) !Bus {
	if name := parse_inproc_iface(iface) {
		return open_inproc_sender(name)
	}
	return open_raw(iface)!
}

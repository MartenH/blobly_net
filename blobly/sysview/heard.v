module sysview

// heard.v — which node of the system a frame or a datagram came from, read off what the buses carry
// with no request of its own: the System panel's "last heard" per node. A frame says its sender
// where the model names one node for its identity (a DBC frame's one transmitter, a node's NM alive
// frame, its diagnostic response); a SOME/IP datagram where its source address is one node's
// endpoint. Built once at Start (`ear`); asking it of a frame allocates nothing, of a datagram it
// reads the source address once.

// Speaker is an identity one node sends on a CAN bus.
pub struct Speaker {
pub:
	id   u32
	ext  bool
	node string
	what string // the frame's name, 'NM' or 'diagnostic response'
	bus  string
}

// speakers is every identity on CAN bus `bus` whose sender the model names alone: each frame of the
// bus's DBC whose one transmitter is a node on the bus, each node's NM alive frame and its diagnostic
// response — the frames of the id allocation that a node sends. An identity two nodes send names
// neither and is left out; one a DBC frame gives several transmitters, or one off the bus,
// likewise, whatever else declares it; and one that is a node's diagnostic request, which a
// tester sends.
pub fn (sys System) speakers(bus string) []Speaker {
	return sys.talk[bus] or { []Speaker{} }
}

fn (sys System) compute_speakers(bus string, alloc []IdUse, senders map[u64][]string) []Speaker {
	mut on_bus := map[string]bool{}
	for n in sys.nodes {
		if bus in n.buses {
			on_bus[n.name] = true
		}
	}
	mut cands := []Speaker{}
	mut shared := map[u64]bool{}
	for a in alloc {
		mut node := a.owner
		mut what := ''
		match a.kind {
			'frame' {
				k := heard_key(0, a.id, a.ext)
				tx := senders[k] or { []string{} }
				if tx.len != 1 || !on_bus[tx[0]] {
					// several transmitters, or one off the bus (a gateway forwards it): the
					// identity names nobody, whatever else declares it
					if tx.len > 0 {
						shared[k] = true
					}
					continue
				}
				node = tx[0]
				what = a.owner
			}
			'nm' {
				what = 'NM'
			}
			'diag-rsp' {
				what = 'diagnostic response'
			}
			else {
				continue
			}
		}
		cands << Speaker{
			id:   a.id
			ext:  a.ext
			node: node
			what: what
			bus:  bus
		}
	}
	// an identity two nodes send names neither, and a node's diagnostic request is a tester's
	mut nodes_of := map[u64]string{}
	for a in alloc {
		if a.kind == 'diag-req' {
			shared[heard_key(0, a.id, a.ext)] = true
		}
	}
	for c in cands {
		k := heard_key(0, c.id, c.ext)
		if prev := nodes_of[k] {
			if prev != c.node {
				shared[k] = true
			}
		} else {
			nodes_of[k] = c.node
		}
	}
	mut out := []Speaker{}
	mut taken := map[u64]bool{}
	for c in cands {
		k := heard_key(0, c.id, c.ext)
		if shared[k] || taken[k] {
			continue
		}
		taken[k] = true
		out << c
	}
	return out
}

// Ear is what a run listens for: the speakers of each wire the project reads, and the nodes' endpoint
// addresses. Built once (`ear`), asked per frame (`frame`) and per datagram (`datagram`).
pub struct Ear {
mut:
	wires map[string]int // wire -> its slot in the keys
	ids   map[u64]int    // heard_key(slot, id, ext) -> index into spk
	spk   []Speaker
	hosts map[string]string // host_key(address) -> node
pub mut:
	// the nodes something this run reads would name: a speaker on a wire it reads, or an endpoint
	// address on the system's segments while a SOME/IP row listens
	known map[string]bool
}

// EarWire is one wire the run reads, by the name of a row on it: a system CAN bus named like the
// row is the bus that wire carries (the rule a node's server and NM cluster are found by).
pub struct EarWire {
pub:
	wire string
	row  string
}

// ear is what a run reading `wires` listens for. `someip` says whether a SOME/IP row listens, so
// whether the endpoint addresses of the nodes on the system's SOME/IP segments can be heard at all
// (not a node whose endpoint says `someip = false`). A wire whose rows name no system CAN bus names
// nobody; of several, the first row naming one decides.
pub fn (sys System) ear(wires []EarWire, someip bool) Ear {
	mut e := Ear{}
	for w in wires {
		if w.wire in e.wires {
			continue
		}
		mut bus := ''
		for b in sys.buses {
			if b.name == w.row && b.is_can() {
				bus = b.name
				break
			}
		}
		if bus == '' {
			continue
		}
		slot := e.wires.len
		e.wires[w.wire] = slot
		for s in sys.speakers(bus) {
			e.ids[heard_key(slot, s.id, s.ext)] = e.spk.len
			e.spk << s
			e.known[s.node] = true
		}
	}
	if someip {
		mut segment := map[string]bool{}
		for b in sys.buses {
			if b.kind == 'someip' {
				segment[b.name] = true
			}
		}
		mut shared := map[string]bool{}
		for n in sys.nodes {
			if n.address == '' || n.no_someip || !n.buses.any(segment[it]) {
				continue
			}
			k := host_key(n.address)
			if prev := e.hosts[k] {
				if prev != n.name {
					shared[k] = true
				}
			} else {
				e.hosts[k] = n.name
			}
		}
		for k, _ in shared {
			e.hosts.delete(k)
		}
		for _, n in e.hosts {
			e.known[n] = true
		}
	}
	return e
}

// frame is the speaker a frame of `wire` with this identity is, none where the model names nobody.
pub fn (e &Ear) frame(wire string, id u32, ext bool) ?Speaker {
	slot := e.wires[wire] or { return none }
	i := e.ids[heard_key(slot, id, ext)] or { return none }
	return e.spk[i]
}

// datagram is the node whose endpoint address sent a datagram from `from` ("host:port", "[v6]:port"),
// none for an address no node has, or two.
pub fn (e &Ear) datagram(from string) ?string {
	if e.hosts.len == 0 {
		return none
	}
	return e.hosts[host_key(host_of(from))] or { return none }
}

// host_key is an address as the endpoint table keys it: canonical, without an IPv6 zone, which a
// datagram's source carries and an address in system.toml does not.
fn host_key(h string) string {
	return canonical_host(if i := h.index('%') { h[..i] } else { h })
}

// host_of is the host of "host:port" or "[v6]:port"; a string with no port is the host itself.
pub fn host_of(from string) string {
	if from.starts_with('[') {
		if i := from.index(']') {
			return from[1..i]
		}
		return from
	}
	i := from.last_index(':') or { return from }
	// a bare IPv6 address has several colons and no port
	if from[..i].contains(':') {
		return from
	}
	return from[..i]
}

fn heard_key(slot int, id u32, ext bool) u64 {
	return u64(id) | (u64(if ext { 1 } else { 0 }) << 32) | (u64(slot) << 33)
}

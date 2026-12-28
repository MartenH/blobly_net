// The diagnostic requests the ECU under test sends as a tester (UDS over ISO-TP), and the nodes
// that answer them: what a rest bus is created with so each such node answers through a server of
// its own (a node's `uds:`, sim.uds_nodes). Who asks whom comes from the databases — Vector's
// DiagRequest, DiagResponse, DiagConnection and DiagState (candb.DiagMsg) — and from a recording,
// which shows a request of the ECU's answered on an id another node sends. What a node answers
// with comes from the recording alone: no CAN database states it.
module restbus

import blobly.candb
import blobly.isotp
import blobly.player
import blobly.project
import blobly.sim
import blobly.transport
import blobly.uds

// answer_within_s is the longest a server may take to answer, or to say it still works (P2*).
const answer_within_s = 5.0

// requests_cap is how many different requests one pair of ids is read for, and answers_cap how many
// different answers to one of them: a data identifier polled while it moves has one per value.
const requests_cap = 2000
const answers_cap = 64

// with_sub_function is the services whose second byte carries the bit asking for no positive answer.
const with_sub_function = [u8(0x10), 0x11, 0x19, 0x27, 0x28, 0x29, 0x31, 0x3E, 0x83, 0x85, 0x86,
	0x87]

// soon_s is how long after a request its answer is expected where another request, sent later, could
// have asked for it as well: a server answers within 50 ms unless it says it needs longer.
const soon_s = 0.15

// IsotpLog rejoins the messages one identity carries by ISO-TP, classic frames or CAN-FD, from a
// log's frames in order.
struct IsotpLog {
mut:
	bad  bool // a frame that is not ISO-TP
	buf  []u8 // the message being rejoined
	want int  // its length, 0 with none begun
	next u8   // the sequence number of its next Consecutive Frame
	from f64  // when the message last completed or begun began
}

// take reads the identity's next frame, sent at `t_s`: the message it completes, none for any other. A
// Consecutive Frame out of its place gives the message up.
fn (mut r IsotpLog) take(data []u8, t_s f64) ?[]u8 {
	if data.len == 0 {
		r.bad = true
		return none
	}
	match data[0] >> 4 {
		0 {
			r.want = 0
			one := isotp.single_frame(data) or {
				r.bad = true
				return none
			}
			r.from = t_s
			return one.clone() // the frame's bytes may be the recording's own row
		}
		1 {
			r.want = 0
			n, at := isotp.first_frame_length(data) or {
				r.bad = true
				return none
			}
			if data.len < 8 || n <= 7 || n > isotp.max_pdu {
				r.bad = true
				return none
			}
			r.buf = data[at..].clone()
			r.want = int(n)
			r.next = 1
			r.from = t_s
		}
		2 {
			if r.want == 0 {
				return none
			}
			if data[0] & 0x0F != r.next {
				r.want = 0
				return none
			}
			r.next = (r.next + 1) & 0x0F
			r.buf << data[1..]
			if r.buf.len >= r.want {
				whole := r.buf[..r.want].clone()
				r.want = 0
				return whole
			}
		}
		3 {
			isotp.parse_flow_control(data) or {
				r.bad = true
				return none
			}
		}
		else {
			r.bad = true
		}
	}
	return none
}

// Exchange is a request and the answer it got, and how often.
struct Exchange {
	req  []u8
	resp []u8
mut:
	n    u64
	last u64 // its latest place among the bus's exchanges
}

// Asked is a request in flight.
struct Asked {
	req []u8
	at  f64
mut:
	until   f64   // when an answer to it must have begun
	pending bool  // a server has said it still works on it
	by      []int // the identities that answered it
}

// takes is whether `resp` answers the request by what it echoes. One that asked for no positive
// answer gets one only from a server that said it needed longer.
fn (a Asked) takes(resp []u8) bool {
	quiet := a.req.len > 1 && a.req[1] & 0x80 != 0 && a.req[0] in with_sub_function
	return match uds.answer_to(a.req, resp) {
		.positive { !quiet || a.pending }
		.negative, .pending { true }
		else { false }
	}
}

// Flight is a request in flight by its places: its identity's in DiagRead.ids, and there in `reqs`.
struct Flight {
	id int
	k  int
}

// DiagId is one identity of the bus as its diagnostics are read.
struct DiagId {
	id       u32
	ext      bool
	owner    Owner
	name     string // the database's message, '' for none
	sender   string // of a message another node sends: that node, '' where several send it
	stated   bool   // the database says the message is diagnostics
	to_every bool   // and that it is a request to every node
mut:
	log     IsotpLog
	longest int     // the longest frame seen on it
	reqs    []Asked // the last request, and the last tester present, which takes no other's place
	long    bool    // a request took more than one frame
	unclear u64     // answers on it that fit more than one request
	msgs    u64     // the messages on it, and how many of them were a request or answered one
	diag    u64
}

// DiagSeen is a request identity and one that answered it, by their places in DiagRead.ids.
struct DiagSeen {
	rx int
	tx int
mut:
	n     u64
	ex    []Exchange
	of    map[string][]int // a request's exchanges, by their places in `ex`
	lost  u64              // exchanges of requests past requests_cap
	first bool             // it was the first to answer, once at least
}

// DiagRead reads one recorded bus's diagnostics, a frame at a time in the recording's order.
struct DiagRead {
	j1939  bool        // the database declares J1939: its transport protocol's ids are no diagnostics
	stated map[u64]u64 // a request's wire identity -> the one the databases state answers it
mut:
	at    map[u64]int // a wire identity's place in `ids`
	ids   []DiagId
	asked []int // the identities a request came on
	pairs []DiagSeen
	n     u64
}

// diag_read is a reader that knows the pairs the database states for the ECU under test.
fn diag_read(db candb.Database, under_test []string) DiagRead {
	mut stated := map[u64]u64{}
	pairs, _ := stated_pairs(db, under_test)
	for p in pairs {
		stated[wire_key(p.rx, p.ext)] = wire_key(p.tx, p.ext)
	}
	return DiagRead{
		j1939:  db.j1939_declared()
		stated: stated
	}
}

// add reads the bus's next frame, `dec` whose it is.
fn (mut r DiagRead) add(db &candb.Database, f transport.CanFrame, t_s f64, dec player.Decision) {
	if dec.tp || (r.j1939 && f.extended && is_transport(f.id)) {
		return
	}
	k := wire_key(f.id, f.extended)
	mut i := r.at[k] or { -1 }
	if i < 0 {
		i = r.ids.len
		r.at[k] = i
		m := if j := db.message_index(f.id, f.extended) { db.messages[j] } else { candb.Message{} }
		r.ids << DiagId{
			id:       f.id
			ext:      f.extended
			owner:    owner_of(dec.verdict)
			name:     m.name
			sender:   if dec.senders.len == 1 { dec.senders[0] } else { '' }
			stated:   m.diag.kind != .none_
			to_every: m.diag.kind == .functional
			// attributed by its parameter group: J1939, and not this id's message
			log:      IsotpLog{ bad: dec.by_pgn }
		}
	}
	if r.ids[i].log.bad && !r.ids[i].stated {
		return
	}
	if f.data.len > r.ids[i].longest {
		r.ids[i].longest = f.data.len
	}
	msg := r.ids[i].log.take(f.data, t_s) or { return }
	r.ids[i].msgs++
	if msg[0] >= 0x10 && player.is_request_sid(msg[0]) {
		r.ids[i].diag++
		// whoever asks: another tester's request has its own answer, which is not one to ours
		r.ids[i].long = r.ids[i].long || f.data[0] >> 4 != 0
		r.ids[i].reqs = r.ids[i].reqs.filter((it.req[0] == 0x3E) != (msg[0] == 0x3E))
		r.ids[i].reqs << Asked{
			req:   msg
			at:    t_s
			until: t_s + answer_within_s
		}
		if i !in r.asked {
			r.asked << i
		}
	} else {
		r.answered(i, msg, r.ids[i].log.from, t_s)
	}
}

// answered takes message `resp` on identity `tx` as the answer to a request in flight. Where it
// answers several by what it echoes, it is to the one the databases state `tx` answers, else the
// one `tx` answered before; else to one sent within soon_s of the last of them, or that a server
// still works on, and of those one no identity has answered yet rather than one asked of several
// nodes. Where that leaves more than one it is not told whose answer it is, and it is left. It is
// in time where it began in time, at `from_s`; `t_s` is when it was whole.
fn (mut r DiagRead) answered(tx int, resp []u8, from_s f64, t_s f64) {
	mut fits := []Flight{}
	mut last := 0.0
	for i in r.asked {
		if i == tx || r.ids[i].ext != r.ids[tx].ext {
			continue
		}
		for k, a in r.ids[i].reqs {
			if from_s >= a.at && from_s <= a.until && tx !in a.by && a.takes(resp) {
				fits << Flight{i, k}
				last = if a.at > last { a.at } else { last }
			}
		}
	}
	if fits.len == 0 {
		return
	}
	r.ids[tx].diag++
	at := r.which(fits, tx, last) or {
		r.ids[tx].unclear++
		return
	}
	i := at.id
	if uds.answer_to(r.ids[i].reqs[at.k].req, resp) == .pending {
		r.ids[i].reqs[at.k].until = t_s + answer_within_s
		r.ids[i].reqs[at.k].pending = true
		return
	}
	r.ids[i].reqs[at.k].by << tx
	mut p := r.pair(i, tx)
	if p < 0 {
		p = r.pairs.len
		r.pairs << DiagSeen{
			rx: i
			tx: tx
		}
	}
	r.n++
	r.pairs[p].n++
	r.pairs[p].first = r.pairs[p].first || r.ids[i].reqs[at.k].by.len == 1
	r.pairs[p].keep(r.ids[i].reqs[at.k].req, resp, r.n)
}

// which is the request of `fits` that identity `tx` answered, the last of them sent at `last`.
fn (r &DiagRead) which(fits []Flight, tx int, last f64) ?Flight {
	if fits.len == 1 {
		return fits[0]
	}
	k := wire_key(r.ids[tx].id, r.ids[tx].ext)
	stated := fits.filter((r.stated[wire_key(r.ids[it.id].id, r.ids[it.id].ext)] or { u64(0) }) == k)
	if stated.len == 1 {
		return stated[0]
	}
	before := fits.filter(r.ids[it.id].reqs[it.k].by.len == 0 && r.pair(it.id, tx) >= 0)
	if before.len == 1 {
		return before[0]
	}
	soon := fits.filter(r.ids[it.id].reqs[it.k].pending
		|| r.ids[it.id].reqs[it.k].at >= last - soon_s)
	open := soon.filter(r.ids[it.id].reqs[it.k].by.len == 0)
	of := if open.len > 0 { open } else { soon }
	if of.len == 1 {
		return of[0]
	}
	known := of.filter(r.pair(it.id, tx) >= 0)
	return if known.len == 1 { known[0] } else { none }
}

// keep counts one more exchange, the bus's `at`th. Past answers_cap different answers to one
// request, a new one takes the place of the one seen least, the oldest of several.
fn (mut p DiagSeen) keep(req []u8, resp []u8, at u64) {
	k := req.hex()
	if k !in p.of && p.of.len >= requests_cap {
		p.lost++
		return
	}
	mut of := p.of[k] or { []int{} }
	mut least := -1
	for i in of {
		if p.ex[i].resp == resp {
			p.ex[i].n++
			p.ex[i].last = at
			return
		}
		if least < 0 || p.ex[i].n < p.ex[least].n
			|| (p.ex[i].n == p.ex[least].n && p.ex[i].last < p.ex[least].last) {
			least = i
		}
	}
	e := Exchange{
		req:  req
		resp: resp
		n:    1
		last: at
	}
	if of.len >= answers_cap {
		p.ex[least] = e
		return
	}
	of << p.ex.len
	p.of[k] = of
	p.ex << e
}

fn (r &DiagRead) pair(rx int, tx int) int {
	for i, p in r.pairs {
		if p.rx == rx && p.tx == tx {
			return i
		}
	}
	return -1
}

// is_diag is whether an identity carries diagnostics: the database says so, or every frame on it
// was ISO-TP and most of its messages a request or an answer to one. A message of another kind may
// look like either now and then, as one that counts in its first bytes does.
fn (d DiagId) is_diag() bool {
	return d.stated || (!d.log.bad && 2 * d.diag >= d.msgs)
}

// seen is the pairs both of whose identities carry diagnostics. One that only ever answered after
// another node did, and once, may have answered a request the recording does not hold: it counts
// where the database says the request goes to every node.
fn (r &DiagRead) seen() []DiagSeen {
	return r.pairs.filter(r.ids[it.rx].is_diag() && r.ids[it.tx].is_diag()
		&& (it.first || it.n > 1 || r.ids[it.rx].to_every))
}

// answers is the identities other nodes answered the ECU under test's requests on: sent when
// asked, so neither on a cycle nor by a track.
fn (r &DiagRead) answers() map[u64]bool {
	mut out := map[u64]bool{}
	for p in r.seen() {
		if r.ids[p.rx].owner == .ours && r.ids[p.tx].owner == .others {
			out[wire_key(r.ids[p.tx].id, r.ids[p.tx].ext)] = true
		}
	}
	return out
}

// DiagPair is a request identity of the ECU under test and the one a node answers it on.
struct DiagPair {
	node string
	rx   u32
	tx   u32
	ext  bool
	// the exchanges a recording shows on it
	n    u64
	ex   []Exchange
	lost u64
	// the databases say so, and not the recording alone
	stated bool
	// asked of every node
	to_every bool
	// a request took more than one frame, so it went to one node
	long bool
	// the longest frame the recording shows the answers in
	longest int
}

fn hex_id(id u32, ext bool) string {
	return if ext { '0x${id:08X}' } else { '0x${id:03X}' }
}

// receivers is the nodes that receive a message, by its signals.
fn receivers(m candb.Message) []string {
	mut out := []string{}
	for s in m.signals {
		for n in s.receivers {
			if n !in out && n != 'Vector__XXX' {
				out << n
			}
		}
	}
	return out
}

// sent_by_any is whether an ECU under test sends the message.
fn sent_by_any(m candb.Message, nodes []string) bool {
	return m.senders().any(it in nodes)
}

// stated_pairs is the pairs a database states for the ECU under test: per DiagRequest message it
// sends, the DiagResponse message of one other node that answers it — the two naming each other's
// id for their Flow Control (CanTpFcFrameId), else sharing a DiagConnection, else the one whose
// node receives the request. None for one another ECU under test answers; a note for a request with
// no such message, or with several.
fn stated_pairs(db candb.Database, under_test []string) ([]DiagPair, []string) {
	mut out := []DiagPair{}
	mut notes := []string{}
	responses := db.messages.filter(it.diag.kind == .response && it.senders().len == 1)
	for q in db.messages {
		if q.diag.kind != .request || !sent_by_any(q, under_test) {
			continue
		}
		fits := responses.filter(it.ext == q.ext && it.senders()[0] !in q.senders())
		mut to := fits.filter((q.tp.carried && q.tp.fc_id == it.id && q.tp.fc_ext == it.ext)
			|| (it.tp.carried && it.tp.fc_id == q.id && it.tp.fc_ext == q.ext))
		if to.len == 0 && q.diag.connection >= 0 {
			to = fits.filter(it.diag.connection == q.diag.connection)
		}
		// a number every message carries tells none apart
		if to.len != 1 {
			asked := receivers(q)
			// one that names another connection answers another request
			of := if to.len > 0 {
				to
			} else {
				fits.filter(q.diag.connection < 0 || it.diag.connection < 0)
			}
			by := of.filter(it.senders()[0] in asked)
			if by.len > 0 || to.len == 0 {
				to = by.clone()
			}
		}
		if to.len != 1 {
			what := if to.len == 0 {
				'no DiagResponse message of another node is its answer'
			} else {
				'its answer may be ${to.map(it.name).join(' or ')}'
			}
			notes << 'diagnostic request ${q.name} (${hex_id(q.id, q.ext)}): ${what}'
			continue
		}
		// another ECU under test answers it itself
		if sent_by_any(to[0], under_test) {
			continue
		}
		out << DiagPair{
			node:   to[0].senders()[0]
			rx:     q.id
			tx:     to[0].id
			ext:    q.ext
			stated: true
		}
	}
	return out, notes
}

// HeldBytes counts how often each value came; `most` is the one that came most, the first of
// several.
struct HeldBytes {
mut:
	vals [][]u8
	n    []u64
}

fn (mut h HeldBytes) saw(v []u8, n u64) {
	for i, x in h.vals {
		if x == v {
			h.n[i] += n
			return
		}
	}
	h.vals << v
	h.n << n
}

fn (h HeldBytes) most() []u8 {
	mut best := 0
	for i, n in h.n {
		if n > h.n[best] {
			best = i
		}
	}
	return h.vals[best]
}

// plain_text is whether bytes read as a text: a part number or a VIN.
fn plain_text(b []u8) bool {
	return b.len >= 4 && b.all(it.is_alnum() || it in [` `, `-`, `.`, `_`]) && b[0] != ` `
		&& b.last() != ` `
}

struct DidRecord {
	id   u32
	data []u8
}

// did_records is the values in an answer to a read of several DIDs: its records follow the
// request's order, a DID the server does not have left out. A record is as long as `sizes` says,
// else up to the next DID asked for, where its number comes once; none where the answer cannot be
// told apart. The limit: a DID the server left out whose number is by chance in the value before it
// (about one in 65536 per byte) is read as a record, since any answer of unknown sizes has that
// second reading and refusing them all would learn nothing.
fn did_records(req []u8, resp []u8, sizes map[u32]int) []DidRecord {
	mut out := []DidRecord{}
	mut at := 1
	for k := 1; k + 1 < req.len && at < resp.len; k += 2 {
		if !starts(resp, at, req, k) {
			continue
		}
		id := u32(req[k]) << 8 | req[k + 1]
		from := at + 2
		mut end := resp.len
		if size := sizes[id] {
			end = from + size
		} else {
			for j := k + 2; j + 1 < req.len; j += 2 {
				at_next := []int{len: resp.len - from, init: from + index}.filter(it > from
					&& starts(resp, it, req, j))
				if at_next.len > 0 {
					end = if at_next.len == 1 { at_next[0] } else { -1 }
					break
				}
			}
		}
		if end <= from || end > resp.len {
			return []DidRecord{}
		}
		out << DidRecord{id, resp[from..end].clone()}
		at = end
	}
	return if at == resp.len { out } else { []DidRecord{} }
}

fn starts(resp []u8, at int, req []u8, k int) bool {
	return at + 1 < resp.len && resp[at] == req[k] && resp[at + 1] == req[k + 1]
}

// contents fills a server's `uds:` from recorded exchanges: each DID with the value most answers
// gave it, the DTCs with their latest status, and the routine controls with the record most
// answers returned.
fn contents(mut cfg project.UdsCfg, ex []Exchange) {
	mut dids := map[u32]HeldBytes{}
	mut did_order := []u32{}
	mut routines := map[u32]HeldBytes{} // id << 8 | control
	mut routine_order := []u32{}
	mut dtcs := map[u32]u8{}
	mut dtc_order := []u32{}
	mut late := ex.clone()
	late.sort(a.last < b.last)
	for e in ex {
		if uds.answer_to(e.req, e.resp) != .positive {
			continue
		}
		if e.req[0] == 0x22 && e.req.len == 3 && e.resp.len > 3
			&& e.resp.len <= 3 + sim.max_did_bytes {
			id := u32(e.req[1]) << 8 | e.req[2]
			if id == uds.did_active_session {
				continue // the server answers it from the session it is in
			}
			if id !in dids {
				did_order << id
				dids[id] = HeldBytes{}
			}
			dids[id].saw(e.resp[3..].clone(), e.n)
		} else if e.req[0] == 0x31 && e.req.len >= 4 && e.resp.len >= 4 && e.req[1] & 0x7F in [
			u8(1),
			2,
			3,
		] {
			key := (u32(e.req[2]) << 8 | e.req[3]) << 8 | (e.req[1] & 0x7F)
			if key !in routines {
				routine_order << key
				routines[key] = HeldBytes{}
			}
			routines[key].saw(e.resp[4..].clone(), e.n)
		}
	}
	// several read at once, by the sizes of those read alone
	mut sizes := map[u32]int{}
	for id, v in dids {
		sizes[id] = v.most().len
	}
	for e in ex {
		if e.req[0] != 0x22 || e.req.len < 5 || uds.answer_to(e.req, e.resp) != .positive {
			continue
		}
		for r in did_records(e.req, e.resp, sizes) {
			if r.id == uds.did_active_session || r.data.len > sim.max_did_bytes {
				continue
			}
			if r.id !in dids {
				did_order << r.id
				dids[r.id] = HeldBytes{}
			}
			dids[r.id].saw(r.data, e.n)
		}
	}
	for e in late {
		if uds.answer_to(e.req, e.resp) != .positive {
			continue
		}
		if e.req[0] == 0x14 && e.req.len == 4 {
			group := u32(e.req[1]) << 16 | u32(e.req[2]) << 8 | e.req[3]
			for code in dtcs.keys() {
				if group == 0xFFFFFF || group == code {
					dtcs.delete(code)
				}
			}
			continue
		}
		if e.req[0] != 0x19 || e.resp.len < 3 || e.resp[1] !in [u8(0x02), 0x0A] {
			continue
		}
		mut listed := map[u32]bool{}
		for at := 3; at + 4 <= e.resp.len; at += 4 {
			code := u32(e.resp[at]) << 16 | u32(e.resp[at + 1]) << 8 | e.resp[at + 2]
			if code !in dtc_order {
				dtc_order << code
			}
			dtcs[code] = e.resp[at + 3]
			listed[code] = true
		}
		// one not listed is gone where all are listed (0x0A); by a mask (0x02) it has none of its bits
		mask := if e.resp[1] == 0x02 && e.req.len > 2 { e.req[2] } else { u8(0xFF) }
		for code in dtcs.keys() {
			if code in listed {
				continue
			}
			left := dtcs[code] & ~mask
			if left == 0 && (e.resp[1] == 0x0A || dtcs[code] & mask != 0) {
				dtcs.delete(code)
			} else {
				dtcs[code] = left
			}
		}
	}
	for id in did_order {
		v := dids[id].most()
		cfg.dids << if plain_text(v) {
			project.DidCfg{
				id:   id
				text: v.bytestr()
			}
		} else {
			project.DidCfg{
				id:    id
				bytes: v
			}
		}
	}
	for code in dtc_order.filter(it in dtcs) {
		if cfg.dtcs.len < sim.max_dtcs {
			cfg.dtcs << project.DtcCfg{
				code:   code
				status: dtcs[code]
			}
		}
	}
	for key in routine_order {
		id := key >> 8
		mut at := -1
		for i, r in cfg.routines {
			if r.id == id {
				at = i
			}
		}
		if at < 0 {
			at = cfg.routines.len
			cfg.routines << project.RoutineCfg{
				id: id
			}
		}
		rec := routines[key].most()
		match key & 0xFF {
			1 { cfg.routines[at].start = rec }
			2 { cfg.routines[at].stop = rec }
			else { cfg.routines[at].results = rec }
		}
	}
}

// answered_as asks the server `node` describes each different request recorded, in the order
// first asked, and returns how many it was asked and those it answers otherwise than any answer
// recorded: refused where it was granted or the reverse, another refusal, or another length. A
// value may differ, since a recorded one may have moved. What changes what is read afterwards, a
// clear of the DTCs and a write, is asked last.
fn answered_as(node project.NodeCfg, ex []Exchange) (int, []string) {
	mut servers := sim.uds_nodes([node])
	if servers.len == 0 {
		return 0, []string{}
	}
	mut asked := [][]u8{}
	mut otherwise := []string{}
	changes := [u8(0x14), 0x2E]
	mut order := ex.filter(it.req[0] !in changes)
	order << ex.filter(it.req[0] in changes)
	for e in order {
		if e.req in asked {
			continue
		}
		asked << e.req
		got := servers[0].server.handle(e.req)
		if !ex.any(it.req == e.req && alike(it.resp, got)) {
			first := if e.req.len > 6 { e.req[..6] } else { e.req }
			otherwise << first.map('${it:02X}').join(' ') + if e.req.len > 6 { ' ..' } else { '' }
		}
	}
	return asked.len, otherwise
}

fn alike(recorded []u8, got []u8) bool {
	if got.len != recorded.len || got.len == 0 || got[0] != recorded[0] {
		return false
	}
	return got[0] != 0x7F || got == recorded
}

// diagnostics is the servers the rest bus of `row` is created with, one per node the ECU under
// test asks — each a node of that name with its `uds:` alone — and the notes about them. `read` is
// the recorded bus's diagnostics, empty with no recording. One server per node: a node with
// several pairs gets the one with the most exchanges, a stated one of two alike, the rest said.
fn diagnostics(db candb.Database, under_test []string, row project.Channel, read DiagRead) ([]project.NodeCfg, []string) {
	mut found, mut notes := stated_pairs(db, under_test)
	mut functional := map[u64][]string{} // a functional request's identity -> the nodes it reaches
	mut to_all := map[u64]bool{} // those whose database names no receiver: every node
	for m in db.messages {
		if m.diag.kind == .functional && sent_by_any(m, under_test) {
			k := wire_key(m.id, m.ext)
			functional[k] = receivers(m)
			to_all[k] = functional[k].len == 0
		}
	}
	seen := read.seen()
	mut foreign := []string{}
	for p in seen {
		q, a := read.ids[p.rx], read.ids[p.tx]
		k := wire_key(q.id, q.ext)
		if q.owner == .others || a.owner == .ours {
			continue // another tester's, or the ECU under test's own answer
		}
		if q.owner != .ours || a.owner != .others {
			foreign << '${hex_id(q.id, q.ext)} / ${hex_id(a.id, a.ext)}'
			continue
		}
		if a.sender == '' {
			notes << '${a.name} (${hex_id(a.id, a.ext)}) answers ${q.name}: several nodes send it, so none is given a server'
			continue
		}
		others := seen.filter(it.rx == p.rx).map(read.ids[it.tx]).filter(it.owner == .others
			&& it.sender !in ['', a.sender])
		// answered by several nodes: asked of every node, whatever the database calls it
		if k in functional || (!q.stated && others.len > 0) {
			mut to := functional[k] or { []string{} }
			if a.sender !in to {
				to << a.sender
			}
			functional[k] = to
			continue
		}
		mut known := false
		for i, f in found {
			if f.rx == q.id && f.tx == a.id && f.ext == q.ext {
				found[i] = DiagPair{
					...f
					n:       p.n
					lost:    p.lost
					ex:      p.ex
					longest: a.longest
					long:    q.long
				}
				known = true
			}
		}
		if !known {
			found << DiagPair{
				node:    a.sender
				rx:      q.id
				tx:      a.id
				ext:     q.ext
				n:       p.n
				lost:    p.lost
				ex:      p.ex
				longest: a.longest
				long:    q.long
			}
		}
	}
	for i, d in read.ids {
		if d.unclear > 0 && d.owner == .others && d.is_diag() && !seen.any(it.tx == i) {
			notes << '${message_name(db, d.id, d.ext)}: the recording does not show which request its answers are to, so none is set up'
		}
	}
	// the databases say one node answers a request, and the recording that another does
	for f in found.clone() {
		by := found.filter(it.n > 0 && it.rx == f.rx && it.ext == f.ext && it.tx != f.tx)
		if f.n == 0 && by.len > 0 {
			notes << '${message_name(db, f.rx, f.ext)}: the databases state ${message_name(db, f.tx, f.ext)} (${f.node}) as its answer, and the recording shows ${message_name(db, by[0].tx, by[0].ext)} (${by[0].node}); set up as recorded'
			found = found.filter(it.tx != f.tx || it.rx != f.rx || it.ext != f.ext)
		}
	}
	mut nodes := []project.NodeCfg{}
	mut names := []string{}
	for f in found {
		if f.node !in names {
			names << f.node
		}
	}
	for name in names {
		of := found.filter(it.node == name)
		f := own_pair(of)
		// an id serves one node, asked or answering
		if nodes.any(taken(it, f)) {
			notes << "${name}: ${pair_words(db, f)} shares an id with another node's; no server is set up for it"
			continue
		}
		if f.ext && (f.rx <= 0x7FF || f.tx <= 0x7FF) {
			notes << '${name}: ${pair_words(db, f)}: a 29-bit id of 0x7FF or below cannot be stated in a `uds:` block; no server is set up for it'
			continue
		}
		mut cfg := project.UdsCfg{
			rx: f.rx
			tx: f.tx
		}
		mut ex := f.ex.clone()
		// what it is asked on besides: ids asked of every node, and any other it answers on `tx`
		mut others := of.filter(it.tx == f.tx && it.ext == f.ext && it.rx != f.rx)
		for k, to in functional {
			if (name !in to && !to_all[k]) || (k & 1 == 1) != f.ext {
				continue
			}
			mut o := DiagPair{
				...f
				rx:       u32(k >> 1)
				to_every: true
				n:        0
				ex:       []Exchange{}
				lost:     0
			}
			for p in seen {
				if wire_key(read.ids[p.rx].id, read.ids[p.rx].ext) == k
					&& read.ids[p.tx].id == f.tx && read.ids[p.tx].ext == f.ext {
					o = DiagPair{
						...o
						n:    p.n
						ex:   p.ex
						lost: p.lost
					}
				}
			}
			others << o
		}
		mut lost := f.lost
		mut every := -1
		for i, o in others {
			ex << o.ex
			lost += o.lost
			if every < 0 || (o.to_every && !others[every].to_every)
				|| (o.to_every == others[every].to_every && o.n > others[every].n) {
				every = i
			}
		}
		if every >= 0 && (!f.ext || others[every].rx > 0x7FF) {
			cfg.functional = others[every].rx
		}
		cfg.tx_dl = answer_dl(db, f, row)
		contents(mut cfg, ex)
		node := project.NodeCfg{
			name: name
			uds:  cfg
		}
		nodes << node
		notes << '${name} answers the diagnostic requests ${asker(db, f, under_test)} sends it (${pair_words(db, f)}): ${content_words(cfg, ex)}'
		asked, otherwise := answered_as(node, ex)
		if otherwise.len > 0 {
			shown := if otherwise.len > 5 {
				otherwise[..5].join(', ') + ', …'
			} else {
				otherwise.join(', ')
			}
			notes << '${name}: ${otherwise.len} of the ${asked} different requests recorded are answered otherwise than they were (${shown})'
		}
		if i := db.message_index(f.tx, f.ext) {
			tp := db.messages[i].tp
			if tp.carried && (tp.fc_id != f.rx || tp.fc_ext != f.ext) {
				notes << '${name}: the Flow Control for ${db.messages[i].name} comes on ${hex_id(tp.fc_id, tp.fc_ext)}, and its server reads it on ${hex_id(f.rx, f.ext)}: an answer longer than one frame does not get through'
			}
		}
		if lost > 0 {
			notes << '${name}: ${lost} recorded exchanges are not read, past ${requests_cap} different requests'
		}
		if cfg.functional != 0 && !others[every].to_every {
			o := others[every]
			notes << '${name}: requests on ${message_name(db, o.rx, o.ext)}, a second request id, are answered as those sent to every node are: only one of a single frame, and with no word where the service or identifier is not supported'
		}
		for i, o in others {
			if i != every || cfg.functional == 0 {
				notes << '${name}: requests on ${message_name(db, o.rx, o.ext)} are not answered: a server has one request id of its own and one for requests to every node'
			}
		}
		for o in of {
			if o.tx != f.tx || o.ext != f.ext {
				notes << '${name}: ${pair_words(db, o)} is not answered: a node has one server'
			}
		}
	}
	// an id one node is asked on alone is not one every node listens to
	for i, n in nodes {
		mut u := n.uds or { continue }
		if u.functional != 0 && nodes.any(owns_id(it, u.functional)) {
			notes << "${n.name}: requests on ${message_name(db, u32(u.functional), u.rx > 0x7FF)} are not answered: it is an id of another node's server"
			u.functional = 0
			nodes[i].uds = u
		}
	}
	for k, to in functional {
		unanswered := to.filter(it !in names && it !in under_test && seen.any(wire_key(read.ids[it.rx].id, read.ids[it.rx].ext) == k))
		if unanswered.len > 0 {
			notes << '${unanswered.join(', ')} answered requests sent to every node on ${hex_id(u32(k >> 1), k & 1 == 1)} only: no server is set up, since no request id of its own is known'
		}
	}
	if foreign.len > 0 {
		notes << 'recorded diagnostics on ${foreign.join(', ')} are not set up: the databases do not say who sends both'
	}
	return nodes, notes
}

// own_pair is the pair a node's server is set up on: of the response ids it answers on, the one
// with the most exchanges; of the request ids answered there, the one the databases state, else
// one a request longer than a Single Frame came on (which is sent to one node only), else the one
// with the most different requests — a request sent to every node is mostly the same few.
fn own_pair(of []DiagPair) DiagPair {
	mut tx := of[0]
	mut most := u64(0)
	for o in of {
		mut n := u64(0)
		for x in of {
			if x.tx == o.tx && x.ext == o.ext {
				n += x.n
			}
		}
		if n > most {
			tx, most = o, n
		}
	}
	// one the recording never shows is no match for one it does
	mut best := tx
	for o in of.filter(it.tx == tx.tx && it.ext == tx.ext && (it.n > 0 || most == 0)) {
		if (best.n == 0 && o.n > 0) || o.own_rank() > best.own_rank() {
			best = o
		}
	}
	return best
}

fn (p DiagPair) own_rank() int {
	mut asked := map[string]bool{}
	for e in p.ex {
		asked[e.req.hex()] = true
	}
	return asked.len + if p.long { 1 << 20 } else { 0 } + if p.stated { 1 << 21 } else { 0 }
}

// owns_id is whether `id` is one node `n`'s server is asked on alone, or answers on.
fn owns_id(n project.NodeCfg, id u64) bool {
	u := n.uds or { return false }
	return id == u.rx || id == u.tx
}

// taken is whether node `n`'s server uses an id of pair `f`.
fn taken(n project.NodeCfg, f DiagPair) bool {
	u := n.uds or { return false }
	return (u.rx > 0x7FF) == f.ext && (u.rx in [u64(f.rx), f.tx] || u.tx in [
		u64(f.rx),
		f.tx,
	])
}

// answer_dl is the length of the frames the answers go out in on a CAN-FD row: the longest the
// recording shows, else the database's for the answer's message; 0 — frames of 8 bytes — where
// that is none a CAN-FD ISO-TP sender uses.
fn answer_dl(db candb.Database, f DiagPair, row project.Channel) u32 {
	if !row.fd {
		return 0
	}
	mut n := f.longest
	if n == 0 {
		i := db.message_index(f.tx, f.ext) or { return 0 }
		m := db.messages[i]
		if m.tp.carried || m.format == .classic {
			return 0
		}
		n = m.payload_len()
	}
	return if n > 8 && n in isotp.tx_dls { u32(n) } else { 0 }
}

fn message_name(db candb.Database, id u32, ext bool) string {
	i := db.message_index(id, ext) or { return hex_id(id, ext) }
	return '${db.messages[i].name} ${hex_id(id, ext)}'
}

fn pair_words(db candb.Database, f DiagPair) string {
	return '${message_name(db, f.rx, f.ext)}, answered on ${message_name(db, f.tx, f.ext)}'
}

// asker is the ECU under test that sends the pair's requests.
fn asker(db candb.Database, f DiagPair, under_test []string) string {
	i := db.message_index(f.rx, f.ext) or { return under_test.join(', ') }
	return db.messages[i].senders().filter(it in under_test).join(', ')
}

fn content_words(cfg project.UdsCfg, ex []Exchange) string {
	mut what := []string{}
	if cfg.dids.len > 0 {
		what << counted(cfg.dids.len, 'DID', 'DIDs')
	}
	if cfg.dtcs.len > 0 {
		what << counted(cfg.dtcs.len, 'DTC', 'DTCs')
	}
	if cfg.routines.len > 0 {
		what << counted(cfg.routines.len, 'routine', 'routines')
	}
	if what.len > 0 {
		return '${what.join(', ')} from the recording'
	}
	from := if ex.len > 0 { 'the recording shows it answer' } else { 'its databases state' }
	return '${from} no DID, DTC or routine, so a request for one is refused; list them in its `uds:`'
}

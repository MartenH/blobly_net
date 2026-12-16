// wiretap — who put this frame on the wire?
//
// On a normal bench three parties transmit on one bus: we act as the tester, we simulate the
// ECUs around the device under test, and the device under test is real. Every backend delivers
// our own sends back to a monitoring bus instance (transport.test_inproc_cross_delivery pins
// that), so all three arrive at a monitor looking identical, and a trace that only records
// "did I press send" cannot tell them apart.
//
// The label has to be OBSERVED, never declared. Deriving it from configuration ("this id
// belongs to a simulated node") mislabels the one case most worth catching: leave a simulated
// ECU running while the real ECU it stands in for is on the bench and both transmit the same
// id — config-derived labelling paints that collision as normal.
//
// So each emitter records what it is about to send, and a received frame is matched against
// those records. What is left over — everything that matches nothing of ours — is the other
// side. This module is that record; the caller owns the display.
//
// Pure V, no OS-specific code and no GUI (see the module convention in CLAUDE.md).
module wiretap

import blobly.transport

// Origins, in the vocabulary CAN tooling already uses: TX is us, RX is somebody else. The
// simulation is still us, so it is a TX with a marker rather than a category of its own.
//
// REP is the one that is not a direction. A recording opened in the viewer was never transmitted
// by anyone here — and a candump line does not say whether its recorder sent or received it — so
// calling it TX or RX would claim something the file cannot support. (If replay-onto-the-bus
// lands, see #98, those frames ARE ours and become tx_sim; REP keeps meaning "a file on screen".)
pub const tx = 'TX' // we emitted it, as tester
pub const tx_sim = 'TX-S' // our simulated rest-of-bus emitted it
pub const rep = 'REP' // from a recording open in the viewer; nothing was transmitted
pub const rx = 'RX' // not ours — the device under test, or anything else real on the wire

// How long an emission may take to come back before it counts as missing. Generous on purpose:
// an echo is normally there in microseconds, and calling a slow one missing would accuse a
// healthy bus of a fault it does not have.
pub const default_window_ms = f64(2000)

// Bound on outstanding emissions. A bus that never echoes at all (down link, no ACK) would
// otherwise grow this without limit. Dropping the oldest costs a `missed` verdict, never a
// wrong one — the row simply stays unresolved.
pub const default_cap = 1024

// Claim is what an echo resolved to: the caller's identity for the emission, and whether this
// was the FIRST monitor to account for it. Several monitors may watch one interface and each
// claims its own copy, so a caller that acts once per frame — writing a recording, say — must
// act on the first only.
pub struct Claim {
pub:
	seq   u64
	first bool
	tag   string // whatever the caller attached at note(): the logical channel, here
	done  bool   // the caller already accounted for this emission at note() time
	// the send this is the echo of has not settled yet (see Ring.sends_settle): refuse() may
	// still give the echo to another send, or to nobody
	open bool
}

// Provisional is one monitor's claim on a record whose send has not settled: what refuse() needs
// to take the echo again.
struct Provisional {
	monitor int
	t_ms    f64  // when the echo was read
	first   bool // this claim was the first on the record
	esi     bool // the received frame's, which echo identity leaves out
	// the received frame's receive stamp, which echo identity leaves out too (CanFrame.hw_ns)
	hw_ns     i64
	hw_domain string
mut:
	ctx u64 // the caller's identity for what it did with the echo (attach)
}

// Reclaim is what refuse() did with one echo the refused send had claimed: given to the identical
// send noted before the echo was read (`found`, with that send's claim in `to`), else to nobody,
// which makes the frame somebody else's.
pub struct Reclaim {
pub:
	monitor int
	t_ms    f64
	iface   string             // the wire, as wire_key spells it
	frame   transport.CanFrame // as received, ESI and the receive stamp included
	ctx     u64                // as attached to the refused send's claim, else none_ctx
	first   bool               // the refused send's claim was the first on it
	done    bool               // the refused send was accounted for at note() (Claim.done)
	found   bool
	to      Claim
}

// none_ctx is a claim nothing was attached to.
pub const none_ctx = u64(0xFFFF_FFFF_FFFF_FFFF)

// EchoFate is what a refused send's echo comes to for whoever acted on it.
pub enum EchoFate {
	moved     // another send's echo, and the first claim on it: what was done stays, now that send's
	duplicate // another send's echo, already accounted for: what was done is undone
	foreign   // nobody's send: the frame is somebody else's
}

// fate is the one reading of a Reclaim.
pub fn (rc Reclaim) fate() EchoFate {
	if !rc.found {
		return .foreign
	}
	return if rc.to.first && !rc.to.done { EchoFate.moved } else { EchoFate.duplicate }
}

// Pending is one emission still waiting for its echo. `seq` is the caller's row identity,
// returned when the echo arrives so the caller can mark the right row.
struct Pending {
	seq u64
	// Cheap discriminator, computed once at note(). The scan walks every outstanding record for
	// each received frame, and comparing an interface STRING plus a payload ARRAY 1024 times cost
	// ~200us per frame — three times the gap between frames on a saturated 1 Mbit bus. Comparing
	// a u64 first turns that into a rounding error; the exact comparison still runs on a match,
	// so a hash collision cannot attribute somebody else's frame to us.
	key u64
	tag string // caller-owned label, returned with the claim (see Claim.tag)
	// The caller already accounted for this emission itself (wrote it to a recording, say), so
	// whoever claims the echo must not do it again.
	done  bool
	iface string
	id    u32
	ext   bool
	rtr   bool
	fd    bool // CAN-FD: a kind difference, like `ext` — not a decoration on the same frame
	brs   bool
	data  []u8
	t_ms  f64
	// The monitors that existed WHEN THIS WAS SENT. A monitor that opened afterwards never saw
	// the frame, so letting it claim the record would suppress a real frame that merely looks
	// identical.
	//
	// EMPTY means nobody was known to be watching — the sim emits its first frames before the
	// rx loops finish opening, and the same window exists as one shuts down. Those are still our
	// frames, so any monitor may claim them: mislabelling our own traffic as the device under
	// test's breaks the one promise this column makes, and it is the worse trade against
	// possibly swallowing a byte-identical real frame inside that startup window. What an empty
	// set does NOT buy is a verdict: nobody was watching, so nothing can be called missing.
mut:
	allowed []int
	// Every observer that could have seen this went away before it could answer. Distinguishes
	// "nobody was watching when it was sent" (allowed empty from the start) from "the watcher
	// was removed afterwards" — both earn no verdict, but only the second can still be claimed
	// by a straggling echo already in that socket's queue.
	watched_gone bool
	// Which monitors have already accounted for this emission. Several monitors may watch one
	// interface (two channel entries can share a bus), and each gets its own copy of every
	// frame — so a record consumed outright by the first would make our own frame look foreign
	// to the second. Claimed once PER MONITOR keeps both honest while still exposing a second
	// transmitter: a repeat arriving at a monitor that already claimed this record finds
	// nothing left for it.
	claimed []int
	// The send has not been reported sent or refused (Ring.sends_settle only), and the claims
	// made meanwhile, which refuse() takes back.
	// The first provisional claim inline, the rest beside it: nearly every send has one
	// monitor, and the claim path must not allocate per frame.
	open        bool
	prov0       Provisional
	has_prov0   bool
	provisional []Provisional
}

// settled: every monitor that could have seen this emission has accounted for it, so no future
// frame can match it, and its send is not open (a refusal would need it back). Nothing is lost by
// dropping it, so it is dropped as it settles (drop_if_settled).
fn (p &Pending) settled() bool {
	if p.open || p.allowed.len == 0 {
		return false // nobody named: any monitor may still claim it (see `allowed`)
	}
	for m in p.allowed {
		if m !in p.claimed {
			return false
		}
	}
	return true
}

// reportable: dropping this record without its echo is a verdict somebody must hear — it was
// watched, nobody has answered for it, and the watchers are still there. The ONE spelling for
// both eviction paths (cap in note(), age in expire()): two spellings would let one path accuse a
// bus the other exonerates.
fn (p &Pending) reportable() bool {
	return p.claimed.len == 0 && p.allowed.len > 0 && !p.watched_gone
}

// Ring holds the emissions not yet accounted for. Not thread-safe: the caller serialises it
// (the GUI already holds one mutex over the trace this indexes into).
pub struct Ring {
pub mut:
	window_ms f64 = default_window_ms
	cap       int = default_cap
	// The caller reports every noted send's outcome, sent() or refuse(), and a claim stays
	// provisional until it does: a send refused after an identical send's echo claimed its record
	// gives that echo back (refuse).
	sends_settle bool
mut:
	// by reference, so dropping one shifts a pointer per record behind it, not the record
	items []&Pending
}

// note records a frame we are about to put on the wire. Call it BEFORE the send: a monitor
// thread can see the frame the instant the driver takes it, and a record added afterwards
// arrives too late to claim its own echo.
// Returns the row identities evicted to stay within `cap` without ever having been accounted
// for — reported, not dropped in silence, because the whole point of the record is that every
// emission ends with a verdict. Silent eviction would go quiet in exactly the sustained-traffic
// case where a dead bus matters most.
pub fn (mut r Ring) note(seq u64, iface string, f transport.CanFrame, t_ms f64, monitors []int, tag string, done bool) []u64 {
	// THE WIRE, not the spelling. An emitter and the monitor that will see its echo do not have
	// to name the destination the same way: one enabled row may transmit through a tap opened as
	// `vector:ch1` while the single reader for that wire was opened as `vector:1`, and both are
	// the same application channel. Matching raw strings left the emission unclaimable and the
	// frame duplicated as RX — the very bug this ring exists to prevent (codex #174 P1).
	//
	// wire_key, and NOT destination_key: the difference is the whole safety boundary here.
	// destination_key keeps the `@<bitrate>`, and the two sides of an echo do not spell the rate
	// the same way — a tap's identity is built with the rate STRIPPED while a reader claims under
	// its channel's full interface string, so on any wire not at the 500000 default the two would
	// resolve differently and nothing would ever match. wire_key is that identity without the
	// rate, which is right on its own terms too: the rate is a setting ON a wire, not which wire
	// it is. For the software buses it is canonical_iface, so nothing changes for them — and it
	// leaves their `@` alone, because `inproc:bench@A` is a bus NAME.
	wire := transport.wire_key(iface)
	// the payload copied from a local: a clone of the parameter's own field would put the whole
	// frame on the heap first (V3's escape of `f`), per note
	payload := f.data
	r.items << &Pending{
		seq:     seq
		key:     frame_key(wire, f)
		tag:     tag
		done:    done
		allowed: monitors.clone()
		iface:   wire
		id:      f.id
		ext:     f.extended
		rtr:     f.rtr
		fd:      f.fd
		brs:     f.brs
		data:    payload.clone()
		t_ms:    t_ms
		open:    r.sends_settle
	}
	if r.cap > 0 && r.items.len > r.cap + r.cap / 8 {
		// back down to the cap once it is over by an eighth: one walk per cap/8 notes rather than
		// a walk and a shift of the whole ring per note, and never fewer records kept than the cap
		return r.evict(r.items.len - r.cap)
	}
	return []u64{}
}

// evict gives up `k` records, IN PLACE (one compacting pass, nothing allocated), and returns the
// row identities of those whose drop is a verdict (reportable). Cost order, not arrival order: a
// verdictless record (never claimable, never reportable) goes first, then a claimed one whose
// send is still open (it costs a refusal's reclaim, never a verdict), then the oldest. Plain
// arrival order would drop an unwatched record — still claimable, and the startup window depends
// on that — before a watched one, and a watched record before a verdictless one, accusing a
// healthy bus of a miss. A settled record never waits here: it leaves the ring as it settles.
fn (mut r Ring) evict(k int) []u64 {
	mut count := [3]int{}
	for i in 0 .. r.items.len {
		count[r.items[i].cost()]++
	}
	mut take := [3]int{}
	mut left := k
	for c in 0 .. 3 {
		take[c] = if count[c] < left { count[c] } else { left }
		left -= take[c]
	}
	mut evicted := []u64{}
	mut w := 0
	for i in 0 .. r.items.len {
		c := r.items[i].cost()
		if take[c] > 0 {
			take[c]--
			if r.items[i].reportable() {
				evicted << r.items[i].seq
			}
			continue
		}
		if w != i {
			r.items[w] = r.items[i]
		}
		w++
	}
	r.items.delete_many(w, r.items.len - w) // clears the tail, so the dropped records can be collected
	return evicted
}

// cost is a record's eviction class, cheapest first (see evict).
fn (p &Pending) cost() int {
	if p.allowed.len == 0 || p.watched_gone {
		return 0
	}
	return if p.open && !p.reportable() { 1 } else { 2 }
}

// frame_key is a cheap discriminator over everything the exact comparison checks: the interface,
// the id, its width, the RTR flag and the payload. FNV-1a — it only has to spread, not to resist
// anything, because a collision costs one exact comparison and never a wrong answer.
fn frame_key(iface string, f transport.CanFrame) u64 {
	mut h := u64(0xcbf2_9ce4_8422_2325)
	for c in iface {
		h = (h ^ u64(c)) * 0x0000_0100_0000_01b3
	}
	h = (h ^ u64(f.id)) * 0x0000_0100_0000_01b3
	h = (h ^ u64(if f.extended { 1 } else { 0 })) * 0x0000_0100_0000_01b3
	h = (h ^ u64(if f.rtr { 1 } else { 0 })) * 0x0000_0100_0000_01b3
	// FD and BRS are part of the frame's KIND, exactly as `extended` is. Without them a classic
	// frame and an FD frame with the same id and an 8-byte payload hash alike, and a real ECU's
	// classic frame could claim the echo of our FD transmission (or the reverse) — the trace
	// then shows one of ours confirmed by traffic that was never it.
	h = (h ^ u64(if f.fd { 1 } else { 0 })) * 0x0000_0100_0000_01b3
	h = (h ^ u64(if f.brs { 1 } else { 0 })) * 0x0000_0100_0000_01b3
	h = (h ^ u64(f.data.len)) * 0x0000_0100_0000_01b3
	for b in f.data {
		h = (h ^ u64(b)) * 0x0000_0100_0000_01b3
	}
	return h
}

// claim reports which emission this frame is the echo of, consuming it, or none if the frame
// is somebody else's.
//
// ONE-SHOT, oldest first. Consuming the record is what makes a duplicate transmitter visible:
// when a simulated ECU and the real one both send the same id, the first frame claims our
// record and the second finds nothing left, so it is attributed to the bus. Matching without
// consuming would attribute both to us and hide the collision this exists to surface.
pub fn (mut r Ring) claim(monitor int, iface string, f transport.CanFrame, t_ms f64) ?Claim {
	return r.claim_noted_by(monitor, iface, f, t_ms, 1e300)
}

// claim_noted_by is claim over the emissions noted at or before `noted_ms` only, for a caller
// that notes them in time order: a frame taken again after the emission it first claimed came to
// nothing cannot be the echo of a send noted after it arrived.
pub fn (mut r Ring) claim_noted_by(monitor int, iface string, f transport.CanFrame, t_ms f64, noted_ms f64) ?Claim {
	r.drop_expired(t_ms)
	// Resolved the same way `note` resolved it, or an emitter and its monitor that spell one
	// wire differently never meet. See the comment there.
	wire := transport.wire_key(iface)
	want := frame_key(wire, f)
	// BY INDEX, not `for i, p in`. That form copies each Pending — strings, payload, monitor
	// lists and all — for every candidate, which cost ~200us per received frame at a full ring:
	// three times the gap between frames on a saturated 1 Mbit bus. Nothing here needs a copy.
	for i in 0 .. r.items.len {
		if r.items[i].key != want {
			continue // cheap reject before touching anything heap-allocated
		}
		p := r.items[i]
		if p.t_ms > noted_ms {
			break // noted in time order: every later record was noted later still
		}
		if monitor in p.claimed {
			continue // this monitor already accounted for that emission
		}
		if p.allowed.len > 0 && monitor !in p.allowed {
			continue // this socket did not exist when the frame went out
		}
		if p.allowed.len == 0 && p.watched_gone {
			// Its watchers DEPARTED — their sockets are closed, so nothing will read the frame
			// they might have received. An empty allowed set otherwise means "nobody was named,
			// so anyone may claim", and a channel disabled and re-enabled inside the window
			// reuses its index: that new socket never saw this emission, and letting it claim
			// would credit our echo to the wrong row and suppress a real frame as ours.
			continue
		}
		// Width- and kind-exact. An extended frame is NOT the echo of a standard one that
		// happens to share the low 11 bits, an RTR request is not the echo of the data frame
		// answering it, and a CAN-FD frame is not the echo of a classic one carrying the same
		// eight bytes — every shortcut here attributes a real ECU's frame to us.
		if p.iface == wire && p.id == f.id && p.ext == f.extended && p.rtr == f.rtr && p.fd == f.fd
			&& p.brs == f.brs && p.data == f.data {
			first := p.claimed.len == 0
			r.items[i].claimed << monitor
			if p.open {
				pv := Provisional{
					monitor:   monitor
					t_ms:      t_ms
					first:     first
					esi:       f.esi
					hw_ns:     f.hw_ns
					hw_domain: f.hw_domain
					ctx:       none_ctx
				}
				if !p.has_prov0 {
					r.items[i].prov0 = pv
					r.items[i].has_prov0 = true
				} else {
					r.items[i].provisional << pv
				}
			}
			c := Claim{
				seq:   p.seq
				first: first
				tag:   p.tag
				done:  p.done
				open:  p.open
			}
			r.drop_if_settled(i)
			return c
		}
	}
	return none
}

// expire retires emissions whose echo never came, returning their row identities. Callers drive
// this from the emit/receive paths, so on a bus that falls completely silent the last few stay
// unresolved until something moves — the alternative is a timer thread whose only job is to say
// "still nothing", which is a worse trade than a late verdict.
pub fn (mut r Ring) expire(now_ms f64) []u64 {
	mut missed := []u64{}
	// Same prefix property as drop_expired: walk only what has actually aged out, and leave the
	// rest in place instead of rebuilding the array every time this is called.
	mut cut := 0
	for cut < r.items.len && now_ms - r.items[cut].t_ms > r.window_ms {
		cut++
	}
	if cut == 0 {
		return missed
	}
	// Only what NO monitor ever saw, and only where one COULD have: a record kept for a second
	// monitor has already been accounted for once (reporting it again would accuse a bus that
	// carried the frame perfectly well), and an emission made while nothing was watching has no
	// evidence either way — silence is not a fault.
	for i in 0 .. cut {
		if r.items[i].reportable() {
			missed << r.items[i].seq
		}
	}
	// IN PLACE, like note()'s eviction: `r.items[cut..].clone()` copied the whole remaining ring
	// to drop a prefix, on every emitted frame that found one record aged — ~100 KB each at a
	// steady trickle, the rate at which the ring never fills and the cap path never runs.
	r.items.delete_many(0, cut)
	return missed
}

// drop_monitor retires an observer that has gone away — a channel disabled mid-run, or an rx
// loop that exited. Its id leaves every outstanding record, and a record left with NO eligible
// observer can no longer earn a verdict: the frame may well have reached the wire, and the only
// thing that could have said so was deliberately removed. Marking it missing would accuse the
// bus of a fault the user caused by unticking a box.
pub fn (mut r Ring) drop_monitor(monitor int) {
	for i := r.items.len - 1; i >= 0; i-- {
		// Only records this monitor was ELIGIBLE for. An emission noted while nothing was
		// watching has an empty allowed set from the start and must stay claimable — that is the
		// startup window — so an unrelated monitor exiting must not turn it into "its watchers
		// departed".
		if monitor !in r.items[i].allowed {
			continue
		}
		// ELIGIBILITY only. A claim this monitor already made is EVIDENCE — it saw the frame on
		// the wire — and deleting it would let a record with a live second monitor that never
		// received its copy retire as missing, contradicting the one observation we have.
		r.items[i].allowed = r.items[i].allowed.filter(it != monitor)
		if r.items[i].allowed.len == 0 {
			r.items[i].watched_gone = true
		}
		r.drop_if_settled(i) // the monitors left had all answered
	}
}

// forget discards the record for one emission without a verdict — for a send that FAILED, where
// the frame never went out and the caller has already said so on the row itself.
pub fn (mut r Ring) forget(seq u64) {
	for i, p in r.items {
		if p.seq == seq {
			r.items.delete(i)
			return
		}
	}
}

// index_of is the record of emission `seq`, searched from the newest: a send settles moments after
// it is noted.
fn (r &Ring) index_of(seq u64) int {
	for i := r.items.len - 1; i >= 0; i-- {
		if r.items[i].seq == seq {
			return i
		}
	}
	return -1
}

// attach keeps the caller's identity for what it did with `monitor`'s provisional claim on `seq`
// (a recording entry, say), returned by refuse() if that send is refused.
pub fn (mut r Ring) attach(seq u64, monitor int, ctx u64) {
	i := r.index_of(seq)
	if i < 0 {
		return
	}
	if r.items[i].has_prov0 && r.items[i].prov0.monitor == monitor {
		r.items[i].prov0.ctx = ctx
	}
	for k in 0 .. r.items[i].provisional.len {
		if r.items[i].provisional[k].monitor == monitor {
			r.items[i].provisional[k].ctx = ctx
		}
	}
}

// sent settles emission `seq`: the driver took it, so the echoes it claimed are its own.
pub fn (mut r Ring) sent(seq u64) {
	i := r.index_of(seq)
	if i < 0 || !r.items[i].open {
		return
	}
	r.items[i].open = false
	r.items[i].has_prov0 = false
	if r.items[i].provisional.len > 0 {
		r.items[i].provisional = []
	}
	r.drop_if_settled(i)
}

// drop_if_settled removes record i once it is settled: no frame can match it again, and a full
// ring of records nothing will ever ask about made every note and claim walk all of them.
fn (mut r Ring) drop_if_settled(i int) {
	if r.items[i].settled() {
		r.items.delete(i)
	}
}

// unsure settles emission `seq` whose write failed and may still have gone out: the echoes it
// claimed stay its own, and with none its record goes without a verdict, since the caller has
// already said the send failed.
pub fn (mut r Ring) unsure(seq u64) {
	i := r.index_of(seq)
	if i < 0 {
		return
	}
	if r.items[i].claimed.len == 0 {
		r.items.delete(i)
		return
	}
	r.sent(seq)
}

// refuse settles emission `seq` as refused: its record goes without a verdict, and each echo it
// had claimed is claimed again from what is left — by an identical send noted no later than the
// echo was read, else by nobody (the echo was somebody else's frame). Returns what became of
// each, oldest claim first.
pub fn (mut r Ring) refuse(seq u64) []Reclaim {
	i := r.index_of(seq)
	if i < 0 {
		return []
	}
	p := r.items[i]
	r.items.delete(i)
	mut out := []Reclaim{}
	if !p.has_prov0 {
		return out
	}
	f := transport.CanFrame{
		id:       p.id
		extended: p.ext
		rtr:      p.rtr
		fd:       p.fd
		brs:      p.brs
		data:     p.data
	}
	mut provs := [p.prov0]
	provs << p.provisional
	for pv in provs {
		mut rc := Reclaim{
			monitor: pv.monitor
			t_ms:    pv.t_ms
			iface:   p.iface
			frame:   transport.CanFrame{
				...f
				esi:       pv.esi
				hw_ns:     pv.hw_ns
				hw_domain: pv.hw_domain
			}
			ctx:     pv.ctx
			first:   pv.first
			done:    p.done
		}
		if c := r.claim_noted_by(pv.monitor, p.iface, f, pv.t_ms, pv.t_ms) {
			rc = Reclaim{
				...rc
				found: true
				to:    c
			}
		}
		out << rc
	}
	return out
}

// drop_expired discards timed-out records without reporting them — used on the claim path,
// where the caller is asking a different question and expire() drives the verdicts.
fn (mut r Ring) drop_expired(now_ms f64) {
	// A PREFIX, not a rebuild. Records are appended in time order, so everything expired sits at
	// the front — and the old version copied all 1024 items (strings, payloads, monitor lists)
	// into a fresh array on EVERY claim, which is where ~170us per received frame was going.
	// Usually nothing has expired and this costs one comparison.
	mut cut := 0
	for cut < r.items.len && now_ms - r.items[cut].t_ms > r.window_ms {
		cut++
	}
	if cut > 0 {
		// A prefix, dropped IN PLACE (one memmove, nothing allocated). The slice-and-clone this
		// replaced kept the prefix property and still copied every surviving record, so at a
		// trickle — one record aging per received frame — it was the rebuild-per-frame class
		// note() had, on the RX thread, under the app lock. bench_test.v pins it in bytes.
		r.items.delete_many(0, cut)
	}
}

// outstanding is how many emissions are still unaccounted for.
// unclaimed is how many records still wait for their echo: what a reader about to stop would
// miss.
pub fn (r &Ring) unclaimed() int {
	return r.items.count(it.reportable())
}

pub fn (r Ring) outstanding() int {
	return r.items.len
}

// No clear(): a trace Clear must NOT drop these. The records are what makes an echo still in
// flight recognisable as ours; forgetting them turns the next few of our own frames into RX
// rows, recording entries and E2E-verifier input. Row identities are monotonic and the trace
// base already makes old ones unresolvable, so a stale record can suppress its echo without
// ever confirming a row that came later.

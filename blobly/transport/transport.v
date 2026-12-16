// transport — CAN bus abstraction. The SocketCanBus backend (socketcan.v) talks
// to a Linux SocketCAN interface (vcan0 now, can0 later). Keeping a `Bus`
// interface means future backends (LIN, Ethernet) — or a mock — drop in without
// touching callers. GUI-free and independently testable.
module transport

// CanFrame is one classic CAN 2.0 frame (CAN-FD comes later).
pub struct CanFrame {
pub mut:
	id       u32  // 11-bit (SFF) or 29-bit (EFF) identifier, without flag bits
	extended bool // 29-bit extended identifier
	rtr      bool // remote transmission request
	// CAN-FD. `fd` is the FDF/EDL bit: a flexible-data-rate frame, which may carry up to 64
	// payload bytes and cannot be sent by a classic-only backend. `brs` is Bit Rate Switch —
	// the data phase runs at the faster rate. Both are properties of the FRAME, not the bus:
	// an FD-capable bus carries classic frames too, and a receiver distinguishes them.
	fd  bool
	brs bool
	// SEND-SIDE ONLY: the caller STATED `fd`/`brs`, classic included, so the wire's declared
	// format is not stamped onto it (#203). `fd == false` alone means "not stated" and is promoted
	// on a CAN-FD wire; this is what says "classic, on purpose". Set through `FrameFormat.stamp`,
	// consumed by the framing decision (`Framing.apply`, `framed_for_wire`) — the frame that goes
	// on to a backend, a record or a receiver never carries it.
	format_stated bool
	// SEND-SIDE ONLY: the project row this frame is sent as, by name (RowFramedBus, #384): a frame
	// stating no format takes that row's (WirePolicy.rows) where it is FD, decided in the one read
	// of the wire's policy that also frames it for the wire. Consumed with `format_stated`.
	row string
	// ESI — the transmitting node was error-passive when it sent this. A received STATUS, not a
	// choice the sender makes, which is why it is deliberately absent from the echo identity in
	// `wiretap` and from the trace's group key: a message whose transmitter goes error-passive
	// mid-run would otherwise split into two rows, or stop matching its own echo, on a bit that
	// says nothing about which message it is.
	esi bool
	// THE BEST RECEIVE TIME THE BACKEND HAS for a received frame, and which clock read it (#149) —
	// a controller's own stamp where a backend reads one, the kernel's software stamp at device
	// receive on SocketCAN. Either way it is free of our reader's scheduling delay, which host
	// receipt time is not. Frames with equal `hw_domain` carry directly comparable stamps — a delta
	// within a domain is taken from these — and `timebase` places each domain on one timeline.
	// `hw_domain == ''` means NO STAMP: `hw_ns` then means nothing, and a consumer falls back to its
	// own receipt time knowingly, never by a substituted clock. A received fact like `esi`, and for
	// the same reason absent from wiretap's echo identity and the trace's group key. Ignored on
	// send, and cleared by the in-process bus, which hands the sender's struct to its subscribers.
	hw_ns     i64
	hw_domain string
	// where `hw_ns` was placed on the host's monotonic clock, by a backend that places its foreign
	// stamp once at ingress (transport.placed_at_ingress), so every reader gives the frame one time;
	// 0 where nothing placed it. A received fact, cleared with the stamp by the in-process bus.
	placed_ns i64
	// and its steady time (transport.RxTimes), fixed at the same moment; 0 beside placed_ns 0
	steady_ns i64
	// 0..8 payload bytes for a classic frame; 0..64 for an FD one, and only the lengths a DLC
	// can encode (0..8, 12, 16, 20, 24, 32, 48, 64) — anything else is padded on the way out.
	// A payload RECEIVED off a software bus may be BORROWED: the in-process bus hands every
	// subscriber the sender's own header, and a replay sends views into its recording — so a
	// receiver that keeps a payload past the call clones it, and none writes through it.
	data []u8
}

// socketcan_domain is the clock domain of every SocketCAN receive stamp on a host (#149). The kernel
// stamps with ONE clock for every CAN socket, so all SocketCAN interfaces share it and their stamps
// compare directly — a gateway's latency between can0 and can1 is a plain subtraction. Here rather
// than beside the Linux backend so the name means the same on every platform.
pub const socketcan_domain = 'kernel'

// on_host_clock reports whether a domain's stamps are already on the host's MONOTONIC clock, and so
// need no mapping to sit beside host time. True of SocketCAN only: its shim converts the kernel's
// wall-clock stamp at read. Every vendor clock is foreign and is mapped (timebase.Placer).
pub fn on_host_clock(domain string) bool {
	return domain == socketcan_domain
}

// stamp_order_slack_ns is how far a converted SocketCAN stamp may fall below the previous one and
// still be in order: the conversion is late by at most its tight clock bracket (see the shim's
// ct_rt_minus_mono), so two stamps in true order can convert up to that far apart the other way.
const stamp_order_slack_ns = i64(2000)

// in_order_stamp applies the one ordering a socket guarantees: its receive queue is FIFO in stamp
// order, so a stamp BELOW the last accepted one is impossible — except as the artefact of a FORWARD
// wall-clock step while frames sat queued (WSL resyncing after the host sleeps), which converts them
// early by the whole step. Such a stamp is dropped (0, "no stamp"); anything in order is kept, however
// OLD — a reader stalled in a debugger drains valid stamps late, and an age test would have thrown
// them away (codex on #353, which replaced one). Returns the stamp to use and the new last accepted.
//
// WHAT IT DOES NOT CATCH, stated because the first version of this comment claimed more: a step-early
// stamp that still lands ABOVE the last accepted one — the socket's first frame, or one after a
// silence longer than the step. Catching those means knowing which queued frames were stamped before
// the step, and from userspace the step is visible only as the clock offset moving between two reads,
// never per frame. Those frames — the few queued at the instant of a forward step — are placed early by
// the step (codex round 2 on #353).
// @[markused]: called from socketcan_linux.v, so unused in a Windows build
@[markused]
fn in_order_stamp(stamp i64, last i64) (i64, i64) {
	if stamp == 0 {
		return 0, last
	}
	if stamp < last - stamp_order_slack_ns {
		return 0, last
	}
	return stamp, if stamp > last { stamp } else { last }
}

// fd_lengths are the only payload sizes a CAN-FD DLC can express. A frame of 9 bytes does not
// exist on the wire: it is sent as 12 with the remainder padded, which is what every controller
// does and what a receiver expects.
pub const fd_lengths = [0, 1, 2, 3, 4, 5, 6, 7, 8, 12, 16, 20, 24, 32, 48, 64]

// fd_dlc_for is the DLC CODE a CAN-FD controller is given for a payload length, or none when no
// code stands for it. The table above IS the mapping — index 9 means 12 bytes, 15 means 64 — so
// this indexes it rather than restating the jumps, which is the form they are wrong in.
pub fn fd_dlc_for(n int) ?u8 {
	for i, l in fd_lengths {
		if l == n {
			return u8(i)
		}
	}
	return none
}

// fd_len_for is the payload length a DLC code stands for — the inverse of fd_dlc_for, and the
// half a receiver needs. A vendor read hands back the CODE; treating it as a byte count turns a
// 12-byte frame into 12 bytes of a 24-byte payload without saying anything.
pub fn fd_len_for(dlc u8) int {
	d := int(dlc) & 0x0F
	return fd_lengths[d]
}

// fd_padded_len rounds a payload length up to the next encodable CAN-FD length, or returns the
// length unchanged when it is already one. Above 64 there is nothing valid to round to.
pub fn fd_padded_len(n int) int {
	for l in fd_lengths {
		if n <= l {
			return l
		}
	}
	return 64
}

// fd_pad returns the payload a CAN-FD controller would actually transmit: the caller's bytes,
// zero-filled up to the next encodable length. ONE implementation, used by every backend — the
// software buses previously sent unpadded payloads while SocketCAN padded, so an in-process test
// did not reproduce the wire and a 9-byte frame behaved differently in each.
pub fn fd_pad(data []u8) []u8 {
	want := fd_padded_len(data.len)
	if want == data.len {
		return data
	}
	mut out := []u8{len: want}
	for i, b in data {
		if i < want {
			out[i] = b
		}
	}
	return out
}

// timed_out is the error('timeout') a receive answers when nothing came in time, built once: it is
// the commonest answer a waiting reader gets, and an error built per answer allocates.
const timed_out = error('timeout')

// Bus is the transport contract. recv(timeout_ms) returns error('timeout') when
// no frame arrives in time; timeout_ms < 0 blocks indefinitely.
pub interface Bus {
mut:
	send(frame CanFrame) !
	// recv(0) IS A LOOK at what is already queued: a frame queued now is returned; records the
	// backend filters (our own echoes, TX confirmations, chip-state, status and error records,
	// malformed datagrams) are skipped while they are already queued, bounded by count and by
	// about a millisecond (`look_again`, zero_poll.v) — a look stopped by that bound answers
	// 'timeout' with zero_poll_spent_code, a plain 'timeout' is an empty queue; nothing new is
	// waited for; and a shared-hub handle not yet subscribed takes one non-blocking batch as its
	// boundary. A polling
	// caller — a script's run() looks at several channels this way every 0.1 ms — turns every
	// exception into latency or a lost frame. A positive timeout skips filtered records for as
	// long as it lasts, and never answers timeout early because one was skipped.
	recv(timeout_ms int) !CanFrame
	close()
	// health is the controller's fault ladder (see health.v). Backends whose driver reports
	// it decode the vendor's word; software buses answer .unknown — "cannot say" is a state
	// here, never a guess. On the interface itself rather than an optional side-interface:
	// the RX loop polls this per wire, and V's interface-to-interface casts are not a
	// foundation to build a hot path on.
	health() BusHealth
	// diagnostics is what the backend knows that is neither a frame nor a health rung — dropped
	// records, controller error records, undecodable records — as counts since open (#213). On
	// the interface for the reason health() is: the RX loop polls it per wire beside health, and
	// V's interface-to-interface casts are not a foundation to build that on. Empty for a backend
	// with nothing to say; a wrapper passes its inner bus's through.
	diagnostics() BusDiagnostics
	// error_counters is the controller's TEC and REC as it last reported them (errcounters.v);
	// `known` false where the backend cannot say. Moves when health() does: on a `needs_reader`
	// wire only while something reads it. A wrapper passes its inner bus's through.
	error_counters() ErrorCounters
	// reconcile_silence brings this wire's CONTROLLER into line with the listen-only policy, for
	// the backends that have a controller to bring. Everything else answers by doing nothing:
	// a software bus has no acknowledgement to suppress, so refusing to send is already the whole
	// of listening-only there. A SocketCAN or bridged interface, whose mode is set on its host,
	// is READ and held against the mark instead, a disagreement a declared fault (canlink.v).
	//
	// ON THE INTERFACE, for the reason health() is and one more. `SilentBus` wraps every bus `open`
	// hands out and REFUSES a send on a silenced wire before the backend is reached — so a backend
	// that reconciled inside its own send could never see the mark going ON, which is the direction
	// that matters. On a wire whose only handles are transmit taps (a disabled row keeps them open,
	// #165) nothing else runs at all: the process stops transmitting, and the controller goes on
	// acknowledging the bus indefinitely (codex round 1 on #219). The wrapper has to be able to ask
	// through to the driver before it decides, and V has no interface-to-interface cast to ask with.
	//
	// `want` IS PASSED IN, NEVER RE-READ. The wrapper reads the wire's policy once and uses that
	// ONE answer for both the reconcile and the refusal after it. Read again in here, a mark set
	// between the two reads reconciled the controller to the OLD state while the wrapper refused on
	// the NEW one — and on a transmit-only wire nothing runs again to correct it, so the controller
	// acknowledges indefinitely while the app reports the wire as silent (codex round 3 on #219).
	// It is the same two-reads defect `wire_policy` was introduced to end one level down (#202 r3),
	// reintroduced one level up.
	reconcile_silence(want bool) !
}

// echoes_own_sends reports whether frames written to this interface come back to another bus
// instance on the same host. The virtual backends and SocketCAN do (SocketCAN loops transmitted
// frames back to every other socket by default), and so does VECTOR — we open separate ports on
// one XL channel and the driver hands a frame from one to the others (#139), and Kvaser, whose
// canlib does the same between handles on a channel. PCAN does NOT, so there a caller waiting
// for its own frame waits forever, and must not read that silence as the bus having dropped it.
// THE VENDOR BACKENDS ARE NOT ONE CLASS HERE: reading this answer off vendor_iface below, which
// groups all three, is what filed every Vector transmission a second time as the device under
// test's.
// vendor_iface reports the Windows vendor backends, whose address may carry an `@<bitrate>`
// suffix. Nothing else uses `@` as syntax — `inproc:bench@A` is a perfectly good bus NAME, and
// treating the suffix as universal sent the emitters to a different hub than the monitor.
// The identity predicates below are asked PER SEND and PER RECEIVE, on every wire in the
// process: note_emit asks which rows monitor a wire by comparing wire_key over every channel,
// the load accounting asks destination_key over every channel, the listen-only table asks
// wire_key once more, and wiretap once per note and per claim — about 150 times per replayed
// frame on a 13-bus project. Spelled with trim_space() and to_lower() each answer allocated a
// throwaway string or three, ~16 MB/s of garbage inside the GUI at replay rates and a share of
// its collector's schedule (#299's follow-up). So they are answered in place: a prefix compared
// case-insensitively at an offset, and a string handed back UNCHANGED when there is nothing to
// trim. Same answers, pinned by iface_prefix_test.v against the spellings they replace.

// is_space is what trim_space strips, spelled once.
fn is_space(c u8) bool {
	return c == ` ` || c == `\n` || c == `\t` || c == `\v` || c == `\f` || c == `\r`
}

// lead_space is where trim_space would start: the index of the first byte it would keep.
fn lead_space(s string) int {
	mut i := 0
	for i < s.len && is_space(s[i]) {
		i++
	}
	return i
}

// prefix_fold reports whether s, read from `start`, begins with the ASCII prefix p, case folded
// — `s[start..].to_lower().starts_with(p)` without either string.
fn prefix_fold(s string, start int, p string) bool {
	if s.len - start < p.len {
		return false
	}
	for i in 0 .. p.len {
		mut c := s[start + i]
		if c >= `A` && c <= `Z` {
			c += 32
		}
		if c != p[i] {
			return false
		}
	}
	return true
}

// trimmed is trim_space() that returns its input, not a copy, when there is nothing to trim —
// which is every interface string a project file ever writes.
fn trimmed(s string) string {
	if s.len == 0 {
		return s
	}
	if lead_space(s) == 0 && !is_space(s[s.len - 1]) {
		return s
	}
	return s.trim_space()
}

pub fn vendor_iface(iface string) bool {
	// `cansub:` FIRST, and outside the platform guard below, because it is the one hardware
	// backend that is not a vendor DLL: the device is an HTTP server on the end of a USB cable
	// and the same code reaches it from Linux and Windows alike. The guard below exists because
	// `pcan:bench` on Linux is an ordinary SocketCAN name; `cansub:` means one thing everywhere.
	if prefix_fold(iface, 0, 'cansub:') {
		return true
	}
	// PLATFORM-DEPENDENT, because the dispatchers are: only open_windows.v routes `pcan:`,
	// `kvaser:` and `vector:` to a vendor driver. On Linux open_linux.v sends everything that is not a
	// software bus to SocketCAN — which echoes — so a channel someone configured as
	// `pcan:bench` there is an ordinary SocketCAN name, and treating it as a vendor backend
	// would leave its frames untracked and its echoes filed as the device under test's.
	$if windows {
		return prefix_fold(iface, 0, 'pcan:') || prefix_fold(iface, 0, 'kvaser:')
			|| prefix_fold(iface, 0, 'vector:')
	} $else {
		return false
	}
}

pub fn echoes_own_sends(iface string) bool {
	start := lead_space(iface)
	// VECTOR DOES, and treating the three vendor backends as one class was the bug (#139). We
	// open SEPARATE PORTS on one XL channel — the monitor's rx_loop is not the port a replay,
	// generator or tester transmits on — and XL delivers a frame from one port to the others on
	// that channel as a plain RECEIVE_MSG with no TX flag. The shim already drops the
	// TRANSMITTING port's own confirmation (CT_XL_CAN_MSG_FLAG_TX_COMPLETED), but the monitor's
	// port cannot tell that copy from bus traffic. Answering `false` here meant note_emit never
	// registered the emission, so rx_loop had nothing to claim the echo against and filed every
	// replayed frame a second time as the ECU's — measured on a VN1630A, 431 us apart.
	//
	// Not `,silent` -sensitive and not bitrate-sensitive: this is a property of the DRIVER, so
	// the prefix decides it. The claim itself is already scoped to one wire (wiretap keys on the
	// interface string), which is what keeps a SECOND Vector channel on the same physical bus
	// reporting the frame as RX — from there it is genuinely bus traffic somebody else's port
	// put on the wire.
	if prefix_fold(iface, start, 'vector:') {
		return true
	}
	// KVASER DOES, THE VECTOR WAY. canlib delivers a frame written on one handle to every other
	// handle open on the channel (canIOCTL_SET_LOCAL_TXECHO, default on), and this app opens
	// each wire several times per Start — the reader is not the handle a generator writes on —
	// so our own sends came back on the reader as plain RX with no TX flag, and answering false
	// here filed every cyclic frame twice, TX then RX 0.5 ms later, on Kvaser alone (measured
	// 2026-08-29: 20 sent on one handle, PCAN on the wire heard 20, the sibling handle heard
	// 20). Turning the echo OFF at the driver was tried and is the wrong fix: local echo is
	// also how a frame another PROCESS sends on this channel reaches us, and how canlib's
	// virtual channels deliver at all — so it stays on, and wiretap claims what matches our
	// own recent sends, as it does for Vector (codex round 1 on #255).
	if prefix_fold(iface, start, 'kvaser:') {
		return true
	}
	// A CANsub does too, by a different mechanism and for the same reason. It acknowledges every
	// frame it puts on the wire back over the same WebSocket, `open_cansub_bus` asks for those
	// (`tx_ack_frames`), and they arrive carrying a hardware timestamp taken at start-of-frame —
	// better than the send site's guess, so they are delivered rather than dropped. Answered
	// `false`, note_emit would never register the emission and every frame this tester transmits
	// would be filed a second time as the ECU's.
	if prefix_fold(iface, 0, 'cansub:') {
		return true
	}
	// PCAN does not. Matched by DISPATCHER prefix, separator included: on Linux
	// anything without one is opened as SocketCAN, which does echo, so a plain interface a user
	// happened to name `pcan0` must not be mistaken for one.
	return !vendor_iface(iface)
}

// clamps_to_classic reports whether this backend rewrites a frame on the way out. The kernel and
// vendor drivers take a classic CAN frame — 11/29-bit id, at most 8 bytes — and silently clamp
// both (ct_can_send). The SOFTWARE buses carry what they are handed or refuse it
// (software_frame_refusal), which is what makes in-process CAN-FD payloads work
// (docs/simulation.md), so normalising there would not describe the wire, it would damage it.
pub fn clamps_to_classic(iface string) bool {
	// SocketCAN only. The software buses carry what they are given or refuse it, and the VENDOR drivers
	// REJECT an out-of-range id or length rather than truncating it — CAN_Write and canWrite
	// return an error, which PcanBus.send/KvaserBus.send surface. Masking before handing them
	// the frame would turn that rejection into a valid-but-different transmission (0x800 sent as
	// 0x000), which is the opposite of what a bench needs from a malformed frame.
	// NOR A CAN BRIDGE: its driver refuses a frame no controller could send (bridge.v) rather than
	// hand it to the far side's SocketCAN to clamp, so normalising it here would turn that refusal
	// into a different frame on the wire.
	return !software_iface(iface) && !vendor_iface(iface) && !iface.starts_with('bridge:')
}

// software_iface recognises the in-process and UDP buses the SAME way the dispatcher does:
// the bare word or the word plus ':'. A loose prefix test would claim a perfectly ordinary
// SocketCAN interface named `udp0` or `inproc0`, which on Linux opens as SocketCAN — and then
// the frame we recorded would differ from the one the kernel actually clamped and sent.
pub fn software_iface(iface string) bool {
	// CASE-SENSITIVE, like the dispatcher's own parsers: `UDP` and `INPROC` are not the software
	// buses, they are ordinary interface names that open as SocketCAN on Linux — and treating
	// them as software buses leaves their frames un-normalised while the kernel clamps what it
	// actually transmits.
	return iface == 'inproc' || iface.starts_with('inproc:') || iface == 'udp'
		|| iface.starts_with('udp:')
}

// canonical_iface collapses the spellings of one bus to a single identity. `inproc` and
// `inproc:CAN` open the same hub, as do `udp` and `udp:239.63.42.1:20000` — the parsers fill the
// defaults. As STRINGS they differ, so a monitor opened one way and a generator override written
// the other way would key their pending records, watcher lists and send locks separately: the
// frame reaches the monitor, cannot claim its own record, and lands in the trace as the device
// under test's. Physical opens still take the caller's spelling; this is for identity only.
pub fn canonical_iface(iface string) string {
	// NO trim: the dispatcher does not trim either, so `inproc:bench` and `inproc:bench ` are two
	// different hubs. Collapsing them here would give two physically separate buses one identity,
	// and a generator on the second would try to claim the first one's echoes.
	i := iface // case as given, too: the dispatcher's parsers are case-sensitive
	if i == 'inproc' || i == 'inproc:' {
		return 'inproc:CAN' // parse_inproc_iface's default name, for both empty spellings
	}
	if i == 'udp' || i.starts_with('udp:') {
		if t := parse_udp_iface(i) {
			return 'udp:${t.group}:${t.port}'
		}
	}
	return i
}

// same_destination reports whether two interface strings would open the SAME bus. Stricter than
// canonical_iface, which normalises the software buses only: the Windows vendor backends accept
// SEVERAL spellings of one channel (`PCAN_USBBUS1`, `usb1`, `1`, `0x51` all resolve to one
// handle) and treat an omitted bitrate as the default, so two mappings can address one physical
// channel while looking different. A conflict check that compares strings misses exactly that,
// and the cost is two recorded buses emitted onto one wire.
pub fn same_destination(a string, b string) bool {
	return destination_key(a) == destination_key(b)
}

// destination_key is the identity used for that comparison: the canonical software-bus form,
// or for a vendor interface the backend, the RESOLVED channel handle and the bitrate.
//
// Resolved by the backend's own function, not by a second implementation of its rules. A
// parallel one drifts: stripping the `usb` prefix gave `pcan:usb1` the key `1` while `pcan:0x51`
// — the same channel, since PCAN_USBBUS1 IS 0x51 — keyed as `81`, so two mappings onto one
// physical bus still looked different. Whatever the backend will open is the identity.
pub fn destination_key(iface string) string {
	i := trimmed(iface)
	if !vendor_iface(i) {
		return canonical_iface(i)
	}
	return vendor_destination_key(i)
}

// open_key is the identity of the bus an open of `iface` reaches: destination_key for a vendor
// address, whose open reads it trimmed and by value, and the address as canonical_iface spells it
// otherwise, untrimmed as the dispatcher reads it (`inproc:bench ` is a hub of its own).
pub fn open_key(iface string) string {
	if vendor_iface(trimmed(iface)) {
		return vendor_destination_key(iface)
	}
	return canonical_iface(iface)
}

// vendor_destination_key is the vendor half of destination_key, WITHOUT the platform guard.
// Callers that are opening a bus want destination_key; callers reading a project written
// elsewhere want this.
pub fn vendor_destination_key(iface string) string {
	i := trimmed(iface)
	body := i.all_before('@')
	kind := body.all_before(':').to_lower()
	ch := body.all_after(':').trim_space()
	// NUMERICALLY, where the backend parses numerically. open_kvaser takes `.int()` of the
	// channel and both vendor opens take `.int()` of the bitrate, so `kvaser:0` and `kvaser:00`,
	// or `@500000` and `@0500000`, open the same channel at the same rate while differing as
	// strings. Comparing the strings let two mappings share one physical bus undetected.
	raw_rate := if i.contains('@') { i.all_after('@').trim_space() } else { '500000' }
	// BOTH PHASES, normalised separately. `.int()` stops at the first non-digit, so a CAN-FD rate
	// token reduced as one number becomes its arbitration half — and `vector:1@500000/2000000`
	// then keyed identically to classic `vector:1@500000`. They address one wire, which is why
	// wire_key_for (this without the rate) is what the conflict check groups on; but they are not
	// one BUS, and a transport table that shares a handle between them hands the second opener a
	// port running the other protocol. Keeping the data rate here keeps those two answers apart.
	rate := if raw_rate.contains('/') {
		'${raw_rate.all_before('/').int()}/${raw_rate.all_after('/').int()}'
	} else {
		raw_rate.int().str()
	}
	// NOT UNDER `$if windows`. These resolvers are pure string logic — pcan_handle, vector_key
	// and `.int()` — and they describe how the VENDOR reads a channel name, which is a fact
	// about the vendor and not about the machine running this code. Gated on the platform, a
	// Linux GUI reading a Windows project saw `vector:1` and `vector:ch1` as two wires and split
	// its verifier map and its bus count accordingly. What stays platform-dependent is
	// vendor_iface — whether a prefixed name is a vendor bus AT ALL here — and that guard is
	// still in destination_key, where opening is decided.
	mut resolved := ch.to_lower()
	if kind == 'pcan' {
		if h := pcan_handle(ch) {
			resolved = '0x${h:X}'
		}
		// An unresolvable channel keeps its spelling: two identical bad strings still collide,
		// and a wrong guess here would merge buses that never open at all.
	} else if kind == 'kvaser' {
		resolved = ch.int().str() // exactly what open_kvaser does with it
	} else if kind == 'cansub' {
		// `<id>/<channel>`, and the CHANNEL is what needs normalising: the device numbers its
		// channels and `parse_cansub_iface` reads that number with `.int()`, so `id/01` and `id/1`
		// open the same one while differing as strings. Left unresolved they keyed as two wires,
		// and the vendor is explicit that "a single client can be connected to each WebSocket" —
		// so shared_open would hand out two clients for a channel that permits one, and the rate,
		// listen-only and framing checks would never meet. The id is a name and stays a name.
		if ch.contains('/') {
			// TRIMMED, because the PARSER trims. `cansub:id / 1` and `cansub:id/1` open the same
			// device channel, and a key that kept the spaces made them two wires — so they evaded
			// the rate and mode conflict checks and reached `shared_open` under different keys,
			// which hands out two clients for a channel the vendor permits one on (codex round 17
			// on #204). Whatever the parser ignores, this has to ignore too.
			dev := ch.all_before('/').trim_space().to_lower()
			num := ch.all_after_last('/').trim_space().int().str()
			resolved = '${dev}/${num}'
		}
	} else if kind == 'vector' {
		// Through the SAME resolver open_vector uses, so `vector:1`, `vector:ch1` and
		// `vector:app01` are one destination. The mode suffix is already gone: it sits after the
		// bitrate, which this function reduces to a number.
		resolved = vector_key(ch)
	}
	return '${kind}:${resolved}@${rate}'
}

// wire_key_for is destination_key_for WITHOUT the bitrate. Two rows that disagree about the rate
// must still be recognised as addressing one wire — keyed with the rate in it, a 250k row and a
// 500k row on one channel produced two different keys and never met, so the check that exists to
// find exactly that disagreement could not fire at all.
pub fn wire_key_for(adapter string, iface string) string {
	return destination_key_for(adapter, iface).all_before('@')
}

// destination_key_for is destination_key for code that is READING a project rather than opening
// it. The platform guard in vendor_iface is right for opening — on Linux a channel somebody
// named `pcan:bench` really is a SocketCAN interface — but wrong for analysis: opening a
// recording on Linux against a project authored for a Windows bench must still see `vector:1`
// and `vector:ch1` as one wire, because on the machine that made the recording they were.
//
// The project's own `adapter` field is what settles it, and only these paths have it.
pub fn destination_key_for(adapter string, iface string) string {
	if adapter_configures_bitrate(adapter) {
		return vendor_destination_key(iface)
	}
	return destination_key(iface)
}

// socketcan_payload is the payload SocketCanBus.send hands the kernel and wire_frame records: an
// FD one padded to a length a DLC can express (at most 64), a classic one clamped to 8.
pub fn socketcan_payload(f CanFrame) []u8 {
	if f.fd {
		return fd_pad(f.data)
	}
	if f.data.len > 8 {
		return f.data[..8].clone()
	}
	return f.data
}

// wire_frame is the frame this interface will ACTUALLY put on the bus. Where the backend clamps,
// that means a classic id masked to its declared width and at most 8 bytes: a caller that records
// what it ASKED for records something that never existed — and, for echo matching, something that
// can never come back. Where the backend does not clamp, the frame is already what goes out.
//
// SEND this, do not merely record it, or the record and the echo disagree the other way round.
pub fn wire_frame(iface string, f CanFrame) CanFrame {
	if !clamps_to_classic(iface) {
		// The software buses carry ids and lengths verbatim, but an FD payload is still padded
		// to an encodable length on its way out — so it is padded HERE too. Otherwise the record
		// holds 9 bytes while 12 go on the wire, the echo never matches its own record, and the
		// frame shows up as somebody else's traffic plus one of ours that never came back.
		// (past 64 bytes it is left whole: the bus refuses it)
		if f.fd && f.data.len <= 64 && fd_padded_len(f.data.len) != f.data.len {
			return CanFrame{
				...f
				data: fd_pad(f.data)
			}
		}
		return f
	}
	// The ID too, and to its DECLARED width: SocketCAN masks a standard id with can_sff_mask, so
	// `extended: false` with 0x800 goes out as 0x000 while the caller recorded 0x800 — a record
	// that can never match its own echo, hence a false BUS row and an unconfirmed one of ours.
	id := if f.extended { f.id & 0x1FFF_FFFF } else { f.id & 0x7FF }
	// An FD frame is NOT clamped to 8. SocketCAN carries it whole now, and the vendor backends
	// refuse it outright rather than sending a short version — so truncating here would record a
	// frame that never goes out either way, which is the mistake this function exists to avoid.
	// It is still padded to a length a DLC can express, because that is what reaches the wire.
	data := socketcan_payload(f)
	if id == f.id && data.len == f.data.len {
		return f
	}
	return CanFrame{
		...f
		id:   id
		data: data
	}
}

// str renders a frame like `0x123 [3] DE AD BF` for logs/trace.
pub fn (f CanFrame) str() string {
	mut s := if f.extended { '0x${f.id:08X}' } else { '0x${f.id:03X}' }
	s += ' [${f.data.len}]'
	for b in f.data {
		s += ' ${b:02X}'
	}
	if f.rtr {
		s += ' RTR'
	}
	return s
}

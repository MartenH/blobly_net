// candb — minimal CAN signal database: messages, signals, and bit-level
// encode/decode. GUI-free and independently testable (see candb_test.v). This
// is the foundation the DBC phase will build on; for now signals are defined in
// code. Intel (little-endian) bit ordering only, for now.
module candb

import math

pub enum ByteOrder {
	little_endian // Intel:    start_bit = LSB, bits ascend in the LSB-0 numbering
	big_endian    // Motorola: start_bit = MSB, bits descend sawtooth across bytes
}

pub struct Signal {
pub mut:
	name       string
	start_bit  int // start bit (LSB for Intel, MSB for Motorola) in LSB-0 numbering
	length     int // width in bits
	factor     f64 = 1.0
	offset     f64
	minimum    f64 // physical range from the DBC [min|max] (0,0 if unspecified)
	maximum    f64
	unit       string
	desc       string         // human-readable description / interpretation
	values     map[u64]string // DBC VAL_ table: raw value -> named state (enum)
	is_signed  bool
	byte_order ByteOrder = .little_endian
	// Multiplexing (DBC 'M' / 'm<N>'): a message may have ONE multiplexor switch
	// signal; multiplexed signals are only present when the switch equals their
	// selector value. is_multiplexor and is_multiplexed can both be true for
	// extended multiplexing ('m<N>M').
	// the ECUs that receive this signal (DBC SG_ receiver list; an ARXML frame's IN ports and
	// I-PDU groups). Empty means none declared — 'Vector__XXX' is normalised away, like sender.
	receivers         []string
	is_multiplexor    bool // 'M' — selects which multiplexed signals are present
	is_multiplexed    bool // 'm<N>' — present only when the switch == multiplexor_value
	multiplexor_value int  // the N in 'm<N>'
	// the raw value a node sends before anything sets the signal (DBC GenSigStartValue, else its
	// BA_DEF_DEF_), as the field's bits — two's complement for a signed signal; has_start false
	// where the file states none (0 is a start value)
	start_raw u64
	has_start bool
	// what a write or change of the signal does to its message (DBC GenSigSendType, else its
	// BA_DEF_DEF_): the choice as the file spells it ('' for none), how it is read, and whether
	// the send it starts is repeated (…WithRepetition)
	send_type_name string
	send_type      SigSend
	send_repeats   bool
}

// SigSend is a signal's GenSigSendType as this model reads it: the signal's own word. Whether a
// change of it sends its message is the message's rule (Message.sent_on), since an event or mixed
// message none of whose signals says on write or on change is sent on a change of any of them.
pub enum SigSend {
	unstated  // the file gives none
	cyclic    // sent with its message's cycle: by its own word a change of it starts no send
	on_write  // its message is sent when the signal is written, read as: when it changes
	on_change // its message is sent when the signal changes
	if_active // its message is sent while the signal is not at its inactive value: not acted on
	not_sent  // NoSigSendType: by its own word a change of it starts no send
	other     // a choice this reader does not recognise: read as unstated
}

// sig_send_of reads a GenSigSendType choice, as the file spells it, into a SigSend and whether
// it repeats.
pub fn sig_send_of(choice string) (SigSend, bool) {
	c := choice.to_lower()
	repeats := c.contains('withrepetition')
	return if c == '' {
		SigSend.unstated
	} else if c.contains('onwrite') {
		SigSend.on_write
	} else if c.contains('onchange') {
		SigSend.on_change
	} else if c.contains('ifactive') {
		SigSend.if_active
	} else if c.contains('cyclic') {
		SigSend.cyclic
	} else if c in ['nosigsendtype', 'none'] {
		SigSend.not_sent
	} else {
		SigSend.other
	}, repeats
}

// name is the word a script reads for it: '' for unstated.
pub fn (t SigSend) name() string {
	return match t {
		.unstated { '' }
		.cyclic { 'cyclic' }
		.on_write { 'on_write' }
		.on_change { 'on_change' }
		.if_active { 'if_active' }
		.not_sent { 'none' }
		.other { 'other' }
	}
}

// sends_on_change is whether a change of the signal sends its message by the signal's own word.
pub fn (s Signal) sends_on_change() bool {
	return s.send_type in [.on_write, .on_change]
}

// start is the signal's start value in physical units, none where the file states none.
pub fn (s Signal) start() ?f64 {
	if !s.has_start {
		return none
	}
	return s.phys_from_raw(s.start_raw)
}

// label returns the VAL_ table name for the signal's current raw value in
// `data` (e.g. Gear 3 -> "Third"), or '' if the signal has no value table /
// no entry for that value.
// senders is every node the database says transmits this message: the BO_ transmitter plus any
// BO_TX_BU_ additions, without duplicates and without the 'no transmitter' placeholders. Asking
// `m.sender == node` instead misses a node declared only as an additional transmitter — which,
// where the question is "is this the ECU under test's own message?", answers a safety question
// with the wrong half of the data.
pub fn (m Message) senders() []string {
	mut out := []string{}
	if m.sender != '' && m.sender != 'Vector__XXX' {
		out << m.sender
	}
	for n in m.tx_nodes {
		if n != '' && n != 'Vector__XXX' && n !in out {
			out << n
		}
	}
	return out
}

pub fn (s Signal) label(data []u8) string {
	return s.values[s.raw_value(data)]
}

// signal_named is the message's signal called `name`.
pub fn (m Message) signal_named(name string) ?Signal {
	for s in m.signals {
		if s.name == name {
			return s
		}
	}
	return none
}

// payload_len is the length an encoding of the message has: its DLC, none for a DLC a file wrote
// negative.
pub fn (m Message) payload_len() int {
	return if m.dlc > 0 { m.dlc } else { 0 }
}

// template is the payload a message is encoded into: payload_len bytes, every signal at raw 0, so
// a signal the caller does not set goes out as 0. Every builder completes it with fill_unused once
// its signals are encoded, before any checksum is stamped.
pub fn (m Message) template() []u8 {
	return []u8{len: m.payload_len()}
}

// fill_unused sets every bit of `data` that no signal it carries covers to the bit at the same
// position in m.fill: a signal the payload holds whole and its switch selects covers its bits, so
// for a multiplexed message the bits of a branch the switch does not select are filled too. A fill
// of 0 leaves `data` as it is, the template's own fill.
pub fn (m Message) fill_unused(mut data []u8) {
	if m.fill == 0 {
		return
	}
	sw := m.switch_in(data)
	mut covered := []bool{len: data.len * 8}
	for s in m.signals {
		if sw.holds_selected(s, data.len) {
			s.mark_bits(mut covered)
		}
	}
	for g, c in covered {
		if !c {
			mask := u8(1) << (g % 8)
			data[g / 8] = (data[g / 8] & ~mask) | (m.fill & mask)
		}
	}
}

// initial is the payload a node sends before anything sets a signal: template with every signal
// the file gives a start value (Signal.start_raw) at it, the multiplexor switch at `switch_raw`
// when given (a caller about to set it), else at its own start value, and only the multiplexed
// signals that switch selects filled.
pub fn (m Message) initial(switch_raw ?u64) []u8 {
	mut data := m.template()
	sw := m.multiplexor_index()
	if sw >= 0 {
		if v := switch_raw {
			m.signals[sw].set_raw(mut data, v)
		} else if m.signals[sw].has_start {
			m.signals[sw].set_raw(mut data, m.signals[sw].start_raw)
		}
	}
	carried := m.carriage(data)
	for i, s in m.signals {
		if i != sw && s.has_start && carried.carries(s) {
			s.set_raw(mut data, s.start_raw)
		}
	}
	return data
}

// cyclic_period is the period a node sends the message on: its cycle (GenMsgCycleTime), unless
// its send type says it is not sent cyclically (event-only, or not sent at all) or the database
// marks it a diagnostic answer (DiagResponse), which goes out when asked for and takes its cycle
// from the file's default; 0 for none.
pub fn (m Message) cyclic_period() int {
	if m.cycle_ms <= 0 || m.send_type in [.event, .not_sent] || m.diag.kind == .response {
		return 0
	}
	return m.cycle_ms
}

// ChangeSends is a message's rule for being sent on a change, read from it once: for a caller
// that asks per signal, or on every pass of a loop.
pub struct ChangeSends {
pub:
	by_signal bool // a signal of it says a write or change of it sends the message
	by_type   bool // its GenMsgSendType is event or mixed
}

// change_sends reads the message's rule for being sent on a change.
pub fn (m Message) change_sends() ChangeSends {
	mut by_signal := false
	for i in 0 .. m.signals.len {
		if m.signals[i].sends_on_change() {
			by_signal = true
			break
		}
	}
	return ChangeSends{
		by_signal: by_signal
		by_type:   m.send_type in [.event, .mixed]
	}
}

// any is whether the message is sent on a change at all.
pub fn (c ChangeSends) any() bool {
	return c.by_signal || c.by_type
}

// sent_on is whether a change of signal `s` of the message starts a send of it: where a signal
// of the message says a write or change of it does, only such a signal; otherwise every signal
// of an event or mixed message.
pub fn (c ChangeSends) sent_on(s Signal) bool {
	return if c.by_signal { s.sends_on_change() } else { c.by_type }
}

// on_change is whether the message is also sent when a signal of it changes: its GenMsgSendType
// is event or mixed, or a signal of it says a write or change of it sends its message
// (GenSigSendType), whatever the message's own type.
pub fn (m Message) on_change() bool {
	return m.change_sends().any()
}

// sent_on is whether a change of signal `s` of this message starts a send of it
// (ChangeSends.sent_on).
pub fn (m Message) sent_on(s Signal) bool {
	return m.change_sends().sent_on(s)
}

// repeats_on is whether the send a change of signal `s` starts is repeated (GenMsgNrOfRepetition
// more times): the signal's own word where it has one, else the message's.
pub fn (m Message) repeats_on(s Signal) bool {
	return s.send_repeats || !s.sends_on_change()
}

// SendType is a message's GenMsgSendType as this model reads it.
pub enum SendType {
	unstated // the file gives none
	cyclic   // on its cycle (cyclic, cyclicIfActive, …)
	event    // when a signal changes (spontaneous, OnChange, OnWrite, …)
	mixed    // on its cycle and when a signal changes (cyclicAndSpontaneous, Mixed, POE, …)
	not_sent // NoMsgSendType: the node does not send it
	other    // a choice this reader does not recognise: read as unstated
}

// send_type_of reads a GenMsgSendType choice, as the file spells it, into a SendType.
pub fn send_type_of(choice string) SendType {
	c := choice.to_lower()
	if c == '' {
		return .unstated
	}
	if c in ['nomsgsendtype', 'none', 'nosendtype'] {
		return .not_sent
	}
	// Mixed and POE (periodic or on event) are the OEM spellings of both
	if c in ['mixed', 'poe'] {
		return .mixed
	}
	cyc := c.contains('cyclic') || c.contains('periodic') || c.contains('ifactive')
	ev := c.contains('spontan') || c.contains('event') || c.contains('onchange')
		|| c.contains('onwrite')
	return if cyc && ev {
		.mixed
	} else if cyc {
		.cyclic
	} else if ev {
		.event
	} else {
		.other
	}
}

// name is the word a script reads for it: '' for unstated.
pub fn (t SendType) name() string {
	return match t {
		.unstated { '' }
		.cyclic { 'cyclic' }
		.event { 'event' }
		.mixed { 'mixed' }
		.not_sent { 'none' }
		.other { 'other' }
	}
}

pub struct Message {
pub mut:
	name     string
	id       u32
	ext      bool // 29-bit extended identifier (DBC EFF high-bit was set)
	dlc      int
	sender   string // transmitting node (DBC BO_ transmitter); '' / 'Vector__XXX' = none
	// ADDITIONAL transmitters, from a `BO_TX_BU_` record. A DBC may declare that several nodes
	// send the same message; `sender` names only the first. Anything asking "does node X send
	// this?" must consult both — see senders(). Empty for the overwhelming majority of messages.
	tx_nodes []string
	cycle_ms int    // GenMsgCycleTime attribute if present, else its BA_DEF_DEF_ (0 = not cyclic / unknown)
	// GenMsgSendType: the choice as the file spells it ('' where it states none) and its reading
	send_type_name string
	send_type      SendType
	cycle_fast_ms  int // GenMsgCycleTimeFast: the period of a message's repetitions (0: none stated)
	repetitions    int // GenMsgNrOfRepetition: how many times a change is sent again after the first
	delay_ms       int // GenMsgDelayTime: the least time between two sends of the message
	start_delay_ms int // GenMsgStartDelayTime: the time from the node's start to its first send
	// sent at the occurrences a recording showed (its row's track, project.LearnedMsg.onto): a
	// simulated node sends it then, and neither on a cycle nor on a change
	by_track bool
	// DECLARED J1939, from `BA_ "VFrameFormat" … J1939PG`. False means "the file did not say
	// so", never "this is not J1939" — most J1939 DBCs carry no such attribute at all.
	//
	// It exists because a 29-bit id ALONE is not evidence. `j1939_pgn` will compute a PGN for
	// any extended id, and lookup_frame's fallback matches on it, so two unrelated messages —
	// a UDS request and its response, say — can share one. Anything that would make a CLAIM
	// about a frame from a PGN match needs the file to have said the bus is J1939; anything
	// merely choosing how to decode a frame it already has may use the fallback and accept the
	// ambiguity (#95).
	j1939   bool
	// The frame format the file STATES for this message: `VFrameFormat` (StandardCAN /
	// ExtendedCAN / J1939PG classic, StandardCAN_FD / ExtendedCAN_FD CAN-FD) and `CANFD_BRS`, per
	// message or from the file-wide default; ARXML's CAN-FRAME-TX/RX-BEHAVIOR. `unstated` leaves
	// the format to the row a frame is sent on (project.message_format is what a send takes).
	format MsgFormat
	// The E2E contracts the file DECLARES for this message (#271: `BA_ "E2ECounterSignal"` /
	// `"E2ECrcSignal"` / `"E2EProfile"` / `"E2EDataId"` / `"E2ETimeout"`, docs/dbc_attributes.md) — stated once in the file the whole
	// bench shares, for its sender to stamp and its receivers to check. One per WINDOW (#615): at
	// BO_ scope the whole payload, at SG_ scope the bytes a signal group spans (e2e_window). The
	// simulation stamps them (sim.protection_for). Empty when the file declares none.
	e2e     []E2eDecl
	signals []Signal
	// the byte a bit no signal covers takes, bit for bit (fill_unused): an ARXML PDU's
	// UNUSED-BIT-PATTERN, 0 for a DBC, which states none; a row's `fill:` replaces it (Database.filled)
	fill u8
	// the signal groups (`SIG_GROUP_`), in file order: what an SG_-scope E2E declaration's
	// window is, and kept so a Save writes them back
	groups []SignalGroup
	// the frame carries its sender's NM PDU (a DBC's NmAsrMessage, dbc_nm.v)
	nm bool
	// its part in CAN TP, where the file states one (a DBC's CanTpFcFrameId, dbc_tp.v)
	tp CanTp
	// what it is to diagnostics, where the file states it (a DBC's DiagRequest, dbc_diag.v)
	diag DiagMsg
}

// SignalGroup is a `SIG_GROUP_` record: a named set of a message's signals.
pub struct SignalGroup {
pub mut:
	name        string
	repetitions int = 1
	signals     []string
}

// E2eWindow is the bytes one E2E declaration protects: `length` 0 is the message's whole payload.
pub struct E2eWindow {
pub:
	name   string // the signal group's; '' for the whole payload
	offset int
	length int
}

// bytes is the window's first byte and the one past its last in a payload of `n` bytes: the
// whole payload where it has no length.
pub fn (w E2eWindow) bytes(n int) (int, int) {
	if w.length == 0 {
		return 0, n
	}
	return w.offset, w.offset + w.length
}

// e2e_overlap: the windows of two of the message's declarations share a byte. A declaration
// whose window cannot be found (e2e_window) shares none.
pub fn (m Message) e2e_overlap(a E2eDecl, b E2eDecl) bool {
	wa := m.e2e_window(a) or { return false }
	wb := m.e2e_window(b) or { return false }
	a0, a1 := wa.bytes(m.payload_len())
	b0, b1 := wb.bytes(m.payload_len())
	return a0 < b1 && b0 < a1
}

// window_name is what a protected window of the message is called, by its signal group's name
// (E2eWindow.name): that name, else the message's for the whole payload.
pub fn (m Message) window_name(group string) string {
	return if group != '' { group } else { m.name }
}

// e2e_declared: the file declares E2E for this message in any window.
pub fn (m Message) e2e_declared() bool {
	return m.e2e.any(it.declared())
}

// e2e_states_anything: the file wrote any E2E attribute for this message.
pub fn (m Message) e2e_states_anything() bool {
	return m.e2e.any(it.states_anything())
}

// e2e_in_order is the message's declarations in the order they take precedence, which is the
// order a Save writes them: the whole payload's (BO_) first, then by the signal each sits on — so
// of two whose windows overlap, which one applies does not depend on how the file was laid out.
pub fn (m Message) e2e_in_order() []E2eDecl {
	mut out := m.e2e.clone()
	out.sort_with_compare(fn (a &E2eDecl, b &E2eDecl) int {
		return a.signal.compare(b.signal)
	})
	return out
}

// frame_e2e is the declaration at BO_ scope (the whole payload), if the file states one.
pub fn (m Message) frame_e2e() ?E2eDecl {
	for d in m.e2e {
		if d.signal == '' {
			return d
		}
	}
	return none
}

// byte_range is the first and last byte any bit of the signal occupies, in either byte order.
pub fn (s Signal) byte_range() (int, int) {
	if s.length <= 0 {
		return s.start_bit / 8, s.start_bit / 8
	}
	if s.byte_order == .little_endian {
		return s.start_bit / 8, (s.start_bit + s.length - 1) / 8
	}
	return s.start_bit / 8, s.lowest_bit() / 8
}

// lowest_bit is the payload bit holding the signal's least significant bit.
pub fn (s Signal) lowest_bit() int {
	if s.byte_order == .little_endian {
		return s.start_bit
	}
	// Motorola: the MSB at start_bit, the bits after it walking down a byte and on to the next
	mut pos := s.start_bit
	for _ in 1 .. s.length {
		pos = if pos % 8 == 0 { pos + 15 } else { pos - 1 }
	}
	return pos
}

// group_window is the bytes a group's member signals span, the first to the last.
pub fn (m Message) group_window(g SignalGroup) !E2eWindow {
	mut lo := -1
	mut hi := -1
	for name in g.signals {
		sig := m.signal_named(name) or {
			return error('signal group ${g.name} names "${name}", which is not a signal of ${m.name}')
		}
		a, b := sig.byte_range()
		if lo < 0 || a < lo {
			lo = a
		}
		if b > hi {
			hi = b
		}
	}
	if lo < 0 {
		return error('signal group ${g.name} has no signals')
	}
	return E2eWindow{
		name:   g.name
		offset: lo
		length: hi - lo + 1
	}
}

// group_holding is the one signal group of the message that holds `signal`.
pub fn (m Message) group_holding(signal string) !SignalGroup {
	held := m.groups.filter(signal in it.signals)
	if held.len == 0 {
		return error('no SIG_GROUP_ of ${m.name} holds "${signal}"')
	}
	if held.len > 1 {
		return error('"${signal}" is in several signal groups of ${m.name} (${held.map(it.name).join(', ')})')
	}
	return held[0]
}

// e2e_window is the bytes declaration `d` protects: the whole payload at BO_ scope, at SG_ scope
// the span of the signal group holding the signal its attributes sit on.
pub fn (m Message) e2e_window(d E2eDecl) !E2eWindow {
	if d.signal == '' {
		return E2eWindow{}
	}
	return m.group_window(m.group_holding(d.signal)!)!
}

// rename_signal keeps the E2E declarations and the signal groups naming a signal the editor renamed.
pub fn (mut m Message) rename_signal(old string, new string) {
	for mut d in m.e2e {
		d.follow_rename(old, new)
		if d.signal == old {
			d.signal = new
		}
	}
	for mut g in m.groups {
		for i, s in g.signals {
			if s == old {
				g.signals[i] = new
			}
		}
	}
}

// forget_signal drops a deleted signal from the E2E declarations and the signal groups. An SG_
// declaration whose own signal went moves to its CRC signal, else its counter, else goes too.
pub fn (mut m Message) forget_signal(name string) {
	for mut g in m.groups {
		g.signals = g.signals.filter(it != name)
	}
	m.groups = m.groups.filter(it.signals.len > 0)
	mut kept := []E2eDecl{}
	for d0 in m.e2e {
		mut d := d0
		d.forget(name)
		if d.signal == name {
			d.signal = if d.crc != '' { d.crc } else { d.counter }
			if d.signal == '' {
				continue
			}
		}
		kept << d
	}
	m.e2e = kept
}

// MsgFormat is the frame format a database states for a message: none, classic CAN, or CAN-FD
// without or with the bit-rate switch.
pub enum MsgFormat {
	unstated
	classic
	fd
	fd_brs
}

// name is the format as a send states it (transport.parse_frame_format's spelling): '' for none.
pub fn (f MsgFormat) name() string {
	return match f {
		.unstated { '' }
		.classic { 'classic' }
		.fd { 'fd' }
		.fd_brs { 'fd_brs' }
	}
}

// is_fd says whether the format is a CAN-FD one.
pub fn (f MsgFormat) is_fd() bool {
	return f == .fd || f == .fd_brs
}

// E2eDecl is a message's declared E2E contract: the counter and CRC SIGNALS (so positions come
// from the layout), the profile (`autosar_p01`, `autosar_p05`, or a primitive in e2e_profiles) and
// the Data ID.
pub struct E2eDecl {
pub mut:
	// the signal the attributes sit on at SG_ scope (a group's CRC signal, else its counter); ''
	// at BO_ scope
	signal      string
	counter     string
	crc         string
	profile     string
	data_id     u32
	has_data_id bool   // 0 is a legitimate Data ID, so presence is its own fact
	bad_data_id string // an E2EDataId the file wrote that is not a Data ID — never read as absent
	// E2ETimeout: a receiver's E2E sender-loss timeout in ms (REQ-E2E-002 on blobly_emb), 0
	// meaning none. The simulation does not use it; it is carried so a Save and an export keep it.
	timeout_ms  u32
	has_timeout bool   // stated per message (0 included)
	bad_timeout string // an E2ETimeout the file wrote that is not a number of ms
	// why the counter and CRC of a declaration that names neither could not be found at the
	// file's places (e2e_places.v) — never read as a declaration with no signals
	unplaced string
}

// e2e_p01_dbc is how a DBC spells AUTOSAR E2E Profile 1 in `E2EProfile` (docs/dbc_attributes.md).
pub const e2e_p01_dbc = 'P01'

// e2e_p05_dbc is how a DBC spells AUTOSAR E2E Profile 5 in `E2EProfile`.
pub const e2e_p05_dbc = 'P05'

// profile_from_dbc is the profile an `E2EProfile` value names: Profile 1 under any of its
// spellings — `P01`, AUTOSAR's `PROFILE_01`, and `autosar_p01`, the name the simulation uses —
// Profile 5 under `P05`, `PROFILE_05` and `autosar_p05`, and anything else as written, for the
// validators to refuse or accept.
pub fn profile_from_dbc(v string) string {
	return match v {
		'P01', 'PROFILE_01', 'autosar_p01' { 'autosar_p01' }
		'P05', 'PROFILE_05', 'autosar_p05' { 'autosar_p05' }
		else { v }
	}
}

// profile_to_dbc is the `E2EProfile` value a profile is written as.
pub fn profile_to_dbc(p string) string {
	return match profile_from_dbc(p) {
		'autosar_p01' { e2e_p01_dbc }
		'autosar_p05' { e2e_p05_dbc }
		else { p }
	}
}

// declared: the file said anything about this message's E2E at all.
pub fn (d E2eDecl) declared() bool {
	return d.counter != '' || d.crc != '' || d.profile != '' || d.has_data_id || d.bad_data_id != ''
}

// states_anything: the file wrote any E2E attribute for this message — a receiver-only timeout
// included, which on its own declares no protection.
pub fn (d E2eDecl) states_anything() bool {
	return d.declared() || d.has_timeout || d.bad_timeout != ''
}

// follow_rename keeps the declaration naming a signal the editor renamed.
pub fn (mut d E2eDecl) follow_rename(old string, new string) {
	if d.counter == old {
		d.counter = new
	}
	if d.crc == old {
		d.crc = new
	}
}

// forget drops a deleted signal from the declaration — which then says it is incomplete, rather
// than naming a signal that no longer exists.
pub fn (mut d E2eDecl) forget(name string) {
	if d.counter == name {
		d.counter = ''
	}
	if d.crc == name {
		d.crc = ''
	}
}

// fits is whether every bit of the signal lies in a payload of `len` bytes. raw_value reads a bit
// past the payload as 0, a value that was never on the wire, so a decoder that reports what a
// frame carries leaves such a signal out.
pub fn (s Signal) fits(len int) bool {
	return signal_fits_frame(s, len)
}

// scalar_bits is the widest signal a number is read from or encoded into: the 64-bit raw scalar
// raw_value and set_raw work in.
pub const scalar_bits = 64

// is_scalar is whether the signal carries a number: 1 .. scalar_bits wide. A wider one (a byte
// array in a CAN FD frame) has none, so decode leaves it out (MuxSwitch.selects) and every encode
// refuses it (scalar_refusal).
pub fn (s Signal) is_scalar() bool {
	return s.length >= 1 && s.length <= scalar_bits
}

// scalar_refusal is why a value cannot be encoded into the signal, '' when it can.
pub fn (s Signal) scalar_refusal() string {
	if s.is_scalar() {
		return ''
	}
	return '${s.name} is ${s.length} bits wide: a value is encoded into 1 .. ${scalar_bits}'
}

// SignalKind is what a signal is read and written as.
pub enum SignalKind {
	number  // 1 .. scalar_bits wide: a raw value, physical by factor and offset
	bytes   // wider, starting on a byte boundary and whole bytes long: bytes in payload order
	nothing // wider and not whole bytes from a byte boundary: nothing is read or written
}

// name is the kind as a script reads it: number, bytes or none.
pub fn (k SignalKind) name() string {
	return match k {
		.number { 'number' }
		.bytes { 'bytes' }
		.nothing { 'none' }
	}
}

// kind is what the signal is read and written as. A byte signal's bytes are payload bytes
// start_bit/8 .. start_bit/8 + length/8 - 1: an Intel one starts at a byte's bit 0 (start_bit % 8 ==
// 0), a Motorola one at a byte's bit 7 (start_bit % 8 == 7, its most significant bit), and either
// way its bits run through whole bytes in payload order.
pub fn (s Signal) kind() SignalKind {
	if s.is_scalar() {
		return .number
	}
	edge := if s.byte_order == .little_endian { 0 } else { 7 }
	if s.length > scalar_bits && s.length % 8 == 0 && s.start_bit >= 0 && s.start_bit % 8 == edge {
		return .bytes
	}
	return .nothing
}

// is_bytes is whether the signal is read and written as bytes (kind).
pub fn (s Signal) is_bytes() bool {
	return s.kind() == .bytes
}

// bytes_refusal is why the signal takes no bytes, '' when it does.
pub fn (s Signal) bytes_refusal() string {
	return match s.kind() {
		.bytes { '' }
		.number { '${s.name} is a number (${s.length} bits), not bytes' }
		.nothing { '${s.name} is ${s.length} bits wide from bit ${s.start_bit}: bytes are read from a signal past ${scalar_bits} bits that starts on a byte boundary and is whole bytes long' }
	}
}

// bytes_value is a byte signal's bytes in `data`, in payload order: refused for a signal that is
// not one (bytes_refusal), or a payload that does not hold it whole.
pub fn (s Signal) bytes_value(data []u8) ![]u8 {
	at := s.byte_span(data.len)!
	return data[at..at + s.length / 8].clone()
}

// set_bytes writes `b`, in payload order, into a byte signal of `data`: refused for a signal that
// is not one, `b` not length/8 bytes, or a payload that does not hold it whole.
pub fn (s Signal) set_bytes(mut data []u8, b []u8) ! {
	at := s.byte_span(data.len)!
	if b.len != s.length / 8 {
		return error('${s.name} takes ${s.length / 8} bytes, not ${b.len}')
	}
	for i, v in b {
		data[at + i] = v
	}
}

// byte_span is the first payload byte of a byte signal a payload of `len` bytes holds whole.
fn (s Signal) byte_span(len int) !int {
	why := s.bytes_refusal()
	if why != '' {
		return error(why)
	}
	at := s.start_bit / 8
	if !s.fits(len) {
		return error('${s.name} is payload bytes ${at} .. ${at + s.length / 8 - 1}, past a payload of ${len}')
	}
	return at
}

// scalar_notes says each signal wider than scalar_bits that is not a byte signal (kind), one line
// each: a load note, since such a signal loads but carries nothing to decode or encode.
pub fn (db Database) scalar_notes() []string {
	mut out := []string{}
	for m in db.messages {
		for s in m.signals {
			if s.kind() == .nothing && s.length > scalar_bits {
				out << '${m.name}: signal ${s.name} is ${s.length} bits wide, past the ${scalar_bits}-bit scalar model and not whole bytes from a byte boundary — decode leaves it out and encode refuses it'
			}
		}
	}
	return out
}

// raw_value extracts the unsigned raw bits of the signal from `data`. Handles
// both Intel (little-endian) and Motorola (big-endian) bit ordering. Bits use
// the LSB-0 numbering: position p -> byte p/8, bit p%8 (bit 0 = byte LSB).
pub fn (s Signal) raw_value(data []u8) u64 {
	mut raw := u64(0)
	if s.byte_order == .little_endian {
		for i in 0 .. s.length {
			g := s.start_bit + i
			byte_idx := g / 8
			bit_idx := g % 8
			if byte_idx >= data.len {
				continue
			}
			bit := (data[byte_idx] >> bit_idx) & 1
			raw |= u64(bit) << i
		}
	} else {
		// Motorola: start_bit is the MSB; walk MSB->LSB, dropping to the next
		// byte's bit 7 each time we fall off the bottom of a byte (sawtooth).
		mut pos := s.start_bit
		for _ in 0 .. s.length {
			byte_idx := pos / 8
			bit_idx := pos % 8
			raw <<= 1
			if byte_idx < data.len {
				raw |= u64((data[byte_idx] >> bit_idx) & 1)
			}
			pos = if bit_idx == 0 { pos + 15 } else { pos - 1 }
		}
	}
	return raw
}

// phys_from_raw applies sign-extension, factor and offset to a raw bit value:
// phys = signed(raw) * factor + offset. Use for raw values not read from a frame,
// e.g. a VAL_ table key (which is stored two's-complement for signed signals).
pub fn (s Signal) phys_from_raw(raw u64) f64 {
	mut v := f64(raw)
	if s.is_signed && s.length == 64 {
		// the full word: the pattern IS the i64, and the shift below would be by 64
		v = f64(i64(raw))
	} else if s.is_signed && s.length > 0 && s.length < 64 {
		sign_bit := u64(1) << (s.length - 1)
		if raw & sign_bit != 0 {
			v = f64(i64(raw) - (i64(1) << s.length)) // two's-complement negative
		}
	}
	return v * s.factor + s.offset
}

// raw_from_phys is the inverse of phys_from_raw: physical -> raw bits (two's-complement,
// masked to the signal width for signed signals). Only the WIDTH is enforced: a value past what
// the width holds clamps to its nearer end (an unsigned signal's negative to 0, its overflow to
// the mask; ±inf likewise), and NaN encodes as raw 0. The DBC's [min|max] is NOT applied — a
// tester must be able to send an out-of-range value on purpose.
pub fn (s Signal) raw_from_phys(phys f64) u64 {
	// round half away from zero; a bare `+ 0.5` truncates negatives wrongly.
	r := math.round((phys - s.offset) / s.factor)
	if math.is_nan(r) {
		return 0 // stated rather than left to a C cast, which is undefined for NaN
	}
	mask := if s.length >= 64 { ~u64(0) } else { (u64(1) << s.length) - 1 }
	// CLAMPED TO THE DOMAIN'S ENDPOINTS before the cast: f64 cannot hold 2^64-1 or 2^63-1
	// exactly, so a wide signal set to its maximum rounded to 2^64 (zero, on the C backend) or
	// to 2^63 (the sign bit: the MINIMUM) — the opposite endpoint (codex on #273 round 31).
	if s.is_signed && s.length > 0 {
		top := if s.length >= 64 { u64(1) << 63 } else { u64(1) << (s.length - 1) }
		if r >= f64(top) {
			return (top - 1) & mask
		}
		if r < -f64(top) {
			return top & mask
		}
		// through i64: a negative's two's-complement pattern masked to the width IS the raw value
		return u64(i64(r)) & mask
	}
	if r >= f64(mask) + 1.0 {
		// f64(mask) + 1 is exactly 2^length for every width, 64 included
		return mask
	}
	if r < 0 {
		return 0 // below an unsigned width: its bottom end, never wrapped to the top
	}
	// through u64 DIRECTLY — via i64 it saturates at 2^63, so the top half of an unsigned
	// 64-bit signal's domain encoded as INT64_MIN.
	return u64(r) & mask
}

// physical applies sign-extension, factor and offset: phys = raw * factor + offset.
pub fn (s Signal) physical(data []u8) f64 {
	return s.phys_from_raw(s.raw_value(data))
}

// set_raw writes `raw` into `data` at the signal's bit position. Mirrors
// raw_value for both Intel (little-endian) and Motorola (big-endian) ordering.
pub fn (s Signal) set_raw(mut data []u8, raw u64) {
	if s.byte_order == .little_endian {
		for i in 0 .. s.length {
			g := s.start_bit + i
			byte_idx := g / 8
			bit_idx := g % 8
			if byte_idx >= data.len {
				continue
			}
			mask := u8(1) << bit_idx
			bit := u8((raw >> i) & 1)
			data[byte_idx] = (data[byte_idx] & ~mask) | (bit << bit_idx)
		}
	} else {
		// Motorola: write MSB-first along the same sawtooth as raw_value.
		mut pos := s.start_bit
		for i in 0 .. s.length {
			byte_idx := pos / 8
			bit_idx := pos % 8
			bit := u8((raw >> (s.length - 1 - i)) & 1)
			if byte_idx < data.len {
				mask := u8(1) << bit_idx
				data[byte_idx] = (data[byte_idx] & ~mask) | (bit << bit_idx)
			}
			pos = if bit_idx == 0 { pos + 15 } else { pos - 1 }
		}
	}
}

// mark_bits sets covered[g] for every bit g of the signal inside `covered`, along the bit order
// set_raw writes.
fn (s Signal) mark_bits(mut covered []bool) {
	mut pos := s.start_bit
	for _ in 0 .. s.length {
		if pos >= 0 && pos < covered.len {
			covered[pos] = true
		}
		pos = if s.byte_order == .little_endian {
			pos + 1
		} else if pos % 8 == 0 {
			pos + 15
		} else {
			pos - 1
		}
	}
}

// encode converts a physical value to raw and writes it into `data`. A signal with no number
// (is_scalar) is left as it is: every front end refuses it first, by scalar_refusal.
pub fn (s Signal) encode(mut data []u8, phys f64) {
	if !s.is_scalar() {
		return
	}
	s.set_raw(mut data, s.raw_from_phys(phys))
}

// owns reports whether global bit index `g` (LSB-0 numbering) belongs to this
// signal. Little-endian signals occupy a contiguous range; big-endian (Motorola)
// signals zig-zag across bytes, so we walk the sawtooth to test membership.
pub fn (s Signal) owns(g int) bool {
	if s.byte_order == .little_endian {
		return g >= s.start_bit && g < s.start_bit + s.length
	}
	mut pos := s.start_bit
	for _ in 0 .. s.length {
		if pos == g {
			return true
		}
		pos = if pos % 8 == 0 { pos + 15 } else { pos - 1 }
	}
	return false
}

// signal_at returns the index of the signal owning global bit `g`, or -1.
pub fn (m Message) signal_at(g int) int {
	for i, s in m.signals {
		if s.owns(g) {
			return i
		}
	}
	return -1
}

// multiplexor_index returns the index of the message's multiplexor switch
// signal ('M'), or -1 if the message is not multiplexed.
pub fn (m Message) multiplexor_index() int {
	for i, s in m.signals {
		if s.is_multiplexor {
			return i
		}
	}
	return -1
}

// active_signals returns the signals actually present in `data`: every signal the payload holds
// whole, less the multiplexed ones whose selector does not match the multiplexor switch's value
// and those with no number to read (Signal.is_scalar). For a non-multiplexed message whose
// payload holds every signal it returns all signals unchanged.
pub fn (m Message) active_signals(data []u8) []Signal {
	sw := m.switch_in(data)
	if !sw.present && m.signals.all(it.fits(data.len) && it.is_scalar()) {
		return m.signals
	}
	mut out := []Signal{}
	for s in m.signals {
		if sw.selects(s, data.len) {
			out << s
		}
	}
	return out
}

// carried is active_signals' answer by position: which of the message's signals `data` carries.
// A signal the payload does not hold whole is not carried, nor a multiplexed one when the switch
// itself is cut short: raw_value reads a missing byte as 0, a value never on the wire.
pub fn (m Message) carried(data []u8) []bool {
	c := m.carriage(data)
	mut out := []bool{len: m.signals.len}
	for i, s in m.signals {
		out[i] = c.carries(s)
	}
	return out
}

// Carriage is carried's answer for one payload, its switch read once and nothing allocated: what
// a caller asks of each signal while it writes the others, the payload as it was when read.
pub struct Carriage {
	sw  MuxSwitch
	len int
}

// carriage is the Carriage of `data`.
pub fn (m Message) carriage(data []u8) Carriage {
	return Carriage{
		sw:  m.switch_in(data)
		len: data.len
	}
}

// carries is whether the payload carries signal `s` of its message (carried's rule).
pub fn (c Carriage) carries(s Signal) bool {
	return c.sw.selects(s, c.len)
}

// carried_bytes is carried's answer for the byte signals (Signal.is_bytes): which of the
// message's signals `data` carries as bytes, by the same rule of payload length and switch.
pub fn (m Message) carried_bytes(data []u8) []bool {
	sw := m.switch_in(data)
	mut out := []bool{len: m.signals.len}
	for i, s in m.signals {
		out[i] = sw.selects_bytes(s, data.len)
	}
	return out
}

// byte_signals is carried_bytes' answer as the signals: the byte signals `data` carries.
pub fn (m Message) byte_signals(data []u8) []Signal {
	on := m.carried_bytes(data)
	mut out := []Signal{}
	for i, s in m.signals {
		if on[i] {
			out << s
		}
	}
	return out
}

// holds is whether a payload of `len` bytes holds `s` whole, and the switch that selects it when it
// is multiplexed: what a payload must hold for `s` to be carried, whichever branch it selects.
pub fn (m Message) holds(s Signal, len int) bool {
	if !s.fits(len) {
		return false
	}
	i := m.multiplexor_index()
	return !s.is_multiplexed || i < 0 || m.signals[i].fits(len)
}

// whole_value_refusal is why a whole number held on signal `s` of the message would not go out in
// every frame of it as it is, whichever of those its bits hold: a checksum or counter written over
// it, bits past the payload or past a scalar, a page that does not carry it, or a factor and offset
// that step past whole numbers.
pub fn (m Message) whole_value_refusal(s Signal) ?string {
	if m.e2e.any(s.name in [it.counter, it.crc]) {
		return '${s.name} is stamped by the E2E protection of ${m.name}'
	}
	if !m.holds(s, m.payload_len()) {
		return '${s.name} lies past the ${m.payload_len()}-byte payload of ${m.name}'
	}
	if !s.is_scalar() {
		return s.scalar_refusal()
	}
	if s.is_multiplexor {
		return '${s.name} is a multiplexor in the DBC'
	}
	if s.is_multiplexed {
		return '${s.name} is multiplexed in the DBC'
	}
	if !is_whole(1 / s.factor) || !is_whole(s.offset / s.factor) {
		return 'factor ${s.factor} and offset ${s.offset} of ${s.name} do not carry every whole value'
	}
	return none
}

// is_whole is whether `v`, worked out in f64 from a DBC's decimals, is a whole number.
pub fn is_whole(v f64) bool {
	return math.abs(v - math.round(v)) <= 1e-9 * math.max(1.0, math.abs(v))
}

// Carrier is carried's answer for one signal, its message's switch found once, for a caller that
// asks of many payloads.
pub struct Carrier {
pub:
	sig     Signal
	has_mux bool
	mux     Signal
}

// carrier is the Carrier of the signal named `name`.
pub fn (m Message) carrier(name string) ?Carrier {
	sig := m.signal_named(name)?
	i := m.multiplexor_index()
	return Carrier{
		sig:     sig
		has_mux: i >= 0
		mux:     if i >= 0 { m.signals[i] } else { Signal{} }
	}
}

// carried_by is whether `data` carries the signal.
pub fn (c Carrier) carried_by(data []u8) bool {
	sw := if c.sig.is_multiplexed { read_switch(c.has_mux, c.mux, data) } else { MuxSwitch{} }
	return sw.selects(c.sig, data.len)
}

// MuxSwitch is a message's multiplexor switch as one payload holds it.
struct MuxSwitch {
	present bool // the message has a switch
	held    bool // the payload holds the switch whole
	value   u64
}

fn (m Message) switch_in(data []u8) MuxSwitch {
	i := m.multiplexor_index()
	if i < 0 {
		// no Signal{} stands in for the missing switch: its empty value table allocates
		return MuxSwitch{}
	}
	return read_switch(true, m.signals[i], data)
}

fn read_switch(present bool, mux Signal, data []u8) MuxSwitch {
	if !present {
		return MuxSwitch{}
	}
	held := mux.fits(data.len)
	return MuxSwitch{
		present: true
		held:    held
		value:   if held { mux.raw_value(data) } else { u64(0) }
	}
}

// selects is whether a payload of `len` bytes with this switch carries `s` — a number of it: a
// signal wider than scalar_bits is never carried as one.
fn (sw MuxSwitch) selects(s Signal, len int) bool {
	return s.is_scalar() && sw.holds_selected(s, len)
}

// selects_bytes is whether a payload of `len` bytes with this switch carries byte signal `s`.
fn (sw MuxSwitch) selects_bytes(s Signal, len int) bool {
	return s.is_bytes() && sw.holds_selected(s, len)
}

// holds_selected is whether the payload holds `s` whole and this switch selects it.
fn (sw MuxSwitch) holds_selected(s Signal, len int) bool {
	if !s.fits(len) {
		return false
	}
	return !s.is_multiplexed || !sw.present || (sw.held && u64(s.multiplexor_value) == sw.value)
}

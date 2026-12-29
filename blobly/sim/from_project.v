// Turning a project's node configuration into a simulation ECU. ONE implementation, in the
// module that owns the engine.
//
// This lived as three byte-identical copies — cmd/blobly_net, cmd/script (the headless runner
// CI and runtests.sh use) and cmd/sim_startup_check — one of which was commented "mirror
// src/main.v". Adding end-to-end protection to the GUI copy alone meant the same project
// transmitted protected frames interactively and unprotected ones under a script, which would
// have invalidated scripted bench results in the least visible way possible.
module sim

import blobly.candb
import blobly.project

// gen_from_cfg maps a project generator entry onto an engine generator.
pub fn gen_from_cfg(g project.GenCfg) Gen {
	return match g.typ {
		'sine' { gen_sine(g.offset, g.amplitude, g.freq, g.phase) }
		'sawtooth' { gen_sawtooth(g.min, g.max, g.period) }
		'counter' { gen_counter(g.start, g.step, g.modulo) }
		'stepmod' { gen_stepmod(g.period, g.count, g.base) }
		else { gen_const(g.value) }
	}
}

// from_project builds the ECU a NodeCfg describes.
// protection_for is how `node` protects a message it sends, one E2e per window — the ONE answer
// stamping, the fault panel, Lua's sim.fault and response-format selection all ask: its protect:
// entries if it has any (the node's own word, overriding the file), else what the DBC declares
// (#271). Empty when neither applies — an entry that cannot be stamped as specified is not
// stamped at all (validate_protection says why).
pub fn protection_for(cfg project.NodeCfg, m candb.Message) []E2e {
	mine := cfg.protect.filter(it.message == m.name)
	if mine.len > 0 {
		return windows_of(m, mine.filter(stampable(m, it)))
	}
	return declared_e2e(m)
}

// stampable: a protect: entry that protects something and can be stamped as written.
fn stampable(m candb.Message, p project.ProtectCfg) bool {
	e := e2e_of(p)
	return e.active() && !p.window_malformed && shape_problem(m, e) == none
}

// protections is what `cfg`'s node stamps on each message it sends, by name, per window — the map
// the engine attaches to every message of that name, so the last protected message of a name
// decides.
pub fn protections(db candb.Database, cfg project.NodeCfg) map[string][]E2e {
	mut prot := map[string][]E2e{}
	for m in db.messages_from(cfg.name) {
		ws := protection_for(cfg, m)
		if ws.len > 0 {
			prot[m.name] = ws
		}
	}
	return prot
}

pub fn from_project(db candb.Database, cfg project.NodeCfg) SimEcu {
	mut ecu := ecu_of(db, cfg)
	// what its diagnostic server sends, the engine does not: neither the message itself, nor the
	// Flow Control a long request is answered with on the same id
	ecu.messages = ecu.messages.filter(!served_message(cfg, it.msg))
	return ecu
}

// served_warnings names what the node's configuration asks of a message its diagnostic server
// sends in the simulation's place (served_message): none of it takes effect.
fn served_warnings(db candb.Database, cfg project.NodeCfg) []string {
	mut warns := []string{}
	msgs := db.messages_from(cfg.name)
	for m in msgs.filter(served_message(cfg, it)) {
		mut what := []string{}
		for g in cfg.signals {
			// one another message carries too is generated there
			if m.signals.any(it.name == g.signal)
				&& !msgs.any(!served_message(cfg, it) && it.signals.any(it.name == g.signal)) {
				what << 'the generator of ${g.signal}'
			}
		}
		if cfg.protect.any(it.message == m.name) {
			what << 'its protect: entry'
		}
		if what.len > 0 {
			warns << '${cfg.name}: ${m.name} is what its diagnostic server answers on (uds: tx), so it is sent when a tester asks and not by the simulation: ${what.join(', ')} not used'
		}
	}
	return warns
}

// served_message is whether `cfg`'s diagnostic server answers on message `m`'s id, which is then
// the server's to send, when asked, and not the simulation's. So too where the server is not
// started since another node's has one of its ids (said by validate_uds): a diagnostic answer
// nobody asked for is not sent in its stead. A Flow Control frame for another message than the
// server's requests stays the simulation's: the server does not hear that message.
pub fn served_message(cfg project.NodeCfg, m candb.Message) bool {
	u := cfg.uds or { return false }
	if m.tp.flow_only() && (u64(m.tp.data_id) != u.rx || m.tp.data_ext != m.ext) {
		return false
	}
	return structurally_ok(u) && u.tx == u64(m.id) && (u.tx > 0x7FF || u.rx > 0x7FF) == m.ext
}

fn ecu_of(db candb.Database, cfg project.NodeCfg) SimEcu {
	prot := protections(db, cfg)
	// No generators and no response rules: the node has no explicit BEHAVIOUR, so keep the
	// built-in model — which for 'SUT' is the hand-tuned reference with its own generators and
	// request/response rule. Protection is orthogonal to behaviour and is layered on top;
	// treating a protect: block as "this node is configured now" would silently replace the
	// SUT's defaults with a generic DBC-derived ECU merely because someone enabled a checksum.
	if cfg.signals.len == 0 && cfg.responses.len == 0 {
		mut ecu := build_ecu(db, cfg.name)
		attach_protection(mut ecu, prot)
		return ecu
	}
	mut gens := map[string]Gen{}
	for g in cfg.signals {
		gens[g.signal] = gen_from_cfg(g)
	}
	mut rules := []ResponseRule{}
	for r in cfg.responses {
		rules << ResponseRule{
			req_id:     r.request
			resp_id:    r.response
			byte_index: r.byte
			add:        r.add
			// The DBC decides whether the response is a standard or an extended frame — it is
			// a property of the message, not of the rule, and ResponseCfg has nowhere to say
			// it. Leaving this at false made a protected EXTENDED response unfindable once the
			// lookup started matching on ext: no protection applied, and the reply emitted as
			// a standard frame. Unresolved ids keep false, which is the correct default for a
			// rule that names no DBC message at all.
			resp_ext:   resp_is_extended(db, cfg, r.response)
		}
	}
	return build_protected_ecu(db, cfg.name, gens, rules, prot)
}

// validate_cfg reports everything in a node's configuration that will NOT take effect: an
// unknown node or generator signal, and any protection that matches nothing.
//
// ONE entry point, because the two halves were inconsistent: protection typos were reported
// while generator typos were not — `validate_node` existed for exactly that and had zero
// callers, so its warnings were computed nowhere. A single function means a consumer cannot
// wire up half the checking.
pub fn validate_cfg(db candb.Database, cfg project.NodeCfg) []string {
	mut sigs := []string{}
	for g in cfg.signals {
		sigs << g.signal
	}
	mut warns := []string{}
	// A node with response rules is a legitimate configuration even when the DBC knows nothing
	// about it: the rules carry raw request/response ids and answer them, which is explicitly
	// supported. Reporting "transmits nothing" there presents working behaviour as broken, so
	// the transmitter check only applies when nothing else would make the node do anything.
	if cfg.responses.len == 0 {
		warns << validate_node(db, cfg.name, sigs)
	} else if db.messages_from(cfg.name).len > 0 {
		warns << validate_node(db, cfg.name, sigs) // has messages too: signal names still count
	}
	warns << validate_protection(db, cfg)
	warns << validate_uds([cfg])
	warns << served_warnings(db, cfg)
	ecu := from_project(db, cfg)
	unsent := unsent_note(ecu)
	if unsent != '' {
		warns << unsent
	}
	tp := cantp_note(ecu)
	if tp != '' {
		warns << tp
	}
	return warns
}

// unsent_note says how many of an ECU's messages it never sends, '' for none: no cycle
// (Message.cyclic_period), no response rule answering with it, and no generator to change it
// where it is sent on a change (a value a script sets sends it too; the hint says which signals;
// a J1939 message among them is still sent when a Request asks for it, which the hint says too).
// An NM message (Message.nm) is the node's announcement, which the NM notes speak for, and a
// CAN TP Flow Control frame its answer to a First Frame (cantp_note).
pub fn unsent_note(ecu SimEcu) string {
	mut names := []string{}
	mut by_type := false
	mut by_signal := false
	mut by_request := false
	for m in ecu.messages {
		if m.sends() || m.msg.nm || m.msg.tp.flow_only()
			|| ecu.rules.any(it.resp_id == m.msg.id && it.resp_ext == m.msg.ext) {
			continue
		}
		by_request = by_request || m.on_request()
		rule := m.msg.change_sends()
		by_signal = by_signal || rule.by_signal
		by_type = by_type || (rule.by_type && !rule.by_signal)
		names << m.msg.name
	}
	if names.len == 0 {
		return ''
	}
	shown := if names.len > 5 { names[..5].join(', ') + ', …' } else { names.join(', ') }
	mut hint := ''
	if by_type {
		hint += '; an event message is sent when a generator or a value set changes one of its signals'
	}
	if by_signal {
		hint += '; a message a signal sends (GenSigSendType) is sent when a generator or a value set changes such a signal'
	}
	if by_request {
		hint += '; a J1939 message is sent when a Request (PGN 0xEA00) asks for its group'
	}
	return '${names.len} of its ${ecu.messages.len} messages are never sent, with no cycle to send them on (${shown})${hint}'
}

// validate_protection reports every `protect:` entry that will NOT take effect.
//
// A misspelled or stale message name matches nothing, so attach_protection quietly does
// nothing while the panel still shows the configured count — the simulation then transmits
// ordinary frames that a protected receiver rejects, and the UI insists protection is on.
// That is the worst kind of failure this feature can have: silent, and contradicted by the
// display. Same for a counter or checksum signal that is not in the named message.
pub fn validate_protection(db candb.Database, cfg project.NodeCfg) []string {
	mut warns := []string{}
	mut msgs := map[string]candb.Message{}
	for m in db.messages_from(cfg.name) {
		msgs[m.name] = m
	}
	// A rule whose response id matches BOTH a standard and an extended message: the reply's
	// format, DLC and protection all hinge on which one is chosen.
	for r in cfg.responses {
		mut fmts := map[string]bool{}
		for m in db.messages_from(cfg.name) {
			if m.id == r.response {
				fmts['${m.ext}'] = true
			}
		}
		if fmts.len > 1 {
			// How many of the candidates carry protection decides whether the hint resolves it.
			mut protected_hits := 0
			for m in db.messages_from(cfg.name) {
				if m.id != r.response {
					continue
				}
				// the same question resp_is_extended asks: an entry, or a declaration it stamps
				if cfg.protect.any(it.message == m.name) || protection_for(cfg, m).len > 0 {
					protected_hits++
				}
			}
			warns << if protected_hits == 1 {
				'responses: id 0x${r.response:X} matches both a standard and an extended message; the protected one is used'
			} else {
				// zero protected candidates, or several: nothing distinguishes them, so the
				// DBC order decides the reply format, DLC, protection layout and counter
				'responses: id 0x${r.response:X} matches both a standard and an extended message and protect: does not single one out — the DBC order decides which is sent; give exactly one of them a protect: entry'
			}
		}
	}
	// the DBC's own declarations (#271): applied without a protect: entry, so one that cannot be
	// applied must be said — and an entry that differs from one overrides it, which is legitimate
	// (a wrong Data ID on purpose) but worth saying
	for m in db.messages_from(cfg.name) {
		if !m.e2e_declared() {
			continue
		}
		mine := cfg.protect.filter(it.message == m.name)
		if mine.len == 0 {
			_, refused := declared_set(m)
			for r in refused {
				// a malformed Data ID, signals not found at the file's places and a window the
				// file does not resolve are said once, by the reader's load notes (candb.e2e_notes)
				if r.decl.bad_data_id != '' || r.decl.unplaced != '' || !window_resolves(m, r.decl) {
					continue
				}
				warns << 'dbc: the E2E declaration of ${r.decl.where_in(m)} cannot be applied — ${r.why}; it is sent unprotected'
			}
		} else if !same_as_declared(m, mine) {
			warns << 'protect: ${m.name} differs from the E2E the DBC declares — the protect: entries apply'
		}
	}
	mut seen := map[string]int{}
	for p in cfg.protect {
		seen[p.message]++
	}
	for msg, n in seen {
		if n < 2 {
			continue
		}
		m := msgs[msg] or { continue }
		// the entries protection_for stamps from; the rest are said one by one below
		entries := cfg.protect.filter(it.message == msg && stampable(m, it))
		if entries.len > 1 && entries.any(!it.window()) {
			// one window per entry: an entry naming none is the whole payload, which any other overlaps
			warns << 'protect: "${msg}" appears more than once and not every entry names its window (offset:/length:) — only the first applies; give each its window, or put counter and crc in ONE entry'
			continue
		}
		mut kept := []E2e{}
		for p in entries {
			mut e := e2e_of(p)
			e.group = window_name(m, e)
			if why := clash_with(kept, m, e) {
				warns << 'protect: ${msg}: the window at byte ${e.offset}: ${why} — not applied'
				continue
			}
			kept << e
		}
	}
	for p in cfg.protect {
		// Neither field set = nothing to apply. E2e.active() is false, every frame goes out
		// bare, and the panel still counts the entry as protection — so say it plainly. A
		// data_id alone is this case too: an id feeds a checksum that was never requested.
		if p.counter == '' && p.crc == '' {
			warns << 'protect: "${p.message}" sets neither counter nor crc — nothing is protected'
		}
		if p.window_malformed {
			warns << 'protect: the window of "${p.message}" is not two whole numbers, offset: and length: (> 0) — protection not applied'
		}
		m := msgs[p.message] or {
			warns << 'protect: message "${p.message}" is not sent by ${cfg.name} — protection not applied'
			continue
		}
		mut have := map[string]bool{}
		for sg in m.signals {
			have[sg.name] = true
		}
		if p.counter != '' && p.counter !in have {
			warns << 'protect: counter "${p.counter}" is not a signal of ${p.message}'
		}
		if p.crc != '' && p.crc !in have {
			warns << 'protect: checksum "${p.crc}" is not a signal of ${p.message}'
		}
		// A multiplexed counter or checksum is only written when its branch is selected, so
		// protection comes and goes with the payload — legal, but never what someone means.
		for sg in m.signals {
			if sg.is_multiplexed && (sg.name == p.counter || sg.name == p.crc) {
				warns << 'protect: "${sg.name}" on ${p.message} is multiplexed — it is only written when its branch is active'
			}
		}
		if p.crc == '' && p.data_id != none {
			// apply() returns before the id is ever read: with no checksum there is nothing to
			// mix it into. It still displays and still serializes, so it reads as configured.
			warns << 'protect: "${p.message}" sets data_id but no crc — the id is not used'
		}
		for sg in m.signals {
			if sg.name == p.crc && sg.length != crc_width(p.profile) {
				// a wider field carries zeros in its upper bits, a narrower one truncates the
				// checksum — either way a receiver computing over the DBC-declared width rejects
				// the frame.
				warns << 'protect: checksum "${p.crc}" on ${p.message} is ${sg.length} bits — profile ${p.profile} produces ${crc_width(p.profile)}'
			}
		}
		if p.counter != '' && p.counter == p.crc {
			// apply() writes the counter, then zeroes that field to compute the checksum over
			// it, then writes the checksum there — so the counter is overwritten and the frame
			// goes out with none. Both membership checks pass, which is why this needs saying.
			warns << 'protect: counter and crc are both "${p.counter}" on ${p.message} — the checksum overwrites the counter'
		}
		if p.crc != '' && p.profile !in candb.e2e_profiles {
			warns << 'protect: unknown profile "${p.profile}" on ${p.message} — falling back to sum8'
		}
		for name in [p.counter, p.crc] {
			if why := past_payload(m, name) {
				warns << 'protect: ${why}'
			}
		}
		if why := shape_problem(m, e2e_of(p)) {
			warns << 'protect: ${p.message}: ${why} — protection not applied'
		}
		if p.data_id_mode != '' && (p.profile != p01 || p.crc == '') {
			// read by autosar_p01 alone; elsewhere it saves and reloads while changing nothing
			warns << 'protect: data_id_mode on ${p.message} applies to profile autosar_p01 with a crc only — ignored'
		}
	}
	return warns
}

// resp_is_extended reports the frame format the DBC gives the message with this id among the
// node's own messages. False when nothing matches — a rule may legitimately name an id that is
// not a DBC message.
//
// A standard and an extended message may share a number, and ResponseCfg has no field to say
// which is meant. When one of them is named by a `protect:` entry, that is the answer: you do
// not configure protection for a message you did not intend to send. Otherwise the first match
// wins and validate_cfg reports the ambiguity, rather than silently picking a format that
// decides the reply's DLC and whether protection applies at all.
fn resp_is_extended(db candb.Database, cfg project.NodeCfg, id u32) bool {
	mut first := ?bool(none)
	for m in db.messages_from(cfg.name) {
		if m.id != id {
			continue
		}
		if cfg.protect.any(it.message == m.name) || protection_for(cfg, m).len > 0 {
			return m.ext
		}
		if first == none {
			first = m.ext
		}
	}
	return first or { false }
}

// attach_protection applies per-message protection to an already-built ECU.
pub fn attach_protection(mut ecu SimEcu, prot map[string][]E2e) {
	for i, m in ecu.messages {
		if ws := prot[m.msg.name] {
			ecu.messages[i].e2e = ws.clone()
		}
	}
}

// same_as_declared: a message's protect: entries state what its DBC declares, window for window.
fn same_as_declared(m candb.Message, entries []project.ProtectCfg) bool {
	decl := declared_e2e(m)
	ws := windows_of(m, entries)
	if decl.len != ws.len {
		return false
	}
	for i, e in ws {
		d := decl[i]
		if e.counter != d.counter || e.crc != d.crc || e.profile != d.profile
			|| !same_data_id(e.data_id, d.data_id) || e.offset != d.offset || e.length != d.length {
			return false
		}
	}
	return true
}

// window_resolves: the window of declaration `d` is one the file states.
fn window_resolves(m candb.Message, d candb.E2eDecl) bool {
	m.e2e_window(d) or { return false }
	return true
}

// same_data_id: two Data IDs are both absent, or both present and equal.
fn same_data_id(a ?u32, b ?u32) bool {
	x := a or { return b == none }
	y := b or { return false }
	return x == y
}

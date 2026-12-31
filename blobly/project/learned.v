module project

import blobly.candb
import math
import os
import strings
import yaml

// learned.v — what a recording taught about a bus (docs/rest_bus_design.md): a file beside the
// project, named by a CAN row's `learned:`, giving per message of the row's databases — by name
// — the cycle it came on and the value each signal held. It is put onto the database the row's
// frames are built from (row_db), so a simulated node sends the message on that cycle and starts
// each signal at that value, by the rules it sends a database's own cycle and start values by;
// the databases the trace decodes through are not changed. A protected window the file says its
// sender does not populate is not stamped: its counter and checksum are signals like the rest.
// A message that came on no cycle is `track: true`: sent at the occurrences the file's `track:`,
// a candump log beside it, holds (track.v).

// LearnedValue is one signal's learned value, in physical units.
pub struct LearnedValue {
pub:
	signal string
	value  f64
}

// LearnedMsg is what was learned of one message.
pub struct LearnedMsg {
pub:
	message  string
	cycle_ms int            // the cycle it came on; 0 for none learned
	values   []LearnedValue // in the file's order
	// the protected windows its sender does not populate, each by its signal group's name, else
	// the message's: not stamped, so their bytes are what the signals' values give
	unpopulated []string
	// sent at the occurrences the profile's track holds of it, not on a cycle or a change
	track bool
	// how the database read the message's payload when its frames were recorded into the track
	// (candb.Message.payload_key), which holds their bytes; '' where the file does not say
	layout string
}

// Learned is a row's profile.
pub struct Learned {
pub:
	recording string // what it was read from, as its `source:` says; '' where it says none
	bus       string // the recorded bus it was read from
	// the candump log holding the occurrences of the tracked messages, as the file names it
	// (beside the file; '' for none), and the time they span, after which they start over (s)
	track_file string
	track_s    f64
	messages   []LearnedMsg
}

const learned_keys = ['source', 'track', 'messages']
const learned_track_keys = ['file', 'span_s']
const learned_source_keys = ['recording', 'bus']
const learned_message_keys = ['message', 'cycle_ms', 'unpopulated', 'track', 'layout', 'values']

// unknown_in names the keys of mapping `v` that `known` does not list.
fn unknown_in(v yaml.Any, known []string, at string) []string {
	mut out := []string{}
	if v is map[string]yaml.Any {
		for k, _ in v.as_map() {
			if k !in known {
				out << 'unknown key `${k}` in ${at} (known: ${known.join(', ')})'
			}
		}
	}
	return out
}

// number is a YAML scalar that is a number, none for anything else: a text, and a literal past
// what a number holds (1e309 reads as infinity).
fn number(v yaml.Any) ?f64 {
	x := match v {
		f64, i64, int, u64 { v.f64() }
		else { return none }
	}
	return if math.is_inf(x, 0) || math.is_nan(x) { none } else { x }
}

// parse_learned reads a profile and what there is to say about its text (a key it does not
// read). Refused: a file or a `source:` that is not a mapping, and, naming the entry, a message
// with no name, a name that is not text (YAML reads a bare `On` or `No` as a boolean) or named
// twice, a cycle that is not a whole number of milliseconds above 0, a value that is not a
// number, an `unpopulated:` that is not a list of names, a `track:` that is not a mapping of a
// file and a span above 0, a message's `track:` that is not true or false, or true where the
// file names no track or the message states a cycle, a `layout:` that is not text. An empty
// `cycle_ms:`, `unpopulated:`, `track:`, `layout:` or `values:` states nothing.
pub fn parse_learned(text string) !(Learned, []string) {
	doc := yaml.parse_text(text)!
	if doc.root !is map[string]yaml.Any && doc.root !is yaml.Null {
		return error('the file is not a mapping of `source:` and `messages:`')
	}
	mut notes := unknown_in(doc.root, learned_keys, 'the profile')
	src := doc.value('source')
	if src !is map[string]yaml.Any && src !is yaml.Null {
		return error('source: is not a mapping of `recording:` and `bus:`')
	}
	notes << unknown_in(src, learned_source_keys, 'source')
	trk := doc.value('track')
	mut track_file := ''
	mut track_s := 0.0
	if trk !is yaml.Null {
		if trk !is map[string]yaml.Any {
			return error('track: is not a mapping of `file:` and `span_s:`')
		}
		notes << unknown_in(trk, learned_track_keys, 'track')
		file := trk.value('file')
		if file !is string || file.string() == '' {
			return error('track: names no file')
		}
		track_file = file.string()
		span := trk.value('span_s')
		track_s = number(span) or { 0.0 }
		if track_s <= 0 {
			return error('track: span_s: ${span.str()} is not a time above 0')
		}
	}
	mut msgs := []LearnedMsg{}
	mut seen := map[string]bool{}
	entries := doc.value('messages')
	if entries is []yaml.Any {
		for e in entries.array() {
			named := e.value('message')
			name := named.default_to('').string()
			if name == '' {
				return error('a message entry names no message')
			}
			if named !is string {
				return error('a message entry\'s name reads as ${name}, not as text: quote it')
			}
			if name in seen {
				return error('${name} is given twice')
			}
			seen[name] = true
			notes << unknown_in(e, learned_message_keys, name)
			mut cycle := 0
			c := e.value('cycle_ms')
			if c !is yaml.Null {
				ms := number(c) or { -1.0 }
				if ms < 1 || ms != math.trunc(ms) || ms > max_i32 {
					return error('${name}: cycle_ms: ${c.str()} is not a whole number of milliseconds above 0')
				}
				cycle = int(ms)
			}
			mut values := []LearnedValue{}
			v := e.value('values')
			if v !is yaml.Null {
				if v !is map[string]yaml.Any {
					return error('${name}: values: is not a mapping of signal to value')
				}
				for sig, x in v.as_map() {
					values << LearnedValue{
						signal: sig
						value:  number(x) or {
							return error('${name}: ${sig}: ${x.str()} is not a number')
						}
					}
				}
			}
			tracked := e.value('track')
			if tracked !is yaml.Null && tracked !is bool {
				return error('${name}: track: ${tracked.str()} is not true or false')
			}
			if tracked.default_to(false).bool() && track_file == '' {
				return error('${name}: track: the file names no `track:` to send it from')
			}
			if tracked.default_to(false).bool() && cycle > 0 {
				return error('${name}: states a cycle_ms and track: true; the track sends it on no cycle')
			}
			layout := e.value('layout')
			if layout !is yaml.Null && layout !is string {
				return error('${name}: layout: ${layout.str()} is not text: quote it')
			}
			msgs << LearnedMsg{
				message:     name
				cycle_ms:    cycle
				values:      values
				unpopulated: str_list(e.value('unpopulated'), '${name}: unpopulated')!
				track:       tracked.default_to(false).bool()
				layout:      layout.default_to('').string()
			}
		}
	} else if entries !is yaml.Null {
		return error('messages: is not a list')
	}
	return Learned{
		recording:  src.value('recording').default_to('').string()
		bus:        src.value('bus').default_to('').string()
		track_file: track_file
		track_s:    track_s
		messages:   msgs
	}, notes
}

// with_layouts is the profile with the layout `db`, the database `track` was written through,
// gives each tracked message.
pub fn (l Learned) with_layouts(db candb.Database, track Track) Learned {
	whole, _ := track.rejoined(db)
	mut msgs := l.messages.clone()
	for i, lm in l.messages {
		if !lm.track {
			continue
		}
		m := whole.message_in(db, lm.message) or { continue }
		msgs[i] = LearnedMsg{
			...lm
			layout: m.payload_key()
		}
	}
	return Learned{
		...l
		messages: msgs
	}
}

// learned_num writes a value so that it reads back as the same number.
fn learned_num(v f64) string {
	return if v == math.trunc(v) && math.abs(v) < 1e15 { '${i64(v)}' } else { '${v}' }
}

// to_yaml is the profile as its file holds it.
pub fn (l Learned) to_yaml() string {
	mut b := strings.new_builder(256)
	b.writeln("# What a recording taught about this bus: a row's `learned:` (docs/rest_bus_details.md).")
	b.writeln('# Per message of the row\'s databases, the cycle it came on and the value each signal held.')
	if l.recording != '' || l.bus != '' {
		b.writeln('source:')
		// quoted whatever they hold: a bus labelled 01 would read back as the number 1
		b.writeln('  recording: ${yaml_flow_scalar(l.recording)}')
		b.writeln('  bus: ${yaml_flow_scalar(l.bus)}')
	}
	if l.track_file != '' {
		b.writeln('track:')
		b.writeln('  file: ${yaml_flow_scalar(l.track_file)}')
		b.writeln('  span_s: ${learned_num(l.track_s)}')
	}
	b.writeln('messages:')
	for m in l.messages {
		b.writeln('  - message: ${yaml_scalar(m.message)}')
		if m.cycle_ms > 0 {
			b.writeln('    cycle_ms: ${m.cycle_ms}')
		}
		if m.unpopulated.len > 0 {
			b.writeln('    unpopulated: [${m.unpopulated.map(yaml_scalar(it)).join(', ')}]')
		}
		if m.track {
			b.writeln('    track: true')
		}
		if m.layout != '' {
			// quoted: one of digits alone would read back as a number
			b.writeln('    layout: ${yaml_flow_scalar(m.layout)}')
		}
		if m.values.len > 0 {
			b.writeln('    values:')
			for v in m.values {
				b.writeln('      ${yaml_scalar(v.signal)}: ${learned_num(v.value)}')
			}
		}
	}
	return b.str()
}

// takes is whether signal `s` of message `m` can start at a learned value: it carries a number,
// and the message's payload holds it.
fn takes(m candb.Message, s candb.Signal) bool {
	return s.is_scalar() && s.fits(m.payload_len())
}

// window_called is the name of the window declaration `d` of message `m` protects: its signal
// group's, else the message's — what a simulation calls it too (sim.E2e.label).
fn window_called(m candb.Message, d candb.E2eDecl) string {
	w := m.e2e_window(d) or { return '' }
	return m.window_name(w.name)
}

// populated is the message's declarations, in their precedence (candb.Message.e2e_in_order),
// less the windows named `still` and less each declaration that follows one of them and shares a
// byte with it: left in, a declaration the named window kept out would apply in its place.
fn populated(m candb.Message, still []string) []candb.E2eDecl {
	mut gone := []candb.E2eDecl{}
	mut out := []candb.E2eDecl{}
	for d in m.e2e_in_order() {
		if window_called(m, d) in still {
			gone << d
		} else if !gone.any(m.e2e_overlap(it, d)) {
			out << d
		}
	}
	return out
}

// onto is message `m` as the profile has it sent: on the learned cycle — one whose send type
// says it is sent on an event alone, or not at all, sent on the cycle too — each signal the
// entry names, that can take one (takes), starting at the learned value (clamped to what the
// signal's bits hold, candb.Signal.raw_from_phys), without the declaration of each window
// the entry says is not populated, so nothing stamps it, and marked as sent by the row's track
// where the entry says so (candb.Message.by_track).
fn (lm LearnedMsg) onto(m candb.Message) candb.Message {
	// a CAN TP Flow Control frame is its message's answer: no cycle, value or track sends it
	if m.tp.flow_only() {
		return m
	}
	mut sigs := m.signals.clone()
	for v in lm.values {
		for j, s in sigs {
			if s.name == v.signal && takes(m, s) {
				sigs[j] = candb.Signal{
					...s
					start_raw: s.raw_from_phys(v.value)
					has_start: true
				}
			}
		}
	}
	e2e := if lm.unpopulated.len == 0 { m.e2e } else { populated(m, lm.unpopulated) }
	if lm.cycle_ms <= 0 {
		return candb.Message{
			...m
			signals:  sigs
			e2e:      e2e
			by_track: lm.track
		}
	}
	return candb.Message{
		...m
		signals:   sigs
		e2e:       e2e
		by_track:  lm.track
		cycle_ms:  lm.cycle_ms
		send_type: match m.send_type {
			.event { candb.SendType.mixed }
			.not_sent { candb.SendType.cyclic }
			else { m.send_type }
		}
	}
}

// apply is database `db` as a row with this profile builds frames from it: every message the
// profile names as LearnedMsg.onto has it; `db` itself where it names none of them.
pub fn (l Learned) apply(db candb.Database) candb.Database {
	if l.messages.len == 0 {
		return db
	}
	mut at := map[string]int{}
	for i, m in l.messages {
		at[m.message] = i
	}
	mut msgs := []candb.Message{}
	for i, m in db.messages {
		k := at[m.name] or { continue }
		if msgs.len == 0 {
			msgs = db.messages.clone()
		}
		msgs[i] = l.messages[k].onto(m)
	}
	if msgs.len == 0 {
		return db
	}
	return candb.Database{
		...db
		messages: msgs
	}
}

// names_listed is up to eight names, and how many more there are.
fn names_listed(names []string) string {
	return if names.len <= 8 {
		names.join(', ')
	} else {
		'${names[..8].join(', ')} and ${names.len - 8} more'
	}
}

// unapplied is what of the profile `db`, the row's databases merged, gives nothing to apply to:
// the messages it does not define, and per message the signals it does not have, that carry no
// number, or that lie past its payload, and the windows it does not declare.
pub fn (l Learned) unapplied(db candb.Database) []string {
	mut notes := []string{}
	mut gone := []string{}
	mut flow := []string{}
	for lm in l.messages {
		m := db.message_named(lm.message) or {
			gone << lm.message
			continue
		}
		if m.tp.flow_only() {
			flow << lm.message
			continue
		}
		mut missing := []string{}
		mut wide := []string{}
		mut past := []string{}
		for v in lm.values {
			s := m.signal_named(v.signal) or {
				missing << v.signal
				continue
			}
			if !s.is_scalar() {
				wide << v.signal
			} else if !takes(m, s) {
				past << v.signal
			}
		}
		if missing.len > 0 {
			notes << '${lm.message} has no signal ${names_listed(missing)}'
		}
		if wide.len > 0 {
			notes << '${lm.message}: ${names_listed(wide)} ${if wide.len == 1 { 'carries' } else { 'carry' }} no number'
		}
		if past.len > 0 {
			notes << '${lm.message}: ${names_listed(past)} ${if past.len == 1 { 'lies' } else { 'lie' }} past its payload'
		}
		declared := m.e2e.filter(it.declared()).map(window_called(m, it))
		unknown := lm.unpopulated.filter(it !in declared)
		if unknown.len > 0 {
			notes << '${lm.message} declares no protected window ${names_listed(unknown)}'
		}
	}
	if gone.len > 0 {
		notes.prepend('the databases define no message ${names_listed(gone)}')
	}
	if flow.len > 0 {
		notes << '${names_listed(flow)} ${if flow.len == 1 { 'is a CAN TP Flow Control frame' } else { 'are CAN TP Flow Control frames' }}, sent as the answer to a First Frame: what the file says of ${if flow.len == 1 { 'it' } else { 'them' }} is not applied'
	}
	return notes
}

// learned_notes is what the row's profile names that `db`, the row's databases merged as loaded
// (not row_db, which no longer declares a window the profile says is not populated), gives
// nothing to apply to (Learned.unapplied) or to send (track_notes), each line under the row's
// name.
pub fn (ch Channel) learned_notes(db candb.Database) []string {
	mut notes := ch.profile.unapplied(db)
	notes << ch.track_notes(db)
	return notes.map('${ch.name}: learned: ${it}')
}

// load_profiles reads each CAN row's `learned:` file, from `dir` (resolve_asset), into the row's
// profile, and the track file it names (track_path) into the row's track, and returns what of
// them is not read, kept as `learned_unread` too: a file that cannot be read or is refused —
// nothing learned is applied for that row —, a key a profile carries that is not read, a track
// that cannot be read — its messages are then not sent — or holds frames past its span, and
// the key on a row that is no CAN bus.
pub fn (mut p Project) load_profiles(dir string) []string {
	mut notes := []string{}
	for i, ch in p.channels {
		p.channels[i].profile = Learned{}
		p.channels[i].track = Track{}
		if ch.learned == '' {
			continue
		}
		if ch.kind() != .can {
			notes << '${ch.name}: learned: only a CAN bus takes one; ${ch.learned} is not read'
			continue
		}
		path := resolve_asset(dir, ch.learned)
		text := os.read_file(path) or {
			notes << '${ch.name}: learned: ${ch.learned} cannot be read; nothing learned is applied'
			continue
		}
		profile, said := parse_learned(text) or {
			notes << '${ch.name}: learned: ${ch.learned}: ${err.msg()}; nothing learned is applied'
			continue
		}
		p.channels[i].profile = profile
		for s in said {
			notes << '${ch.name}: learned: ${ch.learned}: ${s}'
		}
		if profile.track_file != '' {
			log := os.read_file(track_path(path, profile.track_file)) or {
				notes << '${ch.name}: learned: the track ${profile.track_file} cannot be read; its messages are not sent'
				continue
			}
			track, past := track_of(log, profile.track_s)
			p.channels[i].track = track
			if past > 0 {
				notes << '${ch.name}: learned: the track ${profile.track_file} holds ${frames_counted(past)} past its span of ${learned_num(profile.track_s)} s, not sent'
			}
		}
	}
	p.learned_unread = notes
	return notes
}

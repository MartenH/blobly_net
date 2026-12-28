// The coverage as counts and as text.
module restbus

// Count is a number of messages and the frames recorded of them.
pub struct Count {
pub mut:
	messages int
	frames   u64
}

fn (mut c Count) take(s Stream) {
	c.messages++
	c.frames += s.frames
}

// Protection counts the E2E windows declared on recorded messages.
pub struct Protection {
pub mut:
	windows     int // windows the simulation stamps: declared, and applied
	as_declared int // of them, the recording reads as declared
	unpopulated int // the recorded counter and checksum never change
	crc_off     int // the recorded checksum is not the declaration's
	counter_off int // the checksum is, and the counter does not step as declared
	short       int // the recorded frames are too short to hold the window
	refused     int // declarations that cannot be applied: the message goes out unprotected
	reasons     map[string]int // why they cannot, by reason
}

fn (mut p Protection) take(s Stream) {
	for w in s.windows {
		p.windows++
		match w.reading() {
			.as_declared { p.as_declared++ }
			.unpopulated { p.unpopulated++ }
			.crc_off { p.crc_off++ }
			.counter_off { p.counter_off++ }
			.short { p.short++ }
		}
	}
	for r in s.refused {
		p.refused++
		p.reasons[r.why]++
	}
}

// Tally is a coverage in numbers: of one bus, or of every bus of a recording.
pub struct Tally {
pub mut:
	others       Count    // what the nodes not under test sent: the rest bus's to send
	by_fit       [5]Count // the same, by Fit
	by_pgn       Count    // of them, recorded from a source address the database does not spell
	ours         Count    // what the ECU under test sent
	unattributed Count    // defined, with no transmitter
	unknown      Count    // not in the database
	protection   Protection // the other nodes'
	own          Protection // the ECU under test's
	missing      int // other nodes' messages the database defines and the recording never shows
	extra        int // of them, the ones the simulation sends all the same
}

// take adds one bus.
pub fn (mut t Tally) take(b BusReport) {
	for s in b.streams {
		match s.owner {
			.others {
				t.others.take(s)
				t.by_fit[int(s.fit)].take(s)
				if s.by_pgn {
					t.by_pgn.take(s)
				}
				t.protection.take(s)
			}
			.ours {
				t.ours.take(s)
				t.own.take(s)
			}
			.unattributed {
				t.unattributed.take(s)
			}
			.unknown {
				t.unknown.take(s)
			}
		}
	}
	for m in b.missing {
		if !m.ours {
			t.missing++
			if m.cycle_ms > 0 {
				t.extra++
			}
		}
	}
}

// of is the count of the other nodes' messages of one fit.
pub fn (t Tally) of(f Fit) Count {
	return t.by_fit[int(f)]
}

// tally is the bus in numbers.
pub fn (b BusReport) tally() Tally {
	mut t := Tally{}
	t.take(b)
	return t
}

// tally is every bus of the recording in numbers.
pub fn (r Report) tally() Tally {
	mut t := Tally{}
	for b in r.buses {
		t.take(b)
	}
	return t
}

fn percent(part u64, whole u64) f64 {
	return if whole == 0 { 0.0 } else { 100.0 * f64(part) / f64(whole) }
}

fn id_text(id u32, ext bool) string {
	return if ext { '0x${id:08X}' } else { '0x${id:03X}' }
}

fn plural(n int, one string) string {
	return if n == 1 { '1 ${one}' } else { '${n} ${one}s' }
}

// label_width is the column the counts of a block start after: the longest label's width.
const label_width = 46

// row is a label and its count, the counts of a block in one column.
fn row(pad string, label string, n int) string {
	gap := if label.len < label_width { label_width - label.len } else { 0 }
	return '${pad}  ${label}${' '.repeat(gap)} ${n:5}'
}

// lines is the tally as the report's block, each line behind `pad`.
fn (t Tally) lines(pad string) []string {
	mut out := []string{}
	out << '${pad}other nodes sent ${plural(t.others.messages, 'message')}, ${t.others.frames} frames; from the database alone the simulation'
	for f in [Fit.right, .differs, .unjudged, .periodic, .sporadic] {
		c := t.of(f)
		if c.messages == 0 && f != .right {
			continue
		}
		out << '${row(pad, f.words(), c.messages)}  ${percent(c.frames, t.others.frames):5.1f} % of the frames'
	}
	if t.by_pgn.messages > 0 {
		out << '${pad}  ${plural(t.by_pgn.messages, 'message')} of them from a source address the database does not spell: sent under the database\'s id'
	}
	p := t.protection
	if p.windows + p.refused > 0 {
		out << '${pad}their protection: ${plural(p.windows + p.refused, 'window')} declared'
		out << row(pad, 'stamped, and the recording reads as declared', p.as_declared)
		if p.unpopulated > 0 {
			out << row(pad, 'stamped, and the recording never populates it', p.unpopulated)
		}
		if p.crc_off + p.counter_off > 0 {
			out << '${row(pad, 'stamped, and the recording reads otherwise', p.crc_off +
				p.counter_off)}  (checksum ${p.crc_off}, counter ${p.counter_off})'
		}
		if p.short > 0 {
			out << row(pad, 'stamped, and the recorded frames are too short for it', p.short)
		}
		if p.refused > 0 {
			out << row(pad, 'not stamped: the declaration cannot be applied', p.refused)
			out << reasons(p.reasons, '${pad}    ')
		}
	}
	if t.ours.messages > 0 {
		o := t.own
		mut said := []string{}
		if o.windows > 0 {
			said << 'its protection reads as declared in ${o.as_declared} of ${plural(o.windows,
				'window')}'
		}
		if o.refused > 0 {
			said << '${plural(o.refused, 'declaration')} of its protection cannot be applied'
		}
		own := if said.len == 0 { '' } else { '; ' + said.join(', and ') }
		out << '${pad}the ECU under test sent ${plural(t.ours.messages, 'message')}, ${t.ours.frames} frames${own}'
	}
	if t.unknown.messages + t.unattributed.messages > 0 {
		out << '${pad}nobody\'s by the database: ${plural(t.unknown.messages, 'id')} it does not define (${t.unknown.frames} frames), ${plural(t.unattributed.messages,
			'message')} with no transmitter (${t.unattributed.frames} frames)'
	}
	if t.missing > 0 {
		out << '${pad}never recorded: ${plural(t.missing, 'message')} of other nodes, ${t.extra} of them sent by the simulation all the same'
	}
	return out
}

struct Reason {
	why string
	n   int
}

// reasons is each reason with how many declarations it refused, the commonest first.
fn reasons(by map[string]int, pad string) []string {
	mut all := []Reason{cap: by.len}
	for why, n in by {
		all << Reason{why, n}
	}
	all.sort_with_compare(fn (a &Reason, b &Reason) int {
		return if a.n != b.n { b.n - a.n } else { a.why.compare(b.why) }
	})
	return all.map('${pad}${it.n} x ${it.why}')
}

fn (s Stream) who() string {
	name := if s.name == '' { '' } else { ' ${s.name}' }
	by := if s.by_pgn { ', by its parameter group' } else { '' }
	from := if s.senders.len == 0 { '' } else { ' (${s.senders.join(', ')}${by})' }
	return '${id_text(s.id, s.ext)}${name}${from}'
}

fn (t Timing) text() string {
	return '${t.period_ms:.1f} ms recorded (${t.low_ms:.1f} .. ${t.high_ms:.1f})'
}

// detail is the bus's messages one by one: every other node's message the simulation does not
// send at the recorded cycle, every window that is not as declared, and what is nobody's.
fn (b BusReport) detail(pad string) []string {
	mut out := []string{}
	for f in [Fit.differs, .unjudged, .periodic, .sporadic] {
		of := b.streams.filter(it.owner == .others && it.fit == f)
		if of.len == 0 {
			continue
		}
		out << '${pad}${f.words()}:'
		for s in of {
			out << '${pad}  ${s.who()}: ' + match f {
				.differs { '${s.cycle_ms} ms in the database, ${s.timing.text()}, ${s.frames} frames' }
				.periodic { '${s.timing.text()}, ${s.frames} frames' }
				else { '${plural(int(s.frames), 'frame')} over ${s.last_s - s.first_s:.1f} s' }
			} + if !f.sent() && s.send_type != '' { ', send type ${s.send_type}' } else { '' }
		}
	}
	mut windows := []string{}
	mut refused := []string{}
	for s in b.streams {
		whose := if s.owner == .ours { ', the ECU under test\'s' } else { '' }
		for w in s.windows {
			if w.reading() == .unpopulated {
				windows << '${pad}  ${s.who()} [${w.label}, ${w.profile}${whose}]: over ${w.judged} frames its counter and checksum never change: not populated'
			} else if !w.as_declared() {
				short := if w.short > 0 { '${w.short} too short for it, ' } else { '' }
				windows << '${pad}  ${s.who()} [${w.label}, ${w.profile}${whose}]: of ${w.judged +
					w.short} frames, ${short}${w.bad_crc} checksums off, ${w.repeated + w.skipped} counter steps off'
			}
		}
		for r in s.refused {
			refused << '${pad}  ${r.at}${whose}: ${r.why}'
		}
	}
	if windows.len > 0 {
		out << '${pad}protection the recording reads otherwise:'
		out << windows
	}
	if refused.len > 0 {
		out << '${pad}protection declared and not applied:'
		out << refused
	}
	nobody := b.streams.filter(it.owner in [.unknown, .unattributed])
	if nobody.len > 0 {
		out << '${pad}nobody\'s by the database:'
		for s in nobody {
			out << '${pad}  ${s.who()}: ${plural(int(s.frames), 'frame')}'
		}
	}
	missing := b.missing.filter(!it.ours)
	if missing.len > 0 {
		out << '${pad}never recorded:'
		for m in missing {
			sent := if m.cycle_ms > 0 { ', sent every ${m.cycle_ms} ms all the same' } else { '' }
			out << '${pad}  ${id_text(m.id, m.ext)} ${m.name} (${m.senders.join(', ')})${sent}'
		}
	}
	return out
}

// title is the bus's heading.
fn (b BusReport) title() string {
	name := if b.name == '' { '' } else { ' (${b.name})' }
	defined := b.streams.filter(it.owner != .unknown).len
	return '${b.bus}${name} through ${b.database}: ${b.span_s:.1f} s, ${b.frames} frames, ${defined} of ${plural(b.streams.len,
		'id')} defined'
}

// lines is the report as text: a block per bus, the buses read through no database, and the
// recording as a whole. `detail` adds each bus's messages one by one.
pub fn (r Report) lines(detail bool) []string {
	mut out := ['rest bus coverage of ${r.source}', 'ECU under test: ${r.under_test.join(', ')}']
	for n in r.notes {
		out << 'note: ${n}'
	}
	for b in r.buses {
		out << ''
		out << b.title()
		out << b.tally().lines('  ')
		if b.silent.len > 0 {
			out << '  nodes never heard: ${b.silent.join(', ')}'
		}
		if b.tp_frames + b.tp_flow > 0 {
			out << '  by CAN TP: ${b.tp_frames} frames of messages longer than a frame, each message read whole; ${b.tp_flow} Flow Control frames'
		}
		if b.remote + b.transfers > 0 {
			out << '  not judged: ${b.transfers} frames of J1939 transfers, ${b.remote} remote frames'
		}
		out << b.answers.lines('  ', detail)
		if detail {
			out << b.detail('  ')
		}
	}
	for m in r.unread {
		out << ''
		out << '${m.bus}: read through no database — ${m.why}'
	}
	if r.buses.len > 1 {
		out << ''
		out << 'all ${r.buses.len} buses read'
		out << r.tally().lines('  ')
	}
	return out
}

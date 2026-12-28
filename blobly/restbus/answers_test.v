module restbus

import os
import blobly.candb
import blobly.canlog
import blobly.transport

// A body controller asked by SUT: Command carries what SUT asks for, State what the body answers,
// each on a cycle; Ask and Reply are sent on none.
const answers_dbc = 'VERSION ""

BU_: SUT Body Other

BO_ 256 Command: 4 SUT
 SG_ Wanted : 0|2@1+ (1,0) [0|3] "" Body
 SG_ Alive : 8|4@1+ (1,0) [0|15] "" Body
 SG_ Lamp : 16|1@1+ (1,0) [0|1] "" Body

BO_ 257 Ask: 1 SUT
 SG_ AskFor : 0|8@1+ (1,0) [0|255] "" Body

BO_ 512 State: 4 Body
 SG_ Door : 0|2@1+ (1,0) [0|3] "" SUT
 SG_ Speed : 8|8@1+ (0.5,0) [0|127] "" SUT
 SG_ Copy : 16|2@1+ (1,0) [0|3] "" SUT

BO_ 513 Reply: 1 Body
 SG_ Given : 0|8@1+ (1,0) [0|255] "" SUT

BO_ 514 Switch: 1 Other
 SG_ Pressed : 0|2@1+ (1,0) [0|3] "" SUT

BA_DEF_ BO_ "GenMsgCycleTime" INT 0 65535;
BA_DEF_DEF_ "GenMsgCycleTime" 0;
BA_ "GenMsgCycleTime" BO_ 256 20;
BA_ "GenMsgCycleTime" BO_ 512 50;
BA_ "GenMsgCycleTime" BO_ 514 50;
VAL_ 512 Door 0 "Closed" 1 "Open" ;
'

// Take collects a recording a message at a time.
struct Take {
mut:
	es []canlog.LogEntry
}

fn (mut t Take) frame(bus string, at_s f64, id u32, data []u8) {
	t.es << canlog.LogEntry{
		t_s:   at_s
		iface: bus
		frame: transport.CanFrame{
			id:   id
			data: data
		}
	}
}

fn (t Take) log() canlog.Log {
	mut es := t.es.clone()
	es.sort(a.t_s < b.t_s)
	return canlog.from_entries(es)
}

// Change is a value a signal takes from a moment on.
struct Change {
	at_s f64
	v    u8
}

fn at(changes []Change, t f64) u8 {
	mut v := u8(0)
	for c in changes {
		if c.at_s <= t {
			v = c.v
		}
	}
	return v
}

// Scene is 40 seconds of that bus.
struct Scene {
	switch_s f64 = 0.05 // the cycle of Switch
	wanted   []Change
	door     []Change
	copy     []Change
	pressed  []Change
	asks     []f64
	replies  []f64
}

fn (s Scene) take() Take {
	mut t := Take{}
	for i in 0 .. 2000 {
		x := f64(i) * 0.02
		t.frame('can0', x, 256, [at(s.wanted, x), u8(i & 15), 0, 0])
	}
	for i in 0 .. 800 {
		x := f64(i) * 0.05 + 0.003
		t.frame('can0', x, 512, [at(s.door, x), u8(i), at(s.copy, x), 0])
	}
	for i in 0 .. int(40 / s.switch_s) {
		x := f64(i) * s.switch_s + 0.003
		t.frame('can0', x, 514, [at(s.pressed, x)])
	}
	for i, x in s.asks {
		t.frame('can0', x, 257, [u8(i)])
	}
	for i, x in s.replies {
		t.frame('can0', x, 513, [u8(i)])
	}
	return t
}

fn search(t Take, dbc string) Answers {
	db := candb.parse_dbc(dbc) or { panic(err) }
	mut m := meter_of(db, ['SUT'], false, true)
	log := t.log()
	for i in 0 .. log.len() {
		m.add(log.frame(i), log.t_s(i))
	}
	return m.done('can0', '', 'x.dbc').answers
}

// asked is four requests of a short recording, 1 and 0 by turns.
const asked = [Change{5.0, 1}, Change{12.0, 0}, Change{21.0, 1}, Change{33.0, 0}]

// after is `asked` answered, each `by` seconds later.
fn after(by []f64) []Change {
	mut out := []Change{}
	for i, c in asked {
		out << Change{c.at_s + by[i], c.v}
	}
	return out
}

fn test_an_answer_is_found_in_a_short_recording() {
	a := search(Scene{ wanted: asked, door: after([0.1, 0.2, 0.15, 0.1]) }.take(), answers_dbc)
	assert a.searched && a.found.len == 1, a.found.str()
	got := a.found[0]
	assert got.request == 'Command' && got.request_signal == 'Wanted'
	assert got.answer == 'State' && got.answer_signal == 'Door'
	assert got.times == 4 && got.of == 4 && got.doubt == ''
	assert got.low_ms > 90 && got.high_ms < 260
	assert got.values == [ValueAnswer{'0', 'Closed'}, ValueAnswer{'1', 'Open'}]
	assert a.by_chance == 0
	assert a.lines('', false) == [
		'answers to the ECU under test: 1 pair found, of which about 0 by coincidence',
		'  0x100 Command -> 0x200 State',
		'    ${got.text()}',
	]
	assert got.text().starts_with('Wanted -> Door: 4 of 4 times, ')
	assert got.text().ends_with(' ms; 0 gives Closed, 1 gives Open')
}

fn test_twice_is_too_few() {
	a := search(Scene{ wanted: asked[..2], door: after([0.1, 0.1, 0.1, 0.1])[..2] }.take(),
		answers_dbc)
	// nor is Alive, which changes with every frame, one to look for answers to
	assert a.requests == 0 && a.found.len == 0
	assert a.lines('', false)[0].contains('not looked for')
}

fn test_a_signal_that_moves_by_itself_is_no_answer() {
	// it changes after the requests, and as often with none before it
	mut door := after([0.1, 0.1, 0.1, 0.1])
	door << [Change{8.0, 0}, Change{9.0, 1}, Change{15.0, 1}, Change{17.0, 0}, Change{25.0, 0},
		Change{27.0, 1}]
	door.sort(a.at_s < b.at_s)
	a := search(Scene{ wanted: asked, door: door }.take(), answers_dbc)
	assert a.requests == 1 && a.found.len == 0
	assert a.lines('', false) == ['answers to the ECU under test: none found']
}

fn test_the_answer_has_to_follow_the_value() {
	wanted := [Change{4, 1}, Change{8, 0}, Change{12, 1}, Change{16, 0}, Change{20, 1}, Change{24, 0}]
	vals := [u8(1), 2, 3, 1, 2, 3]
	mut door := []Change{}
	for i, c in wanted {
		door << Change{c.at_s + 0.1, vals[i]}
	}
	assert search(Scene{ wanted: wanted, door: door }.take(), answers_dbc).found.len == 0
}

fn test_messages_on_no_cycle_answer_each_other() {
	asks := [4.0, 11.0, 19.0, 34.0]
	a := search(Scene{ asks: asks, replies: asks.map(it + 0.03) }.take(), answers_dbc)
	// the signal of each, which changes from frame to frame, and the messages themselves
	texts := a.found.map(it.pair_text())
	assert 'sent -> sent' in texts || 'AskFor -> sent' in texts, texts.str()
	assert a.found.all(it.request == 'Ask' && it.answer == 'Reply' && it.low_ms > 29
		&& it.high_ms < 31), a.found.str()
	// the message is left out where its signal says as much
	for f in a.found {
		assert f.request_signal != '' || !a.found.any(it.request_signal != ''
			&& it.answer_signal == f.answer_signal)
	}
}

fn test_an_earlier_change_of_another_node_puts_it_in_doubt() {
	mut pressed := []Change{}
	for c in asked {
		pressed << Change{c.at_s - 0.2, c.v}
	}
	a := search(Scene{ wanted: asked, door: after([0.1, 0.1, 0.1, 0.1]), pressed: pressed }.take(),
		answers_dbc)
	door := a.found.filter(it.answer_signal == 'Door')
	assert door.len == 1 && door[0].doubt == 'Switch.Pressed changes before both', a.found.str()
	short := a.lines('', false)
	assert short.last() == '  in doubt, something else may cause both: 1 (--detail lists them)'
	assert a.lines('', true).last().ends_with('(Switch.Pressed changes before both)')
}

fn test_a_slow_message_puts_it_in_doubt_too() {
	// Switch comes once a second, its frames 0.2 s before the requests
	wanted := [Change{5.2, 1}, Change{12.2, 0}, Change{21.2, 1}]
	mut door := []Change{}
	mut pressed := []Change{}
	for c in wanted {
		door << Change{c.at_s + 0.1, c.v}
		pressed << Change{c.at_s - 0.2, c.v}
	}
	a := search(Scene{ wanted: wanted, door: door, pressed: pressed, switch_s: 1 }.take(),
		answers_dbc)
	got := a.found.filter(it.answer_signal == 'Door')
	assert got.len == 1 && got[0].doubt == 'Switch.Pressed changes before both', a.found.str()
}

fn test_two_answers_to_quick_requests_do_not_doubt_each_other() {
	mut wanted := []Change{}
	mut both := []Change{}
	for start in [5.0, 25.0] {
		for i in 0 .. 6 {
			wanted << Change{start + i * 0.4, u8((i + 1) & 1)}
			both << Change{start + i * 0.4 + 0.1, u8((i + 1) & 1)}
		}
	}
	a := search(Scene{ wanted: wanted, door: both, copy: both }.take(), answers_dbc)
	assert a.found.len == 2 && a.found.all(it.doubt == '' && it.times == 12), a.found.str()
}

fn test_requests_at_even_intervals_are_no_cycle() {
	asks := [2.0, 9, 16.5, 23.5, 31, 38]
	a := search(Scene{ asks: asks, replies: asks.map(it + 0.06) }.take(), answers_dbc)
	assert a.found.any(it.answer == 'Reply' && it.times >= 5), a.found.str()
	assert on_a_cycle(Timing{ gaps: 40, period_ms: 100, on_ms: 4000, low_ms: 100, high_ms: 100 }, 4)
	assert !on_a_cycle(Timing{ gaps: 5, period_ms: 7000, on_ms: 35000, low_ms: 7000, high_ms: 7000 },
		40)
}

fn test_moments_where_much_changes_put_it_in_doubt() {
	for cycle_s in [0.05, 1.0] {
		much_changes_at(cycle_s)
	}
}

fn much_changes_at(cycle_s f64) {
	mut dbc := answers_dbc
	mut t := Scene{
		wanted: asked
		door:   after([0.1, 0.1, 0.1, 0.1])
	}.take()
	for n in 0 .. 6 {
		dbc = dbc.replace('BA_DEF_ BO_', 'BO_ ${600 + n} Slow${n}: 1 Other\n SG_ Slow${n}Value : 0|2@1+ (1,0) [0|3] "" SUT\n\nBA_DEF_ BO_')
		for i in 0 .. int(40 / cycle_s) {
			x := f64(i) * cycle_s + 0.054
			t.frame('can0', x, u32(600 + n), [at(after([0.05, 0.05, 0.05, 0.05]), x)])
		}
	}
	a := search(t, dbc)
	assert a.found.len >= 1 && a.found.all(it.doubt == much_changes), a.found.str()
	assert a.found.any(it.answer_signal == 'Door')
}

fn test_a_protected_messages_counter_and_the_multiplexor_are_not_followed() {
	mut msg := candb.Message{
		name:    'Guarded'
		dlc:     4
		signals: ['Value', 'Crc', 'Counter', 'Page'].map(candb.Signal{ name: it, length: 8 })
	}
	msg.signals[3].is_multiplexor = true
	msg.e2e << candb.E2eDecl{
		counter: 'Counter'
		crc:     'Crc'
	}
	assert answerable(msg) == [true, false, false, false]
}

fn test_a_signal_that_never_rests_is_let_go() {
	mut many := Moves{}
	for i in 0 .. values_cap + 2 {
		many.value(f64(i), u64(i))
	}
	assert many.over && many.at.len == 0
	mut often := Moves{}
	for i in 0 .. moves_cap + 3 {
		often.value(f64(i), u64(i & 1))
	}
	assert often.over && often.at.len == 0
	mut one := Moves{}
	one.value(1, 5)
	one.value(2, 5)
	assert one.at.len == 0
	one.value(3, 6)
	assert one.at == [3.0] && one.to == [u64(6)]
}

fn test_the_arithmetic() {
	assert needed(3) == 3 && needed(4) == 4 && needed(5) == 4 && needed(10) == 8
	assert covered([1.0, 1.2, 9.0], 0.5, 0, 10) > 0.1199
	assert covered([1.0, 1.2, 9.0], 0.5, 0, 10) < 0.1201
	assert covered([0.1], 0.5, 0, 10) < 0.0101
	p := at_random(3, 3, 0.1)
	assert p > 0.00099 && p < 0.00101
	q := at_random(4, 0, 0.3)
	assert q > 0.9999 && q < 1.0001
	s := Search{
		start: 10
		end:   20
	}
	m := s.moved(Series{ at: [11.0, 15, 19], to: [u64(1), 2, 3] }, 4)
	assert m.at == [13.0, 15, 19] && m.to == [u64(3), 1, 2]
}

fn test_an_answer_past_the_recordings_end_is_not_missed() {
	s := Search{
		start: 0
		end:   10
	}
	got := s.answered(Series{ at: [1.0, 5, 9.8] }, Series{ at: [1.1, 5.7], window: 0.5 })
	assert got == [0, -1, -2]
}

fn test_a_request_the_next_one_ended_is_missed_near_the_end_too() {
	req := Series{
		at: [1.0, 5, 9, 9.7, 9.8]
		to: []u64{len: 5}
	}
	ans := Series{
		at:     [1.1, 5.1, 9.1]
		to:     []u64{len: 3}
		window: 0.5
	}
	s := Search{
		end: 10
	}
	assert s.answered(req, ans) == [0, 1, 2, -1, -2]
}

fn test_a_meter_not_asked_does_not_search() {
	db := candb.parse_dbc(answers_dbc) or { panic(err) }
	a := new_meter(db, ['SUT']).done('can0', '', 'x.dbc').answers
	assert !a.searched && a.lines('', true).len == 0
}

fn test_pairs_of_one_answer_are_shown_together() {
	mut a := []Answer{}
	for n in ['A', 'B', 'C', 'D', 'E'] {
		a << Answer{
			request:        'Command'
			request_signal: 'Wanted'
			answer:         'State'
			answer_signal:  n
			times:          3
			of:             3
		}
	}
	all := Answers{
		searched: true
		requests: 1
		found:    a
	}
	short := all.lines('', false)
	assert short.len == 6 && short.last() == '    and 2 more (--detail lists them)'
	assert all.lines('', true).len == 7
	assert Answers{ searched: true }.lines('', false)[0].contains('not looked for')
}

fn test_a_recordings_report_lists_them() {
	path := os.join_path(os.vtmp_dir(), 'answers_${os.getpid()}.log')
	defer {
		os.rm(path) or {}
	}
	log := Scene{
		wanted: asked
		door:   after([0.1, 0.2, 0.15, 0.1])
	}.take().log()
	mut text := []string{}
	for i in 0 .. log.len() {
		text << canlog.format_line(log.at(i))
	}
	os.write_file(path, text.join_lines()) or { panic(err) }
	o := Options{
		under_test: ['SUT']
		sources:    [
			Source{
				name: 'x.dbc'
				db:   candb.parse_dbc(answers_dbc) or { panic(err) }
			},
		]
	}
	assert !cover_file(path, o)!.lines(true).any(it.contains('answers to'))
	asked_for := cover_file(path, Options{ ...o, answers: true })!.lines(false)
	assert '  answers to the ECU under test: 1 pair found, of which about 0 by coincidence' in asked_for
}

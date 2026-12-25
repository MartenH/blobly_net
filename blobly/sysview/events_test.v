module sysview

import encoding.binary
import math
import os
import blobly.someip

// A SOME/IP segment with blobly_emb's example events (examples/host_someip, whose generated
// trace-manifest.csv `ethlayout` rows are the golden layouts below, and system_full's
// PowerStatusEvent), three members, one of them a plain IP host.
const events_toml = '
[bus.compute]
interface = "can0"

[bus.tel]
kind    = "someip"
service = 0x0100
version = 1

[[signal]]
name = "BenchLoad"
fields = { load = "u8" }
producer = "telem"
[[signal]]
name = "BenchTicks"
fields = { wraps = "u16", ticks = "u32" }
producer = "telem"
[[signal]]
name = "MixedVal"
fields = { setpoint = "u16" }
producer = "telem"
[[signal]]
name = "PowerStatus"
fields = { compute = "u32", demand = "u8", edge = "u32", keep = "bool", mode = "i8", reasons = "u8", wake = "i16" }
producer = "sysnode"
[[signal]]
name = "Analog"
fields = { volts = "f32", precise = "f64", big = "u64", down = "i64" }
producer = "sysnode"
[[signal]]
name = "Later"
fields = { samples = "u8[200]", n = "u8" }
producer = "sysnode"
[[signal]]
name = "WaveOut"
fields = { samples = "[349]f32", active = "[4]bool" }
producer = "telem"
[[signal]]
name = "Scope"
fields = { samples = "[9]i16", channel = "u8" }
producer = "telem"

[[frame]]
name = "BenchTelem"
bus = "tel"
id = 0x8001
signals = ["BenchLoad", "BenchTicks"]
tx = { cycle_ms = 300 }
e2e = { data_id = 0x21, counter_pos = 7, crc_pos = 8, timeout_ms = 1000 }
[[frame]]
name = "BenchMixed"
bus = "tel"
id = 0x8003
signals = ["MixedVal"]
[[frame]]
name = "PowerStatusEvent"
bus = "tel"
id = 0x8021
signals = ["PowerStatus"]
tx = { mode = "mixed", cycle_ms = 1000, min_delay_ms = 100 }
[[frame]]
name = "AnalogEvent"
bus = "tel"
id = 0x8022
signals = ["Analog"]
tx = { mode = "event", min_delay_ms = 30 }
[[frame]]
name = "LaterEvent"
bus = "tel"
id = 0x8023
signals = ["Later"]
[[frame]]
name = "BenchWaveOut"
bus = "tel"
id = 0x8005
signals = ["WaveOut"]
tx = { mode = "event", min_delay_ms = 30 }
[[frame]]
name = "ScopeEvent"
bus = "tel"
id = 0x8024
signals = ["Scope", "MixedVal"]

[[node]]
name = "sysnode"
buses = ["compute", "tel"]
endpoint = { address = "192.168.77.50", port = 30490 }
ecu = "sysnode.toml"
[[node]]
name = "telem"
buses = ["tel"]
endpoint = { address = "192.168.77.51", port = 30490 }
ecu = "telem.toml"
[[node]]
name = "tester"
buses = ["compute", "tel"]
endpoint = { address = "192.168.77.190", port = 30491 }
ecu = "tester.toml"
[[node]]
name = "tcu"
buses = ["tel"]
endpoint = { address = "192.168.77.60", someip = false }
'

fn events_system(text string) System {
	dir := os.join_path(os.temp_dir(), 'sysview_events_${os.getpid()}')
	os.rmdir_all(dir) or {}
	os.mkdir_all(dir) or { panic(err) }
	defer {
		os.rmdir_all(dir) or {}
	}
	os.write_file(os.join_path(dir, 'system.toml'), text) or { panic(err) }
	for name, reads in {
		'sysnode': '[]'
		'telem':   '["PowerStatus"]'
		'tester':  '["PowerStatus", "BenchLoad", "MixedVal"]'
	} {
		os.write_file(os.join_path(dir, '${name}.toml'), '
[[fb]]
name = "Fb"
  [[fb.handler]]
  name = "tick"
  reads = ${reads}
') or {
			panic(err)
		}
	}
	return load(os.join_path(dir, 'system.toml')) or { panic(err) }
}

fn event(sys &System, name string) SysEvent {
	for e in sys.events {
		if e.name == name {
			return e
		}
	}
	panic('no event ${name}: ${sys.errs}')
}

fn layout(e SysEvent) []string {
	return e.fields.map('${it.signal},${it.name},${it.offset},${it.width},${it.typ}')
}

fn header(e SysEvent, n int) someip.Header {
	return someip.Header{
		service:           e.service
		method:            e.id
		length:            u32(8 + n)
		protocol_version:  someip.protocol_version
		interface_version: e.version
		msg_type:          someip.mt_notification
	}
}

fn test_the_layout_is_the_one_blobly_emb_generates() {
	sys := events_system(events_toml)
	t := event(sys, 'BenchTelem')
	assert layout(t) == ['BenchLoad,load,0,1,u8', 'BenchTicks,ticks,1,4,u32', 'BenchTicks,wraps,5,2,u16']
	assert t.len == 9 && t.problem == ''
	e2e := t.e2e or { panic('no trailer') }
	assert e2e.data_id == 0x21 && e2e.counter_pos == 7 && e2e.crc_pos == 8 && e2e.timeout_ms == 1000
	m := event(sys, 'BenchMixed')
	assert layout(m) == ['MixedVal,setpoint,0,2,u16'] && m.len == 2 && m.e2e == none
	p := event(sys, 'PowerStatusEvent')
	assert p.fields.map('${it.name}@${it.offset}') == ['compute@0', 'demand@4', 'edge@5', 'keep@9', 'mode@10',
		'reasons@11', 'wake@12']
	assert p.len == 14
}

fn test_an_array_lies_where_blobly_emb_puts_it() {
	sys := events_system(events_toml)
	w := event(sys, 'BenchWaveOut')
	assert w.problem == '' && w.len == 1400
	assert layout(w) == ['WaveOut,active,0,4,[4]bool', 'WaveOut,samples,4,1396,[349]f32']
	s := event(sys, 'ScopeEvent')
	assert layout(s) == ['Scope,channel,0,1,u8', 'Scope,samples,1,18,[9]i16', 'MixedVal,setpoint,19,2,u16']
}

fn test_an_array_reads_as_its_elements() {
	sys := events_system(events_toml)
	s := event(sys, 'ScopeEvent')
	mut b := [u8(3)]
	for i in 0 .. 9 {
		v := u16(i16(-1000 * i)) // little-endian, one after another
		b << [u8(v), u8(v >> 8)]
	}
	b << [u8(0x39), 0x05]
	assert value_line(s.decode(b)) == 'Scope: channel 3, samples [0, -1000, -2000, -3000, -4000, -5000, -6000, -7000, … 9 in all] · MixedVal: setpoint 1337'
	all := s.lines(b, 0, s.line_count())
	assert all.map('${it.signal}.${it.field}=${it.text}') == ['Scope.channel=3',
		'Scope.samples[0..7]=0, -1000, -2000, -3000, -4000, -5000, -6000, -7000',
		'Scope.samples[8]=-8000', 'MixedVal.setpoint=1337']
	// any part of the list is that part
	for from in 0 .. all.len + 1 {
		for to in from .. all.len + 1 {
			assert s.lines(b, from, to) == all[from..to], '${from}..${to}'
		}
	}
	assert s.lines(b, 2, 99) == all[2..]
	assert s.lines(b[1..], 0, 4) == [] && s.decode(b[1..]) == []
}

fn test_the_largest_event_reads_whole() {
	sys := events_system(events_toml)
	w := event(sys, 'BenchWaveOut')
	mut b := [u8(1), 0, 7, 1]
	for i in 0 .. 349 {
		mut e := []u8{len: 4}
		binary.little_endian_put_u32(mut e, math.f32_bits(f32(i) + 0.5))
		b << e
	}
	assert w.line_count() == 45
	all := w.lines(b, 0, 45)
	assert all.len == 45
	assert all[0].field == 'active' && all[0].text == 'true, false, true (0x07), true'
	assert all[1].field == 'samples[0..7]' && all[1].text.starts_with('0.5, 1.5, 2.5')
	assert all[44].field == 'samples[344..348]' && all[44].text == '344.5, 345.5, 346.5, 347.5, 348.5'
	d := w.decode(b)
	assert d[0].text == '[true, false, true (0x07), true]' && d[1].text.ends_with(', 7.5, … 349 in all]')
}

fn test_an_array_type_is_a_count_and_a_scalar() {
	for good, n in {
		'[1]u8':    1
		'[50]f32':  50
		'[1392]u8': 1392
		'[174]f64': 174
	} {
		elem, count := array_type(good)
		assert count == n && elem == good.all_after(']'), good
	}
	for bad in ['[0]u8', '[05]u8', '[]u8', '[-3]u8', '[+3]u8', '[x]u8', '[12345]u8', '[2][3]u8',
		'[2]string', '[2]RxStatus', '[2]', '[2', 'u8[2]', 'string', '[ 2]u8'] {
		sys := events_system(events_toml.replace_once('"[349]f32"', '"${bad}"'))
		e := event(sys, 'BenchWaveOut')
		assert e.problem == 'WaveOut.samples is of type "${bad}", which this version does not read'
		assert e.fields == []
	}
}

fn test_an_event_is_named_by_its_bus_and_sent_as_declared() {
	sys := events_system(events_toml)
	t := event(sys, 'BenchTelem')
	assert t.message_id() == 0x01008001 && t.version == 1
	assert t.mode == 'cyclic' && t.cycle_ms == 300 && t.min_delay_ms == 0
	m := event(sys, 'BenchMixed')
	assert m.mode == 'cyclic' && m.cycle_ms == 100 // blobly_emb's default
	p := event(sys, 'PowerStatusEvent')
	assert p.mode == 'mixed' && p.cycle_ms == 1000 && p.min_delay_ms == 100
	a := event(sys, 'AnalogEvent')
	assert a.mode == 'event' && a.cycle_ms == 0 && a.min_delay_ms == 30
}

fn test_the_sender_produces_it_and_the_receivers_read_it() {
	sys := events_system(events_toml)
	t := event(sys, 'BenchTelem')
	assert t.sender == 'telem' && t.receivers == ['tester']
	p := event(sys, 'PowerStatusEvent')
	assert p.sender == 'sysnode' && p.receivers == ['telem', 'tester']
	// read by nobody, on a segment of more than two
	a := event(sys, 'AnalogEvent')
	assert a.sender == 'sysnode' && a.receivers == []
}

fn test_on_a_segment_of_two_the_other_one_receives() {
	sys := events_system('
[bus.tel]
kind = "someip"
service = 1
[[signal]]
name = "S"
fields = { v = "u8" }
producer = "a"
[[frame]]
name = "E"
bus = "tel"
id = 0x8001
signals = ["S"]
[[node]]
name = "a"
buses = ["tel"]
[[node]]
name = "b"
buses = ["tel"]
[[node]]
name = "host"
buses = ["tel"]
endpoint = { address = "10.0.0.9", someip = false }
')
	e := event(sys, 'E')
	assert e.sender == 'a' && e.receivers == ['b']
}

fn test_a_payload_reads_as_its_fields() {
	sys := events_system(events_toml)
	t := event(sys, 'BenchTelem')
	v := t.decode([u8(42), 0x78, 0x56, 0x34, 0x12, 0x02, 0x01, 0x03, 0xAA])
	assert v.map('${it.signal}.${it.field}=${it.text}') == ['BenchLoad.load=42', 'BenchTicks.ticks=305419896',
		'BenchTicks.wraps=258']
	assert value_line(v) == 'BenchLoad: load 42 · BenchTicks: ticks 305419896, wraps 258'
	p := event(sys, 'PowerStatusEvent')
	w := p.decode([u8(1), 0, 0, 0, 2, 3, 0, 0, 0, 1, 0xFE, 5, 0xFF, 0xFF])
	assert w.map(it.text) == ['1', '2', '3', 'true', '-2', '5', '-1']
	assert value_line(w) == 'compute 1, demand 2, edge 3, keep true, mode -2, reasons 5, wake -1'
	assert value_line([]) == ''
	assert p.decode([u8(0), 0, 0, 0, 0, 0, 0, 0, 0, 7, 0, 0, 0, 0])[3].text == 'true (0x07)'
	// of another length: nothing, rather than the fields that fit
	assert p.decode([]u8{len: 13}) == [] && p.decode([]u8{len: 15}) == []
}

fn test_wide_and_float_fields() {
	sys := events_system(events_toml)
	a := event(sys, 'AnalogEvent')
	assert a.fields.map(it.name) == ['big', 'down', 'precise', 'volts'] && a.len == 28
	mut b := []u8{len: 28, init: 0xFF}
	// 1.5 as f64 and 0.1 as f32, little-endian
	for i, x in [u8(0), 0, 0, 0, 0, 0, 0xF8, 0x3F, 0xCD, 0xCC, 0xCC, 0x3D] {
		b[16 + i] = x
	}
	v := a.decode(b)
	assert v[0].text == '18446744073709551615' && v[1].text == '-1'
	assert v[2].text == '1.5'
	assert v[3].text == '0.1'
}

fn test_a_message_is_the_event_only_where_the_receiver_would_take_it() {
	sys := events_system(events_toml)
	e := event(sys, 'BenchMixed')
	h := header(e, 2)
	assert e.refusal(h, 2) == ''
	assert e.refusal(h, 3) == '3 payload bytes, where system.toml gives 2'
	assert e.refusal(someip.Header{ ...h, interface_version: 2 }, 2).contains('interface version 2')
	assert e.refusal(someip.Header{ ...h, msg_type: someip.mt_request }, 2).contains('not a notification')
	assert e.refusal(someip.Header{ ...h, session: 1 }, 2).contains('request id')
	assert e.refusal(someip.Header{ ...h, return_code: 1 }, 2).contains('return code')
	assert e.refusal(someip.Header{ ...h, protocol_version: 9 }, 2).contains('protocol version 9')
	assert e.refusal(someip.Header{ ...h, method: 0x8001 }, 2).contains('0x01008001')
}

fn test_a_field_it_cannot_place_leaves_the_event_undecoded_and_said() {
	sys := events_system(events_toml)
	e := event(sys, 'LaterEvent')
	assert e.problem == 'Later.samples is of type "u8[200]", which this version does not read'
	assert e.fields == [] && e.refusal(header(e, 201), 201) == e.problem
	assert e.sender == 'sysnode' // who sends it is still known
	assert sys.errs.any(it.contains('LaterEvent') && it.contains('not decoded')), '${sys.errs}'
	assert sys.errs.filter(it.contains('Later')).len == 1, '${sys.errs}'
}

fn test_what_a_frame_gets_wrong_is_said() {
	for c in [
		['bus = "tel"\nid = 0x8003', 'bus = "nope"\nid = 0x8003', 'frame BenchMixed: its bus "nope" is not declared'],
		['bus = "tel"\nid = 0x8003', 'bus = "compute"\nid = 0x8003', 'is not a SOME/IP segment'],
		['id = 0x8003', 'id = 0x0103', 'is not a SOME/IP event id'],
		['id = 0x8003', '', 'is not a SOME/IP event id'],
		['id = 0x8003', 'id = 0x8001', 'events BenchTelem and BenchMixed are both 0x01008001'],
		['signals = ["MixedVal"]', 'signals = ["Nobody"]', 'its signal Nobody is not declared'],
		['signals = ["MixedVal"]', '', 'it lists no signals'],
		['service = 0x0100', '', 'states no `service`'],
		['data_id = 0x21, ', '', 'gives no Data ID'],
		['crc_pos = 8', 'crc_pos = 6', 'crc_pos is 6'],
	] {
		assert events_toml.contains(c[0]), c[0]
		sys := events_system(events_toml.replace_once(c[0], c[1]))
		assert sys.errs.any(it.contains(c[2])), '${c[1]}: ${sys.errs}'
	}
}

fn test_the_table_finds_an_event_by_its_message_id() {
	sys := events_system(events_toml)
	t := sys.event_table()
	assert (t.find(0x01008021) or { panic('none') }).name == 'PowerStatusEvent'
	assert t.find(0x02008021) == none && t.find(0x01000103) == none
	// two events of one id: neither, since nothing in a message says which it is
	twice := events_system(events_toml.replace_once('id = 0x8003', 'id = 0x8001')).event_table()
	assert twice.find(0x01008001) == none && twice.find(0x01008021) != none
	assert System{}.event_table().find(0x01008001) == none
}

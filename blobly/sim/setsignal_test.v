module sim

import blobly.candb
import blobly.nm
import blobly.project
import blobly.transport
import blobly.uds

fn sig8(name string, bit int, length int) candb.Signal {
	return candb.Signal{
		name:       name
		start_bit:  bit
		length:     length
		byte_order: .little_endian
		factor:     1
	}
}

fn set_msg() candb.Message {
	return candb.Message{
		name:    'Protected'
		id:      0x123
		dlc:     8
		sender:  'ECU'
		signals: [sig8('AliveCounter', 0, 4), candb.Signal{
			...sig8('Speed', 8, 16)
			maximum: 250
		}, sig8('CRC', 56, 8)]
	}
}

const set_e2e = E2e{
	counter: 'AliveCounter'
	crc:     'CRC'
	profile: 'crc8_j1850'
}

fn set_engine() Engine {
	return Engine{
		ecus: [SimEcu{
			name:     'ECU'
			messages: [SimMessage{
				msg:       set_msg()
				period_ms: 10
				e2e:       [set_e2e]
			}]
		}]
	}
}

fn set_target() FaultTarget {
	plain := candb.Message{
		name:    'Plain'
		id:      0x124
		dlc:     1
		sender:  'ECU'
		signals: [sig8('Full', 0, 8), sig8('Beyond', 8, 8)]
	}
	return FaultTarget{
		channel: 'CAN1'
		iface:   'inproc:SET'
		db:      candb.Database{
			nodes:    ['ECU']
			messages: [set_msg(), plain]
		}
		nodes:   [
			project.NodeCfg{
				name:    'ECU'
				protect: [project.ProtectCfg{
					message: 'Protected'
					counter: 'AliveCounter'
					crc:     'CRC'
					profile: 'crc8_j1850'
				}]
			},
		]
	}
}

fn set_refusal(t FaultTarget, node string, msg string, signal string, value f64) string {
	t.set_signal(node, msg, signal, value) or { return err.msg() }
	return ''
}

// a value set goes out from the next frame, the rest of the message as it was, and the checksum
// and alive counter stamped over it
fn test_a_set_value_goes_out_under_the_checksum() {
	clear_all()
	t := set_target()
	mut e := set_engine()
	apply_injected('inproc:SET', mut e)
	before := e.due_frames(0)[0]
	t.set_signal('ECU', 'Protected', 'Speed', 1234) or { panic(err) }
	apply_injected('inproc:SET', mut e)
	after := e.due_frames(10)[0]
	m := set_msg()
	assert m.signals[1].physical(after.data) == 1234
	assert m.signals[1].physical(before.data) == 0
	assert m.signals[0].raw_value(after.data) == 1, 'the alive counter goes on'
	mut want := after.data.clone()
	set_e2e.apply(m, mut want, 1)
	assert after.data == want, 'the checksum covers the value set'
	t.clear_signal('ECU', 'Protected', 'Speed') or { panic(err) }
	apply_injected('inproc:SET', mut e)
	assert m.signals[1].physical(e.due_frames(20)[0].data) == 0, 'back to the project source'
	assert signal_values('inproc:SET', 'ECU', 'Protected').len == 0
}

// a second set replaces the first; a clear of the message lets go of all of it; a start
// (clear_all) lets go of every value, and clear_faults of none
fn test_set_values_are_kept_replaced_and_cleared() {
	clear_all()
	t := set_target()
	t.set_signal('ECU', 'Protected', 'Speed', 1) or { panic(err) }
	t.set_signal('ECU', 'Protected', 'Speed', 2) or { panic(err) }
	t.set_signal('ECU', 'Plain', 'Full', 3) or { panic(err) }
	assert signal_values('inproc:SET', 'ECU', 'Protected') == [SetValue{ signal: 'Speed', value: 2 }]
	t.clear_signal('ECU', 'Protected', '') or { panic(err) }
	assert signal_values('inproc:SET', 'ECU', 'Protected').len == 0
	clear_faults()
	assert signal_values('inproc:SET', 'ECU', 'Plain').len == 1
	other := FaultTarget{
		...t
		iface: 'inproc:OTHER'
	}
	assert signal_values(other.iface, 'ECU', 'Plain').len == 0, 'keyed by channel'
	clear_all()
	assert signal_values('inproc:SET', 'ECU', 'Plain').len == 0
}

// a set replaces the table's array, never the one an engine was stamped with, which the
// simulation reads without the table's lock until its next pass
fn test_a_set_leaves_a_stamped_engine_as_it_was() {
	clear_all()
	t := set_target()
	mut e := set_engine()
	t.set_signal('ECU', 'Protected', 'Speed', 9) or { panic(err) }
	apply_injected('inproc:SET', mut e)
	t.set_signal('ECU', 'Protected', 'Speed', 4) or { panic(err) }
	mut held := []SetValue{}
	for m in e.ecus[0].messages {
		if m.msg.name == 'Protected' {
			held = m.set.clone()
		}
	}
	assert held == [SetValue{ signal: 'Speed', value: 9 }]
	assert signal_values('inproc:SET', 'ECU', 'Protected') == [SetValue{ signal: 'Speed', value: 4 }]
	clear_all()
}

// a value that could not reach the wire is refused, and nothing is stored
fn test_a_set_that_cannot_take_effect_is_refused() {
	clear_all()
	t := set_target()
	assert set_refusal(t, 'Other', 'Protected', 'Speed', 1) == '"Other" is not simulated on CAN1'
	assert set_refusal(t, 'ECU', 'Missing', 'Speed', 1) == '"ECU" does not send "Missing" on CAN1'
	assert set_refusal(t, 'ECU', 'Protected', 'Nope', 1) == '"Protected" has no signal "Nope"'
	assert set_refusal(t, 'ECU', 'Protected', 'CRC', 1) == '"CRC" on "Protected" is stamped by its E2E protection, which overwrites a value set on it'
	assert set_refusal(t, 'ECU', 'Protected', 'AliveCounter', 1) == '"AliveCounter" on "Protected" is stamped by its E2E protection, which overwrites a value set on it'
	assert set_refusal(t, 'ECU', 'Plain', 'Beyond', 1) == '"Beyond" lies past the 1-byte payload of Plain, so nothing writes it — a value set on it would change nothing'
	assert set_refusal(t, 'ECU', 'Plain', 'Full', 256) == 'Full on "Plain": 256.0 is past what the 8-bit unsigned "Full" holds (0.0 .. 255.0)'
	assert set_refusal(t, 'ECU', 'Plain', 'Full', -1) != ''
	assert set_refusal(t, 'ECU', 'Plain', 'Full', math_nan()) != ''
	eth := FaultTarget{
		...t
		not_can: 'DoIP'
	}
	assert set_refusal(eth, 'ECU', 'Plain', 'Full', 1) == '"CAN1" is a DoIP channel — nothing simulates on it'
	mut cleared := ''
	t.clear_signal('ECU', 'Plain', 'Nope') or { cleared = err.msg() }
	assert cleared == '"Plain" has no signal "Nope"'
	assert signal_values('inproc:SET', 'ECU', 'Protected').len == 0
	assert signal_values('inproc:SET', 'ECU', 'Plain').len == 0
	// past the declared [min|max] is not refused: a tester sends one on purpose
	assert set_refusal(t, 'ECU', 'Protected', 'Speed', 60000) == ''
	clear_all()
}

fn math_nan() f64 {
	z := 0.0
	return z / z
}

// the width bounds a signed and a scaled signal by their physical ends
fn test_encodable_refusal_reads_the_width() {
	s := candb.Signal{
		name:      'T'
		length:    8
		is_signed: true
		factor:    0.5
		offset:    10
	}
	assert encodable_refusal(s, 10 + 127 * 0.5) == none
	assert encodable_refusal(s, 10 - 128 * 0.5) == none
	assert encodable_refusal(s, 10 + 128 * 0.5) != none
	assert encodable_refusal(s, 10 - 129 * 0.5) != none
}

// a multiplexed signal is written only where the frame carries it, the switch set first
fn test_a_set_multiplexed_signal_follows_its_switch() {
	m := candb.Message{
		name:    'Mux'
		id:      0x200
		dlc:     2
		signals: [
			candb.Signal{
				name:              'Page1'
				start_bit:         8
				length:            8
				byte_order:        .little_endian
				factor:            1
				is_multiplexed:    true
				multiplexor_value: 1
			},
			candb.Signal{
				name:           'Mode'
				start_bit:      0
				length:         8
				byte_order:     .little_endian
				factor:         1
				is_multiplexor: true
			},
		]
	}
	mut data := m.template()
	apply_set(m, [SetValue{ signal: 'Page1', value: 7 }], mut data)
	assert data == [u8(0), 0], 'page 1 is not selected'
	apply_set(m, [SetValue{ signal: 'Page1', value: 7 }, SetValue{ signal: 'Mode', value: 1 }], mut data)
	assert data == [u8(1), 7]
}

// a message with a switch and two pages sharing byte 1
fn two_page_message() candb.Message {
	return candb.Message{
		name:    'Mux'
		id:      0x200
		dlc:     2
		signals: [
			candb.Signal{
				name:              'Page1'
				start_bit:         8
				length:            8
				byte_order:        .little_endian
				factor:            1
				is_multiplexed:    true
				multiplexor_value: 1
			},
			candb.Signal{
				name:              'Page2'
				start_bit:         8
				length:            8
				byte_order:        .little_endian
				factor:            1
				is_multiplexed:    true
				multiplexor_value: 2
			},
			candb.Signal{
				name:           'Mode'
				start_bit:      0
				length:         8
				byte_order:     .little_endian
				factor:         1
				is_multiplexor: true
			},
		]
	}
}

// a generator on a page the switch does not select writes nothing, whichever is listed last
fn test_an_off_page_generator_writes_nothing() {
	for mode in [1, 2] {
		for order in [['Page1', 'Page2'], ['Page2', 'Page1']] {
			mut gens := [SimSignal{'Mode', gen_const(mode)}]
			for name in order {
				gens << SimSignal{name, gen_const(if name == 'Page1' { 11 } else { 22 })}
			}
			mut m := SimMessage{
				msg:     two_page_message()
				signals: gens
			}
			want := if mode == 1 { u8(11) } else { u8(22) }
			assert m.build(0).data == [u8(mode), want], 'mode ${mode}, ${order}'
		}
	}
}

// a switch a script sets picks the page the generators write, whichever page is listed last
fn test_a_set_switch_picks_the_generated_page() {
	for order in [['Page1', 'Page2'], ['Page2', 'Page1']] {
		mut gens := [SimSignal{'Mode', gen_const(1)}]
		for name in order {
			gens << SimSignal{name, gen_const(if name == 'Page1' { 11 } else { 22 })}
		}
		mut m := SimMessage{
			msg:     two_page_message()
			signals: gens
			set:     [SetValue{ signal: 'Mode', value: 2 }]
		}
		assert m.build(0).data == [u8(2), 22], '${order}'
		m.set = [SetValue{ signal: 'Mode', value: 2 }, SetValue{ signal: 'Page2', value: 33 }]
		assert m.build(0).data == [u8(2), 33], '${order}'
	}
}

// a simulated node and a `senders:` generator encode one message alike: an off page and a plain
// signal the payload does not hold whole write nothing
fn test_a_node_and_a_sender_encode_alike() {
	db := candb.parse_dbc('BO_ 512 Mux: 2 T
 SG_ Mode M : 0|8@1+ (1,0) [0|255] "" Vector__XXX
 SG_ Page1 m1 : 8|8@1+ (1,0) [0|255] "" Vector__XXX
 SG_ Page2 m2 : 8|8@1+ (1,0) [0|255] "" Vector__XXX
BO_ 513 Short: 2 T
 SG_ A : 0|8@1+ (1,0) [0|255] "" Vector__XXX
 SG_ Past : 8|16@1+ (1,0) [0|65535] "" Vector__XXX
') or { panic(err) }
	cases := {
		'Mux':   {
			'Mode':  1.0
			'Page2': 22.0
			'Page1': 11.0
		}
		'Short': {
			'A':    7.0
			'Past': 0x1234
		}
	}
	for name, vals in cases {
		mut sigs := []project.SenderSig{}
		mut gens := []SimSignal{}
		for sig, v in vals {
			sigs << project.SenderSig{
				name:  sig
				value: v
			}
			gens << SimSignal{sig, gen_const(v)}
		}
		sent := sender_message_frame(project.Sender{ message: name, signals: sigs }, [db], 0,
			0.0) or { panic(err) }
		mut m := SimMessage{
			msg:     db.messages.filter(it.name == name)[0]
			signals: gens
		}
		assert m.build(0).data == sent.data, name
		assert sent.data == [u8(if name == 'Mux' { 1 } else { 7 }), if name == 'Mux' { 11 } else { 0 }], name
	}
}

// a response rule's message carries the value set as a cyclic one does
fn test_a_response_carries_a_set_value() {
	mut e := Engine{
		ecus: [
			SimEcu{
				name:     'ECU'
				messages: [SimMessage{
					msg: candb.Message{
						name:    'Resp'
						id:      0x301
						dlc:     2
						signals: [
							candb.Signal{
								name:       'B'
								start_bit:  8
								length:     8
								byte_order: .little_endian
								factor:     1
							},
						]
					}
					set: [SetValue{ signal: 'B', value: 9 }]
				}]
				rules:    [ResponseRule{
					req_id:  0x300
					resp_id: 0x301
				}]
			},
		]
	}
	out := e.on_frame(id: 0x300, data: [u8(5)])
	assert out.len == 1 && out[0].data == [u8(5), 9]
}

// a value set goes into every message of the name, so it must fit every layout of the signal
fn test_a_set_value_must_fit_every_message_of_the_name() {
	clear_all()
	wide := candb.Message{
		name:    'Dup'
		id:      0x200
		dlc:     2
		sender:  'ECU'
		signals: [sig8('Val', 0, 16)]
	}
	narrow := candb.Message{
		...wide
		id:      0x201
		dlc:     1
		signals: [sig8('Val', 0, 8)]
	}
	t := FaultTarget{
		channel: 'CAN1'
		iface:   'inproc:DUP'
		db:      candb.Database{
			nodes:    ['ECU']
			messages: [wide, narrow]
		}
		nodes:   [project.NodeCfg{
			name: 'ECU'
		}]
	}
	assert set_refusal(t, 'ECU', 'Dup', 'Val', 1000).contains('8-bit')
	assert signal_values('inproc:DUP', 'ECU', 'Dup').len == 0
	assert set_refusal(t, 'ECU', 'Dup', 'Val', 200) == ''
	clear_all()
}

// two messages of one name, only the second protected: the engine stamps that protection on
// both, so its fields are refused as on a message protected alone
fn test_a_later_protected_message_of_the_name_protects_the_name() {
	clear_all()
	plain := candb.Message{
		name:    'Status'
		id:      0x200
		dlc:     8
		sender:  'ECU'
		signals: [sig8('Counter', 0, 4), sig8('CRC', 56, 8)]
	}
	protected := candb.Message{
		...plain
		id:  0x201
		e2e: [
			candb.E2eDecl{
				counter: 'Counter'
				crc:     'CRC'
				profile: 'crc8_j1850'
			},
		]
	}
	db := candb.Database{
		nodes:    ['ECU']
		messages: [plain, protected]
	}
	cfg := project.NodeCfg{
		name: 'ECU'
	}
	assert from_project(db, cfg).messages.all(it.e2e.len == 1 && it.e2e[0].crc == 'CRC')
	t := FaultTarget{
		channel: 'CAN1'
		iface:   'inproc:SET'
		db:      db
		nodes:   [cfg]
	}
	assert set_refusal(t, 'ECU', 'Status', 'CRC', 1) == '"CRC" on "Status" is stamped by its E2E protection, which overwrites a value set on it'
	assert signal_values('inproc:SET', 'ECU', 'Status').len == 0
	clear_all()
}

// A signal a tester controls with 0x2F, from the described server to the node's frames.

const ctl_iface = 'inproc:SET' // set_target's

// a server of the node ECU that lets a tester control Speed under DID 0xF1A0, in the extended
// session
fn ctl_server() uds.Server {
	return uds.server_from(uds.ServerSpec{
		serves_reset: true
		dids:         [uds.DidSpec{
			id:     0xF1A0
			source: .live
			signal: 'Speed'
			data:   [u8(0), 0]
			fields: [uds.FieldSpec{
				width: 2
			}]
		}]
		controls:     [uds.ControlSpec{
			did:    0xF1A0
			signal: 'Speed'
			params: 0x0F
			gate:   uds.GateSpec{
				sessions: uds.in_extended
			}
			hi:     250
			dflt:   30
		}]
	})
}

// the engine of set_engine on the row 'edge', a generator giving Speed 100
fn ctl_engine() Engine {
	mut e := set_engine()
	e.row = 'edge'
	e.ecus[0].messages[0].signals = [SimSignal{
		name: 'Speed'
		gen:  gen_const(100)
	}]
	return e
}

// ctl_send is one pass of a simulation loop at `t`: the frame it sent, its values published.
fn ctl_send(mut e Engine, t f64) transport.CanFrame {
	apply_injected(ctl_iface, mut e)
	mut out := []transport.CanFrame{}
	for f in e.due_frames(t) {
		out << f
	}
	publish_live(ctl_iface, e.row, &e)
	assert out.len == 1
	return out[0]
}

fn ctl_speed(f transport.CanFrame) f64 {
	return set_msg().signals[1].physical(f.data)
}

// ctl_wire points `s` at the node ECU simulated on `rows` of ctl_iface; `own` is the server's own
// row, '' over DoIP.
fn ctl_wire(mut s uds.Server, own string, rows []string) {
	mut sims := []SimNode{}
	for r in rows {
		sims << SimNode{
			row:  FaultTarget{
				channel: r
				iface:   ctl_iface
			}
			name: 'ECU'
		}
	}
	wire_live(mut s, 'ECU', if own != '' { sim_node_key(ctl_iface, own, 'ECU') } else { '' },
		sims)
}

fn ctl_reset() {
	clear_live()
	clear_signal_values()
}

fn test_a_controlled_signal_goes_out_over_everything_and_is_given_back() {
	ctl_reset()
	defer {
		ctl_reset()
	}
	mut s := ctl_server()
	ctl_wire(mut s, 'edge', ['edge'])
	mut e := ctl_engine()
	assert ctl_speed(ctl_send(mut e, 0)) == 100
	assert s.handle([u8(0x10), 0x03])[0] == 0x50
	assert s.handle([u8(0x2F), 0xF1, 0xA0, 0x03, 0, 200]) == [u8(0x6F), 0xF1, 0xA0, 0x03, 0, 200]
	held := ctl_send(mut e, 10)
	assert ctl_speed(held) == 200
	mut want := held.data.clone()
	set_e2e.apply(set_msg(), mut want, 1)
	assert held.data == want, 'the checksum covers the value held'
	assert s.handle([u8(0x22), 0xF1, 0xA0]) == [u8(0x62), 0xF1, 0xA0, 0, 200]

	// a value a script sets waits beneath the tester's, and letting go of the script's leaves it
	set_target().set_signal('ECU', 'Protected', 'Speed', 50) or { panic(err) }
	assert ctl_speed(ctl_send(mut e, 20)) == 200
	assert s.handle([u8(0x2F), 0xF1, 0xA0, 0x00])[0] == 0x6F
	assert ctl_speed(ctl_send(mut e, 30)) == 50
	assert s.handle([u8(0x22), 0xF1, 0xA0]) == [u8(0x62), 0xF1, 0xA0, 0, 50]

	// freeze takes what the node sends now, not what the tester last held
	assert s.handle([u8(0x2F), 0xF1, 0xA0, 0x02]) == [u8(0x6F), 0xF1, 0xA0, 0x02, 0, 50]
	clear_signal_values()
	assert ctl_speed(ctl_send(mut e, 40)) == 50 // the tester's still
	assert s.handle([u8(0x2F), 0xF1, 0xA0, 0x01]) == [u8(0x6F), 0xF1, 0xA0, 0x01, 0, 30]
	assert ctl_speed(ctl_send(mut e, 50)) == 30

	// the default session gives it back: the generator's again, on the wire and in the DID
	assert s.handle([u8(0x10), 0x01])[0] == 0x50
	assert ctl_speed(ctl_send(mut e, 60)) == 100
	assert s.handle([u8(0x22), 0xF1, 0xA0]) == [u8(0x62), 0xF1, 0xA0, 0, 100]
}

// what nothing drives reads its start value again once it is given back, never the tester's
fn test_a_controlled_signal_nothing_drives_publishes_the_start_value() {
	ctl_reset()
	defer {
		ctl_reset()
	}
	mut s := ctl_server()
	ctl_wire(mut s, 'edge', ['edge'])
	mut e := ctl_engine()
	e.ecus[0].messages[0].signals = []
	assert ctl_speed(ctl_send(mut e, 0)) == 0
	s.handle([u8(0x10), 0x03])
	s.handle([u8(0x2F), 0xF1, 0xA0, 0x03, 0, 200])
	assert ctl_speed(ctl_send(mut e, 10)) == 200
	s.handle([u8(0x2F), 0xF1, 0xA0, 0x00])
	assert s.handle([u8(0x22), 0xF1, 0xA0]) == [u8(0x62), 0xF1, 0xA0, 0, 0]
	assert ctl_speed(ctl_send(mut e, 20)) == 0
}

// an ECU on two buses has one signal, whichever of its servers a tester asks: every row that sends
// it carries the value held last, one held before the first frame too, and gives it back
fn test_a_control_reaches_every_row_of_the_node() {
	ctl_reset()
	defer {
		ctl_reset()
	}
	rows := ['edge', 'edge2']
	mut can := ctl_server()
	ctl_wire(mut can, 'edge', rows)
	mut doip := ctl_server()
	ctl_wire(mut doip, '', rows)
	can.handle([u8(0x10), 0x03])
	doip.handle([u8(0x10), 0x03])
	doip.handle([u8(0x2F), 0xF1, 0xA0, 0x03, 0, 210])
	can.handle([u8(0x2F), 0xF1, 0xA0, 0x03, 0, 150])
	mut e := ctl_engine()
	mut second := ctl_engine()
	second.row = 'edge2'
	mut another := ctl_engine()
	another.ecus[0].name = 'Other'
	assert ctl_speed(ctl_send(mut e, 0)) == 150
	assert ctl_speed(ctl_send(mut second, 0)) == 150
	assert ctl_speed(ctl_send(mut another, 0)) == 100
	assert can.handle([u8(0x22), 0xF1, 0xA0]) == [u8(0x62), 0xF1, 0xA0, 0, 150]
	assert doip.handle([u8(0x22), 0xF1, 0xA0]) == [u8(0x62), 0xF1, 0xA0, 0, 150]
	assert doip.handle([u8(0x2F), 0xF1, 0xA0, 0x00])[0] == 0x6F
	assert ctl_speed(ctl_send(mut e, 10)) == 100
	assert ctl_speed(ctl_send(mut second, 10)) == 100
	assert can.handle([u8(0x22), 0xF1, 0xA0]) == [u8(0x62), 0xF1, 0xA0, 0, 100]
	// over DoIP, where no row is the server's own, a freeze keeps the value sent last, whichever
	// row's loop passed last
	second.ecus[0].messages[0].signals = [SimSignal{
		name: 'Speed'
		gen:  gen_const(120)
	}]
	assert ctl_speed(ctl_send(mut second, 20)) == 120
	assert e.due_frames(12).len == 0
	publish_live(ctl_iface, e.row, &e)
	assert doip.handle([u8(0x2F), 0xF1, 0xA0, 0x02]) == [u8(0x6F), 0xF1, 0xA0, 0x02, 0, 120]
	assert ctl_speed(ctl_send(mut e, 20)) == 120
	assert ctl_speed(ctl_send(mut second, 30)) == 120
}

// a node that sends a signal in two messages: its DID reads the one sent last
fn test_a_live_did_reads_the_message_sent_last() {
	ctl_reset()
	defer {
		ctl_reset()
	}
	mut s := ctl_server()
	ctl_wire(mut s, 'edge', ['edge'])
	mut e := ctl_engine()
	e.ecus[0].messages << SimMessage{
		...e.ecus[0].messages[0]
		msg:     candb.Message{
			...set_msg()
			name: 'Slow'
			id:   0x3F0
		}
		signals: [SimSignal{
			name: 'Speed'
			gen:  gen_const(120)
		}]
		next_ms: 5
	}
	ctl_send(mut e, 0)
	assert s.handle([u8(0x22), 0xF1, 0xA0]) == [u8(0x62), 0xF1, 0xA0, 0, 100]
	ctl_send(mut e, 5)
	assert s.handle([u8(0x22), 0xF1, 0xA0]) == [u8(0x62), 0xF1, 0xA0, 0, 120]
	ctl_send(mut e, 10)
	assert s.handle([u8(0x22), 0xF1, 0xA0]) == [u8(0x62), 0xF1, 0xA0, 0, 100]
}

// two rows may each simulate an ECU of one name: a tester of one takes nothing of the other's
fn test_nodes_of_one_name_that_are_different_ecus_share_no_control() {
	ctl_reset()
	defer {
		ctl_reset()
	}
	mut servers := []uds.Server{}
	for row in ['edge', 'edge2'] {
		mut s := ctl_server()
		wire_live(mut s, 'described_${row}', sim_node_key(ctl_iface, row, 'ECU'), [])
		s.handle([u8(0x10), 0x03])
		servers << s
	}
	mut e := ctl_engine()
	mut second := ctl_engine()
	second.row = 'edge2'
	assert servers[0].handle([u8(0x2F), 0xF1, 0xA0, 0x03, 0, 200])[0] == 0x6F
	assert ctl_speed(ctl_send(mut e, 0)) == 200
	assert ctl_speed(ctl_send(mut second, 0)) == 100
	assert servers[1].handle([u8(0x22), 0xF1, 0xA0]) == [u8(0x62), 0xF1, 0xA0, 0, 100]
	assert servers[1].handle([u8(0x2F), 0xF1, 0xA0, 0x03, 0, 150])[0] == 0x6F
	assert servers[1].handle([u8(0x11), 0x01]) == [u8(0x51), 0x01]
	assert ctl_speed(ctl_send(mut e, 10)) == 200
	assert ctl_speed(ctl_send(mut second, 10)) == 100
}

// an ECU on two buses: its server on one row controls, and reads, a signal it sends on the other
fn test_a_control_reaches_the_row_that_sends_the_signal() {
	ctl_reset()
	defer {
		ctl_reset()
	}
	mut s := ctl_server()
	ctl_wire(mut s, 'body', ['edge'])
	assert s.handle([u8(0x22), 0xF1, 0xA0]) == [u8(0x62), 0xF1, 0xA0, 0, 30] // no frame yet
	mut e := ctl_engine()
	assert ctl_speed(ctl_send(mut e, 0)) == 100
	assert s.handle([u8(0x22), 0xF1, 0xA0]) == [u8(0x62), 0xF1, 0xA0, 0, 100]
	s.handle([u8(0x10), 0x03])
	assert s.handle([u8(0x2F), 0xF1, 0xA0, 0x03, 0, 200])[0] == 0x6F
	assert ctl_speed(ctl_send(mut e, 10)) == 200
	s.handle([u8(0x10), 0x01])
	assert ctl_speed(ctl_send(mut e, 20)) == 100
}

// an ECU served on CAN and on DoIP has one signal: what either tester holds, both read, the last
// value held goes out, and the session of the server it was taken through gives it back
fn test_two_servers_of_one_node_share_its_controls() {
	ctl_reset()
	defer {
		ctl_reset()
	}
	mut can := ctl_server()
	ctl_wire(mut can, 'edge', ['edge'])
	mut doip := ctl_server()
	ctl_wire(mut doip, '', ['edge'])
	mut e := ctl_engine()
	assert ctl_speed(ctl_send(mut e, 0)) == 100
	can.handle([u8(0x10), 0x03])
	doip.handle([u8(0x10), 0x03])
	doip.handle([u8(0x2F), 0xF1, 0xA0, 0x03, 0, 210])
	assert ctl_speed(ctl_send(mut e, 10)) == 210
	assert can.handle([u8(0x22), 0xF1, 0xA0]) == [u8(0x62), 0xF1, 0xA0, 0, 210]
	can.handle([u8(0x2F), 0xF1, 0xA0, 0x03, 0, 150])
	assert ctl_speed(ctl_send(mut e, 20)) == 150
	assert doip.handle([u8(0x22), 0xF1, 0xA0]) == [u8(0x62), 0xF1, 0xA0, 0, 150]
	doip.handle([u8(0x10), 0x01]) // its session ends, and the signal is the other tester's now
	assert ctl_speed(ctl_send(mut e, 30)) == 150
	doip.handle([u8(0x10), 0x03])
	assert doip.handle([u8(0x2F), 0xF1, 0xA0, 0x00])[0] == 0x6F // any tester may give it back
	assert ctl_speed(ctl_send(mut e, 40)) == 100
	// an ECU reset gives it back whichever server took it
	assert doip.handle([u8(0x2F), 0xF1, 0xA0, 0x03, 0, 210])[0] == 0x6F
	assert can.handle([u8(0x11), 0x01]) == [u8(0x51), 0x01]
	assert ctl_speed(ctl_send(mut e, 50)) == 100
}

// A signal a tester may control under 0x2F is one whose frames carry what the tester holds, on every
// row the node sends it on: a script's set value is refused by the same rule.
fn test_a_signal_no_frame_carries_as_held_has_no_control() {
	row := set_target()
	kept, none_said := controls_left('Speed', [row])
	assert kept == 1 && none_said == []
	// a node that is not simulated, or sends no such signal there, says nothing of the frames
	for signal, rows in {
		'CRC':       []FaultTarget{}
		'Elsewhere': [row]
	} {
		n, said := controls_left(signal, rows)
		assert n == 1 && said == []
	}
	announcing := FaultTarget{
		...row
		nodes: [project.NodeCfg{
			...row.nodes[0]
			nm: project.NodeNm{
				id:  0x123
				nid: 0x11
			}
		}]
		nm:    nm.Config{
			lo:       0x100
			hi:       0x13F
			cycle_ms: 100
		}
	}
	narrow := FaultTarget{
		...row
		db: candb.Database{
			nodes:    ['ECU']
			messages: [candb.Message{
				...set_msg()
				signals: [sig8('Speed', 8, 7)]
			}]
		}
	}
	coarse := FaultTarget{
		...row
		channel: 'edge'
		db:      candb.Database{
			nodes:    ['ECU']
			messages: [candb.Message{
				...set_msg()
				signals: [candb.Signal{
					...sig8('Speed', 8, 8)
					factor: 2
				}]
			}]
		}
	}
	for c in [
		ControlCase{'Speed', coarse, 'factor 2.0 and offset 0.0 of Speed do not carry every whole value, on edge'},
		ControlCase{'CRC', row, 'stamped by its E2E protection'},
		ControlCase{'Beyond', row, 'lies past the 1-byte payload of Plain'},
		ControlCase{'Speed', announcing, 'announces NM on'},
		ControlCase{'Speed', narrow, '250.0 is past what the 7-bit unsigned "Speed" holds'},
	] {
		n, said := controls_left(c.signal, [c.row])
		assert n == 0, c.signal
		assert said.len == 1
		assert said[0].starts_with('DID 0xF1A0: 0x2F does not control ${c.signal}: '), said[0]
		assert said[0].contains(c.why), said[0]
	}
}

struct ControlCase {
	signal string
	row    FaultTarget
	why    string
}

// controls_left is how many controls ctl_server's server, its ECU simulated as ECU on `rows`, keeps
// when its control is of `signal`, what is said of the others, and that 0x2F answers by it.
fn controls_left(signal string, rows []FaultTarget) (int, []string) {
	of_speed := ctl_server()
	mut s := uds.server_from(uds.ServerSpec{
		...of_speed.spec
		dids:     [uds.DidSpec{
			...of_speed.spec.dids[0]
			signal: signal
		}]
		controls: [uds.ControlSpec{
			...of_speed.spec.controls[0]
			signal: signal
		}]
	})
	said := drop_unsendable_controls(mut s, rows.map(SimNode{
		row:  it
		name: 'ECU'
	}))
	s.handle([u8(0x10), 0x03])
	answer := s.handle([u8(0x2F), 0xF1, 0xA0, 0x03, 0, 200])
	assert (answer[0] == 0x6F) == (s.spec.controls.len == 1)
	return s.spec.controls.len, said
}

// a new run holds nothing a tester of the last one did
fn test_clear_live_ends_the_controls() {
	ctl_reset()
	mut s := ctl_server()
	ctl_wire(mut s, 'edge', ['edge'])
	s.handle([u8(0x10), 0x03])
	s.handle([u8(0x2F), 0xF1, 0xA0, 0x03, 0, 200])
	mut e := ctl_engine()
	assert ctl_speed(ctl_send(mut e, 0)) == 200
	clear_live()
	assert ctl_speed(ctl_send(mut e, 10)) == 100
}

module sim

import blobly.candb
import blobly.project
import blobly.transport

fn faulted_msg() candb.Message {
	return candb.Message{
		name: 'Protected'
		id:   0x123
		dlc:  8
		signals: [
			candb.Signal{
				name:       'AliveCounter'
				start_bit:  0
				length:     4
				byte_order: .little_endian
				factor:     1
			},
			candb.Signal{
				name:       'Speed'
				start_bit:  8
				length:     16
				byte_order: .little_endian
				factor:     1
				minimum:    0
				maximum:    250
			},
			candb.Signal{
				name:       'CRC'
				start_bit:  56
				length:     8
				byte_order: .little_endian
				factor:     1
			},
		]
	}
}

fn protected_engine(f Fault) Engine {
	return Engine{
		ecus: [SimEcu{
			name:     'ECU'
			messages: [SimMessage{
				msg:       faulted_msg()
				period_ms: 10
				e2e:       [E2e{ counter: 'AliveCounter', crc: 'CRC', profile: 'crc8_j1850' }]
				fault:     f
			}]
		}]
	}
}

// A dropped message must not appear on the bus at all — that is what provokes the receiver's
// timeout handling and its DTC.
fn test_drop_removes_the_frame_but_keeps_the_cycle() {
	mut e := protected_engine(Fault{ kind: .drop })
	mut sent := 0
	for t in [f64(0), 10, 20, 30] {
		sent += e.due_frames(t).len
	}
	assert sent == 0, 'a dropped message must not be transmitted'
	// the ECU is still running: its counter has moved on, so recovery shows a GAP, not a stall
	assert e.ecus[0].messages[0].e2e_n == 4
}

// The checksum must be WRONG, and wrong in a way a receiver cannot accept by coincidence.
fn test_bad_crc_differs_from_the_correct_one() {
	mut good := protected_engine(Fault{})
	mut bad := protected_engine(Fault{ kind: .bad_crc })
	g := good.due_frames(0)[0]
	b := bad.due_frames(0)[0]
	assert g.data[..7] == b.data[..7], 'only the checksum may differ'
	assert g.data[7] != b.data[7], 'the checksum must not survive corruption'
	assert b.data[7] == u8(255) - g.data[7], 'every bit inverted, so it cannot coincide with a valid value'
}

// A frozen counter is a sender that stopped advancing — the receiver sees the same value
// cycle after cycle, which is exactly what an alive counter exists to catch.
fn test_freeze_counter_stops_the_sequence_without_stopping_traffic() {
	mut e := protected_engine(Fault{ kind: .freeze_ctr })
	mut seen := []u8{}
	for t in [f64(0), 10, 20, 30] {
		seen << e.due_frames(t)[0].data[0] & 0x0F
	}
	assert seen == [u8(0), 0, 0, 0], 'the counter must not advance, got ${seen}'
	// last_e2e is what the wire saw; e2e_n is the next value, one step past it and untouched by
	// the freeze — which is exactly why recovery needs no transition flag.
	assert e.ecus[0].messages[0].last_e2e == 0, 'the TRANSMITTED counter is what is held back'
	assert e.ecus[0].messages[0].send_n == 4, 'generators keep running — only E2E stalls'
}

// Out of range means outside the DBC's declared maximum, not merely a large number.
fn test_out_of_range_exceeds_the_declared_maximum() {
	mut e := protected_engine(Fault{ kind: .out_of_range, signal: 'Speed' })
	f := e.due_frames(0)[0]
	raw := u64(f.data[1]) | (u64(f.data[2]) << 8)
	assert raw == 0xFFFF, 'the signal must carry its maximum encodable value'
	assert f64(raw) > 250, 'and that must exceed the declared maximum'
	prot := E2e{ counter: 'AliveCounter', crc: 'CRC', profile: 'crc8_j1850' }
	assert can_force_out_of_range(faulted_msg(), 'Speed', [prot])
	// a signal with no declared range has no out-of-range value to send
	assert !can_force_out_of_range(faulted_msg(), 'AliveCounter', [prot])
}

// A timed fault expires by itself: "drop for three seconds and watch the DTC" is the gesture,
// and a fault that must be switched off by hand gets left on.
fn test_timed_fault_expires() {
	mut f := Fault{ kind: .drop, remaining_ms: 100 }
	assert f.tick(40)
	assert f.tick(40)
	assert !f.tick(40), 'it must expire once its time is spent'
	assert f.kind == .none_
	assert !f.active()

	mut forever := Fault{ kind: .drop }
	assert forever.tick(100_000), 'an untimed fault stays until switched off'
}

// The checksum is corrupted AFTER protection has stamped it. The other order produces a valid
// checksum for corrupted data, which a receiver accepts and no test notices.
fn test_corruption_happens_after_protection() {
	mut e := protected_engine(Fault{ kind: .bad_crc })
	f := e.due_frames(0)[0]
	mut recomputed := f.data.clone()
	m := faulted_msg()
	for sig in m.signals {
		if sig.name == 'CRC' {
			sig.set_raw(mut recomputed, 0)
			break
		}
	}
	want := crc8_j1850(recomputed)
	assert f.data[7] != want, 'the frame must NOT validate against its own contents'
}

// Ageing is driven by a wall-clock instant and is idempotent across callers — one simulation
// loop per bus calls it, and an elapsed-time argument made each subtract the same interval
// again, so a two-bus project expired every timed fault twice as fast.
//
// A timed fault must expire even though the engine is re-stamped from the shared table every
// pass: a countdown kept on the engine's copy is overwritten with its original value each time,
// so "drop for 500 ms" dropped forever. The ageing belongs on the table.
fn test_timed_fault_ages_on_the_shared_table() {
	mut t := FaultTable{}
	t.set(fault_key('inproc:B', 'ECU', 'Msg'), Fault{ kind: .drop, remaining_ms: 100 })
	mut e := Engine{
		ecus: [SimEcu{
			name:     'ECU'
			messages: [SimMessage{ msg: faulted_msg(), period_ms: 10 }]
		}]
	}
	e.ecus[0].messages[0].msg.name = 'Msg'

	t.age_to(1000) // establishes the clock
	t.age_to(1040)
	t.apply_to('inproc:B', mut e, false)
	assert e.ecus[0].messages[0].fault.kind == .drop, 'still in force after 40ms'

	t.age_to(1120) // past its 100ms lifetime
	t.apply_to('inproc:B', mut e, false)
	assert e.ecus[0].messages[0].fault.kind == .none_, 'must have expired'
	assert t.get(fault_key('inproc:B', 'ECU', 'Msg')).kind == .none_, 'and be gone from the table'

	// an untimed fault is untouched by ageing
	t.set(fault_key('inproc:B', 'ECU', 'Msg'), Fault{ kind: .bad_crc })
	t.age_to(20_000)
	assert t.get(fault_key('inproc:B', 'ECU', 'Msg')).kind == .bad_crc
}

// A violation written into a protection field is overwritten when the checksum is stamped, so
// the frame goes out perfectly valid and the fault tests nothing. Those fields are not offered.
fn test_protection_fields_are_not_offered_for_range_faults() {
	m := faulted_msg()
	prot := E2e{ counter: 'AliveCounter', crc: 'CRC', profile: 'crc8_j1850' }
	assert !can_force_out_of_range(m, 'CRC', [prot]), 'the checksum field cannot carry it'
	assert !can_force_out_of_range(m, 'AliveCounter', [prot]), 'nor the counter field'
	assert can_force_out_of_range(m, 'Speed', [prot])
	// with no protection configured, the same signals are judged on their own merits
	bare := E2e{}
	assert !can_force_out_of_range(m, 'AliveCounter', [bare]), 'no declared range'
}

// A negative factor puts the physical maximum at raw ZERO, so testing all-ones alone reported
// "no illegal value" for a signal that plainly has one.
fn test_negative_factor_finds_its_endpoint() {
	sig := candb.Signal{
		name:       'Inverted'
		start_bit:  0
		length:     8
		byte_order: .little_endian
		factor:     -1
		offset:     255
		minimum:    0
		maximum:    200
	}
	v := illegal_raw(sig) or { panic('no illegal value found for a signal that has one') }
	assert sig.phys_from_raw(v) > 200, 'the chosen endpoint must actually violate'
}

// Leaving a freeze must not repeat the frozen value once more.
fn test_counter_resumes_cleanly_after_a_freeze() {
	mut e := protected_engine(Fault{ kind: .freeze_ctr })
	for t in [f64(0), 10, 20] {
		e.due_frames(t)
	}
	frozen := e.ecus[0].messages[0].last_e2e
	// clear the fault, as expiry or a clear_fault would
	e.ecus[0].messages[0].fault = Fault{}
	f := e.due_frames(30)[0]
	assert f.data[0] & 0x0F == u8((frozen + 1) % 16), 'the first recovered frame repeated the frozen counter'
}

// The response path needs the same freeze recovery as the cyclic one: recovery was added to
// due_frames only, so a protected response repeated the frozen counter once after the fault
// ended and the receiver saw one more stall.
fn test_response_counter_resumes_cleanly_after_a_freeze() {
	mut resp := faulted_msg()
	resp.id = 0x102
	mut ecu := SimEcu{
		name:     'N'
		messages: [SimMessage{
			msg:       resp
			period_ms: 0
			e2e:       [E2e{ counter: 'AliveCounter', crc: 'CRC', profile: 'crc8_j1850' }]
			fault:     Fault{ kind: .freeze_ctr }
		}]
		rules: [ResponseRule{ req_id: 0x101, resp_id: 0x102, byte_index: 0, add: 1 }]
	}
	mut e := Engine{ ecus: [ecu] }
	req := transport.CanFrame{ id: 0x101, data: []u8{len: 8} }
	e.on_frame(req)
	e.on_frame(req)
	frozen := e.ecus[0].messages[0].last_e2e

	e.ecus[0].messages[0].fault = Fault{} // cleared or expired
	out := e.on_frame(req)
	assert out.len == 1
	assert out[0].data[0] & 0x0F == u8((frozen + 1) % 16), 'the recovered response repeated the frozen counter'
}

// An out_of_range target can sit beyond the echoed request's length. set_raw silently skips
// out-of-bounds bits, so the response went out unchanged while the fault reported itself armed.
fn test_faulted_response_is_sized_to_its_message() {
	mut resp := faulted_msg() // dlc 8, Speed at bits 8..23
	resp.id = 0x102
	mut ecu := SimEcu{
		name:     'N'
		messages: [SimMessage{
			msg:       resp
			period_ms: 0
			fault:     Fault{ kind: .out_of_range, signal: 'Speed' }
		}]
		rules: [ResponseRule{ req_id: 0x101, resp_id: 0x102, byte_index: 0, add: 1 }]
	}
	mut e := Engine{ ecus: [ecu] }
	// a 2-byte request: Speed's bits lie past the echoed length
	out := e.on_frame(transport.CanFrame{ id: 0x101, data: [u8(0), 0] })
	assert out.len == 1
	assert out[0].data.len == 8, 'a faulted response must carry its own layout, got ${out[0].data.len}'
	raw := u64(out[0].data[1]) | (u64(out[0].data[2]) << 8)
	assert raw == 0xFFFF, 'the range violation must actually be written'
}

// Freezing must repeat the LAST transmitted value immediately. Advancing once more first meant
// the receiver saw a valid step before the stall — and a timed freeze spanning a single frame
// changed nothing at all.
fn test_freeze_repeats_immediately_after_normal_traffic() {
	mut e := protected_engine(Fault{})
	a := e.due_frames(0)[0].data[0] & 0x0F
	b := e.due_frames(10)[0].data[0] & 0x0F
	assert b == a + 1, 'normal traffic must advance'

	e.ecus[0].messages[0].fault = Fault{ kind: .freeze_ctr }
	c := e.due_frames(20)[0].data[0] & 0x0F
	assert c == b, 'the FIRST frozen frame must repeat the last value, got ${c} after ${b}'

	e.ecus[0].messages[0].fault = Fault{}
	d := e.due_frames(30)[0].data[0] & 0x0F
	assert d == b + 1, 'recovery must advance exactly one step'
}

// A rebuild mid-freeze kept only the NEXT counter, so the frozen value was lost and the frame
// after recovery repeated it.
fn test_freeze_survives_an_engine_rebuild() {
	mut cache := Carry{}
	mut e := protected_engine(Fault{ kind: .freeze_ctr })
	e.due_frames(0)
	e.due_frames(10)
	frozen := e.ecus[0].messages[0].last_e2e
	e.save_state(mut cache)

	mut fresh := protected_engine(Fault{})
	fresh.restore_state(cache)
	f := fresh.due_frames(20)[0].data[0] & 0x0F
	assert f == u8((frozen + 1) % 16), 'after a rebuild, recovery repeated the frozen counter'
}

// a node sending one protected message and one plain one, on a channel keyed `inproc:ARM`
fn arm_target() FaultTarget {
	plain := candb.Message{
		name:    'Plain'
		id:      0x124
		dlc:     1
		sender:  'ECU'
		signals: [
			candb.Signal{
				name:       'Full'
				start_bit:  0
				length:     8
				byte_order: .little_endian
				factor:     1
				maximum:    255
			},
			candb.Signal{
				name:       'Beyond' // past the one-byte payload
				start_bit:  8
				length:     8
				byte_order: .little_endian
				factor:     1
				maximum:    100
			},
		]
	}
	return FaultTarget{
		channel: 'CAN1'
		iface:   'inproc:ARM'
		db:      candb.Database{
			nodes:    ['ECU']
			messages: [candb.Message{
				...faulted_msg()
				sender: 'ECU'
			}, plain]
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

fn refusal(t FaultTarget, node string, msg string, kind string, signal string) string {
	t.arm(node, msg, kind, 0, signal) or { return err.msg() }
	return ''
}

// what is armed lands in the process table under the channel's key, and a clear lifts it
fn test_an_armed_fault_is_in_the_table_and_a_clear_lifts_it() {
	t := arm_target()
	for kind, want in {
		'drop':           FaultKind.drop
		'bad_crc':        FaultKind.bad_crc
		'freeze_counter': FaultKind.freeze_ctr
	} {
		t.arm('ECU', 'Protected', kind, 300, '') or { panic(err) }
		f := injected_fault('inproc:ARM', 'ECU', 'Protected')
		assert f.kind == want && f.remaining_ms == 300, kind
	}
	t.arm('ECU', 'Protected', 'clear', 0, '') or { panic(err) }
	assert !injected_fault('inproc:ARM', 'ECU', 'Protected').active()
}

// out_of_range forces a signal that can carry the violation: one is chosen when none is named,
// never the counter or the checksum, which protection overwrites
fn test_out_of_range_chooses_or_checks_its_signal() {
	t := arm_target()
	t.arm('ECU', 'Protected', 'out_of_range', 0, '') or { panic(err) }
	assert injected_fault('inproc:ARM', 'ECU', 'Protected').signal == 'Speed'
	t.arm('ECU', 'Protected', 'out_of_range', 0, 'Speed') or { panic(err) }
	assert refusal(t, 'ECU', 'Protected', 'out_of_range', 'CRC') == '"CRC" on "Protected" has no value outside its declared range'
	assert refusal(t, 'ECU', 'Protected', 'out_of_range', 'Nope') == '"Nope" on "Protected" has no value outside its declared range'
	assert refusal(t, 'ECU', 'Plain', 'out_of_range', '') == 'no signal on "Plain" has a value outside its declared range'
	assert refusal(t, 'ECU', 'Plain', 'out_of_range', 'Beyond') == '"Beyond" lies past the 1-byte payload of Plain, so nothing writes it — out_of_range would change nothing'
}

// a signal wider than 64 bits is never written, so it is neither chosen nor accepted for out_of_range
fn test_out_of_range_refuses_a_wide_signal() {
	t := arm_target()
	wide := candb.Message{
		name:    'Wide'
		id:      0x125
		dlc:     24
		sender:  'ECU'
		signals: [
			candb.Signal{
				name:       'Key'
				start_bit:  8
				length:     128
				byte_order: .little_endian
				factor:     1
				maximum:    1
			},
		]
	}
	assert !can_force_out_of_range(wide, 'Key', []E2e{})
	wt := FaultTarget{
		...t
		db: candb.Database{
			...t.db
			messages: [wide]
		}
	}
	assert refusal(wt, 'ECU', 'Wide', 'out_of_range', '') == 'no signal on "Wide" has a value outside its declared range'
	assert refusal(wt, 'ECU', 'Wide', 'out_of_range', 'Key') == 'Key is 128 bits wide: a value is encoded into 1 .. 64 — out_of_range would change nothing'
}

// a fault that could not take effect is refused, and nothing is stored
fn test_a_fault_that_cannot_take_effect_is_refused() {
	clear_all()
	t := arm_target()
	assert refusal(t, 'ECU', 'Protected', 'nonsense', '') == 'unknown fault kind "nonsense"'
	assert refusal(t, 'ECU', 'Missing', 'drop', '') == '"ECU" does not send "Missing" on CAN1'
	assert refusal(t, 'Other', 'Protected', 'drop', '') == '"Other" is not simulated on CAN1'
	no_nodes := FaultTarget{
		...t
		nodes: []
	}
	assert refusal(no_nodes, 'ECU', 'Protected', 'drop', '') == '"ECU" is not simulated on CAN1'
	assert refusal(t, 'ECU', 'Plain', 'bad_crc', '') == '"Plain" on "ECU" has no configured checksum — bad_crc would change nothing'
	assert refusal(t, 'ECU', 'Plain', 'freeze_counter', '') == '"Plain" on "ECU" has no E2E counter — freeze_counter would change nothing'
	eth := FaultTarget{
		...t
		not_can: 'DoIP'
	}
	assert refusal(eth, 'ECU', 'Protected', 'drop', '') == '"CAN1" is a DoIP channel — nothing simulates on it, so a fault there could never take effect'
	assert !injected_fault('inproc:ARM', 'ECU', 'Protected').active()
	assert !injected_fault('inproc:ARM', 'ECU', 'Plain').active()
}

// a protection field the message's own length does not hold is never written, so neither is a
// fault on it
fn test_a_fault_on_a_field_past_the_payload_is_refused() {
	t := arm_target()
	mut short := t.db.messages[0]
	short.dlc = 4 // AliveCounter in byte 0, CRC in byte 7
	cut := FaultTarget{
		...t
		db: candb.Database{
			...t.db
			messages: [short]
		}
	}
	assert refusal(cut, 'ECU', 'Protected', 'bad_crc', '') == '"CRC" lies past the 4-byte payload of Protected, so nothing writes it — bad_crc would change nothing'
	assert refusal(cut, 'ECU', 'Protected', 'freeze_counter', '') == ''
	short.dlc = 0
	empty := FaultTarget{
		...t
		db: candb.Database{
			...t.db
			messages: [short]
		}
	}
	assert refusal(empty, 'ECU', 'Protected', 'freeze_counter', '') == '"AliveCounter" lies past the 0-byte payload of Protected, so nothing writes it — freeze_counter would change nothing'
	muxed := FaultTarget{
		...t
		db:    candb.Database{
			...t.db
			messages: [candb.Message{
			name:    'Muxed'
			id:      0x125
			dlc:     1
			sender:  'ECU'
			signals: [
				candb.Signal{
					name:           'CRC'
					start_bit:      0
					length:         8
					byte_order:     .little_endian
					factor:         1
					is_multiplexed: true
				},
				candb.Signal{
					name:           'Mode'
					start_bit:      8
					length:         8
					byte_order:     .little_endian
					factor:         1
					is_multiplexor: true
				},
			]
		}]
		}
		nodes: [
			project.NodeCfg{
				name:    'ECU'
				protect: [project.ProtectCfg{
					message: 'Muxed'
					crc:     'CRC'
					profile: 'sum8'
				}]
			},
		]
	}
	assert refusal(muxed, 'ECU', 'Muxed', 'bad_crc', '') == 'the multiplexor selecting "CRC" lies past the 1-byte payload of Muxed, so nothing writes it — bad_crc would change nothing'
	clear_all()
}

fn test_fault_kinds_are_spelled_as_scripts_spell_them() {
	assert fault_kind_of('drop')! == .drop
	assert fault_kind_of('bad_crc')! == .bad_crc
	assert fault_kind_of('freeze_counter')! == .freeze_ctr
	assert fault_kind_of('out_of_range')! == .out_of_range
	for none_ in ['clear', 'none', ''] {
		assert fault_kind_of(none_)! == .none_
	}
	if _ := fault_kind_of('DROP') {
		assert false, 'a kind is spelled one way'
	}
}

// a clear restarts the table's clock: a timed fault armed after it is aged from the next pass,
// not from the last pass before the clear
fn test_a_clear_restarts_the_clock() {
	mut t := FaultTable{}
	t.age_to(1000)
	t.clear()
	t.set('k', Fault{ kind: .drop, remaining_ms: 500 })
	t.age_to(60_000)
	assert t.get('k').active(), 'aged across the clear'
	t.age_to(60_400)
	assert t.get('k').active()
	t.age_to(60_600)
	assert !t.get('k').active()
}

// A table is stamped onto an engine only when it changed since the engine's last stamp, or the
// engine's nodes did; an untouched pass leaves what the engine holds alone.
fn test_a_table_is_stamped_only_when_it_changed() {
	mut t := FaultTable{}
	mut e := Engine{
		ecus: [SimEcu{
			name:     'ECU'
			messages: [SimMessage{ msg: faulted_msg(), period_ms: 10 }]
		}]
	}
	e.ecus[0].messages[0].msg.name = 'Msg'
	key := fault_key('inproc:B', 'ECU', 'Msg')
	t.apply_to('inproc:B', mut e, false)
	t.set(key, Fault{ kind: .drop })
	t.apply_to('inproc:B', mut e, false)
	assert e.ecus[0].messages[0].fault.kind == .drop
	// nothing changed: what the engine holds is not stamped anew
	e.ecus[0].messages[0].fault = Fault{}
	t.apply_to('inproc:B', mut e, false)
	assert e.ecus[0].messages[0].fault.kind == .none_
	t.apply_to('inproc:B', mut e, true)
	assert e.ecus[0].messages[0].fault.kind == .drop
	// a fault that expires is a change
	t.set(key, Fault{ kind: .drop, remaining_ms: 10 })
	t.apply_to('inproc:B', mut e, false)
	t.age_to(1000)
	t.age_to(1020)
	t.apply_to('inproc:B', mut e, false)
	assert e.ecus[0].messages[0].fault.kind == .none_
	// cleared too
	t.set(key, Fault{ kind: .bad_crc })
	t.apply_to('inproc:B', mut e, false)
	t.clear()
	t.apply_to('inproc:B', mut e, false)
	assert e.ecus[0].messages[0].fault.kind == .none_
	// a value set or let go
	mut v := ValueTable{}
	v.put(key, 'S', 1)
	v.apply_to('inproc:B', mut e, false)
	assert e.ecus[0].messages[0].set.len == 1
	v.drop(key, '')
	v.apply_to('inproc:B', mut e, false)
	assert e.ecus[0].messages[0].set.len == 0
}

// A message switched off in the project is not sent whatever a script arms or clears, and is sent
// again once it is switched on, with the fault armed meanwhile.
fn test_a_switched_off_message_is_not_a_fault_to_clear() {
	iface := 'inproc:SWOFF'
	mut e := protected_engine(Fault{})
	e.ecus[0].name = 'ECU'
	name := e.ecus[0].messages[0].msg.name
	apply_injected(iface, mut e)
	assert !e.ecus[0].messages[0].fault.active()
	e.switch_off(project.SwitchedOff{}.with_message('ECU', name, true))
	clear_faults()
	inject(iface, 'ECU', name, Fault{
		kind: .bad_crc
	})
	apply_injected(iface, mut e)
	assert e.ecus[0].messages[0].fault.kind == .drop
	e.switch_off(project.SwitchedOff{})
	apply_injected(iface, mut e)
	assert e.ecus[0].messages[0].fault.kind == .bad_crc
	clear_faults()
}

fn test_nothing_is_armed_on_a_switched_off_message() {
	t := FaultTarget{
		...arm_target()
		off: project.SwitchedOff{}.with_message('ECU', 'Protected', true)
	}
	assert refusal(t, 'ECU', 'Protected', 'bad_crc', '').contains('switched off in the project')
	t.set_signal('ECU', 'Protected', 'Speed', 1) or {
		assert err.msg().contains('switched off in the project')
		t.arm('ECU', 'Plain', 'drop', 0, '')!
		clear_faults()
		return
	}
	assert false
}

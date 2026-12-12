module sim

import blobly.candb
import blobly.project

// AUTOSAR E2E Profile 1, pinned by vectors from an INDEPENDENT implementation — autosar-e2e
// 1.0.0 (sut/e2e_oracle.py regenerates them) — on blobly_emb overspeed's BrakeStatus layout:
// payload E8 03 5A 00, the CRC in byte 4, the counter in byte 5's low nibble, Data ID 0x1244
// (distinct bytes, so ALT's choice of byte shows), counters 0..14.
const p01_vectors = {
	'both': [u8(0xE8), 0xF5, 0xD2, 0xCF, 0x9C, 0x81, 0xA6, 0xBB, 0x00, 0x1D, 0x3A, 0x27, 0x74,
		0x69, 0x4E]
	'low':  [u8(0x92), 0x8F, 0xA8, 0xB5, 0xE6, 0xFB, 0xDC, 0xC1, 0x7A, 0x67, 0x40, 0x5D, 0x0E,
		0x13, 0x34]
	'alt':  [u8(0x92), 0x42, 0xA8, 0x78, 0xE6, 0x36, 0xDC, 0x0C, 0x7A, 0xAA, 0x40, 0x90, 0x0E,
		0xDE, 0x34]
}

fn brake_status() candb.Message {
	return candb.Message{
		name:    'BrakeStatus'
		id:      0x301
		dlc:     6
		signals: [
			candb.Signal{
				name:       'BrakePressure'
				start_bit:  0
				length:     16
				byte_order: .little_endian
				factor:     1
			},
			candb.Signal{
				name:       'Pad'
				start_bit:  16
				length:     8
				byte_order: .little_endian
				factor:     1
			},
			candb.Signal{
				name:       'BrakeCrc'
				start_bit:  32
				length:     8
				byte_order: .little_endian
				factor:     1
			},
			candb.Signal{
				name:       'BrakeCounter'
				start_bit:  40
				length:     4
				byte_order: .little_endian
				factor:     1
			},
		]
	}
}

fn p01_e2e(mode string) E2e {
	return E2e{
		counter:      'BrakeCounter'
		crc:          'BrakeCrc'
		profile:      p01
		data_id:      u32(0x1244)
		data_id_mode: mode
	}
}

fn test_p01_matches_the_reference_in_every_supported_mode() {
	m := brake_status()
	for mode, want in p01_vectors {
		e := p01_e2e(mode)
		for n in 0 .. 15 {
			mut d := [u8(0xE8), 0x03, 0x5A, 0x00, 0x00, 0x00]
			e.apply(m, mut d, n)
			assert d[5] & 0x0F == u8(n)
			assert d[4] == want[n], '${mode} counter ${n}: 0x${d[4]:02X}, the reference says 0x${want[n]:02X}'
		}
	}
	// 'both' is the default mode
	mut a := [u8(0xE8), 0x03, 0x5A, 0x00, 0x00, 0x00]
	p01_e2e('').apply(m, mut a, 3)
	assert a[4] == p01_vectors['both'][3]
}

fn test_p01_counter_runs_0_to_14() {
	m := brake_status()
	e := p01_e2e('both')
	for n, want in {
		14: 14
		15: 0
		16: 1
		29: 14
		30: 0
	} {
		mut d := []u8{len: 6}
		e.apply(m, mut d, n)
		assert int(d[5] & 0x0F) == want, 'send ${n}'
	}
}

fn test_p01_verifier_accepts_its_own_frames_and_catches_the_rest() {
	m := brake_status()
	mut v := new_verifier(m, [p01_e2e('alt')])
	for n in 0 .. 40 { // across two wraps: 14 -> 0 is the next counter, not a skip
		mut d := [u8(0xE8), 0x03, 0x5A, 0x00, 0x00, 0x00]
		v.windows[0].apply(m, mut d, n)
		assert v.check(d) == .ok, 'frame ${n}'
	}
	mut bad := [u8(0xE8), 0x03, 0x5A, 0x00, 0x00, 0x00]
	v.windows[0].apply(m, mut bad, 40)
	bad[0] ^= 0x01
	assert v.check(bad) == .bad_crc
	// 15 is never a Profile 1 counter: a frame carrying it, correctly checksummed, is a skip
	mut fifteen := [u8(0xE8), 0x03, 0x5A, 0x00, 0x00, 0x0F]
	sig := m.signals[2]
	fifteen[4] = u8(v.windows[0].checksum(m, sig, fifteen))
	assert v.check(fifteen) == .skipped_ctr
}

fn test_p01_refuses_what_it_cannot_stamp() {
	m := brake_status()
	assert p01_problem(m, p01_e2e('both')) == none
	mut e := p01_e2e('both')
	e.data_id = none
	assert (p01_problem(m, e) or { '' }).contains('needs a data_id')
	e = p01_e2e('both')
	e.data_id = u32(0x10000)
	assert (p01_problem(m, e) or { '' }).contains('16 bits')
	assert (p01_problem(m, p01_e2e('nibble')) or { '' }).contains('not both, low or alt')
	e = p01_e2e('both')
	e.crc = 'BrakePressure' // 16 bits
	assert (p01_problem(m, e) or { '' }).contains('one whole byte')
	e = p01_e2e('both')
	e.counter = 'Pad' // 8 bits
	assert (p01_problem(m, e) or { '' }).contains('4-bit counter')
	// a counter in the CRC's own byte is overwritten by the CRC
	mut over := brake_status()
	over.signals[3].start_bit = over.signals[2].start_bit
	assert (p01_problem(over, p01_e2e('both')) or { '' }).contains('outside the byte of "BrakeCrc"')
	// a primitive is not Profile 1's to judge
	assert p01_problem(m, E2e{ crc: 'BrakePressure', profile: 'crc8_j1850' }) == none
}

fn test_p01_needs_a_counter_and_covers_the_dlc_only() {
	m := brake_status()
	mut e := p01_e2e('alt')
	e.counter = ''
	assert (p01_problem(m, e) or { '' }).contains('counter')
	// a frame carried longer than its DBC length (padding): the CRC covers the 6 declared bytes
	mut d := [u8(0xE8), 0x03, 0x5A, 0x00, 0x00, 0x00]
	p01_e2e('both').apply(m, mut d, 0)
	mut padded := d.clone()
	padded << [u8(0xCC), 0xCC]
	mut v := new_verifier(m, [p01_e2e('both')])
	assert v.check(padded) == .ok
	assert d[4] == p01_vectors['both'][0]
}

fn test_p01_counter_fifteen_is_wrong_even_first() {
	m := brake_status()
	mut v := new_verifier(m, [p01_e2e('both')])
	mut d := [u8(0xE8), 0x03, 0x5A, 0x00, 0x00, 0x0F]
	d[4] = u8(v.windows[0].checksum(m, m.signals[2], d))
	assert v.check(d) == .skipped_ctr
}

// a Profile 1 entry that cannot be stamped as specified is said, and not stamped at all; a
// data_id_mode where nothing reads it is said
fn test_p01_problems_are_reported_and_not_stamped() {
	db := candb.Database{
		nodes:    ['Chassis']
		messages: [candb.Message{
			...brake_status()
			sender: 'Chassis'
		}]
	}
	bad := project.NodeCfg{
		name:    'Chassis'
		protect: [project.ProtectCfg{
			message: 'BrakeStatus'
			counter: 'BrakeCounter'
			crc:     'BrakeCrc'
			profile: 'autosar_p01'
		}]
	}
	w := validate_protection(db, bad)
	assert w.any(it.contains('needs a data_id') && it.contains('not applied')), '${w}'
	ecu := from_project(db, bad)
	assert ecu.messages.all(!any_active(it.e2e)), 'an unstampable Profile 1 entry was applied'
	stray := project.NodeCfg{
		name:    'Chassis'
		protect: [project.ProtectCfg{
			message:      'BrakeStatus'
			counter:      'BrakeCounter'
			crc:          'BrakeCrc'
			profile:      'crc8_j1850'
			data_id_mode: 'alt'
		}]
	}
	assert validate_protection(db, stray).any(it.contains('data_id_mode'))
}

// #271: a node with NO protect: entry stamps what its DBC declares — the reference vector — and a
// protect: entry that differs, or a declaration that cannot be applied, is said
fn test_dbc_declared_e2e_is_stamped_and_checked() {
	mut m := candb.Message{
		...brake_status()
		sender: 'Chassis'
		e2e:    [candb.E2eDecl{
			counter:     'BrakeCounter'
			crc:         'BrakeCrc'
			profile:     'autosar_p01'
			data_id:     0x1244
			has_data_id: true
		}]
	}
	db := candb.Database{
		nodes:    ['Chassis']
		messages: [m]
	}
	e := declared_e2e(m)[0]
	mut d := [u8(0xE8), 0x03, 0x5A, 0x00, 0x00, 0x00]
	e.apply(m, mut d, 5)
	assert d[4] == p01_vectors['both'][5]
	ecu := from_project(db, project.NodeCfg{ name: 'Chassis' })
	assert ecu.messages.any(it.msg.name == 'BrakeStatus' && it.e2e.len == 1 && it.e2e[0].profile == 'autosar_p01')
	differs := project.NodeCfg{
		name:    'Chassis'
		protect: [project.ProtectCfg{
			message: 'BrakeStatus'
			counter: 'BrakeCounter'
			crc:     'BrakeCrc'
			profile: 'autosar_p01'
			data_id: u32(0x99)
		}]
	}
	assert validate_protection(db, differs).any(it.contains('differs from the E2E the DBC declares'))
	m.e2e[0].data_id = 0x10000 // not a Profile 1 Data ID
	bad := candb.Database{
		nodes:    ['Chassis']
		messages: [m]
	}
	assert declared_e2e(m).len == 0
	assert validate_protection(bad, project.NodeCfg{ name: 'Chassis' }).any(it.contains('cannot be applied'))
}

// a declaration is applied with no warning, so every shape an entry is warned about is refused;
// an entry overrides the declaration
fn test_declarations_are_exact_and_entries_override_them() {
	base := candb.Message{
		...brake_status()
		sender: 'Chassis'
		e2e:    [candb.E2eDecl{
			counter:     'BrakeCounter'
			crc:         'BrakeCrc'
			profile:     'crc8_j1850'
			data_id:     7
			has_data_id: true
		}]
	}
	assert declared_e2e(base).len > 0
	mut same := base
	same.e2e = [candb.E2eDecl{ ...base.e2e[0], crc: 'BrakeCounter' }]
	assert declared_problem(same, same.e2e[0]).contains('both counter and crc')
	mut wide := base
	wide.e2e = [candb.E2eDecl{ ...base.e2e[0], crc: 'BrakePressure' }]
	assert declared_problem(wide, wide.e2e[0]).contains('16 bits')
	mut bad := base
	bad.e2e = [candb.E2eDecl{ ...base.e2e[0], has_data_id: false, bad_data_id: '0x2A' }]
	assert declared_problem(bad, bad.e2e[0]).contains('0x2A')
	// protection_for: the declaration, or the node's own entry over it
	assert protection_for(project.NodeCfg{ name: 'Chassis' }, base)[0].profile == 'crc8_j1850'
	own := project.NodeCfg{
		name:    'Chassis'
		protect: [project.ProtectCfg{
			message: 'BrakeStatus'
			counter: 'BrakeCounter'
			profile: 'crc8_j1850'
		}]
	}
	e := protection_for(own, base)[0]
	assert e.crc == '', 'the declaration leaked past the entry'
}

// the byte-level core the simulation and scripts share gives the reference's vectors directly
fn test_p01_crc_bytes_is_the_reference() {
	for mode, want in p01_vectors {
		for n in 0 .. 15 {
			d := [u8(0xE8), 0x03, 0x5A, 0x00, 0x00, u8(n)]
			assert p01_crc_bytes(d, 4, 0x1244, mode, u8(n)) or { panic(err) } == want[n], '${mode} ${n}'
		}
	}
	// what it cannot compute it refuses, rather than answering a CRC nothing matches
	d := [u8(0xE8), 0x03, 0x5A, 0x00, 0x00, 0x00]
	if _ := p01_crc_bytes(d, 4, 0x1244, 'ALT', 0) {
		assert false, 'an unknown mode was computed'
	}
	if _ := p01_crc_bytes(d, 6, 0x1244, 'both', 0) {
		assert false, 'a CRC byte off the frame was computed'
	}
}

// #383: a declaration refused for a malformed Data ID stays unapplied through an editor Save —
// the writer drops it whole and says so, since written without its id a profile that needs none
// would be stamped after the reload
fn test_a_refused_declaration_is_not_applied_after_a_save() {
	text := 'BU_: Chassis
BO_ 769 BrakeStatus: 6 Chassis
 SG_ BrakePressure : 0|16@1+ (1,0) [0|65535] "" Vector__XXX
 SG_ BrakeCrc : 32|8@1+ (1,0) [0|255] "" Vector__XXX
 SG_ BrakeCounter : 40|4@1+ (1,0) [0|15] "" Vector__XXX
BA_DEF_ BO_ "E2EDataId" INT 0 65535;
BA_ "E2ECounterSignal" BO_ 769 "BrakeCounter";
BA_ "E2ECrcSignal" BO_ 769 "BrakeCrc";
BA_ "E2EProfile" BO_ 769 "crc8_j1850";
BA_ "E2EDataId" BO_ 769 bogus;
BA_ "E2ETimeout" BO_ 769 300;
'
	db := candb.parse_dbc(text) or { panic(err) }
	m := db.messages[0]
	assert declared_e2e(m).len == 0, 'refused before the save'
	node := project.NodeCfg{
		name: 'Chassis'
	}
	// said once, by the reader; the simulation refuses without saying the value again
	assert db.e2e_notes() == ['BrakeStatus: E2EDataId bogus is not a Data ID — its E2E declaration is not applied, and a Save drops it']
	assert !validate_protection(db, node).any(it.contains('bogus'))
	assert db.save_drops() == ['BrakeStatus: E2EDataId bogus is not a Data ID — its E2E declaration is not saved']
	again := candb.parse_dbc(db.to_dbc()) or { panic(err) }
	a := again.messages[0]
	assert declared_e2e(a).len == 0, 'a Save turned a refused declaration into an applied one'
	assert !a.e2e_declared(), 'the declaration should be absent after the save'
	assert a.e2e[0].has_timeout && a.e2e[0].timeout_ms == 300, 'the receiver timeout is not part of it'
	assert !from_project(again, node).messages.any(any_active(it.e2e))
	// the editor keeps the saved model, which matches the reload and has nothing left to report
	mut kept := db
	kept.saved()
	assert kept.messages[0].e2e == a.e2e && kept.save_drops().len == 0
}

// #383: a malformed E2ETimeout is the reader's to say (candb.e2e_notes), not the simulation's —
// and it refuses nothing, since the sender does not use it
fn test_a_malformed_timeout_refuses_nothing() {
	m := candb.Message{
		...brake_status()
		sender: 'Chassis'
		e2e:    [candb.E2eDecl{
			counter:     'BrakeCounter'
			crc:         'BrakeCrc'
			profile:     'crc8_j1850'
			bad_timeout: 'soon'
		}]
	}
	db := candb.Database{
		nodes:    ['Chassis']
		messages: [m]
	}
	assert validate_protection(db, project.NodeCfg{ name: 'Chassis' }).len == 0
	assert declared_e2e(m).len > 0, 'a bad receiver timeout refused the sender'
	assert db.save_drops() == ['BrakeStatus: E2ETimeout soon is not a number of ms — not saved']
}

// #383: a protect: entry spells Profile 1 as a DBC does — through the one rule — so the two front
// ends agree: the entry matching the declaration is no difference
fn test_protect_entry_reads_p01_like_the_dbc() {
	for spelling in ['P01', 'PROFILE_01', 'autosar_p01'] {
		p := project.parse('project:
  name: t
channels:
  - name: CAN1
    interface: inproc:CAN1
    simulation:
      - name: Chassis
        protect:
          - { message: BrakeStatus, counter: BrakeCounter, crc: BrakeCrc, profile: ${spelling}, data_id: 0x1244 }
') or {
			panic(err)
		}
		cfg := p.channels[0].nodes[0]
		db := candb.parse_dbc('BU_: Chassis
BO_ 769 BrakeStatus: 6 Chassis
 SG_ BrakeCrc : 32|8@1+ (1,0) [0|255] "" Vector__XXX
 SG_ BrakeCounter : 40|4@1+ (1,0) [0|15] "" Vector__XXX
BA_ "E2ECounterSignal" BO_ 769 "BrakeCounter";
BA_ "E2ECrcSignal" BO_ 769 "BrakeCrc";
BA_ "E2EProfile" BO_ 769 "${spelling}";
BA_ "E2EDataId" BO_ 769 4676;
') or {
			panic(err)
		}
		m := db.messages[0]
		warns := validate_protection(db, cfg)
		assert warns.len == 0, '${spelling}: ${warns}'
		e := protection_for(cfg, m)[0]
		assert e.profile == p01, spelling
	}
}

// a frame a script builds itself: the counter read from (or written into) its byte's low nibble
// and the reference CRC; a high nibble there is kept, and covered like any other bit
fn test_p01_frame_crc_and_protect_are_the_reference() {
	for mode, want in p01_vectors {
		for n in 0 .. 15 {
			d := [u8(0xE8), 0x03, 0x5A, 0x00, 0x00, u8(n)]
			assert p01_frame_crc(d, 0x1244, 4, 5, mode) or { panic(err) } == want[n], '${mode} ${n}'
			p := p01_protect([u8(0xE8), 0x03, 0x5A, 0x00, 0x00, 0x07], 0x1244, 4, 5, n, mode) or {
				panic(err)
			}
			assert p == [u8(0xE8), 0x03, 0x5A, 0x00, want[n], u8(n)], '${mode} ${n}'
		}
	}
	p := p01_protect([u8(0xE8), 0x03, 0x5A, 0x00, 0x00, 0xA7], 0x1244, 4, 5, 3, 'alt') or { panic(err) }
	assert p[5] == 0xA3
	assert p[4] == p01_frame_crc(p, 0x1244, 4, 5, 'alt') or { panic(err) }
	assert p[4] != p01_vectors['alt'][3]
}

fn test_p01_frame_helpers_refuse_what_profile_1_cannot_be() {
	d := [u8(0xE8), 0x03, 0x5A, 0x00, 0x00, 0x00]
	cases := {
		'data_id -1 is not a Data ID':                                         fn [d] () ! {
			p01_frame_crc(d, -1, 4, 5, '')!
		}
		'data_id 4294967364 is not a Data ID':                                 fn [d] () ! {
			p01_frame_crc(d, 0x1_0000_0044, 4, 5, '')!
		}
		'autosar_p01 data_id 0x10000 does not fit its 16 bits':               fn [d] () ! {
			p01_frame_crc(d, 0x10000, 4, 5, '')!
		}
		'autosar_p01 data_id_mode "ALT" is not both, low or alt':             fn [d] () ! {
			p01_frame_crc(d, 0x44, 4, 5, 'ALT')!
		}
		'crc_pos 4 / counter_pos 4 must be distinct bytes of the 6-byte frame': fn [d] () ! {
			p01_frame_crc(d, 0x44, 4, 4, '')!
		}
		'crc_pos 6 / counter_pos 5 must be distinct bytes of the 6-byte frame': fn [d] () ! {
			p01_protect(d, 0x44, 6, 5, 3, '')!
		}
		'crc_pos 1 / counter_pos -1 must be distinct bytes of the 6-byte frame': fn [d] () ! {
			p01_protect(d, 0x44, 1, -1, 3, '')!
		}
		'a Profile 1 counter is 0..14, not 15':                                fn [d] () ! {
			p01_protect(d, 0x44, 4, 5, 15, '')!
		}
	}
	for want, call in cases {
		call() or {
			assert err.msg() == want
			continue
		}
		assert false, 'accepted: ${want}'
	}
}

// a node's frame fills the bits no signal covers at its row's fill before its checksum is stamped,
// so the CRC covers the filled bytes (#671)
fn test_the_fill_goes_under_the_checksum() {
	m := candb.Message{
		...brake_status()
		sender: 'Chassis'
		e2e:    [candb.E2eDecl{
			counter:     'BrakeCounter'
			crc:         'BrakeCrc'
			profile:     'autosar_p01'
			data_id:     0x1244
			has_data_id: true
		}]
	}
	db := candb.Database{
		nodes:    ['Chassis']
		messages: [m]
		fill:     u8(0xFF)
	}
	mut ecu := from_project(db, project.NodeCfg{ name: 'Chassis' })
	f := ecu.messages[0].build(0)
	assert f.data[3] == 0xFF && f.data[5] & 0xF0 == 0xF0, 'the uncovered bits take the fill'
	mut want := f.data.clone()
	want[4] = 0
	declared_e2e(m)[0].apply(m, mut want, 0)
	assert f.data == want, 'the CRC is the one over the filled payload'
	mut zero := f.data.clone()
	zero[3] = 0
	zero[5] &= 0x0F
	declared_e2e(m)[0].apply(m, mut zero, 0)
	assert zero[4] != f.data[4], 'a CRC over the unfilled payload differs'
}

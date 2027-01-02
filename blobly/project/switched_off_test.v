module project

import blobly.candb

const off_yaml = 'project:
  name: off
  version: 21
buses:
  - name: body
    adapter: virtual
    address: OFF
    simulate: [Body, Door, "On"]
    switched_off:
      nodes: ["On"]
      uds: [Door, Body]
      messages:
        - node: Body
          names: [Tick, Event]
  - name: other
    adapter: virtual
    address: OFF2
    simulate: [Body]
'

fn test_what_is_switched_off_is_read_and_written_back() {
	p := parse(off_yaml)!
	assert p.unknown_keys == [] && p.notes == []
	off := p.channels[0].switched_off
	assert off.node('On') && !off.node('Body')
	assert off.server('Body') && !off.answers('Body')
	assert !off.server('On') && !off.answers('On'), 'an ECU switched off answers nothing'
	assert off.message('Body', 'Tick') && off.message('Body', 'Event')
	assert !off.message('Door', 'Tick') && !off.message('Body', 'Other')
	assert p.channels[1].switched_off.is_empty()
	assert p.channels[0].live_nodes().map(it.name) == ['Body', 'Door']
	assert p.live_on_wire(0) == ['Body', 'Door']

	text := p.to_yaml()
	again := parse(text)!
	assert again.version == 21 && again.unknown_keys == []
	assert again.channels[0].switched_off == off
	assert again.to_yaml() == text
	assert text.count('switched_off:') == 1, 'the row with nothing off has no key'
}

fn test_only_a_project_with_something_off_declares_the_version() {
	mut p := parse(off_yaml)!
	p.channels[0].switched_off = SwitchedOff{}
	assert version_for(p) < 21
	assert !p.to_yaml().contains('switched_off')
	// on again is as never switched
	p.channels[0].switched_off = SwitchedOff{}.with_node('Body', true).with_uds('Body', true).with_message('Body',
		'Tick', true)
	assert version_for(p) == 21
	p.channels[0].switched_off = p.channels[0].switched_off.with_node('Body', false).with_uds('Body',
		false).with_message('Body', 'Tick', false)
	assert p.channels[0].switched_off.is_empty() && version_for(p) < 21
}

// A row's copy, as a run's workers hold one, does not see a tick made after it was taken.
fn test_a_change_is_a_new_value() {
	was := SwitchedOff{}.with_message('Body', 'Tick', true).with_node('Door', true)
	now := was.with_message('Body', 'Event', true).with_node('Body', true)
	assert was.messages == {
		'Body': ['Tick']
	}
	assert was.nodes == ['Door']
	assert now.messages['Body'] == ['Event', 'Tick'] && now.nodes == ['Body', 'Door']
	assert now.summary() == 'ECU Body, Door; message Event, Tick of Body'
}

fn test_what_cannot_be_read_is_refused() {
	for bad, why in {
		'switched_off: [Body]':                                  'is a mapping'
		'switched_off: { nodes: [On] }':                         'not text'
		'switched_off: { uds: [[a]] }':                          'not text'
		'switched_off: { messages: { Body: [Tick] } }':          'is a list'
		'switched_off: { messages: [{ names: [Tick] }] }':       'names no node'
		'switched_off: { messages: [Body] }':                    'names no node'
		'switched_off: { messages: [{ node: B, names: [1] }] }': 'not text'
	} {
		if _ := parse('buses:\n  - name: A\n    interface: vcan0\n    ${bad}\n') {
			assert false, 'read: ${bad}'
		} else {
			assert err.msg().contains(why) && err.msg().contains('bus A'), '${bad}: ${err.msg()}'
		}
	}
	p := parse('buses:\n  - { name: A, interface: vcan0, switched_off: { node: [B], messages: [{ node: B, name: [C] }] } }')!
	assert p.unknown_keys.len == 2, p.unknown_keys.str()
	assert parse('buses:\n  - name: A\n    interface: vcan0\n    switched_off:\n')!.channels[0].switched_off.is_empty()
}

fn test_a_name_no_longer_there_is_said() {
	db := candb.parse_dbc('BU_: Body Door
BO_ 256 Event: 2 Body
 SG_ Kind : 0|8@1+ (1,0) [0|255] "" Door
BO_ 258 Tick: 1 Door
 SG_ T : 0|8@1+ (1,0) [0|255] "" Body
')!
	mut ch := Channel{
		name:     'body'
		simulate: ['Body', 'Door']
	}
	ch.switched_off = SwitchedOff{}.with_node('Gone', true).with_uds('Gone', true).with_message('Body',
		'Tick', true).with_message('Body', 'Event', true)
	assert ch.switched_off_notes(db) == [
		'body: switched_off: names Gone, which this row does not simulate',
		'body: switched_off: names Tick of Body, which Body does not send',
	]
}

// Every name that can be switched off can be read back, whatever YAML makes of it unquoted.
fn test_a_name_yaml_reads_as_something_else_is_read_back() {
	mut off := SwitchedOff{}
	for n in ['123', '7E0', '0x10', '_1', '1_0', '.5', 'End:', 'On', 'null', '~', "It's", 'a "b"',
		'a # b', '- x', ' pad ', 'Å'] {
		off = off.with_node(n, true).with_uds(n, true).with_message(n, n, true)
	}
	mut p := parse(off_yaml)!
	p.channels[0].switched_off = off
	assert parse(p.to_yaml())!.channels[0].switched_off == off
}

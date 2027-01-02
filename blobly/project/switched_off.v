// What of a row's simulation is switched off (`switched_off:`, v21): simulated ECUs, the
// diagnostic servers of ECUs, and single messages — the Simulation panel's ticks, kept in the
// project so they are as they were left when it is opened again, and so a run without the GUI
// simulates the same. Everything not named is on.
//
//     switched_off:
//       nodes: [Gateway]
//       uds: [Body]
//       messages:
//         - node: Door
//           names: [DoorState]
module project

import blobly.candb
import strings
import yaml

// SwitchedOff is one row's `switched_off:`. A row is copied into a run's workers and a copy shares
// its lists, so a change is a new value (with_node, with_uds, with_message), never one in place.
pub struct SwitchedOff {
pub:
	nodes    []string            // simulated ECUs that send and answer nothing
	uds      []string            // ECUs whose diagnostic server answers nothing
	messages map[string][]string // by ECU, the messages it does not send
}

pub fn (o SwitchedOff) is_empty() bool {
	return o.nodes.len == 0 && o.uds.len == 0 && o.messages.len == 0
}

// node is whether the whole ECU `name` is switched off.
pub fn (o SwitchedOff) node(name string) bool {
	return name in o.nodes
}

// server is whether the diagnostic server of ECU `name` is switched off by itself.
pub fn (o SwitchedOff) server(name string) bool {
	return name in o.uds
}

// answers is whether ECU `name`'s diagnostic server answers: neither it nor its ECU is switched
// off. An ECU switched on again comes back with its server as it was left.
pub fn (o SwitchedOff) answers(name string) bool {
	return !o.node(name) && !o.server(name)
}

// message is whether ECU `node`'s message `name` is switched off by itself.
pub fn (o SwitchedOff) message(node string, name string) bool {
	names := o.messages[node] or { return false }
	return name in names
}

// with_node is `o` with the ECU `name` switched off, or on.
pub fn (o SwitchedOff) with_node(name string, off bool) SwitchedOff {
	return SwitchedOff{
		...o
		nodes: with_name(o.nodes, name, off)
	}
}

// with_uds is `o` with the diagnostic server of ECU `name` switched off, or on.
pub fn (o SwitchedOff) with_uds(name string, off bool) SwitchedOff {
	return SwitchedOff{
		...o
		uds: with_name(o.uds, name, off)
	}
}

// with_message is `o` with ECU `node`'s message `name` switched off, or on.
pub fn (o SwitchedOff) with_message(node string, name string, off bool) SwitchedOff {
	mut messages := o.messages.clone()
	names := with_name(o.messages[node] or { []string{} }, name, off)
	if names.len > 0 {
		messages[node] = names
	} else {
		messages.delete(node)
	}
	return SwitchedOff{
		...o
		messages: messages
	}
}

// with_name is a new list of `names` with `name` in it, or not; sorted, so a file does not change
// with the order things were switched in.
fn with_name(names []string, name string, in_it bool) []string {
	mut out := names.filter(it != name)
	if in_it {
		out << name
	}
	out.sort()
	return out
}

// live_nodes is the row's simulated nodes that are not switched off.
pub fn (ch Channel) live_nodes() []NodeCfg {
	return ch.all_nodes().filter(!ch.switched_off.node(it.name))
}

// switched_off_notes is what the row's `switched_off:` names that is not there to switch off: a
// node the row does not simulate, and a message `db`, the row's databases merged, does not have
// that node send. Said, since the name may be one a database renamed, whose message is then sent.
pub fn (ch Channel) switched_off_notes(db candb.Database) []string {
	mut out := []string{}
	nodes := ch.all_nodes().map(it.name)
	mut named := ch.switched_off.nodes.clone()
	named << ch.switched_off.uds
	named << ch.switched_off.messages.keys()
	mut said := []string{}
	for n in named {
		if n !in nodes && n !in said {
			said << n
			out << '${ch.name}: switched_off: names ${n}, which this row does not simulate'
		}
	}
	for n, names in ch.switched_off.messages {
		if n !in nodes {
			continue
		}
		sent := db.messages_from(n).map(it.name)
		for m in names {
			if m !in sent {
				out << '${ch.name}: switched_off: names ${m} of ${n}, which ${n} does not send'
			}
		}
	}
	return out
}

// summary is a row's `switched_off:` in one line, '' where nothing is.
pub fn (o SwitchedOff) summary() string {
	mut parts := []string{}
	if o.nodes.len > 0 {
		parts << 'ECU ${o.nodes.join(', ')}'
	}
	if o.uds.len > 0 {
		parts << 'diagnostics of ${o.uds.join(', ')}'
	}
	mut nodes := o.messages.keys()
	nodes.sort()
	for n in nodes {
		parts << 'message ${o.messages[n].join(', ')} of ${n}'
	}
	return parts.join('; ')
}

fn parse_switched_off(v yaml.Any, what string) !SwitchedOff {
	if v is yaml.Null {
		return SwitchedOff{}
	}
	if v !is map[string]yaml.Any {
		return error('${what}: switched_off is a mapping of nodes, uds and messages')
	}
	mut o := SwitchedOff{
		nodes: text_list(v.value('nodes'), '${what}: switched_off: nodes')!
		uds:   text_list(v.value('uds'), '${what}: switched_off: uds')!
	}
	list := v.value('messages')
	if list is yaml.Null {
		return o
	}
	if list !is []yaml.Any {
		return error('${what}: switched_off: messages is a list of { node, names }')
	}
	for i, e in list.array() {
		at := '${what}: switched_off: messages item ${i + 1}'
		node := e.value('node')
		if node !is string || node.string() == '' {
			return error('${at} names no node')
		}
		for name in text_list(e.value('names'), '${at}: names')! {
			o = o.with_message(node.string(), name, true)
		}
	}
	return o
}

// text_list is str_list with every item text: YAML reads a bare `On` as a boolean, which would
// name another ECU than the file means.
fn text_list(v yaml.Any, what string) ![]string {
	for i, x in v.array() {
		if x !is string && x !is yaml.Null {
			return error('${what}: item ${i + 1} is not text (put it in quotes)')
		}
	}
	mut out := []string{}
	for s in str_list(v, what)! {
		out = with_name(out, s, true)
	}
	return out
}

fn write_switched_off(mut b strings.Builder, o SwitchedOff) {
	if o.is_empty() {
		return
	}
	b.writeln('    switched_off:')
	write_names(mut b, '      nodes:', '        - ', o.nodes)
	write_names(mut b, '      uds:', '        - ', o.uds)
	if o.messages.len > 0 {
		b.writeln('      messages:')
		mut nodes := o.messages.keys()
		nodes.sort()
		for n in nodes {
			b.writeln('        - node: ${yaml_quoted(n)}')
			write_names(mut b, '          names:', '            - ', o.messages[n])
		}
	}
}

// write_names quotes every name: one YAML reads as a number (`7E0`) would not be read back as text.
fn write_names(mut b strings.Builder, key string, item string, names []string) {
	if names.len == 0 {
		return
	}
	b.writeln(key)
	for n in names {
		b.writeln('${item}${yaml_quoted(n)}')
	}
}

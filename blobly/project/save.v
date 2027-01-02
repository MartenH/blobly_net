// project/save — serialize a Project back to the `.yml` schema (inverse of parse).
//
// Emits the per-channel simulated ECUs under `simulation:` (the new key that keeps
// the simulation workload visually separate from the bus config; `nodes:` stays a
// read-only alias on parse). Only meaningful fields are written so files stay clean,
// and the output round-trips through parse() — see save_test.v.
module project

import blobly.doip
import blobly.transport
import os
import strings

// to_yaml renders the project as a `.yml` document.
pub fn (p Project) to_yaml() string {
	mut b := strings.new_builder(1024)
	b.writeln('project:')
	b.writeln('  name: ${yaml_scalar(p.name)}')
	// the version THIS project needs, not blindly the newest: a file that uses no v3 feature stays
	// v2 so an older build still opens it without a 'newer format' flag (codex #269)
	b.writeln('  version: ${version_for(p)}')
	if p.under_test.len > 0 {
		b.writeln('  under_test: [${p.under_test.map(yaml_scalar(it)).join(', ')}]')
	}
	b.writeln('')
	b.writeln('buses:')
	for ch in p.channels {
		if ch.kind() == .lin {
			b.write_string(lin_row_yaml(ch))
			continue
		}
		// Effective adapter/address. adapter+address are the v2 source of truth (iface is
		// derived); but some callers (tests, defaults) instead set `iface` directly and leave
		// adapter/address at the struct default (vcan/vcan0 → `vcan0`). Only in THAT case does
		// the raw iface win — otherwise explicit v2 adapter/address stays authoritative (so a
		// `Channel{adapter:'virtual', address:'CAN1'}` isn't serialized as vcan0).
		mut adapter := ch.adapter
		mut address := ch.address
		if compose_iface(adapter, address) == 'vcan0' && ch.iface != 'vcan0' {
			adapter, address = decompose_iface(ch.iface)
		}
		b.writeln('  - name: ${yaml_scalar(ch.name)}')
		if ch.network != '' {
			b.writeln('    network: ${yaml_scalar(ch.network)}')
		}
		if col := ch.color {
			b.writeln('    color: ${color_text(col)}')
		}
		b.writeln('    adapter: ${adapter}')
		if address != '' {
			b.writeln('    address: ${yaml_scalar(address)}')
		}
		if ch.kind() == .can {
			b.writeln('    protocol: ${ch.typ}')
			b.writeln('    bitrate: ${ch.bitrate}')
		}
		if ch.fd {
			b.writeln('    fd: true')
			if ch.data_bitrate > 0 {
				b.writeln('    data_bitrate: ${ch.data_bitrate}')
			}
		}
		if ch.sample_point != 0 {
			b.writeln('    sample_point: ${num(ch.sample_point)}')
		}
		if ch.data_sample_point != 0 {
			b.writeln('    data_sample_point: ${num(ch.data_sample_point)}')
		}
		b.writeln('    mode: ${ch.mode}')
		if ch.listen_only {
			b.writeln('    listen_only: true')
		}
		if ch.j1939 {
			b.writeln('    j1939: true')
		}
		if ch.kind() == .can && !ch.builtin_uds {
			b.writeln('    builtin_uds: false')
		}
		if f := ch.fill {
			b.writeln('    fill: ${fill_yaml(f)}')
		}
		if n := ch.nm {
			cycle := if n.cycle_ms > 0 { ', cycle_ms: ${n.cycle_ms}' } else { '' }
			if n.ranged {
				ext := if n.ext && n.hi <= 0x7FF { ', ext: true' } else { '' }
				b.writeln('    nm: { lo: 0x${n.lo:X}, hi: 0x${n.hi:X}${ext}, timeout_ms: ${n.timeout_ms}${cycle} }')
			} else {
				b.writeln('    nm: { cycle_ms: ${n.cycle_ms} }')
			}
		}
		if ch.diagnostics.len > 0 {
			b.writeln('    diagnostics:')
			for d in ch.diagnostics {
				b.writeln('      - node: ${yaml_scalar(d.node)}')
				b.writeln('        odx: ${yaml_scalar(d.odx)}')
				b.writeln('        variant: ${yaml_scalar(d.variant)}')
				b.writeln('        tx: "0x${d.tx:X}"')
				b.writeln('        rx: "0x${d.rx:X}"')
			}
		}
		b.writeln('    enabled: ${ch.enabled}')
		if ch.timing.brp != 0 || ch.timing.tseg1 != 0 || ch.timing.tseg2 != 0 {
			b.writeln('    timing: { brp: ${ch.timing.brp}, tseg1: ${ch.timing.tseg1}, tseg2: ${ch.timing.tseg2}, sjw: ${ch.timing.sjw} }')
		}
		if ch.kind() == .someip && ch.group != '' {
			b.writeln('    group: ${yaml_scalar(ch.group)}')
		}
		if ch.kind() == .someip && ch.group != '' && ch.group_iface != '' {
			// quoted always: an interface may be named like a number (`001`), which YAML reads as one
			b.writeln('    group_iface: ${yaml_quoted(ch.group_iface)}')
		}
		if ch.kind() == .doip {
			b.writeln('    tester_address: "0x${ch.tester_addr:04X}"')
			b.writeln('    ecu_address: "0x${ch.ecu_addr:04X}"')
			if ch.vin != '' {
				b.writeln('    vin: ${yaml_scalar(ch.vin)}')
			}
			if ch.eid.len > 0 {
				b.writeln('    eid: ${hex_bytes(ch.eid)}')
			}
			// Written because they are READ. A field the parser takes and the writer drops is
			// deleted by the first save — an ECU configured `announce_count: 0` would come
			// back announcing three times, which is the opposite of what it was set to.
			if ch.announce_count != doip.announce_num_default {
				b.writeln('    announce_count: ${ch.announce_count}')
			}
			if ch.announce_interval != doip.announce_interval_default {
				b.writeln('    announce_interval_ms: ${ch.announce_interval}')
			}
			if ch.announce_to != '' {
				b.writeln('    announce_to: ${yaml_scalar(ch.announce_to)}')
			}
		}
		if ch.databases.len > 0 {
			b.writeln('    databases:')
			for d in ch.databases {
				b.writeln('      - ${yaml_scalar(d)}')
			}
		}
		if ch.manifest != '' {
			b.writeln('    manifest: ${yaml_scalar(ch.manifest)}')
		}
		if ch.learned != '' {
			b.writeln('    learned: ${yaml_scalar(ch.learned)}')
		}
		// verify: MUST be written back, like protect: and uds: before it. A field the parser
		// reads and the writer drops loads configured and saves empty, so the checks on the ECU
		// under test silently disappear the first time the project is saved.
		if ch.verify.len > 0 {
			b.writeln('    verify:')
			for pr in ch.verify {
				b.writeln('      - ${protect_inline(pr)}')
			}
		}
		if ch.simulate.len > 0 {
			b.writeln('    simulate:')
			for s in ch.simulate {
				b.writeln('      - ${yaml_scalar(s)}')
			}
		}
		write_switched_off(mut b, ch.switched_off)
		if ch.nodes.len > 0 {
			b.writeln('    simulation:')
			for node in ch.nodes {
				b.writeln('      - name: ${yaml_scalar(node.name)}')
				if node.signals.len > 0 {
					b.writeln('        signals:')
					for g in node.signals {
						b.writeln('          - ${gen_inline(g)}')
					}
				}
				if node.responses.len > 0 {
					b.writeln('        responses:')
					for r in node.responses {
						b.writeln('          - { request: "0x${r.request:X}", response: "0x${r.response:X}", byte: ${r.byte}, add: ${r.add} }')
					}
				}
				// Like `protect` below: a field the parser reads and the writer drops loads
				// configured and saves empty, so the diagnostic addresses silently revert to
				// the channel default and the tester talks to a different ECU than yesterday.
				if u := node.uds {
					b.writeln('        uds:')
					// A DoIP node has no CAN identifiers — it is addressed by the channel's
					// logical pair. Writing them unconditionally turned a deliberately absent
					// pair into `rx: "0x0"` / `tx: "0x0"` on the first save, so the tool's own
					// output then tripped its own "rx/tx are ignored here" warning.
					if ch.kind().nodes_have_can_ids() {
						b.writeln('          rx: "0x${u.rx:X}"')
						b.writeln('          tx: "0x${u.tx:X}"')
						if u.functional != 0 {
							b.writeln('          functional: "0x${u.functional:X}"')
						}
					}
					if u.session != 1 {
						b.writeln('          session: ${u.session}')
					}
					if u.tx_dl != 0 {
						b.writeln('          tx_dl: ${u.tx_dl}')
					}
					if u.dids.len > 0 || 'dids' in u.bad_entries {
						b.writeln('          dids:')
						for e in u.bad_entries['dids'] or { []string{} } {
							b.writeln('            - ${e}') // not a mapping: malformed, as written
						}
						for d in u.dids {
							id := if t := d.id_text { yaml_flow_scalar(t) } else { '"0x${d.id:X}"' }
							// a text given beside bytes is not served, but it is the file's
							text := if d.text != '' { ', text: ${yaml_flow_scalar(d.text)}' } else { '' }
							if d.bytes.len > 0 {
								hex := d.bytes.map('${it:02X}').join(' ')
								b.writeln('            - { id: ${id}, bytes: "${hex}"${text} }')
							} else if bad := d.bad_bytes {
								// malformed: written back as YAML read it, so it stays malformed
								b.writeln('            - { id: ${id}, bytes: ${bad}${text} }')
							} else {
								// ALWAYS quoted: yaml_scalar's rules are for block scalars and
								// only inspect the first character, so "ACME,INC" came out bare
								// inside { } and the comma started another flow entry — the
								// project then failed to reopen, or reopened truncated.
								b.writeln('            - { id: ${id}, text: ${yaml_flow_scalar(d.text)} }')
							}
						}
					}
					if u.dtcs.len > 0 || 'dtcs' in u.bad_entries {
						b.writeln('          dtcs:')
						for e in u.bad_entries['dtcs'] or { []string{} } {
							b.writeln('            - ${e}') // not a mapping: malformed, as written
						}
						for t in u.dtcs {
							code := if c := t.code_text { yaml_flow_scalar(c) } else { '"0x${t.code:06X}"' }
							b.writeln('            - { code: ${code}, status: ${t.status} }')
						}
					}
					if u.io.len > 0 || 'io' in u.bad_entries {
						b.writeln('          io:')
						for e in u.bad_entries['io'] or { []string{} } {
							b.writeln('            - ${e}') // not a mapping: malformed, as written
						}
						for x in u.io {
							id := if t := x.id_text { yaml_flow_scalar(t) } else { '"0x${x.id:X}"' }
							b.writeln('            - { id: ${id}, size: ${x.size} }')
						}
					}
					if u.memory.len > 0 || 'memory' in u.bad_entries {
						b.writeln('          memory:')
						for e in u.bad_entries['memory'] or { []string{} } {
							b.writeln('            - ${e}') // not a mapping: malformed, as written
						}
						for m in u.memory {
							addr := if m.address_text != '' {
								yaml_flow_scalar(m.address_text)
							} else {
								'"0x${m.address:X}"'
							}
							b.writeln('            - { address: ${addr}, size: ${m.size} }')
						}
					}
					if u.routines.len > 0 || 'routines' in u.bad_entries {
						b.writeln('          routines:')
						for e in u.bad_entries['routines'] or { []string{} } {
							b.writeln('            - ${e}') // not a mapping: malformed, as written
						}
						for r in u.routines {
							mut kv := [if text := r.id_text {
								'id: ${yaml_flow_scalar(text)}'
							} else {
								'id: "0x${r.id:X}"'
							}]
							for name, a in {
								'start':   r.start
								'stop':    r.stop
								'results': r.results
							} {
								if bs := a {
									kv << '${name}: "${bs.map('${it:02X}').join(' ')}"'
								} else if text := r.bad[name] {
									kv << '${name}: ${text}'
								}
							}
							b.writeln('            - { ${kv.join(', ')} }')
						}
					}
					for key in ['dids', 'dtcs', 'io', 'memory', 'routines'] {
						if text := u.bad_lists[key] {
							b.writeln('          ${key}: ${text}')
						}
					}
				}
				// Protection MUST be written back. A field the parser reads and the writer drops
				// is worse than one that was never supported: the project loads protected, saves
				// unprotected, and the next run transmits frames the ECU rejects — with the
				// config that would explain it already gone from the file.
				if node.protect.len > 0 {
					b.writeln('        protect:')
					for pr in node.protect {
						b.writeln('          - ${protect_inline(pr)}')
					}
				}
				if nn := node.nm {
					mut parts := []string{}
					if nn.id >= 0 {
						parts << 'id: 0x${nn.id:X}'
						if nn.ext && nn.id <= 0x7FF {
							parts << 'ext: true'
						}
					}
					if nn.nid >= 0 {
						parts << 'nid: 0x${nn.nid:02X}'
					}
					b.writeln('        nm: { ${parts.join(', ')} }')
				}
			}
		}
		if ch.senders.len > 0 {
			b.writeln('    senders:')
			for s in ch.senders {
				b.writeln('      - name: ${yaml_scalar(s.name)}')
				if s.key != '' {
					b.writeln('        key: ${yaml_scalar(s.key)}')
				}
				if s.message != '' {
					b.writeln('        message: ${yaml_scalar(s.message)}')
				}
				if s.id != 0 {
					b.writeln('        id: "0x${s.id:X}"')
				}
				if s.ext {
					b.writeln('        extended: true')
				}
				if s.data.len > 0 {
					b.writeln('        data: ${hex_bytes(s.data)}')
				}
				if s.bus != '' {
					b.writeln('        bus: ${yaml_scalar(s.bus)}')
				}
				b.writeln('        trigger: ${s.trigger}')
				if s.trigger == 'cyclic' && s.cycle_ms > 0 {
					b.writeln('        cycle_ms: ${s.cycle_ms}')
				}
				if s.format != .wire {
					b.writeln('        format: ${transport.frame_format_names[int(s.format)]}')
				}
				if f := s.fill {
					b.writeln('        fill: ${fill_yaml(f)}')
				}
				if s.signals.len > 0 {
					b.writeln('        signals:')
					for sg in s.signals {
						// The static `value` is written ALWAYS, waveform or not: it is the value the
						// signal falls back to (source removed, or a source that cannot be
						// evaluated), so dropping it on save turned a configured fallback into 0
						// on the next open. The waveform's own params follow it, the same
						// vocabulary a simulated ECU's signal uses.
						mut parts := 'name: ${sg.name}, value: ${num(sg.value)}'
						if sg.wave.typ != '' {
							parts += ', type: ${sg.wave.typ}' + gen_params_inline(sg.wave)
						}
						b.writeln('          - { ${parts} }')
					}
				}
			}
		}
		if replay := ch.replay {
			b.writeln('    replay:')
			b.writeln('      source: ${yaml_scalar(replay.source)}')
			if replay.bus != '' {
				b.writeln('      bus: ${yaml_scalar(replay.bus)}')
			}
			if replay.exclude.len > 0 {
				b.writeln('      exclude: [${replay.exclude.map(yaml_scalar(it)).join(', ')}]')
			}
			if replay.withhold.len > 0 {
				b.writeln('      withhold: [${replay.withhold.map("'${it.str()}'").join(', ')}]')
			}
			b.writeln('      speed: ${num(replay.speed)}')
			b.writeln('      loop: ${replay.repeat}')
		}
	}
	return b.str()
}

// save writes the project to a `.yml` file.
pub fn (p Project) save(path string) ! {
	os.write_file(path, p.to_yaml())!
}

// gen_inline renders one signal generator as a compact flow mapping, emitting only
// the params relevant to its type (matching the hand-written demo style).
fn gen_inline(g GenCfg) string {
	return '{ name: ${g.signal}, type: ${g.typ}' + gen_params_inline(g) + ' }'
}

// gen_params_inline is the type-specific half of a generator entry: ", k: v" for exactly the
// params that type reads. Shared so a simulated ECU's signal and a generator's write the same
// vocabulary (the generator prefixes its own name/value, which it keeps as the fallback).
fn gen_params_inline(g GenCfg) string {
	mut parts := []string{}
	for p in wave_params(g.typ) {
		parts << '${p}: ${num(g.param(p))}'
	}
	if parts.len == 0 {
		return ''
	}
	return ', ' + parts.join(', ')
}

// yaml_scalar renders a string as a YAML scalar, double-quoting it when a bare value would
// be misparsed — empty, a leading indicator char (so a bracketed IPv6 address `[::1]:13400`
// stays a scalar and isn't read as flow syntax), an embedded `: ` / ` #`, a newline, or a
// trailing space. Plain values (can0, PCAN_USBBUS1, 127.0.0.1:13400, paths) pass through bare.
// yaml_flow_scalar quotes unconditionally, for values written inside a `{ ... }` flow mapping
// where a bare comma, brace or bracket would be read as structure rather than text.
// protect_inline renders one protection entry as a flow mapping. Shared by a node's `protect:`
// and a channel's `verify:` — the same shape from opposite ends of the wire, so one writer.
fn protect_inline(pr ProtectCfg) string {
	mut parts := ['message: ${yaml_flow_scalar(pr.message)}']
	if mid := pr.id {
		parts << 'id: "0x${mid:X}"'
	}
	if mext := pr.extended {
		parts << 'extended: ${mext}'
	}
	if pr.counter != '' {
		parts << 'counter: ${yaml_flow_scalar(pr.counter)}'
	}
	if pr.crc != '' {
		parts << 'crc: ${yaml_flow_scalar(pr.crc)}'
		parts << 'profile: ${yaml_flow_scalar(pr.profile)}'
	}
	if id := pr.data_id {
		parts << 'data_id: ${id}' // written even when 0 — it is a real id
	}
	if pr.data_id_mode != '' {
		parts << 'data_id_mode: ${yaml_flow_scalar(pr.data_id_mode)}'
	}
	if pr.window_malformed {
		if t := pr.offset_text {
			parts << 'offset: ${yaml_flow_scalar(t)}'
		}
		if t := pr.length_text {
			parts << 'length: ${yaml_flow_scalar(t)}'
		}
	} else {
		if off := pr.offset {
			parts << 'offset: ${off}'
		}
		if n := pr.length {
			parts << 'length: ${n}'
		}
	}
	return '{ ${parts.join(', ')} }'
}

// yaml_flow_scalar: `s` as a double-quoted YAML scalar, a control character escaped, since one
// written as it is (a newline) is folded into a space when read back
fn yaml_flow_scalar(s string) string {
	mut b := strings.new_builder(s.len + 2)
	b.write_u8(`"`)
	for c in s.bytes() {
		match c {
			`\\` { b.write_string('\\\\') }
			`"` { b.write_string('\\"') }
			`\n` { b.write_string('\\n') }
			`\t` { b.write_string('\\t') }
			`\r` { b.write_string('\\r') }
			else {
				if c < 0x20 || c == 0x7F {
					b.write_string('\\u00${c:02X}')
				} else {
					b.write_u8(c)
				}
			}
		}
	}
	b.write_u8(`"`)
	return b.str()
}

fn yaml_scalar(s string) string {
	if s == '' {
		return '""'
	}
	indicators := '[]{},#&*!|>\'"%@?:- '
	// ANY `#`, not only ` #`: vlib's yaml reads `net.arxml#Body` as `net.arxml` and a comment,
	// which the YAML spec does not (docs/known_issues.md)
	// a name spelled like YAML's null reads back as no value, one spelled like a boolean as
	// `true` or `false`
	needs := s[0] in indicators.bytes() || s.contains(': ') || s.contains('#')
		|| s.contains('\n') || s[s.len - 1] == ` `
		|| s.to_lower() in ['null', 'true', 'false', 'yes', 'no', 'on', 'off'] || s == '~'
	if !needs {
		return s
	}
	return yaml_quoted(s)
}

// yaml_quoted is `s` as a double-quoted YAML string, read back as the same text whatever it holds.
fn yaml_quoted(s string) string {
	return '"' + s.replace('\\', '\\\\').replace('"', '\\"') + '"'
}

// hex_bytes renders a raw payload as space-separated hex (round-trips through
// parse_hex_bytes): [0xDE,0xAD] -> "DE AD".
fn hex_bytes(data []u8) string {
	mut parts := []string{}
	for b in data {
		parts << '${b:02X}'
	}
	return parts.join(' ')
}

// num formats an f64 without a trailing `.0` when it's integral (cleaner files).
fn num(v f64) string {
	if v == f64(int(v)) {
		return '${int(v)}'
	}
	return '${v}'
}

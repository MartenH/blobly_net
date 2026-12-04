module telem

// What a dump and its target say about the manifest a host names the dump's lanes from.
//
// Nothing in a record says which build the manifest came from, and a stale one does not fail: it
// names the handlers it knows and leaves the rest as numbers, and where an id was reassigned it
// names the old handler, which looks right. So two independent checks, either one enough:
//   - check_dump: the dump's own records against the manifest — handler and thread ids it does not
//     name, and handlers recorded on another core than the manifest gives them;
//   - judge_ident: the identity the image reports for op_ident against the manifest's `ident` row,
//     which also catches a manifest that names every id but means other handlers by them.
// Both live here so the Trace Chart and cmd/trace_dump read a dump the same way.

// DumpCheck is where a dump contradicts the manifest it is read with. Empty = no contradiction,
// which is not proof the manifest is right (an id reassigned on the same core is invisible here).
pub struct DumpCheck {
pub:
	unnamed_handlers []u16 // FB ids recorded that the manifest has no row for, ascending
	wrong_core       []u16 // FB ids recorded in another core's block than the manifest's core, ascending
	unnamed_threads  []u32 // tkey(core, id) of thread ids recorded that the manifest does not name, ascending
}

// check_dump reads every record of a dump's blocks against the manifest.
pub fn (m &Manifest) check_dump(blocks []Block) DumpCheck {
	mut unnamed := map[u16]bool{}
	mut wrong := map[u16]bool{}
	mut threads := map[u32]bool{}
	for b in blocks {
		for br in b.records {
			r := br.rec
			match r.kind() {
				kind_fb {
					if h := m.lookup(r.id()) {
						if h.core != b.core {
							wrong[r.id()] = true
						}
					} else {
						unnamed[r.id()] = true
					}
				}
				kind_thread {
					// id 0 is idle, which no manifest lists
					k := tkey(b.core, r.id())
					if r.id() != 0 && k !in m.by_tid {
						threads[k] = true
					}
				}
				else {} // an ISR's id is its vector, and CONTROL records are framing
			}
		}
	}
	mut u := unnamed.keys()
	u.sort()
	mut w := wrong.keys()
	w.sort()
	mut t := threads.keys()
	t.sort()
	return DumpCheck{
		unnamed_handlers: u
		wrong_core:       w
		unnamed_threads:  t
	}
}

// clean reports a dump that contradicts its manifest nowhere.
pub fn (c DumpCheck) clean() bool {
	return c.unnamed_handlers.len == 0 && c.wrong_core.len == 0 && c.unnamed_threads.len == 0
}

// notes says each contradiction in one line, naming the ids (as ranges) and, for a handler on the
// wrong core, what the manifest calls it and where it puts it.
pub fn (c DumpCheck) notes(m &Manifest) []string {
	mut out := []string{}
	if c.unnamed_handlers.len > 0 {
		out << 'the dump records ${c.unnamed_handlers.len} handler id(s) the manifest does not name (${id_ranges(c.unnamed_handlers)}) — the manifest names ${m.handlers.len}'
	}
	if c.wrong_core.len > 0 {
		mut each := []string{}
		for id in c.wrong_core {
			h := m.lookup(id) or { continue }
			each << 'id ${id} (${h.name()}, core ${h.core} in the manifest)'
		}
		out << 'handler(s) recorded on another core than the manifest gives them: ${each.join(', ')}'
	}
	if c.unnamed_threads.len > 0 {
		mut each := []string{}
		for k in c.unnamed_threads {
			each << 'c${k >> 16} t${k & 0xffff}'
		}
		out << 'thread id(s) the manifest does not name: ${each.join(', ')}'
	}
	return out
}

// id_ranges writes ascending ids with runs collapsed: [1, 3, 4, 5, 9] -> "1, 3–5, 9".
pub fn id_ranges(ids []u16) string {
	mut parts := []string{}
	mut i := 0
	for i < ids.len {
		mut j := i
		for j + 1 < ids.len && ids[j + 1] == ids[j] + 1 {
			j++
		}
		parts << if j == i { '${ids[i]}' } else { '${ids[i]}–${ids[j]}' }
		i = j + 1
	}
	return parts.join(', ')
}

// IdentVerdict is the image's op_ident answer held against the manifest.
pub enum IdentVerdict {
	same       // the manifest this image was generated with
	different  // not this image's manifest: another identity, or (unstamped) another handler count
	unreported // the image reports no identity (built before op_ident, or never told one)
	unstamped  // the image reports one, the manifest carries none, and their handler counts agree
}

// judge_ident holds an answer against the manifest. A manifest from before the `ident` row is
// still judged by its handler count, since a count that differs is enough to know it is stale.
pub fn (m &Manifest) judge_ident(r IdentRsp) IdentVerdict {
	if r.result != result_ok {
		return .unreported
	}
	if !m.has_ident {
		return if int(r.handlers) != m.handlers.len { .different } else { .unstamped }
	}
	// the count too: a manifest whose rows were edited under its identity row cannot be the image's
	return if r.ident == m.ident && int(r.handlers) == m.handlers.len { .same } else { .different }
}

// ident_text says the verdict in one line.
pub fn (m &Manifest) ident_text(r IdentRsp) string {
	mine := if m.has_ident { 'has 0x${m.ident:08x}' } else { 'has no identity' }
	return match m.judge_ident(r) {
		.same {
			'manifest matches the image (0x${r.ident:08x}, ${r.handlers} handlers)'
		}
		.different {
			'manifest is NOT the one this image was generated with: the image has 0x${r.ident:08x} and ${r.handlers} handlers, the manifest ${mine} and ${m.handlers.len} — regenerate it from the build on the board; lane names are not trustworthy'
		}
		.unreported {
			image_ident_text(r)
		}
		.unstamped {
			'the image reports 0x${r.ident:08x} and ${r.handlers} handlers; this manifest carries no identity (generated before the ident row) but names as many'
		}
	}
}

// ident_unanswered is what a host says when op_ident got no answer: a node without trace, or one
// on another bus — and from it nothing about the manifest.
pub const ident_unanswered = 'the target did not answer op_ident — whether the manifest is this image\'s is unknown'

// image_ident_text says what an answer reports with no manifest to hold it against.
pub fn image_ident_text(r IdentRsp) string {
	return match r.result {
		result_ok {
			'the image was generated with manifest 0x${r.ident:08x} (${r.handlers} handlers)'
		}
		result_bad_opcode {
			'the image does not report which manifest it was generated with (built before op_ident)'
		}
		result_unsupported {
			'the image\'s trace module was given no manifest identity (its runner does not call set_ident)'
		}
		else {
			'the image reports no manifest identity (result ${r.result})'
		}
	}
}

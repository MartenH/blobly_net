module arxmodel

import flatxml
import hash.fnv1a

// The checks the specification's merge asks for that flatxml's merge does not make: short names
// that differ only in case ([constr_2508]), and a non-splittable role repeated in several
// fragments that is not repeated identically ([constr_2524], [TPS_GST_00447]). And the ordered
// split flatxml's merge reports is settled here: flatxml takes documents that give the same items
// by key in the same order as one list, and what it still reports is a split only where the
// documents give the role differently by content. One check is the policy's own,
// not the specification's: the elements it names are given by every fragment of their parent.

// content_mark starts a content key: a separator no text can hold, so a content key is never a
// name's, and paths show such an item by its place rather than by its key.
pub const content_mark = '\x1d'

// ContentHashes is a hash of each element's content, computed once per element, bottom up: its
// name, its attributes (sorted; those that may differ left out), its own text runs and its
// children's hashes. Only elements of repeated roles, and what is below them, are hashed.
@[heap]
pub struct ContentHashes {
	ignore []string
	nm     Naming // how the merge names the documents' elements
mut:
	// the identities (expanded names) of attributes any document spells by an ignored name, so
	// one ignored is ignored however another document spells it, as the merge ignores it
	ignored map[string]bool
	doc_of  map[voidptr]int // a document -> its number here
	hashes  [][]u64         // per document number, per node: the hash, 0 until computed
	// per document number, per node: 1 + its repeat key's index in key_strs, 0 until made (an
	// array of u32 the collector does not scan, made on the document's first key; the keys
	// themselves only for the items that have one)
	key_at   [][]u32
	key_strs []string
	names    map[voidptr][]u64 // per name table: each name's hash, 0 until computed
	// repeat_key's scratch, kept between parents: one parent's items, (hash, position) each
	sibs []HashAt
	// ordered_alike's scratch: the items of the first fragment that gives a role
	seq []u64
	// hash_at's scratch: one element's attributes, a hash each
	attr_hs []u64
	// slot's last answer: most calls ask for the document of the call before
	last_doc  voidptr
	last_slot int
}

// HashAt is an item's content hash and its place among its parent's children.
struct HashAt {
	h   u64
	pos int
	c   u32
}

fn compare_hash_at(a &HashAt, b &HashAt) int {
	if a.h != b.h {
		return if a.h < b.h { -1 } else { 1 }
	}
	return a.pos - b.pos
}

pub fn new_content_hashes(ignore []string, nm Naming) &ContentHashes {
	return &ContentHashes{
		ignore: ignore.clone()
		nm:     nm
	}
}

// observe_ignored records, in every document of the models, the identity of each attribute
// spelled by an ignored name: what the merge ignores in every contribution.
pub fn (mut ch ContentHashes) observe_ignored(models []&Model) {
	ch.ignored = ignored_identities(ch.ignore, models)
}

// ignored_identities are the identities (expanded names) of the attributes any document of the
// models spells by an ignored name: one ignored is ignored however another document spells it.
fn ignored_identities(ignore []string, models []&Model) map[string]bool {
	mut out := map[string]bool{}
	if ignore.len == 0 {
		return out
	}
	for m in models {
		for d in m.set.docs {
			for a in 0 .. d.attr_tag.len {
				if d.attr_name(u32(a)) in ignore {
					out[d.tab.name(d.attr_id(u32(a)))] = true
				}
			}
		}
	}
	return out
}

fn mix(h u64, x u64) u64 {
	return (h ^ x) * u64(0x100000001b3)
}

fn (mut ch ContentHashes) slot(d &flatxml.Doc) int {
	if voidptr(d) == ch.last_doc && ch.last_doc != unsafe { nil } {
		return ch.last_slot
	}
	if k := ch.doc_of[voidptr(d)] {
		ch.last_doc, ch.last_slot = voidptr(d), k
		return k
	}
	k := ch.hashes.len
	ch.last_doc, ch.last_slot = voidptr(d), k
	ch.doc_of[voidptr(d)] = k
	ch.hashes << []u64{len: d.tag.len}
	ch.key_at << []u32{}
	return k
}

// hash is the content hash of element n.
pub fn (mut ch ContentHashes) hash(n flatxml.Node) u64 {
	return ch.hash_at(ch.slot(n.doc), n.doc, n.i)
}

fn (mut ch ContentHashes) hash_at(k int, d &flatxml.Doc, i u32) u64 {
	if ch.hashes[k][i] != 0 {
		return ch.hashes[k][i]
	}
	mut h := mix(u64(0xcbf29ce484222325), ch.name_hash(d, i))
	// attributes, each `identity=value` hashed without making the string, the hashes sorted so
	// the order written does not count
	lo, hi := d.attr_range(i)
	if hi > lo {
		ch.attr_hs.clear()
		for a := lo; a < hi; a++ {
			name := d.attr_name(a)
			id := d.tab.name(d.attr_id(a))
			if name !in ch.ignore && id !in ch.ignore && id !in ch.ignored && !d.is_ns_decl(a) {
				// by its identity (an expanded name in a namespace), as the merge compares it
				ch.attr_hs << attr_hash(id, d.attr_value(a))
			}
		}
		ch.attr_hs.sort()
		for x in ch.attr_hs {
			h = mix(h, x)
		}
	}
	// own text, run by run in its slot among the children (indentation alone is no text), and
	// the children
	if d.text_len[i] != 0 {
		h = mix_text(h, 0, d, i)
	}
	mut slot := u64(0)
	mut c := d.first_child(i)
	for c != flatxml.no_node {
		if d.is_text(c) {
			h = mix_text(h, slot, d, c)
		} else if d.is_element(c) {
			slot++
			h = mix(h, ch.hash_at(k, d, c))
		}
		c = d.next_sibling(c)
	}
	if h == 0 {
		h = 1
	}
	ch.hashes[k][i] = h
	return h
}

// name_hash is the hash of a node's name as the merge names it, once per name of a table.
fn (mut ch ContentHashes) name_hash(d &flatxml.Doc, i u32) u64 {
	t := voidptr(d.tab)
	tag := ch.nm.tag(d, i)
	mut hs := ch.names[t] or { []u64{} }
	if tag < hs.len && hs[tag] != 0 {
		return hs[tag]
	}
	if tag >= hs.len {
		hs = []u64{len: int(tag) * 2 + 64}
		old := ch.names[t] or { []u64{} }
		for j, x in old {
			hs[j] = x
		}
	}
	h := fnv1a.sum64_string(d.tab.name(tag))
	hs[tag] = h
	ch.names[t] = hs
	return h
}

// attr_hash is the FNV-1a hash of `id=value`, made without the string.
fn attr_hash(id string, value string) u64 {
	mut h := u64(0xcbf29ce484222325)
	for i in 0 .. id.len {
		h = (h ^ unsafe { id.str[i] }) * u64(0x100000001b3)
	}
	h = (h ^ `=`) * u64(0x100000001b3)
	for i in 0 .. value.len {
		h = (h ^ unsafe { value.str[i] }) * u64(0x100000001b3)
	}
	return h
}

// mix_text mixes a text node's (or an element's own) text into h, in its slot: text that is only
// white space (indentation) is none.
fn mix_text(h u64, slot u64, d &flatxml.Doc, i u32) u64 {
	raw := d.text_raw(i)
	mut blank := true
	// i < raw.len: no checked index per byte
	for k in 0 .. raw.len {
		b := unsafe { raw.str[k] }
		if b != ` ` && b != `\n` && b != `\t` && b != `\r` {
			blank = false
			break
		}
	}
	if blank {
		return h
	}
	return mix(mix(h, slot), fnv1a.sum64_string(d.text(i).trim_space()))
}

// repeat_key is an unkeyed item's key in a repeated role: its parent's name, its content's hash, and how many
// siblings of the role with that content come before it, so a document's own duplicates stay
// apart while an identical repetition in another document is the same items.
fn (mut ch ContentHashes) repeat_key(n flatxml.Node, children []string) string {
	k := ch.slot(n.doc)
	if ch.key_at[k].len == 0 {
		ch.key_at[k] = []u32{len: n.doc.tag.len}
	}
	if ch.key_at[k][n.i] != 0 {
		return ch.key_strs[ch.key_at[k][n.i] - 1]
	}
	// every child of the role under this parent, keyed at once; identical ones numbered in
	// the order written, by sorting (hash, position) pairs in a scratch list, not by a map
	d := n.doc
	p := d.parent[n.i]
	pname := ch.nm.name(d, p)
	ch.sibs.clear()
	mut c := d.first_child(p)
	mut pos := 0
	for c != flatxml.no_node {
		if d.is_element(c) && (children.len == 0 || ch.nm.name(d, c) in children) {
			ch.sibs << HashAt{ch.hash_at(k, d, c), pos, c}
			pos++
		}
		c = d.next_sibling(c)
	}
	ch.sibs.sort_with_compare(compare_hash_at)
	mut before := 0
	for x, sb in ch.sibs {
		before = if x > 0 && ch.sibs[x - 1].h == sb.h { before + 1 } else { 0 }
		ch.key_strs << content_key(pname, sb.h, before)
		ch.key_at[k][sb.c] = u32(ch.key_strs.len)
	}
	if ch.key_at[k][n.i] == 0 {
		ch.key_strs << content_key(pname, ch.hash_at(k, d, n.i), 0)
		ch.key_at[k][n.i] = u32(ch.key_strs.len)
	}
	return ch.key_strs[ch.key_at[k][n.i] - 1]
}

// content_key is a content key: the parent's name (keys are unique in a scope, which may hold
// several single holders), the content's hash, and the identical siblings before it.
fn content_key(parent string, h u64, before int) string {
	// written into one buffer of its length: `${content_mark}${parent}${key_sep}${h:016x}
	// ${key_sep}${before}`, as interpolation would, without its intermediate strings
	nb := if before == 0 { 1 } else { decimal_len(before) }
	n := content_mark.len + parent.len + 1 + 16 + 1 + nb
	mut b := []u8{len: n}
	mut at := 0
	b[at] = content_mark[0]
	at++
	unsafe { vmemcpy(&b[at], parent.str, parent.len) }
	at += parent.len
	b[at] = flatxml.key_sep[0]
	at++
	for i in 0 .. 16 {
		b[at + 15 - i] = '0123456789abcdef'[int((h >> (4 * i)) & 0xf)]
	}
	at += 16
	b[at] = flatxml.key_sep[0]
	at++
	mut v := before
	for i := n - 1; i >= at; i-- {
		b[i] = u8(`0` + v % 10)
		v /= 10
	}
	return b.bytestr()
}

fn decimal_len(v int) int {
	mut n := 0
	mut x := v
	for x > 0 {
		n++
		x /= 10
	}
	return n
}

// with_repeat_keys is a rule set whose unkeyed rules of repeated roles key their items by their
// content, so an identical repetition is one item.
pub fn with_repeat_keys(rs flatxml.RuleSet, repeat []int, mut ch ContentHashes) flatxml.RuleSet {
	if repeat.len == 0 {
		return rs
	}
	mut rules := rs.rules.clone()
	for k in repeat {
		if k < rules.len && rules[k].key.len == 0 && rules[k].key_fn == none
			&& rules[k].keyer == none && !rules[k].single {
			rules[k] = flatxml.Rule{
				...rules[k]
				keyer: flatxml.Keyer(&RepeatKeys{
					children: rules[k].children.clone()
					ch:       ch
				})
			}
		}
	}
	return flatxml.RuleSet{
		...rs
		rules: rules
	}
}

// RepeatKeys keys the unkeyed items of one repeated role by their content (`repeat_key`).
struct RepeatKeys {
	children []string
mut:
	ch &ContentHashes = unsafe { nil }
}

fn (r &RepeatKeys) key(n flatxml.Node) ?string {
	mut ch := r.ch
	return ch.repeat_key(n, r.children)
}

// merge_rules is the rule set a merge of the models applies: value keys for identity roles, and
// content keys (by ch) for repeated roles.
pub fn (f &Flat) merge_rules(models []&Model, mut ch ContentHashes) flatxml.RuleSet {
	return with_repeat_keys(with_value_keys(f.rules, f.value_keys(models)), f.repeat_rules, mut
		ch)
}

// ignored_problem reports whether a merge problem lies in content the merge does not compare.
fn ignored_problem(v &flatxml.Merged, pr flatxml.Problem, ignored []string) bool {
	if ignored.len == 0 {
		return false
	}
	if pr.what in ignored {
		return true
	}
	return in_ignored(v.node(pr.node), ignored)
}

// in_ignored reports whether a node is, or lies in, an element not compared.
fn in_ignored(n flatxml.MNode, ignored []string) bool {
	mut cur := n
	for cur.ok() {
		if cur.name() in ignored {
			return true
		}
		cur = cur.parent()
	}
	return false
}

// short_name_parts is, for each rule whose key has a short name, the key part that is it; -1 for
// the others (keys of values, of content, of a definition).
fn short_name_parts(rules flatxml.RuleSet) []int {
	mut out := []int{cap: rules.rules.len}
	for r in rules.rules {
		out << if r.key_fn != none || r.keyer != none { -1 } else { r.key.index(short_name) }
	}
	return out
}

// case_only_findings are the children of one parent whose short names differ only in case:
// short names are unique ignoring case ([constr_2508]), compared as written by this policy.
// ShortAt is a short name and its place in a node's list of them.
struct ShortAt {
	s string
	j int
}

fn compare_short_fold(a &ShortAt, b &ShortAt) int {
	return fold_cmp(a.s, b.s)
}

// fold_cmp orders two strings by their bytes in ASCII lower case.
fn fold_cmp(a string, b string) int {
	n := if a.len < b.len { a.len } else { b.len }
	// i < n <= both lengths: no checked index per byte
	for i in 0 .. n {
		mut x := unsafe { a.str[i] }
		mut y := unsafe { b.str[i] }
		if x >= `A` && x <= `Z` {
			x += 32
		}
		if y >= `A` && y <= `Z` {
			y += 32
		}
		if x != y {
			return if x < y { -1 } else { 1 }
		}
	}
	return a.len - b.len
}

// key_part is part `part` of a key, its parts separated by key_sep (as split would give it, ''
// past the last), as a view of the key.
fn key_part(key string, part int) string {
	mut start := 0
	mut k := 0
	// the separators found by memchr, not by a checked index per byte
	for start <= key.len {
		rest := key.len - start
		at := if rest == 0 {
			unsafe { nil }
		} else {
			unsafe { C.memchr(key.str + start, flatxml.key_sep[0], rest) }
		}
		end := if at == unsafe { nil } { key.len } else { int(u64(at) - u64(key.str)) }
		if k == part {
			return unsafe { tos(key.str + start, end - start) }
		}
		if at == unsafe { nil } {
			break
		}
		k++
		start = end + 1
	}
	return ''
}

fn case_only_findings(mut v flatxml.Merged, ix &PathIndex, rules flatxml.RuleSet, p Policy) []Finding {
	parts := short_name_parts(rules)
	mut out := []Finding{}
	// one node's short names, their children and their order ignoring case: lists kept
	// between nodes, as most nodes have none of the clash looked for
	mut shorts := []string{}
	mut ids := []u32{}
	mut folded := []ShortAt{}
	for i in 0 .. v.len() {
		n := v.node(u32(i))
		if n.child_count() < 2 {
			continue
		}
		// the short names of the children whose rule keys by one
		shorts.clear()
		ids.clear()
		for c in n.children() {
			// a child of a keyed rule missing its key has no short name to compare
			if !c.keyed() {
				continue
			}
			k := c.rule_number() or { continue }
			part := parts[k]
			if part < 0 {
				continue
			}
			sn := key_part(c.key(), part)
			if sn != '' {
				shorts << sn
				ids << c.i
			}
		}
		if shorts.len < 2 {
			continue
		}
		// a clash ignoring case: neighbours once sorted ignoring case, without lower-case copies
		folded.clear()
		for j, sn in shorts {
			folded << ShortAt{sn, j}
		}
		folded.sort_with_compare(compare_short_fold)
		mut clash := false
		for j in 1 .. folded.len {
			if fold_cmp(folded[j].s, folded[j - 1].s) == 0 {
				clash = true
				break
			}
		}
		if !clash {
			continue
		}
		lows := shorts.map(it.to_lower_ascii())
		mut by := map[string][]string{}
		mut at_of := map[string][]u32{}
		for j, low in lows {
			if shorts[j] !in (by[low] or { []string{} }) {
				by[low] << shorts[j]
			}
			at_of[low] << ids[j]
		}
		for low, names in by {
			if names.len < 2 {
				continue
			}
			group := (at_of[low] or { []u32{} }).map(v.node(it))
			mut at := []string{}
			for c in group {
				at << c.fragments().map(v.pos(it))
			}
			what := group[0].name()
			out << Finding{
				layer:    .merge
				kind:     'case_only'
				what:     what
				severity: p.severity(.merge, 'case_only', what)
				path:     merged_path(n, ix)
				message:  'short names that differ only in case: ${names.join(', ')}'
				at:       at
			}
		}
	}
	return out
}

// repeat_flags is, per rule, whether it is a repeated role's.
fn repeat_flags(rules flatxml.RuleSet, repeat []int) []bool {
	mut is_repeat := []bool{len: rules.rules.len}
	for k in repeat {
		if k < is_repeat.len {
			is_repeat[k] = true
		}
	}
	return is_repeat
}

// ordered_alike reports whether every fragment of n that gives the items named gives the same
// ones, by their content, in the same order; and how many fragments give any. The merged items
// of an ordered role that is split are those of the first document that gives it, so what each
// fragment gives is read from the fragment itself.
fn (mut ch ContentHashes) ordered_alike(n flatxml.MNode, children []string) (bool, int) {
	mut alike := true
	mut giving := 0
	ch.seq.clear()
	for j in 0 .. n.fragment_count() {
		f := n.fragment(j)
		d := f.doc
		slot := ch.slot(d)
		mut at := 0
		mut c := d.first_child(f.i)
		for c != flatxml.no_node {
			if d.is_element(c) && (children.len == 0 || ch.nm.name(d, c) in children) {
				h := ch.hash_at(slot, d, c)
				if giving == 0 {
					ch.seq << h
				} else if at >= ch.seq.len || ch.seq[at] != h {
					alike = false
				}
				at++
			}
			c = d.next_sibling(c)
		}
		if at > 0 {
			if giving > 0 && at != ch.seq.len {
				alike = false
			}
			giving++
		}
	}
	return alike, giving
}

// settled_split reports whether an ordered split flatxml reports is no finding of its own. A
// repeated role's is not: repeated_findings compares what its fragments give. Nor is that of a
// role whose items merge by key where every document gives the same items, by content, in the
// same order (flatxml splits such a role when an item has no key): the order is the one they
// share, and the items the merge left out are the ones it kept.
fn settled_split(v &flatxml.Merged, pr flatxml.Problem, rules flatxml.RuleSet, is_repeat []bool, mut ch ContentHashes) bool {
	n := v.node(pr.node)
	// the items kept have the rule: one rule names a child of a parent
	for c in n.children() {
		if c.name() != pr.what {
			continue
		}
		k := c.rule_number() or { return false }
		if is_repeat[k] {
			return true
		}
		if !rules.rules[k].merge {
			return false
		}
		alike, _ := ch.ordered_alike(n, rules.rules[k].children)
		return alike
	}
	return false
}

// repeated_findings check each merged element's repeated roles, by the rule flatxml applied to
// each child: every fragment of the element that holds the role holds the same items (in order
// where the role is ordered), and no fragment holds two of one key. A document may write the
// element twice, each time repeating the role identically.
fn repeated_findings(mut v flatxml.Merged, ix &PathIndex, rules flatxml.RuleSet, is_repeat []bool, mut ch ContentHashes, p Policy) []Finding {
	if !is_repeat.any(it) {
		return []
	}
	mut out := []Finding{}
	for i in 0 .. v.len() {
		n := v.node(u32(i))
		if n.child_count() == 0 {
			continue
		}
		// a parent of one fragment: only an item written twice there can be wrong
		if n.fragment_count() < 2 {
			for c in n.children() {
				if c.fragment_count() < 2 {
					continue
				}
				k := c.rule_number() or { continue }
				if is_repeat[k] {
					out << collision_finding(mut v, ix, c, p)
				}
			}
			continue
		}
		mut any := false
		for c in n.children() {
			if k := c.rule_number() {
				if is_repeat[k] {
					any = true
					break
				}
			}
		}
		if !any {
			continue
		}
		// per repeated rule and fragment of n (its document and node): the hashes of its items
		mut seqs := map[u64][]u64{}
		mut rules_seen := []int{}
		for c in n.children() {
			k := c.rule_number() or { continue }
			if !is_repeat[k] {
				continue
			}
			if k !in rules_seen {
				rules_seen << k
			}
			ordered := rules.rules[k].ordered
			mut parents := map[u64]bool{}
			for f in c.fragments() {
				pf := f.parent()
				id := u64(ch.slot(pf.doc)) << 32 | u64(pf.i)
				if id in parents {
					out << collision_finding(mut v, ix, c, p)
					break
				}
				parents[id] = true
				if !ordered {
					seqs[u64(k) << 48 | id] << ch.hash(f)
				}
			}
		}
		for k in rules_seen {
			r := rules.rules[k]
			if r.ordered {
				alike, giving := ch.ordered_alike(n, r.children)
				if !alike {
					out << differs_finding(mut v, ix, n, r, giving, p)
				}
				continue
			}
			mut first := []u64{}
			mut started := false
			mut differs := false
			mut fragments := 0
			for key, hs in seqs {
				if int(key >> 48) != k {
					continue
				}
				fragments++
				mut items := hs.clone()
				if !r.ordered {
					items.sort()
				}
				if !started {
					first = items.clone()
					started = true
				} else if items != first {
					differs = true
				}
			}
			if differs {
				out << differs_finding(mut v, ix, n, r, fragments, p)
			}
		}
	}
	return out
}

// differs_finding is a repeated role of n that its fragments give differently.
fn differs_finding(mut v flatxml.Merged, ix &PathIndex, n flatxml.MNode, r flatxml.Rule, fragments int, p Policy) Finding {
	what := if r.children.len > 0 { r.children[0] } else { '*' }
	role := if r.ordered { 'an ordered role' } else { 'a role' }
	return Finding{
		layer:    .merge
		kind:     'repeated_differs'
		what:     what
		severity: p.severity(.merge, 'repeated_differs', what)
		path:     merged_path(n, ix)
		message:  '${r.children.join(', ')}: ${role} that is not splittable, given differently by ${fragments} fragments'
		at:       n.fragments().map(v.pos(it))
	}
}

// collision_finding is an item of a repeated role written twice in one fragment.
fn collision_finding(mut v flatxml.Merged, ix &PathIndex, c flatxml.MNode, p Policy) Finding {
	return Finding{
		layer:    .merge
		kind:     'collision'
		what:     c.name()
		severity: p.severity(.merge, 'collision', c.name())
		path:     merged_path(c, ix)
		message:  'two items of one key written together, in a role that is not splittable'
		at:       c.fragments().map(v.pos(it))
	}
}

// not_in_all_findings are the elements the policy names (in_every_fragment) that some fragments
// of their parent give and others do not. The specification lets each fragment give what it
// holds; a policy names the elements of which every fragment that has the parent holds a copy.
// A finding's places are the element's own, then the first fragment of its parent without it.
fn not_in_all_findings(mut v flatxml.Merged, ix &PathIndex, rules flatxml.RuleSet, is_repeat []bool, p Policy) []Finding {
	if p.in_every_fragment.len == 0 {
		return []
	}
	mut out := []Finding{}
	// per name id: 1 where the policy names it, 2 where not, 0 until looked up
	mut named := []u8{}
	for i in 0 .. v.len() {
		n := v.node(u32(i))
		nf := n.fragment_count()
		if nf < 2 {
			continue
		}
		for c in n.children() {
			tag := int(c.tag())
			if tag >= named.len {
				named << []u8{len: tag + 1 - named.len}
			}
			if named[tag] == 0 {
				named[tag] = if c.name() in p.in_every_fragment { u8(1) } else { 2 }
			}
			if named[tag] == 2 {
				continue
			}
			// only a child that is one with another fragment's is judged: a single one, or one of
			// a key; one the merge keeps apart from every other is in one fragment by its nature.
			// The items of a repeated role and of an ordered one have their own findings
			// (merge.repeated_differs, merge.ordered_split)
			k := c.rule_number() or { continue }
			r := rules.rules[k]
			if is_repeat[k] || (!r.single && (r.ordered || !c.keyed())) {
				continue
			}
			// the fragments of n that hold a fragment of c, and the first that holds none
			cf := c.fragment_count()
			mut have := 0
			mut without := -1
			for j in 0 .. nf {
				f := n.fragment(j)
				mut held := false
				for x in 0 .. cf {
					g := c.fragment(x)
					if g.doc == f.doc && g.parent().i == f.i {
						held = true
						break
					}
				}
				if held {
					have++
				} else if without < 0 {
					without = j
				}
			}
			if without < 0 {
				continue
			}
			what := c.name()
			mut at := c.fragments().map(v.pos(it))
			at << v.pos(n.fragment(without))
			out << Finding{
				layer:    .merge
				kind:     'not_in_all'
				what:     what
				severity: p.severity(.merge, 'not_in_all', what)
				path:     merged_path(c, ix)
				message:  'given by ${have} of the ${nf} fragments of its ${n.name()}, not by the one at the last place'
				at:       at
			}
		}
	}
	return out
}

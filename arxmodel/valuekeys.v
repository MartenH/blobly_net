module arxmodel

import flatxml

// Values identified by a definition: an ECUC parameter or reference value is the value of the
// definition it names (and of its variation point's label), so two files, or two versions, giving
// it different values give one value that differs. A definition given more than once under one
// parent, in any document read, has several values (a multi-instance parameter or reference):
// those are a set, each value told apart by its content as well. Whether a definition takes
// several values is the definition's own multiplicity, which no schema states and the definition
// files are not always at hand for, so it is seen in the documents.

// IdentityRole is one role whose items are identified so: the element holding them, the items'
// element names, and the paths below an item of its definition and its label.
pub struct IdentityRole {
pub:
	parent     string
	items      []string
	definition string
	label      string
}

// ValueKeys keys the items of identity roles, by what was seen in the documents.
@[heap]
pub struct ValueKeys {
pub mut:
	roles []IdentityRole
	nm    Naming // how the merge names the documents' elements
	// `definition sep label` given more than once under one parent: a set
	multi map[string]bool
mut:
	// observe's scratch, kept between documents: one document's items, by parent
	items []ParentKey
	// per name id of the name table item_tab: 1 where the name is an item's of some role, 2
	// where not, 0 until looked up; most elements are no item, and are passed over by it
	item_tab  voidptr
	item_name []u8
}

// may_be_item reports whether an element's name is that of some role's items: role_of needs
// asking only then.
fn (mut vk ValueKeys) may_be_item(n flatxml.Node) bool {
	if voidptr(n.doc.tab) != vk.item_tab {
		vk.item_tab = voidptr(n.doc.tab)
		vk.item_name.clear()
	}
	t := int(vk.nm.tag(n.doc, n.i))
	if t >= vk.item_name.len {
		vk.item_name << []u8{len: t + 1 - vk.item_name.len}
	}
	if vk.item_name[t] == 0 {
		name := n.doc.tab.name(u32(t))
		vk.item_name[t] = if vk.roles.any(name in it.items) { u8(1) } else { 2 }
	}
	return vk.item_name[t] == 1
}

// role_of is the identity role an element is an item of, by its name and its parent's, each as
// the merge names it (the model's namespace by local names, as the schema's role names are).
fn (vk &ValueKeys) role_of(n flatxml.Node) ?IdentityRole {
	p := n.parent()
	if !p.ok() {
		return none
	}
	name, pname := vk.nm.node_name(n), vk.nm.node_name(p)
	for r in vk.roles {
		if r.parent == pname && name in r.items {
			return r
		}
	}
	return none
}

// ident is an item's definition and label, joined.
fn ident_of(n flatxml.Node, r IdentityRole, nm &Naming) string {
	return nm.text_at(n, r.definition) + flatxml.key_sep + nm.text_at(n, r.label)
}

// observe records, in every document of the models, the definitions given more than once under
// one parent.
pub fn (mut vk ValueKeys) observe(models []&Model) {
	if vk.roles.len == 0 {
		return
	}
	for m in models {
		for d in m.set.docs {
			vk.observe_doc(d)
		}
	}
}

// ParentKey is an item's parent (its node index) and its key.
struct ParentKey {
	p u32
	k string
}

fn compare_parent_key(a &ParentKey, b &ParentKey) int {
	if a.p != b.p {
		return if a.p < b.p { -1 } else { 1 }
	}
	return if a.k < b.k {
		-1
	} else if a.k > b.k {
		1
	} else {
		0
	}
}

// observe_doc records the definitions one document gives more than once under one parent: its
// elements in one pass over the document's arrays (not a walk, a call per element), the items
// then sorted by parent and key.
fn (mut vk ValueKeys) observe_doc(d &flatxml.Doc) {
	vk.items.clear()
	for i in 0 .. d.tag.len {
		if !d.is_element(u32(i)) {
			continue
		}
		n := d.node(u32(i))
		if vk.may_be_item(n) {
			if r := vk.role_of(n) {
				vk.items << ParentKey{d.parent[i], ident_of(n, r, vk.nm)}
			}
		}
	}
	if vk.items.len < 2 {
		return
	}
	vk.items.sort_with_compare(compare_parent_key)
	for j in 1 .. vk.items.len {
		if vk.items[j].p == vk.items[j - 1].p && vk.items[j].k == vk.items[j - 1].k {
			vk.multi[vk.items[j].k] = true
		}
	}
}

// note_repeats adds to multi each key keys holds more than once (sorting keys).
fn note_repeats(mut keys []string, mut multi map[string]bool) {
	if keys.len < 2 {
		return
	}
	keys.sort()
	for i in 1 .. keys.len {
		if keys[i] == keys[i - 1] {
			multi[keys[i]] = true
		}
	}
}

// key is an item's key: its definition and label; for a definition with several values, its
// content too. None for an element of no identity role, or with neither.
pub fn (vk &ValueKeys) key(n flatxml.Node) ?string {
	r := vk.role_of(n)?
	k := ident_of(n, r, vk.nm)
	if flatxml.empty_key(k) {
		return none
	}
	if k in vk.multi {
		return k + flatxml.key_sep + content_of(n, r, vk.nm)
	}
	return k
}

// content_of is what an item holds besides its definition and label: each element's path (of
// names as the merge names them, so a prefix does not tell two values apart) and text, in order.
fn content_of(n flatxml.Node, r IdentityRole, nm &Naming) string {
	skip := [r.definition.all_before('/'), r.label.all_before('/')]
	mut out := []string{}
	for c in n.children() {
		name := nm.node_name(c)
		if name !in skip {
			leaf_texts(c, name, nm, mut out)
		}
	}
	return out.join(flatxml.key_list_sep)
}

fn leaf_texts(n flatxml.Node, path string, nm &Naming, mut out []string) {
	mut any := false
	for c in n.children() {
		any = true
		leaf_texts(c, '${path}/${nm.node_name(c)}', nm, mut out)
	}
	if !any {
		out << '${path}=${n.text().trim_space()}'
	}
}

// names_items_of reports whether a rule is one for the items of an identity role: under its
// parent, naming only its items.
fn (vk &ValueKeys) names_items_of(r flatxml.Rule) bool {
	tail := r.parent.all_after_last('/')
	for role in vk.roles {
		if role.parent == tail && r.children.len > 0 && r.children.all(it in role.items) {
			return true
		}
	}
	return false
}

// with_value_keys is a rule set whose rules for identity roles key their items by `vk`.
pub fn with_value_keys(rs flatxml.RuleSet, vk &ValueKeys) flatxml.RuleSet {
	if vk.roles.len == 0 {
		return rs
	}
	mut rules := []flatxml.Rule{cap: rs.rules.len}
	for r in rs.rules {
		if vk.names_items_of(r) {
			// vk reads the same paths, and more
			rules << flatxml.Rule{
				...r
				key:    []
				key_fn: none
				keyer:  flatxml.Keyer(vk)
			}
		} else {
			rules << r
		}
	}
	return flatxml.RuleSet{
		...rs
		rules: rules
	}
}

// value_keys is the value keys of a set of flat rules, seen in the models.
pub fn (f &Flat) value_keys(models []&Model) &ValueKeys {
	mut vk := &ValueKeys{
		roles: f.identity_roles
		nm:    naming(f.rules.local_ns, models)
	}
	vk.observe(models)
	return vk
}

module imgui

// Combo boxes and list boxes over item arrays or getter callbacks. combo(),
// begin_combo() and end_combo() are in widgets.v.

// ComboItemsCfg holds the options of combo() and combo_getter().
@[params]
pub struct ComboItemsCfg {
pub:
	popup_max_height_in_items int = -1 // height of the open list in items (-1: about 8)
}

// ComboGetter returns the label of item `idx` for combo_getter(). It must be a
// top-level V function (not a closure), must not panic, and must return a
// NUL-terminated string that stays valid during the combo_getter() call (e.g. `.str`
// of a V string kept alive through `user_data`).
pub type ComboGetter = fn (user_data voidptr, idx i32) &char

// ListBoxGetter returns the label of item `idx` for list_box_getter(); the same rules
// as for ComboGetter apply.
pub type ListBoxGetter = fn (user_data voidptr, idx i32) &char

// item_cstrs returns the C strings of `items` (V strings are NUL-terminated), for the
// `const char* const items[]` parameters. The result references the V strings.
fn item_cstrs(items []string) []&char {
	mut ptrs := []&char{cap: items.len}
	for s in items {
		ptrs << cstr(s)
	}
	return ptrs
}

// combo_getter is combo() with `items_count` items whose labels come from `getter`,
// called with `user_data` (ImGui::Combo(label, current_item, getter, user_data,
// items_count, popup_max_height_in_items)); returns true when `current` changed.
pub fn combo_getter(label string, current &int, getter ComboGetter, user_data voidptr, items_count int, cfg ComboItemsCfg) bool {
	mut cur := i32(*current)
	// through a voidptr variable: the C type returns `const char*`
	cb := voidptr(getter)
	changed := C.igCombo_FnStrPtr(cstr(label), &cur, cb, user_data, i32(items_count),
		i32(cfg.popup_max_height_in_items))
	unsafe {
		*current = int(cur)
	}
	return changed
}

// ListBoxCfg holds the options of list_box() and list_box_getter().
@[params]
pub struct ListBoxCfg {
pub:
	height_in_items int = -1 // visible height in items (-1: up to about 7)
}

// list_box shows `items` in a scrolling frame and picks one into `current` (an index);
// returns true when it changed.
pub fn list_box(label string, current &int, items []string, cfg ListBoxCfg) bool {
	ptrs := item_cstrs(items)
	mut cur := i32(*current)
	changed := C.igListBox_Str_arr(cstr(label), &cur, ptrs.data, i32(items.len), i32(cfg.height_in_items))
	unsafe {
		*current = int(cur)
	}
	return changed
}

// list_box_getter is list_box() with `items_count` items whose labels come from
// `getter`, called with `user_data`; returns true when `current` changed.
pub fn list_box_getter(label string, current &int, getter ListBoxGetter, user_data voidptr, items_count int, cfg ListBoxCfg) bool {
	mut cur := i32(*current)
	// through a voidptr variable: the C type returns `const char*`
	cb := voidptr(getter)
	changed := C.igListBox_FnStrPtr(cstr(label), &cur, cb, user_data, i32(items_count),
		i32(cfg.height_in_items))
	unsafe {
		*current = int(cur)
	}
	return changed
}

// BeginListBoxCfg holds the options of begin_list_box().
@[params]
pub struct BeginListBoxCfg {
pub:
	// size of the frame: x 0 is the item width, x < 0 aligns to the right edge; y 0 is
	// about 7 items, y < 0 aligns to the bottom edge
	size Vec2
}

// begin_list_box opens a scrolling frame for custom items (e.g. selectable());
// call end_list_box() only when it returned true.
pub fn begin_list_box(label string, cfg BeginListBoxCfg) bool {
	return C.igBeginListBox(cstr(label), cfg.size.c())
}

// end_list_box closes the frame opened by begin_list_box().
pub fn end_list_box() {
	C.igEndListBox()
}

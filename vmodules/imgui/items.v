module imgui

// Item queries and the options of the next item. The core ones (is_item_hovered, ...)
// are in widgets.v.

// set_next_item_allow_overlap lets the next item overlap later ones: a later item drawn
// over it takes the mouse when both are hovered (e.g. a button on a selectable row).
pub fn set_next_item_allow_overlap() {
	C.igSetNextItemAllowOverlap()
}

// set_next_item_shortcut gives the next item a keyboard shortcut (see chord()): pressing
// it activates the item as a click would, routed like shortcut() with `cfg.flags`.
pub fn set_next_item_shortcut(key_chord i32, cfg ShortcutCfg) {
	C.igSetNextItemShortcut(key_chord, cfg.flags)
}

// is_item_activated reports whether the last item became active this frame (e.g. the
// mouse was pressed on a button).
pub fn is_item_activated() bool {
	return C.igIsItemActivated()
}

// is_item_deactivated reports whether the last item stopped being active this frame
// (e.g. the mouse was released); see also is_item_deactivated_after_edit().
pub fn is_item_deactivated() bool {
	return C.igIsItemDeactivated()
}

// is_any_item_hovered reports whether any item is hovered.
pub fn is_any_item_hovered() bool {
	return C.igIsAnyItemHovered()
}

// is_any_item_active reports whether any item is active (e.g. a button held down or a
// text field being edited).
pub fn is_any_item_active() bool {
	return C.igIsAnyItemActive()
}

// is_any_item_focused reports whether any item has the keyboard or gamepad focus.
pub fn is_any_item_focused() bool {
	return C.igIsAnyItemFocused()
}

// item_id is the id of the last item (0 for items without one, like text).
pub fn item_id() u32 {
	return C.igGetItemID()
}

// item_flags are the item flags of the last item (from push_item_flag() and the item).
pub fn item_flags() ItemFlags {
	return C.igGetItemFlags()
}

// is_rect_visible reports whether a rectangle of `size` at the cursor position is
// visible (not clipped).
pub fn is_rect_visible(size Vec2) bool {
	return C.igIsRectVisible_Nil(size.c())
}

// is_rect_visible_rect reports whether the rectangle `rect_min`..`rect_max` (screen
// coordinates) is visible, for coarse clipping of custom drawing.
pub fn is_rect_visible_rect(rect_min Vec2, rect_max Vec2) bool {
	return C.igIsRectVisible_Vec2(rect_min.c(), rect_max.c())
}

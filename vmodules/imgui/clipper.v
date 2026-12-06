module imgui

// More ListClipper methods (the type is in widgets.v): rows that must not be clipped
// and seeking the cursor to a row.

// include_item_by_index makes row `item_index` part of the displayed rows even when it
// is not visible (e.g. the row that has the keyboard focus). Call it before the first
// step() (ImGuiListClipper::IncludeItemByIndex).
pub fn (mut l ListClipper) include_item_by_index(item_index int) {
	C.ImGuiListClipper_IncludeItemByIndex(l.ptr, i32(item_index))
}

// include_items_by_index makes rows `item_begin` until `item_end` (exclusive) part of
// the displayed rows even when they are not visible. Call it before the first step()
// (ImGuiListClipper::IncludeItemsByIndex).
pub fn (mut l ListClipper) include_items_by_index(item_begin int, item_end int) {
	C.ImGuiListClipper_IncludeItemsByIndex(l.ptr, i32(item_begin), i32(item_end))
}

// seek_cursor_for_item moves the cursor to where row `item_index` starts. With an
// unknown row count (max_i32) call it with the real count after the last step()
// (ImGuiListClipper::SeekCursorForItem).
pub fn (mut l ListClipper) seek_cursor_for_item(item_index int) {
	C.ImGuiListClipper_SeekCursorForItem(l.ptr, i32(item_index))
}

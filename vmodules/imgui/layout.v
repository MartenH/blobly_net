module imgui

// Layout: cursor and scrolling on both axes, item flags and width, ids from pointers and
// integers. The core ones are in widgets.v.

// ---- cursor
//
// cursor_pos(), cursor_pos_x/y() and their setters are relative to the top-left corner
// of the window's contents: scrolling does not change them. cursor_start_pos() and
// set_scroll_from_pos_x/y() are relative to the top-left corner of the window as shown,
// so they move with the scroll.

// cursor_pos_x is cursor_pos().x.
pub fn cursor_pos_x() f32 {
	return C.igGetCursorPosX()
}

// cursor_pos_y is cursor_pos().y.
pub fn cursor_pos_y() f32 {
	return C.igGetCursorPosY()
}

// set_cursor_pos_x moves the cursor horizontally to `local_x`.
pub fn set_cursor_pos_x(local_x f32) {
	C.igSetCursorPosX(local_x)
}

// set_cursor_pos_y moves the cursor vertically to `local_y`.
pub fn set_cursor_pos_y(local_y f32) {
	C.igSetCursorPosY(local_y)
}

// cursor_start_pos is where the window's first item is, from the window's top-left
// corner as shown: the window padding minus the scroll. Add a position in the contents
// to get the `local_x`/`local_y` of set_scroll_from_pos_x/y.
pub fn cursor_start_pos() Vec2 {
	return Vec2.from_c(C.igGetCursorStartPos())
}

// ---- scrolling (0 .. scroll_max_x/y)

// scroll_x is the horizontal scroll amount in pixels.
pub fn scroll_x() f32 {
	return C.igGetScrollX()
}

// scroll_max_x is the largest horizontal scroll amount (content width - window width).
pub fn scroll_max_x() f32 {
	return C.igGetScrollMaxX()
}

// set_scroll_x sets the horizontal scroll amount in pixels (applied at the next frame).
pub fn set_scroll_x(scroll_x f32) {
	C.igSetScrollX_Float(scroll_x)
}

// SetScrollHereXCfg holds the options of set_scroll_here_x().
@[params]
pub struct SetScrollHereXCfg {
pub:
	center_x_ratio f32 = 0.5 // 0: the item's left edge at the left, 0.5: centered, 1: right edge at the right
}

// set_scroll_here_x scrolls horizontally so the last item is visible.
pub fn set_scroll_here_x(cfg SetScrollHereXCfg) {
	C.igSetScrollHereX(cfg.center_x_ratio)
}

// SetScrollFromPosXCfg holds the options of set_scroll_from_pos_x().
@[params]
pub struct SetScrollFromPosXCfg {
pub:
	center_x_ratio f32 = 0.5 // where to put local_x: 0 left, 0.5 center, 1 right
}

// set_scroll_from_pos_x scrolls horizontally so `local_x`, from the window's left edge as
// shown (e.g. cursor_start_pos().x + an x in the contents), is visible.
pub fn set_scroll_from_pos_x(local_x f32, cfg SetScrollFromPosXCfg) {
	C.igSetScrollFromPosX_Float(local_x, cfg.center_x_ratio)
}

// SetScrollFromPosYCfg holds the options of set_scroll_from_pos_y().
@[params]
pub struct SetScrollFromPosYCfg {
pub:
	center_y_ratio f32 = 0.5 // where to put local_y: 0 top, 0.5 center, 1 bottom
}

// set_scroll_from_pos_y scrolls vertically so `local_y`, from the window's top edge as
// shown (e.g. cursor_start_pos().y + a y in the contents), is visible.
pub fn set_scroll_from_pos_y(local_y f32, cfg SetScrollFromPosYCfg) {
	C.igSetScrollFromPosY_Float(local_y, cfg.center_y_ratio)
}

// ---- item flags and width

// push_item_flag sets (`enabled`) or clears the item flag `option` for the following
// items, e.g. push_item_flag(.no_tab_stop, true). Pair with pop_item_flag().
pub fn push_item_flag(option ItemFlags, enabled bool) {
	C.igPushItemFlag(option, enabled)
}

// pop_item_flag undoes the last push_item_flag().
pub fn pop_item_flag() {
	C.igPopItemFlag()
}

// calc_item_width is the width the next item will have, from push_item_width() or
// set_next_item_width() (in pixels).
pub fn calc_item_width() f32 {
	return C.igCalcItemWidth()
}

// ---- ids

// push_id_ptr scopes the ids of following widgets with a pointer (only its address is
// hashed; the memory is never read). Pair with pop_id().
pub fn push_id_ptr(ptr_id voidptr) {
	C.igPushID_Ptr(ptr_id)
}

// get_id_ptr is the id that push_id_ptr(ptr_id) would push, hashed with the id stack.
pub fn get_id_ptr(ptr_id voidptr) u32 {
	return C.igGetID_Ptr(ptr_id)
}

// get_id_int is the id that push_id_int(int_id) would push, hashed with the id stack.
pub fn get_id_int(int_id int) u32 {
	return C.igGetID_Int(i32(int_id))
}

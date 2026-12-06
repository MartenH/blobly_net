module imgui

// Keyboard and mouse queries and actions: what the user did this frame, as Dear
// ImGui saw it (input arrives through the ImGuiIO methods in io.v), the mouse cursor
// shape and key ownership. Positions are in screen coordinates.

// ---- keyboard

// is_key_released reports whether `key` was released this frame.
pub fn is_key_released(key Key) bool {
	return C.igIsKeyReleased_Nil(key)
}

// is_key_chord_pressed reports whether the modifiers and key of `key_chord` (see
// chord()) were pressed this frame. Unlike shortcut() it does not check which window
// has the focus or route the chord.
pub fn is_key_chord_pressed(key_chord i32) bool {
	return C.igIsKeyChordPressed_Nil(key_chord)
}

// key_pressed_amount returns how many times `key` repeated this frame when held, with
// a first repeat after `repeat_delay` seconds and then one every `rate` seconds: most
// often 0 or 1, more when a frame is longer than `rate`.
pub fn key_pressed_amount(key Key, repeat_delay f32, rate f32) int {
	return int(C.igGetKeyPressedAmount(key, repeat_delay, rate))
}

// key_name returns the English name of `key`, e.g. 'Enter', 'A', 'Ctrl' (for
// .mod_ctrl), 'None' for .none.
pub fn key_name(key Key) string {
	return vstring(C.igGetKeyName(key))
}

// set_item_key_owner makes the last item own `key` while it is hovered or active,
// so other code (e.g. the window's scrolling, for .mouse_wheel_y) does not see it;
// returns true when the ownership was taken.
pub fn set_item_key_owner(key Key) bool {
	return C.igSetItemKeyOwner_Nil(key)
}

// set_nav_cursor_visible shows or hides the keyboard/gamepad navigation cursor (the
// highlight around the focused item).
pub fn set_nav_cursor_visible(visible bool) {
	C.igSetNavCursorVisible(visible)
}

// ---- mouse

// is_mouse_down reports whether `button` is held.
pub fn is_mouse_down(button MouseButton) bool {
	return C.igIsMouseDown_Nil(button)
}

// is_mouse_released reports whether `button` was released this frame.
pub fn is_mouse_released(button MouseButton) bool {
	return C.igIsMouseReleased_Nil(button)
}

// is_mouse_released_with_delay returns true once, on the frame `delay` seconds after
// the last release of `button`, if the button is still up. It does not look at the
// click count: after a double click it fires `delay` seconds after the second
// release. To tell a single click from a double click, also check
// `io().MouseClickedLastCount[button] == 1` and use a delay >= io.MouseDoubleClickTime,
// as imgui.h recommends.
pub fn is_mouse_released_with_delay(button MouseButton, delay f32) bool {
	return C.igIsMouseReleasedWithDelay(button, delay)
}

// mouse_clicked_count returns the number of quick successive clicks of `button` on
// the frame of a click (1 single, 2 double, ...), 0 on other frames.
pub fn mouse_clicked_count(button MouseButton) int {
	return int(C.igGetMouseClickedCount(button))
}

// IsMouseHoveringRectCfg holds the options of is_mouse_hovering_rect().
@[params]
pub struct IsMouseHoveringRectCfg {
pub:
	clip bool = true // only inside the current clip rectangle
}

// is_mouse_hovering_rect reports whether the mouse is inside the rectangle from
// `r_min` to `r_max`, regardless of which window is in front.
pub fn is_mouse_hovering_rect(r_min Vec2, r_max Vec2, cfg IsMouseHoveringRectCfg) bool {
	return C.igIsMouseHoveringRect(r_min.c(), r_max.c(), cfg.clip)
}

// IsMousePosValidCfg holds the options of is_mouse_pos_valid().
@[params]
pub struct IsMousePosValidCfg {
pub:
	mouse_pos ?Vec2 // none: the current mouse position
}

// is_mouse_pos_valid reports whether a mouse position is a real position: false for
// (-max_f32, -max_f32), Dear ImGui's "no mouse".
pub fn is_mouse_pos_valid(cfg IsMousePosValidCfg) bool {
	mut pos := Vec2{} // laid out like ImVec2
	return C.igIsMousePosValid(opt_ptr(cfg.mouse_pos, mut pos))
}

// is_any_mouse_down reports whether any mouse button is held.
pub fn is_any_mouse_down() bool {
	return C.igIsAnyMouseDown()
}

// mouse_pos_on_opening_current_popup returns where the mouse was when the current
// popup was opened (inside begin_popup .. end_popup).
pub fn mouse_pos_on_opening_current_popup() Vec2 {
	return Vec2.from_c(C.igGetMousePosOnOpeningCurrentPopup())
}

// IsMouseDraggingCfg holds the options of is_mouse_dragging().
@[params]
pub struct IsMouseDraggingCfg {
pub:
	lock_threshold f32 = -1 // distance in pixels; < 0: io.MouseDragThreshold
}

// is_mouse_dragging reports whether `button` is held and the mouse has moved more
// than the lock threshold since it was pressed.
pub fn is_mouse_dragging(button MouseButton, cfg IsMouseDraggingCfg) bool {
	return C.igIsMouseDragging(button, cfg.lock_threshold)
}

// MouseDragDeltaCfg holds the options of mouse_drag_delta().
@[params]
pub struct MouseDragDeltaCfg {
pub:
	button         MouseButton = .left
	lock_threshold f32         = -1 // distance in pixels; < 0: io.MouseDragThreshold
}

// mouse_drag_delta returns how far the mouse moved since the button was pressed,
// while it is held or on the frame it is released; (0, 0) until the mouse has once
// moved past the lock threshold (ImGui::GetMouseDragDelta).
pub fn mouse_drag_delta(cfg MouseDragDeltaCfg) Vec2 {
	return Vec2.from_c(C.igGetMouseDragDelta(cfg.button, cfg.lock_threshold))
}

// ResetMouseDragDeltaCfg holds the options of reset_mouse_drag_delta().
@[params]
pub struct ResetMouseDragDeltaCfg {
pub:
	button MouseButton = .left
}

// reset_mouse_drag_delta makes the current mouse position the start of the drag, so
// mouse_drag_delta() counts from here.
pub fn reset_mouse_drag_delta(cfg ResetMouseDragDeltaCfg) {
	C.igResetMouseDragDelta(cfg.button)
}

// ---- mouse cursor

// mouse_cursor returns the cursor shape requested for this frame (reset to .arrow by
// new_frame()); the host shows it.
pub fn mouse_cursor() MouseCursor {
	return C.igGetMouseCursor()
}

// set_mouse_cursor requests the cursor shape for this frame; .none hides the cursor.
pub fn set_mouse_cursor(cursor_type MouseCursor) {
	C.igSetMouseCursor(cursor_type)
}

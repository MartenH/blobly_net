module imgui

// ImGuiIO's input event queue, as methods on the context's ImGuiIO (io()): this is how
// a platform backend (or a test) feeds input to Dear ImGui. Events are queued and seen
// by the next new_frame(), in order, so a press and a release in the same frame are
// both noticed.
//
//	mut io := imgui.io()
//	io.add_mouse_pos_event(120, 40)
//	io.add_mouse_button_event(.left, true)
//
// Also the per-frame capture overrides (SetNextFrameWantCaptureKeyboard/Mouse).

// add_key_event queues a key press (`down`) or release. Modifier keys are reported
// with their own Key values (.left_ctrl, ...) and with .mod_ctrl, .mod_shift,
// .mod_alt and .mod_super for the modifier state (ImGuiIO::AddKeyEvent).
pub fn (io &C.ImGuiIO) add_key_event(key Key, down bool) {
	C.ImGuiIO_AddKeyEvent(io, key, down)
}

// add_key_analog_event queues a key event with an analog value `v` in 0..1, for
// gamepad triggers and sticks (ImGuiIO::AddKeyAnalogEvent).
pub fn (io &C.ImGuiIO) add_key_analog_event(key Key, down bool, v f32) {
	C.ImGuiIO_AddKeyAnalogEvent(io, key, down, v)
}

// add_mouse_pos_event queues a mouse move to (x, y) in screen coordinates;
// (-max_f32, -max_f32) means that no mouse is available (ImGuiIO::AddMousePosEvent).
pub fn (io &C.ImGuiIO) add_mouse_pos_event(x f32, y f32) {
	C.ImGuiIO_AddMousePosEvent(io, x, y)
}

// add_mouse_button_event queues a press (`down`) or release of a mouse button; Dear
// ImGui knows 5 buttons, the ones after .middle are unsafe { MouseButton(3) } and
// MouseButton(4) (ImGuiIO::AddMouseButtonEvent).
pub fn (io &C.ImGuiIO) add_mouse_button_event(button MouseButton, down bool) {
	C.ImGuiIO_AddMouseButtonEvent(io, i32(button), down)
}

// add_mouse_wheel_event queues a wheel movement: `wheel_y` > 0 scrolls up,
// `wheel_x` > 0 scrolls left; 1 is about 5 lines of text (ImGuiIO::AddMouseWheelEvent).
pub fn (io &C.ImGuiIO) add_mouse_wheel_event(wheel_x f32, wheel_y f32) {
	C.ImGuiIO_AddMouseWheelEvent(io, wheel_x, wheel_y)
}

// add_mouse_source_event queues a change of the device that drives the mouse (mouse,
// touch screen or pen); it is kept in io.MouseSource (ImGuiIO::AddMouseSourceEvent).
pub fn (io &C.ImGuiIO) add_mouse_source_event(source MouseSource) {
	C.ImGuiIO_AddMouseSourceEvent(io, source)
}

// add_mouse_viewport_event queues the id of the viewport under the mouse, for
// multi-viewport backends that set BackendFlags.has_mouse_hovered_viewport; it is
// kept in io.MouseHoveredViewport (ImGuiIO::AddMouseViewportEvent).
pub fn (io &C.ImGuiIO) add_mouse_viewport_event(id u32) {
	C.ImGuiIO_AddMouseViewportEvent(io, id)
}

// add_focus_event queues the application window gaining (`focused`) or losing focus.
// Losing it releases every key and mouse button that is down (ImGuiIO::AddFocusEvent).
pub fn (io &C.ImGuiIO) add_focus_event(focused bool) {
	C.ImGuiIO_AddFocusEvent(io, focused)
}

// add_input_character queues one typed character, a Unicode code point. This build
// keeps characters as 16 bits (ImWchar): code points above U+FFFF become U+FFFD
// (ImGuiIO::AddInputCharacter).
pub fn (io &C.ImGuiIO) add_input_character(c u32) {
	C.ImGuiIO_AddInputCharacter(io, c)
}

// add_input_character_utf16 queues one typed UTF-16 code unit; a surrogate pair is
// queued as two calls (ImGuiIO::AddInputCharacterUTF16).
pub fn (io &C.ImGuiIO) add_input_character_utf16(c u16) {
	C.ImGuiIO_AddInputCharacterUTF16(io, c)
}

// add_input_characters_utf8 queues the characters of the UTF-8 text `s` (up to its
// first NUL byte). The text is passed as characters, never as a format string
// (ImGuiIO::AddInputCharactersUTF8).
pub fn (io &C.ImGuiIO) add_input_characters_utf8(s string) {
	C.ImGuiIO_AddInputCharactersUTF8(io, cstr(s))
}

// IOSetKeyEventNativeDataCfg holds the options of set_key_event_native_data().
@[params]
pub struct IOSetKeyEventNativeDataCfg {
pub:
	native_legacy_index int = -1 // index for the pre-1.87 IsKeyXXX() functions; -1: none
}

// set_key_event_native_data records the platform key code and scan code of the last
// key event of `key`. Dear ImGui only uses them for legacy key indices, which this
// build does not have, so this is for backends that call it anyway
// (ImGuiIO::SetKeyEventNativeData).
pub fn (io &C.ImGuiIO) set_key_event_native_data(key Key, native_keycode int, native_scancode int, cfg IOSetKeyEventNativeDataCfg) {
	C.ImGuiIO_SetKeyEventNativeData(io, key, i32(native_keycode), i32(native_scancode),
		i32(cfg.native_legacy_index))
}

// set_app_accepting_events makes the add_*_event methods ignore new events while
// `accepting_events` is false, e.g. while a native modal dialog is open
// (ImGuiIO::SetAppAcceptingEvents).
pub fn (io &C.ImGuiIO) set_app_accepting_events(accepting_events bool) {
	C.ImGuiIO_SetAppAcceptingEvents(io, accepting_events)
}

// clear_events_queue drops the events queued since the last frame
// (ImGuiIO::ClearEventsQueue).
pub fn (io &C.ImGuiIO) clear_events_queue() {
	C.ImGuiIO_ClearEventsQueue(io)
}

// clear_input_keys releases every key and clears the typed characters, without
// queueing events (ImGuiIO::ClearInputKeys).
pub fn (io &C.ImGuiIO) clear_input_keys() {
	C.ImGuiIO_ClearInputKeys(io)
}

// clear_input_mouse releases every mouse button and clears the wheel, without
// queueing events (ImGuiIO::ClearInputMouse).
pub fn (io &C.ImGuiIO) clear_input_mouse() {
	C.ImGuiIO_ClearInputMouse(io)
}

// set_next_frame_want_capture_keyboard overrides io.WantCaptureKeyboard for the next
// frame: true tells the application not to handle the keyboard itself.
pub fn set_next_frame_want_capture_keyboard(want_capture_keyboard bool) {
	C.igSetNextFrameWantCaptureKeyboard(want_capture_keyboard)
}

// set_next_frame_want_capture_mouse overrides io.WantCaptureMouse for the next frame:
// true tells the application not to handle the mouse itself.
pub fn set_next_frame_want_capture_mouse(want_capture_mouse bool) {
	C.igSetNextFrameWantCaptureMouse(want_capture_mouse)
}

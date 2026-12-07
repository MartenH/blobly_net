module imgui

// Dear ImGui's built-in tool windows (show_demo_window and show_metrics_window are in
// context.v). The show_*_window functions open their own window; call them every frame
// while it should be shown. The _closable variants add a close button that sets `open`
// to false.

// show_about_window shows the 'About Dear ImGui' window: version, credits and build
// information.
pub fn show_about_window() {
	C.igShowAboutWindow(unsafe { nil })
}

// show_about_window_closable is show_about_window with a close button that sets `open` to
// false.
pub fn show_about_window_closable(open &bool) {
	C.igShowAboutWindow(open)
}

// show_debug_log_window shows the 'Dear ImGui Debug Log' window, which lists the events
// Dear ImGui logs (focus, popups, navigation, ...).
pub fn show_debug_log_window() {
	C.igShowDebugLogWindow(unsafe { nil })
}

// show_debug_log_window_closable is show_debug_log_window with a close button that sets
// `open` to false.
pub fn show_debug_log_window_closable(open &bool) {
	C.igShowDebugLogWindow(open)
}

// show_id_stack_tool_window shows the 'Dear ImGui ID Stack Tool' window, which explains
// how the id of the hovered item was built.
pub fn show_id_stack_tool_window() {
	C.igShowIDStackToolWindow(unsafe { nil })
}

// show_id_stack_tool_window_closable is show_id_stack_tool_window with a close button
// that sets `open` to false.
pub fn show_id_stack_tool_window_closable(open &bool) {
	C.igShowIDStackToolWindow(open)
}

// show_user_guide draws Dear ImGui's basic help (mouse and keyboard controls) into the
// current window.
pub fn show_user_guide() {
	C.igShowUserGuide()
}

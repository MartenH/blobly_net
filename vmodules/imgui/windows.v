module imgui

// Windows: SetNextWindow* before begin(), SetWindow* on the current or a named window,
// and queries about the current window. The core ones (begin, begin_child,
// set_next_window_pos/size/focus, window_pos/size) are in widgets.v.

// begin_child_id is begin_child() with a numeric id (e.g. from get_id()), for creating
// a child window from another place of the id stack. Always call end_child().
pub fn begin_child_id(id u32, cfg ChildCfg) bool {
	return C.igBeginChild_ID(id, cfg.size.c(), cfg.child_flags, cfg.window_flags)
}

// is_window_appearing reports whether the current window is appearing this frame (first
// frame, or shown again after being hidden or collapsed).
pub fn is_window_appearing() bool {
	return C.igIsWindowAppearing()
}

// is_window_collapsed reports whether the current window is collapsed to its title bar.
pub fn is_window_collapsed() bool {
	return C.igIsWindowCollapsed()
}

// window_dpi_scale is the DPI scale of the current window's viewport (1 = 96 DPI).
pub fn window_dpi_scale() f32 {
	return C.igGetWindowDpiScale()
}

// window_width is the width of the current window in pixels (window_size().x).
pub fn window_width() f32 {
	return C.igGetWindowWidth()
}

// window_height is the height of the current window in pixels (window_size().y).
pub fn window_height() f32 {
	return C.igGetWindowHeight()
}

// SizeCallback adjusts a window's size while it is resized, for
// set_next_window_size_constraints(): write `data.DesiredSize`; `data.UserData` is the
// `custom_callback_data` passed with it. It must be a top-level V function (not a
// closure) and must not panic: Dear ImGui calls it from C++.
pub type SizeCallback = fn (data &C.ImGuiSizeCallbackData)

// SetNextWindowSizeConstraintsCfg holds the options of
// set_next_window_size_constraints().
@[params]
pub struct SetNextWindowSizeConstraintsCfg {
pub:
	custom_callback      SizeCallback = unsafe { nil } // called to apply other constraints
	custom_callback_data voidptr // passed to custom_callback as data.UserData
}

// set_next_window_size_constraints limits the size of the next window to
// `size_min`..`size_max` (0 or max_f32 for no limit; -1 on both for the current size on
// that axis); a callback can apply other constraints (e.g. a fixed aspect ratio).
pub fn set_next_window_size_constraints(size_min Vec2, size_max Vec2, cfg SetNextWindowSizeConstraintsCfg) {
	C.igSetNextWindowSizeConstraints(size_min.c(), size_max.c(), voidptr(cfg.custom_callback),
		cfg.custom_callback_data)
}

// set_next_window_content_size sets the size of the next window's contents (without
// decorations, 0 on an axis: automatic), which sets the scrollbar ranges.
pub fn set_next_window_content_size(size Vec2) {
	C.igSetNextWindowContentSize(size.c())
}

// SetNextWindowCollapsedCfg holds the options of set_next_window_collapsed().
@[params]
pub struct SetNextWindowCollapsedCfg {
pub:
	cond Cond // when to apply it; .none is .always
}

// set_next_window_collapsed collapses or expands the next window.
pub fn set_next_window_collapsed(collapsed bool, cfg SetNextWindowCollapsedCfg) {
	C.igSetNextWindowCollapsed(collapsed, cfg.cond)
}

// set_next_window_scroll sets the scroll position of the next window (< 0 on an axis
// keeps it).
pub fn set_next_window_scroll(scroll Vec2) {
	C.igSetNextWindowScroll(scroll.c())
}

// set_next_window_bg_alpha sets the background alpha (0..1) of the next window, over
// the style's colour; e.g. 0 for a transparent overlay.
pub fn set_next_window_bg_alpha(alpha f32) {
	C.igSetNextWindowBgAlpha(alpha)
}

// SetWindowCfg are the options of the set_window_* functions.
@[params]
pub struct SetWindowCfg {
pub:
	cond Cond // when to apply it; .none is .always
}

// set_window_pos moves the current window (call between begin() and end()). Prefer
// set_next_window_pos(), which avoids a frame drawn at the old position.
pub fn set_window_pos(pos Vec2, cfg SetWindowCfg) {
	C.igSetWindowPos_Vec2(pos.c(), cfg.cond)
}

// set_window_size resizes the current window (0 on an axis: fit the contents). Prefer
// set_next_window_size().
pub fn set_window_size(size Vec2, cfg SetWindowCfg) {
	C.igSetWindowSize_Vec2(size.c(), cfg.cond)
}

// set_window_collapsed collapses or expands the current window. Prefer
// set_next_window_collapsed().
pub fn set_window_collapsed(collapsed bool, cfg SetWindowCfg) {
	C.igSetWindowCollapsed_Bool(collapsed, cfg.cond)
}

// set_window_focus focuses the current window and brings it to the front. Prefer
// set_next_window_focus().
pub fn set_window_focus() {
	C.igSetWindowFocus_Nil()
}

// set_window_pos_by_name moves window `name` (SetWindowPos with a name).
pub fn set_window_pos_by_name(name string, pos Vec2, cfg SetWindowCfg) {
	C.igSetWindowPos_Str(cstr(name), pos.c(), cfg.cond)
}

// set_window_size_by_name resizes window `name` (0 on an axis: fit the contents).
pub fn set_window_size_by_name(name string, size Vec2, cfg SetWindowCfg) {
	C.igSetWindowSize_Str(cstr(name), size.c(), cfg.cond)
}

// set_window_collapsed_by_name collapses or expands window `name`.
pub fn set_window_collapsed_by_name(name string, collapsed bool, cfg SetWindowCfg) {
	C.igSetWindowCollapsed_Str(cstr(name), collapsed, cfg.cond)
}

// set_window_focus_by_name focuses window `name` and brings it to the front; '' removes
// the focus from every window.
pub fn set_window_focus_by_name(name string) {
	C.igSetWindowFocus_Str(opt_cstr(name))
}

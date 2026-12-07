module imgui

// Viewports and platform windows. A viewport is a platform (OS) window that Dear ImGui
// draws into: the main viewport is the application's window. With multi-viewport
// (ConfigFlags.viewports_enable, AppConfig.viewports in the host) a Dear ImGui window
// moved outside the main window gets a viewport and an OS window of its own, which the
// platform backend creates in update_platform_windows().

// window_viewport returns the viewport of the current window (GetWindowViewport).
pub fn window_viewport() &C.ImGuiViewport {
	return C.igGetWindowViewport()
}

// set_next_window_viewport puts the next window into the viewport `viewport_id`.
pub fn set_next_window_viewport(viewport_id u32) {
	C.igSetNextWindowViewport(viewport_id)
}

// find_viewport_by_id returns the viewport with id `viewport_id`; none when there is
// none.
pub fn find_viewport_by_id(viewport_id u32) ?&C.ImGuiViewport {
	vp := C.igFindViewportByID(viewport_id)
	if vp == unsafe { nil } {
		return none
	}
	return vp
}

// find_viewport_by_platform_handle returns the viewport whose PlatformHandle is
// `platform_handle` (with the GLFW host, a `&C.GLFWwindow`, e.g. App.window); none when
// there is none.
pub fn find_viewport_by_platform_handle(platform_handle voidptr) ?&C.ImGuiViewport {
	vp := C.igFindViewportByPlatformHandle(platform_handle)
	if vp == unsafe { nil } {
		return none
	}
	return vp
}

// update_platform_windows creates, moves, resizes and destroys the platform windows of
// the secondary viewports (through the platform backend). With multi-viewport, call it
// every frame after render(); the host does. It does nothing without multi-viewport.
pub fn update_platform_windows() {
	C.igUpdatePlatformWindows()
}

// RenderPlatformWindowsDefaultCfg holds the options of render_platform_windows_default().
@[params]
pub struct RenderPlatformWindowsDefaultCfg {
pub:
	platform_render_arg voidptr // passed to the platform backend's RenderWindow/SwapBuffers
	renderer_render_arg voidptr // passed to the renderer backend's RenderWindow/SwapBuffers
}

// render_platform_windows_default draws and presents the secondary viewports that are
// not minimized, through the backends' RenderWindow and SwapBuffers handlers. Call it
// after update_platform_windows(); with OpenGL it changes the current context (the host
// restores it).
pub fn render_platform_windows_default(cfg RenderPlatformWindowsDefaultCfg) {
	C.igRenderPlatformWindowsDefault(cfg.platform_render_arg, cfg.renderer_render_arg)
}

// destroy_platform_windows destroys the platform windows of all viewports (through the
// backends). The backends' shutdown and destroy_context() call it; call it yourself to
// close the windows earlier.
pub fn destroy_platform_windows() {
	C.igDestroyPlatformWindows()
}

// ---- ImGuiViewport: owned by Dear ImGui

// center returns the center of the viewport (GetCenter).
pub fn (vp &C.ImGuiViewport) center() Vec2 {
	return Vec2.from_c(C.ImGuiViewport_GetCenter(vp))
}

// work_center returns the center of the viewport's work area: the viewport without
// menu bars, task bars and the like (GetWorkCenter).
pub fn (vp &C.ImGuiViewport) work_center() Vec2 {
	return Vec2.from_c(C.ImGuiViewport_GetWorkCenter(vp))
}

// debug_name returns the name of the window that owns the viewport, 'n/a' when no window
// owns it (the main viewport).
pub fn (vp &C.ImGuiViewport) debug_name() string {
	return vstring(C.ImGuiViewport_GetDebugName(vp))
}

// pos returns the viewport's position, in Dear ImGui's coordinates (with multi-viewport,
// the desktop's).
pub fn (vp &C.ImGuiViewport) pos() Vec2 {
	return Vec2.from_c(vp.Pos)
}

// size returns the viewport's size.
pub fn (vp &C.ImGuiViewport) size() Vec2 {
	return Vec2.from_c(vp.Size)
}

// work_pos returns the position of the viewport's work area (>= pos()).
pub fn (vp &C.ImGuiViewport) work_pos() Vec2 {
	return Vec2.from_c(vp.WorkPos)
}

// work_size returns the size of the viewport's work area (<= size()).
pub fn (vp &C.ImGuiViewport) work_size() Vec2 {
	return Vec2.from_c(vp.WorkSize)
}

// ---- ImGuiPlatformIO: the viewports and monitors

// viewports returns all viewports; the first one is the main viewport.
pub fn (pio &C.ImGuiPlatformIO) viewports() []&C.ImGuiViewport {
	mut out := []&C.ImGuiViewport{cap: int(pio.Viewports.Size)}
	for i in 0 .. int(pio.Viewports.Size) {
		out << unsafe { pio.Viewports.Data[i] }
	}
	return out
}

// monitors returns the monitors, as the platform backend reported them (empty without
// a platform backend, e.g. headless).
pub fn (pio &C.ImGuiPlatformIO) monitors() []PlatformMonitor {
	mut out := []PlatformMonitor{cap: int(pio.Monitors.Size)}
	for i in 0 .. int(pio.Monitors.Size) {
		out << PlatformMonitor.from_c(unsafe { pio.Monitors.Data[i] })
	}
	return out
}

// PlatformMonitor is ImGuiPlatformMonitor, a plain value: the area of a monitor in
// Dear ImGui's (desktop) coordinates, and its DPI scale.
pub struct PlatformMonitor {
pub mut:
	main_pos        Vec2
	main_size       Vec2
	work_pos        Vec2 // the area without task bars and the like
	work_size       Vec2
	dpi_scale       f32 = 1 // 1: 96 DPI
	platform_handle voidptr // the backend's handle, e.g. a GLFWmonitor*
}

// c converts to cimgui's ImGuiPlatformMonitor.
pub fn (m PlatformMonitor) c() C.ImGuiPlatformMonitor {
	return C.ImGuiPlatformMonitor{
		MainPos:        m.main_pos.c()
		MainSize:       m.main_size.c()
		WorkPos:        m.work_pos.c()
		WorkSize:       m.work_size.c()
		DpiScale:       m.dpi_scale
		PlatformHandle: m.platform_handle
	}
}

// from_c converts an ImGuiPlatformMonitor.
pub fn PlatformMonitor.from_c(m C.ImGuiPlatformMonitor) PlatformMonitor {
	return PlatformMonitor{
		main_pos:        Vec2.from_c(m.MainPos)
		main_size:       Vec2.from_c(m.MainSize)
		work_pos:        Vec2.from_c(m.WorkPos)
		work_size:       Vec2.from_c(m.WorkSize)
		dpi_scale:       m.DpiScale
		platform_handle: m.PlatformHandle
	}
}

// PlatformImeData is ImGuiPlatformImeData, a plain value: where the platform should
// show its input method editor. Dear ImGui passes it to the platform's
// Platform_SetImeDataFn handler (ImGuiPlatformIO).
pub struct PlatformImeData {
pub mut:
	want_visible      bool // a widget wants the IME to be visible
	want_text_input   bool // a widget wants text input
	input_pos         Vec2 // position of the input cursor
	input_line_height f32
	viewport_id       u32 // the viewport of the input
}

// c converts to cimgui's ImGuiPlatformImeData.
pub fn (d PlatformImeData) c() C.ImGuiPlatformImeData {
	return C.ImGuiPlatformImeData{
		WantVisible:     d.want_visible
		WantTextInput:   d.want_text_input
		InputPos:        d.input_pos.c()
		InputLineHeight: d.input_line_height
		ViewportId:      d.viewport_id
	}
}

// from_c converts an ImGuiPlatformImeData.
pub fn PlatformImeData.from_c(d C.ImGuiPlatformImeData) PlatformImeData {
	return PlatformImeData{
		want_visible:      d.WantVisible
		want_text_input:   d.WantTextInput
		input_pos:         Vec2.from_c(d.InputPos)
		input_line_height: d.InputLineHeight
		viewport_id:       d.ViewportId
	}
}

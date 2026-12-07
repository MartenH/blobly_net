module imgui

// Context lifecycle, frames and global state. The host (host.c.v) does all of this for
// a window; these are for custom hosts and headless use.

// version is the Dear ImGui version string, e.g. '1.92.8'.
pub fn version() string {
	return vstring(C.igGetVersion())
}

// check_version asks Dear ImGui to verify that the sizes of its core structs, as V's C
// compiler sees them (cimgui.h), match the compiled library. It aborts with a message
// on a mismatch, like IMGUI_CHECKVERSION().
pub fn check_version() bool {
	return C.igDebugCheckVersionAndDataLayout(C.igGetVersion(), sizeof(C.ImGuiIO), sizeof(C.ImGuiStyle),
		sizeof(C.ImVec2_c), sizeof(C.ImVec4_c), sizeof(C.ImDrawVert), sizeof(u16))
}

// CreateContextCfg holds the options of create_context().
@[params]
pub struct CreateContextCfg {
pub:
	// shared_font_atlas is a font atlas that several contexts use (FontAtlas.share());
	// nil: the context creates its own, io().Fonts.
	shared_font_atlas &C.ImFontAtlas = unsafe { nil }
}

// create_context creates a Dear ImGui context and makes it current. With
// cfg.shared_font_atlas, Dear ImGui deletes that atlas when the last context that uses it
// is destroyed.
pub fn create_context(cfg CreateContextCfg) &C.ImGuiContext {
	check_version()
	return C.igCreateContext(cfg.shared_font_atlas)
}

// DestroyContextCfg holds the options of destroy_context().
@[params]
pub struct DestroyContextCfg {
pub:
	ctx &C.ImGuiContext = unsafe { nil } // the context to destroy; nil: the current one
}

// destroy_context destroys cfg.ctx, by default the current context. It saves the ini
// file first (when there is one), and releases the file name set_ini_filename() keeps.
pub fn destroy_context(cfg DestroyContextCfg) {
	ctx := if cfg.ctx == unsafe { nil } { C.igGetCurrentContext() } else { cfg.ctx }
	C.igDestroyContext(cfg.ctx)
	mut keep := unsafe { ini_filenames }
	keep.names.delete(voidptr(ctx))
}

// io returns the current context's ImGuiIO.
pub fn io() &C.ImGuiIO {
	return C.igGetIO_Nil()
}

// platform_io returns the current context's ImGuiPlatformIO.
pub fn platform_io() &C.ImGuiPlatformIO {
	return C.igGetPlatformIO_Nil()
}

// style returns the current style, for changing sizes and colours.
pub fn style() &C.ImGuiStyle {
	return C.igGetStyle()
}

// new_frame starts a frame (after the backends' NewFrame).
pub fn new_frame() {
	C.igNewFrame()
}

// end_frame ends a frame without rendering (render() calls it).
pub fn end_frame() {
	C.igEndFrame()
}

// render ends the frame and builds the draw data.
pub fn render() {
	C.igRender()
}

// draw_data returns the draw data built by the last render().
pub fn draw_data() &C.ImDrawData {
	return C.igGetDrawData()
}

// frame_count is the number of frames since the context was created.
pub fn frame_count() int {
	return C.igGetFrameCount()
}

// time is the time in seconds as Dear ImGui sees it (sum of io.DeltaTime).
pub fn time() f64 {
	return C.igGetTime()
}

// Theme is one of Dear ImGui's built-in colour themes, for set_theme() and AppCfg.
pub enum Theme {
	dark
	light
	classic
}

// StyleColorsCfg holds the options of set_theme() and the style_colors_* functions.
@[params]
pub struct StyleColorsCfg {
pub:
	// dst is the style that gets the colours, e.g. a Style's raw(); nil: the current
	// context's style().
	dst &C.ImGuiStyle = unsafe { nil }
}

// style_colors_dark sets the colours of Dear ImGui's dark theme (the default).
pub fn style_colors_dark(cfg StyleColorsCfg) {
	C.igStyleColorsDark(cfg.dst)
}

// style_colors_light sets the colours of Dear ImGui's light theme.
pub fn style_colors_light(cfg StyleColorsCfg) {
	C.igStyleColorsLight(cfg.dst)
}

// style_colors_classic sets the colours of Dear ImGui's classic theme.
pub fn style_colors_classic(cfg StyleColorsCfg) {
	C.igStyleColorsClassic(cfg.dst)
}

// set_theme applies one of Dear ImGui's built-in colour themes (to cfg.dst, by default
// the current style()), with style_colors_dark/light/classic().
pub fn set_theme(t Theme, cfg StyleColorsCfg) {
	match t {
		.dark { style_colors_dark(cfg) }
		.light { style_colors_light(cfg) }
		.classic { style_colors_classic(cfg) }
	}
}

// style_color returns the style colour `idx`.
pub fn style_color(idx Col) Vec4 {
	return Vec4.from_c(*C.igGetStyleColorVec4(idx))
}

// color_u32 returns the style colour `idx` packed as ImU32, with its alpha multiplied by
// the style's global alpha and cfg.alpha_mul.
pub fn color_u32(idx Col, cfg ColorU32Cfg) u32 {
	return C.igGetColorU32_Col(idx, cfg.alpha_mul)
}

// show_demo_window shows Dear ImGui's demo window.
pub fn show_demo_window() {
	C.igShowDemoWindow(unsafe { nil })
}

// show_demo_window_closable is show_demo_window with a close button that sets `open` to
// false.
pub fn show_demo_window_closable(open &bool) {
	C.igShowDemoWindow(open)
}

// show_metrics_window shows Dear ImGui's metrics/debugger window.
pub fn show_metrics_window() {
	C.igShowMetricsWindow(unsafe { nil })
}

// show_metrics_window_closable is show_metrics_window with a close button that sets
// `open` to false.
pub fn show_metrics_window_closable(open &bool) {
	C.igShowMetricsWindow(open)
}

// IniFilenames holds the file names set_ini_filename() gave Dear ImGui, per context.
// Dear ImGui keeps the pointer (io().IniFilename) and its heap is not scanned by V's
// garbage collector, so V code must hold the string for as long as the context uses it.
struct IniFilenames {
mut:
	names map[voidptr]string
}

const ini_filenames = &IniFilenames{}

// set_ini_filename sets the file that window positions and sizes are loaded from and
// saved to ('' disables the ini file). The current context keeps its own copy of `path`
// (also through V's garbage collection) until it is replaced, cleared or the context is
// destroyed with destroy_context(), so any string will do, e.g. os.join_path(...).
pub fn set_ini_filename(path string) {
	ctx := voidptr(C.igGetCurrentContext())
	mut keep := unsafe { ini_filenames }
	mut i := io()
	if path == '' {
		i.IniFilename = unsafe { nil }
		keep.names.delete(ctx)
		return
	}
	// A copy: `path` may be a slice of a buffer that the caller changes later.
	name := path.clone()
	i.IniFilename = &char(name.str)
	keep.names[ctx] = name
}

// ini_filename returns the file that window positions are saved to ('': none), i.e.
// io().IniFilename.
pub fn ini_filename() string {
	// IniFilename is a `const char*`: the cast drops the const for vstring (only the
	// pointer type changes; vstring copies the string and handles nil)
	name := unsafe { &char(voidptr(io().IniFilename)) }
	return vstring(name)
}

// NullBackend is Dear ImGui's null renderer: it accepts font textures without drawing
// anything. Use it to run frames without a window (tests, tools).
pub struct NullBackend {}

// NullBackend.init sets the renderer flags of the current context (including
// RendererHasTextures, so the 1.92 dynamic font atlas works).
pub fn NullBackend.init() NullBackend {
	C.ImGui_ImplNullRender_Init()
	return NullBackend{}
}

// render processes the frame's texture requests; call it after render().
pub fn (n NullBackend) render() {
	C.ImGui_ImplNullRender_RenderDrawData(draw_data())
}

// shutdown clears the backend flags again.
pub fn (n NullBackend) shutdown() {
	C.ImGui_ImplNullRender_Shutdown()
}

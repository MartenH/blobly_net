module imgui

import os

// The GLFW + OpenGL 3 host: one window, Dear ImGui with its GLFW and OpenGL 3 backends,
// FreeType fonts scaled for the monitor, and an event-driven frame loop that sleeps
// while nothing happens. Other threads wake it with wake().

#include <GLFW/glfw3.h>
#include "vimgui_host.h"

// GLFWvidmode is GLFW's video mode of a monitor (only used through pointers).
@[typedef]
pub struct C.GLFWvidmode {}

fn C.glfwInit() i32
fn C.vimgui_wake()
fn C.vimgui_set_glfw_alive(alive i32)
fn C.vimgui_set_glfw_error_callback(cb fn (code i32, desc &char))
fn C.glfwTerminate()
fn C.glfwWindowHint(hint i32, value i32)
fn C.glfwCreateWindow(width i32, height i32, title &char, monitor &C.GLFWmonitor, share &C.GLFWwindow) &C.GLFWwindow
fn C.glfwDestroyWindow(window &C.GLFWwindow)
fn C.glfwMakeContextCurrent(window &C.GLFWwindow)
fn C.glfwGetCurrentContext() &C.GLFWwindow
fn C.glfwSwapInterval(interval i32)
fn C.glfwWindowShouldClose(window &C.GLFWwindow) i32
fn C.glfwSetWindowShouldClose(window &C.GLFWwindow, value i32)
fn C.glfwPollEvents()
fn C.glfwWaitEventsTimeout(timeout f64)
fn C.glfwPostEmptyEvent()
fn C.glfwGetFramebufferSize(window &C.GLFWwindow, width &i32, height &i32)
fn C.glfwGetWindowSize(window &C.GLFWwindow, width &i32, height &i32)
fn C.glfwSwapBuffers(window &C.GLFWwindow)
fn C.glfwGetTime() f64
fn C.glfwGetPrimaryMonitor() &C.GLFWmonitor
fn C.glfwGetWindowAttrib(window &C.GLFWwindow, attrib i32) i32
fn C.glfwSetWindowTitle(window &C.GLFWwindow, title &char)
fn C.glfwShowWindow(window &C.GLFWwindow)
fn C.glViewport(x i32, y i32, width i32, height i32)
fn C.glClearColor(r f32, g f32, b f32, a f32)
fn C.glClear(mask u32)
fn C.glReadBuffer(mode u32)
fn C.glReadPixels(x i32, y i32, width i32, height i32, format u32, typ u32, data voidptr)

const glfw_context_version_major = i32(0x00022002)
const glfw_context_version_minor = i32(0x00022003)
const glfw_opengl_forward_compat = i32(0x00022006)
const glfw_opengl_profile = i32(0x00022008)
const glfw_opengl_core_profile = i32(0x00032001)
const glfw_iconified = i32(0x00020002)
const glfw_visible = i32(0x00020004)
const gl_color_buffer_bit = u32(0x00004000)
const gl_back = u32(0x0405)
const gl_pack_alignment = u32(0x0D05)
const gl_rgb = u32(0x1907)

// AppConfig configures the window, the fonts and the frame loop.
@[params]
pub struct AppConfig {
pub:
	title       string = 'v-imgui'
	width       int    = 1280 // logical size; multiplied by the scale
	height      int    = 800
	vsync       bool   = true
	hidden      bool // create the window hidden (tests)
	theme       Theme
	clear_color Vec4 = Vec4{0.1, 0.1, 0.12, 1}
	// Fonts. The main font is font_path, else the installed font_family; merge_fonts
	// (families or files) add their glyphs to it, e.g. a symbol font. mono_family is
	// loaded as App.mono_font. Without any font file, Dear ImGui's built-in font is used.
	font_family string = 'sans-serif'
	font_path   string
	font_size   f32 = 15 // pixels at scale 1
	merge_fonts []string
	mono_family string = 'monospace'
	// 0: the primary monitor's content scale (env VIMGUI_SCALE overrides it).
	scale f32
	// Dear ImGui settings
	ini_path     string // where window layout is saved; '' = not saved
	docking      bool
	keyboard_nav bool = true
	// Multi-viewport: a Dear ImGui window moved out of the main window gets an OS window
	// of its own (ConfigFlags.viewports_enable). Needs a platform that can place windows
	// (X11; not Wayland, where Dear ImGui turns it off again).
	viewports bool
	// Frame loop: when idle the loop sleeps up to idle_timeout seconds; after any event
	// it renders settle_frames more frames so hover and animations finish.
	idle_timeout  f64 = 0.5
	settle_frames int = 3
	// Stop after this many frames (0 = run until closed). Env VIMGUI_MAX_FRAMES sets it
	// too, which is how the examples are smoke-tested.
	max_frames int
	// With max_frames: the last frame is saved to this file as a binary PPM (P6), read
	// back before it is shown. For checking a window no screen capture sees (WSLg, a CI
	// display). Env VIMGUI_SCREENSHOT sets it too.
	screenshot string
}

// App is a running window.
pub struct App {
pub:
	cfg AppConfig
pub mut:
	window     &C.GLFWwindow = unsafe { nil }
	scale      f32           = 1
	font       &C.ImFont     = unsafe { nil } // the main UI font
	mono_font  &C.ImFont     = unsafe { nil } // monospace font (falls back to the main font)
	frames     u64 // frames rendered so far
	max_frames u64
	screenshot string // the file the last frame is saved to (see AppConfig.screenshot)
mut:
	ctx         &C.ImGuiContext = unsafe { nil }
	busy_frames int
	ini_path    string
	shut_down   bool
	glfw_ready  bool // the backends were initialised (shutdown must match)
	gl_ready    bool
}

fn glfw_error(code i32, desc &char) {
	eprintln('glfw error ${code}: ${vstring(desc)}')
}

// display_available reports whether a display is configured: on Linux and the BSDs X11
// or Wayland (DISPLAY or WAYLAND_DISPLAY); Windows and macOS always have one.
pub fn display_available() bool {
	$if windows || macos {
		return true
	} $else {
		return os.getenv('DISPLAY') != '' || os.getenv('WAYLAND_DISPLAY') != ''
	}
}

// gl_context returns the OpenGL version the host asks GLFW for, and the GLSL version
// line Dear ImGui's OpenGL 3 renderer compiles its shaders with. macOS only has core
// profiles (3.2 and later, forward-compatible), with GLSL 150; elsewhere OpenGL 3.0
// with GLSL 130 works everywhere, as in Dear ImGui's GLFW/OpenGL 3 example.
fn gl_context() (int, int, string) {
	$if macos {
		return 3, 2, '#version 150'
	} $else {
		return 3, 0, '#version 130'
	}
}

// NoDisplayError is App.new's error when GLFW cannot connect to a display at all, as
// opposed to a failure to create the window, the OpenGL context or the backends.
pub struct NoDisplayError {
	Error
}

// msg describes the error.
pub fn (e NoDisplayError) msg() string {
	return 'glfwInit failed: no usable display'
}

// App.new opens the window and sets up Dear ImGui, its backends and the fonts.
pub fn App.new(cfg AppConfig) !&App {
	C.vimgui_set_glfw_error_callback(glfw_error)
	if C.glfwInit() == 0 {
		return NoDisplayError{}
	}
	C.vimgui_set_glfw_alive(1)
	mut app := &App{
		cfg:      cfg
		ini_path: cfg.ini_path
	}
	app.max_frames = u64(cfg.max_frames)
	if env := os.getenv_opt('VIMGUI_MAX_FRAMES') {
		app.max_frames = env.u64()
	}
	app.screenshot = cfg.screenshot
	if env := os.getenv_opt('VIMGUI_SCREENSHOT') {
		app.screenshot = env
	}
	app.scale = cfg.scale
	if s := os.getenv_opt('VIMGUI_SCALE') {
		app.scale = f32(s.f64())
	}
	if app.scale <= 0 {
		app.scale = C.ImGui_ImplGlfw_GetContentScaleForMonitor(C.glfwGetPrimaryMonitor())
	}
	if app.scale <= 0 {
		app.scale = 1
	}

	// OpenGL 3.0 + GLSL 130 (macOS: 3.2 core + GLSL 150, see gl_context), as Dear
	// ImGui's GLFW/OpenGL 3 example. Like that example, the size is scaled here and
	// GLFW_SCALE_TO_MONITOR is not set: on X11, GLFW would multiply the size by the
	// content scale a second time. On macOS the scale is 1 (Dear ImGui's GLFW backend
	// reports no content scale there): window sizes are in points, and a Retina
	// framebuffer has more pixels, which the backends account for
	// (io.DisplayFramebufferScale; fonts are rasterised at that density).
	gl_major, gl_minor, glsl := gl_context()
	C.glfwWindowHint(glfw_context_version_major, i32(gl_major))
	C.glfwWindowHint(glfw_context_version_minor, i32(gl_minor))
	$if macos {
		C.glfwWindowHint(glfw_opengl_profile, glfw_opengl_core_profile)
		C.glfwWindowHint(glfw_opengl_forward_compat, 1)
	}
	if cfg.hidden {
		C.glfwWindowHint(glfw_visible, 0)
	}
	app.window = C.glfwCreateWindow(i32(f32(cfg.width) * app.scale), i32(f32(cfg.height) * app.scale),
		cstr(cfg.title), unsafe { nil }, unsafe { nil })
	if app.window == unsafe { nil } {
		C.vimgui_set_glfw_alive(0)
		C.glfwTerminate()
		return error('could not create a GLFW window with OpenGL ${gl_major}.${gl_minor}')
	}
	C.glfwMakeContextCurrent(app.window)
	C.glfwSwapInterval(if cfg.vsync { 1 } else { 0 })

	app.ctx = create_context()
	mut gio := io()
	if cfg.keyboard_nav {
		gio.ConfigFlags.set(.nav_enable_keyboard)
	}
	if cfg.docking {
		gio.ConfigFlags.set(.docking_enable)
	}
	if cfg.viewports {
		gio.ConfigFlags.set(.viewports_enable)
	}
	set_ini_filename(app.ini_path)
	set_theme(cfg.theme)
	mut st := style()
	C.ImGuiStyle_ScaleAllSizes(st, app.scale)
	st.FontScaleDpi = app.scale
	st.FontSizeBase = cfg.font_size
	if cfg.viewports {
		// As in Dear ImGui's examples: platform windows look like the windows they host.
		st.WindowRounding = 0
		st.Colors[int(Col.window_bg)].w = 1
	}

	if !C.ImGui_ImplGlfw_InitForOpenGL(app.window, true) {
		app.shutdown()
		return error('ImGui_ImplGlfw_InitForOpenGL failed')
	}
	app.glfw_ready = true
	if !C.ImGui_ImplOpenGL3_Init(cstr(glsl)) {
		app.shutdown()
		return error('ImGui_ImplOpenGL3_Init failed')
	}
	app.gl_ready = true
	app.load_fonts()
	return app
}

fn (mut app App) load_fonts() {
	use_freetype()
	size := app.cfg.font_size
	main_path := if app.cfg.font_path != '' {
		app.cfg.font_path
	} else {
		find_font(app.cfg.font_family)
	}
	if f := add_font_file(main_path, size_pixels: size) {
		app.font = f
		for m in app.cfg.merge_fonts {
			p := find_font(m)
			if p == '' || add_font_file(p, size_pixels: size, merge_mode: true) == none {
				eprintln('v-imgui: font `${m}` not found, not merged')
			}
		}
	} else {
		if main_path != '' {
			eprintln('v-imgui: cannot load font ${main_path}, using the built-in font')
		} else {
			eprintln('v-imgui: font `${app.cfg.font_family}` not found, using the built-in font')
		}
		app.font = add_default_font(size_pixels: size) or {
			panic('v-imgui: cannot add the built-in font')
		}
	}
	app.mono_font = app.font
	if app.cfg.mono_family != '' {
		if f := add_font_family(app.cfg.mono_family, size_pixels: size) {
			app.mono_font = f
		}
	}
	set_default_font(app.font)
}

// wake makes a sleeping frame loop render a frame. It is safe to call from any thread,
// e.g. after a worker thread has queued a result, and also while or after the app shuts
// down (then it does nothing): c/vimgui_host.cpp serialises it with glfwTerminate.
pub fn wake() {
	C.vimgui_wake()
}

// request_frames keeps the loop rendering for `n` more frames (animations, progress).
pub fn (mut app App) request_frames(n int) {
	if n > app.busy_frames {
		app.busy_frames = n
	}
}

// should_close reports whether the window was closed or close() was called.
pub fn (app &App) should_close() bool {
	if app.max_frames > 0 && app.frames >= app.max_frames {
		return true
	}
	return C.glfwWindowShouldClose(app.window) != 0
}

// window_size is the window's size in screen coordinates (the configured size times
// the scale, unless the user or the window manager resized it).
pub fn (app &App) window_size() (int, int) {
	mut w := i32(0)
	mut h := i32(0)
	C.glfwGetWindowSize(app.window, &w, &h)
	return int(w), int(h)
}

// close asks the loop to stop after the current frame.
pub fn (mut app App) close() {
	C.glfwSetWindowShouldClose(app.window, 1)
}

// set_title changes the window title.
pub fn (mut app App) set_title(title string) {
	C.glfwSetWindowTitle(app.window, cstr(title))
}

// wait_events sleeps until there is something to draw: an input event, wake(), the
// idle timeout (text cursor blink, tooltips) or pending request_frames().
fn (mut app App) wait_events() {
	if app.max_frames > 0 || app.busy_frames > 0 {
		C.glfwPollEvents()
		if app.busy_frames > 0 {
			app.busy_frames--
		}
		return
	}
	for {
		mut timeout := app.cfg.idle_timeout
		if io().WantTextInput && timeout > 0.25 {
			timeout = 0.25
		}
		t0 := C.glfwGetTime()
		C.glfwWaitEventsTimeout(timeout)
		if C.glfwGetTime() - t0 < timeout * 0.9 {
			// Woken by an event rather than the timeout: let the UI settle.
			app.busy_frames = app.cfg.settle_frames
		}
		if C.glfwGetWindowAttrib(app.window, glfw_iconified) == 0
			|| C.glfwWindowShouldClose(app.window) != 0 {
			return
		}
		// Minimised: draw nothing and keep sleeping.
	}
}

// begin_frame waits for events and starts a frame; false when the app should stop.
pub fn (mut app App) begin_frame() bool {
	if app.should_close() {
		return false
	}
	app.wait_events()
	C.ImGui_ImplOpenGL3_NewFrame()
	C.ImGui_ImplGlfw_NewFrame()
	C.igNewFrame()
	return true
}

// end_frame renders the frame and shows it.
pub fn (mut app App) end_frame() {
	C.igRender()
	mut w := i32(0)
	mut h := i32(0)
	C.glfwGetFramebufferSize(app.window, &w, &h)
	C.glViewport(0, 0, w, h)
	c := app.cfg.clear_color
	C.glClearColor(c.x * c.w, c.y * c.w, c.z * c.w, c.w)
	C.glClear(gl_color_buffer_bit)
	C.ImGui_ImplOpenGL3_RenderDrawData(C.igGetDrawData())
	if app.screenshot != '' && app.max_frames > 0 && app.frames + 1 == app.max_frames {
		save_ppm(app.screenshot, int(w), int(h)) or { eprintln('v-imgui: screenshot: ${err.msg()}') }
	}
	if io().ConfigFlags.has(.viewports_enable) {
		// Multi-viewport: the platform windows have OpenGL contexts of their own, and
		// rendering them changes the current one.
		backup := C.glfwGetCurrentContext()
		update_platform_windows()
		render_platform_windows_default()
		C.glfwMakeContextCurrent(backup)
	}
	C.glfwSwapBuffers(app.window)
	app.frames++
}

// save_ppm writes the back buffer (w x h pixels) to path as a binary PPM, top row first.
fn save_ppm(path string, w int, h int) ! {
	if w <= 0 || h <= 0 {
		return error('the framebuffer is empty')
	}
	mut px := []u8{len: w * h * 3}
	C.glReadBuffer(gl_back)
	C.glPixelStorei(gl_pack_alignment, 1)
	C.glReadPixels(0, 0, i32(w), i32(h), gl_rgb, gl_unsigned_byte, px.data)
	mut f := os.create(path)!
	defer {
		f.close()
	}
	f.write_string('P6\n${w} ${h}\n255\n')!
	row := w * 3
	for y := h - 1; y >= 0; y-- { // OpenGL's first row is the bottom one
		f.write(px[y * row..(y + 1) * row])!
	}
}

// run calls `frame` once per frame until the window is closed, then shuts down.
pub fn (mut app App) run(frame fn (mut app App)) {
	for app.begin_frame() {
		frame(mut app)
		app.end_frame()
	}
	app.shutdown()
}

// shutdown tears down the backends, the context and the window. run() calls it.
pub fn (mut app App) shutdown() {
	if app.shut_down {
		return
	}
	app.shut_down = true
	if app.ctx != unsafe { nil } {
		// Close the platform windows (multi-viewport) while both backends are alive,
		// then make the main window's context current for the renderer's shutdown.
		destroy_platform_windows()
		if app.window != unsafe { nil } {
			C.glfwMakeContextCurrent(app.window)
		}
		if app.gl_ready {
			C.ImGui_ImplOpenGL3_Shutdown()
		}
		if app.glfw_ready {
			C.ImGui_ImplGlfw_Shutdown()
		}
		destroy_context(ctx: app.ctx)
		app.ctx = unsafe { nil }
	}
	if app.window != unsafe { nil } {
		C.glfwDestroyWindow(app.window)
		app.window = unsafe { nil }
	}
	C.vimgui_set_glfw_alive(0)
	C.glfwTerminate()
}

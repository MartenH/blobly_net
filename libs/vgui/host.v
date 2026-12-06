// host.v — vgui's own host: the GLFW window and context, the event-driven wait with busy
// frames, the render/present split, the PPM dump, the theme, fonts, ini, the menu bar and the
// dock grips and splitters, over v-imgui's raw C layer.
module vgui

import imgui
import imgui.plot as _

// macOS's GL driver deprecated the fixed-function/compatibility API in 10.14 but still ships
// it; v-imgui's imgui.c.v passes -DGL_SILENCE_DEPRECATION on darwin, which silences the warning
// noise from the plain gl* calls here rather than rewriting them onto a second, VAO-based path
// this module has no other reason to carry.

// GLFWimage is GLFW's image (glfw3.h): an icon candidate for glfwSetWindowIcon.
@[typedef]
struct C.GLFWimage {
mut:
	width  i32
	height i32
	pixels &u8 = unsafe { nil }
}

fn C.glfwSetWindowPos(window &C.GLFWwindow, xpos i32, ypos i32)
fn C.glfwSetWindowIcon(window &C.GLFWwindow, count i32, images &C.GLFWimage)

// glfw3.h
const host_glfw_context_version_major = i32(0x00022002)
const host_glfw_context_version_minor = i32(0x00022003)
const host_glfw_opengl_forward_compat = i32(0x00022006)
const host_glfw_opengl_profile = i32(0x00022008)
const host_glfw_opengl_core_profile = i32(0x00032001)
const host_glfw_true = i32(1)

// GL 1.1 tokens (gl.h)
const host_gl_texture_2d = u32(0x0DE1)
const host_gl_texture_mag_filter = u32(0x2800)
const host_gl_texture_min_filter = u32(0x2801)
const host_gl_texture_wrap_s = u32(0x2802)
const host_gl_texture_wrap_t = u32(0x2803)
const host_gl_linear = i32(0x2601)
// GL 1.2 token; Windows' GL 1.1 header may lack it
const host_gl_clamp_to_edge = i32(0x812F)
const host_gl_unpack_alignment = u32(0x0CF5)
const host_gl_pack_alignment = u32(0x0D05)
const host_gl_rgb = u32(0x1907)
const host_gl_rgba = u32(0x1908)
const host_gl_unsigned_byte = u32(0x1401)
const host_gl_color_buffer_bit = u32(0x00004000)
const host_gl_back = u32(0x0405)

// HostViewportFn is the shape of ImGuiPlatformIO's Platform_RenderWindow,
// Renderer_RenderWindow, Platform_SwapBuffers and Renderer_SwapBuffers.
type HostViewportFn = fn (vp &C.ImGuiViewport, render_arg voidptr)

// HostState is the host's state between frames.
struct HostState {
mut:
	win          &C.GLFWwindow = unsafe { nil }
	event_driven bool          = true
	dump         &char         = unsafe { nil }
	// Frames to keep rendering at full rate after the last UI activity, so imgui animations
	// (window close, dock reflow, tab/hover fades) play smoothly instead of at the idle wait
	// rate. Set in vgui_frame_end when activity is detected; counted down here.
	busy_frames  int
	dockspace_id u32
	// Menu-bar vertical padding — the host window's menu-bar height is baked at Begin() from
	// FramePadding.y, so we push a bigger value just around Begin() (and again around the menu
	// items in vgui_menu_bar_begin) to get a tall, easy-to-hit menu bar without inflating every
	// other framed widget.
	menu_pad_y f32 = 16.0
	// vgui_set_ini_path: where ImGui keeps window rects and the dock tree. Default is imgui.ini in
	// the working directory, i.e. per checkout or bundle; the app points it at the same per-user
	// directory its settings live in, so the layout and the preferences have ONE home (#306).
	//
	// The APP owns the write (#308). IniFilename stays null -- ImGui's own writer is fopen, write,
	// fclose over the live path, so an overlapping write from a second instance of one user could
	// leave a half-written file, and ImGui answers an unreadable layout by silently falling back to
	// the default one. Read here (before the first frame, which is when NewFrame would have done
	// it), and written by the app through the temp-and-rename every other per-user file here goes
	// through. What is NOT bought back is coordination: two instances still race, and the last
	// writer still wins, exactly as for settings.toml (#309).
	ini_path string
}

const host_st = &HostState{}

// apply our style tweaks on top of imgui's palette (StyleColors* resets these, so this
// is re-run after every theme switch).
fn host_apply_style_tweaks() {
	mut s := C.igGetStyle()
	// imgui defaults are very tight — loosen the whole UI for a desktop-app feel.
	s.WindowPadding = C.ImVec2_c{10.0, 8.0}
	s.FramePadding = C.ImVec2_c{10.0, 7.0} // taller menu bar / buttons / inputs
	s.ItemSpacing = C.ImVec2_c{10.0, 8.0} // gap between widgets (rows breathe)
	s.ItemInnerSpacing = C.ImVec2_c{8.0, 6.0}
	s.CellPadding = C.ImVec2_c{8.0, 4.0} // table cell padding
	s.IndentSpacing = 20.0
	s.ScrollbarSize = 14.0
	s.GrabMinSize = 12.0
	s.WindowRounding = 5.0
	s.FrameRounding = 4.0
	s.PopupRounding = 4.0
	s.TabRounding = 4.0
	s.GrabRounding = 3.0
	s.ScrollbarRounding = 4.0
	s.WindowBorderSize = 1.0
	s.FrameBorderSize = 0.0
	s.DockingSeparatorSize = 6.0 // the bar between docked panels, as wide as a pane's
}

// hx() unpacks 0xRRGGBB (+ alpha) into an imgui ImVec4.
fn host_hx(c u32, a f32) C.ImVec4_c {
	return C.ImVec4_c{f32((c >> 16) & 0xFF) / 255.0, f32((c >> 8) & 0xFF) / 255.0, f32(c & 0xFF) / 255.0, a}
}

// VS Code "Dark+" flavoured palette — neutral #1E1E1E greys with a #007ACC blue accent
// (selection/headers/checks). Seeds every slot from StyleColorsDark first so slots not set
// below (text links, nav highlights) stay sane, then overlays the visible chrome.
fn host_style_vscode_dark() {
	C.igStyleColorsDark(unsafe { nil })
	bg0, bg1, bg2, bg3 := u32(0x1E1E1E), u32(0x252526), u32(0x2D2D2D), u32(0x333333)
	input, input_hov, border, border_lt := u32(0x3C3C3C), u32(0x464647), u32(0x3C3C3C), u32(0x303031)
	txt, txt_dim := u32(0xD4D4D4), u32(0x858585)
	accent, accent_hov, sel, sel_text := u32(0x007ACC), u32(0x1177BB), u32(0x094771), u32(0x264F78)
	mut st := C.igGetStyle()
	st.Colors[int(imgui.Col.text)] = host_hx(txt, 1.0)
	st.Colors[int(imgui.Col.text_disabled)] = host_hx(txt_dim, 1.0)
	st.Colors[int(imgui.Col.window_bg)] = host_hx(bg0, 1.0)
	st.Colors[int(imgui.Col.child_bg)] = host_hx(0, 0.0)
	st.Colors[int(imgui.Col.popup_bg)] = host_hx(bg1, 1.0)
	// WINDOW EDGES, and child-panel edges with them: ImGui has one Border slot and
	// vgui_child_begin asks for borders, so this colour outlines both. That is what bounds how
	// far it can go -- 1.51:1 was too little to separate two stacked windows, and the ~2.9:1 it
	// would take to clear the 3:1 guideline turns every child panel in the app into a wireframe.
	// 2.00:1 is the compromise, and it is deliberately the SMALLER half of net#154: the focus
	// cue above is what answers "which window am I about to click", and an outline cannot.
	st.Colors[int(imgui.Col.border)] = host_hx(0x4E4E4E, 1.0)
	st.Colors[int(imgui.Col.border_shadow)] = host_hx(0, 0.0)
	st.Colors[int(imgui.Col.frame_bg)] = host_hx(input, 1.0)
	st.Colors[int(imgui.Col.frame_bg_hovered)] = host_hx(input_hov, 1.0)
	st.Colors[int(imgui.Col.frame_bg_active)] = host_hx(sel, 1.0)
	st.Colors[int(imgui.Col.title_bg)] = host_hx(bg1, 1.0)
	// THE FOCUS CUE, and the theme had none. All three title slots were bg1, so a focused window
	// was drawn exactly like an unfocused one -- and at 1.09:1 against the body the bar itself is
	// barely a bar. Overlapping floating windows had a 1px 1.51:1 outline between them and
	// nothing else, which is what "you have to look twice to click the right one" is (net#154).
	//
	// `sel`, NOT `accent`, and the difference is one a screenshot settled. ImGui paints a DOCKED
	// node's tab-bar background from these same slots, so this colour is not the narrow strip on
	// a floating window it looks like in the palette -- it is a full-width bar across the top of
	// whichever docked panel has focus. In accent (3.40:1) that is a slab of bright blue and the
	// loudest thing on screen. `sel` is the palette's dark selection blue: a clear hue shift off
	// the neutral bar next to it, at a weight a full-width strip can carry.
	st.Colors[int(imgui.Col.title_bg_active)] = host_hx(sel, 1.0)
	st.Colors[int(imgui.Col.title_bg_collapsed)] = host_hx(bg1, 1.0)
	st.Colors[int(imgui.Col.menu_bar_bg)] = host_hx(bg1, 1.0)
	st.Colors[int(imgui.Col.scrollbar_bg)] = host_hx(bg0, 1.0)
	st.Colors[int(imgui.Col.scrollbar_grab)] = host_hx(0x4E4E4E, 1.0)
	st.Colors[int(imgui.Col.scrollbar_grab_hovered)] = host_hx(0x5A5A5A, 1.0)
	st.Colors[int(imgui.Col.scrollbar_grab_active)] = host_hx(0x646464, 1.0)
	st.Colors[int(imgui.Col.check_mark)] = host_hx(accent, 1.0)
	st.Colors[int(imgui.Col.slider_grab)] = host_hx(accent, 1.0)
	st.Colors[int(imgui.Col.slider_grab_active)] = host_hx(accent_hov, 1.0)
	st.Colors[int(imgui.Col.button)] = host_hx(bg3, 1.0)
	st.Colors[int(imgui.Col.button_hovered)] = host_hx(0x454545, 1.0)
	st.Colors[int(imgui.Col.button_active)] = host_hx(sel, 1.0)
	st.Colors[int(imgui.Col.header)] = host_hx(sel, 1.0) // selected rows / tree / menu items
	st.Colors[int(imgui.Col.header_hovered)] = host_hx(0x37373D, 1.0)
	st.Colors[int(imgui.Col.header_active)] = host_hx(sel, 1.0)
	st.Colors[int(imgui.Col.separator)] = host_hx(border, 1.0)
	st.Colors[int(imgui.Col.separator_hovered)] = host_hx(accent, 1.0)
	st.Colors[int(imgui.Col.separator_active)] = host_hx(accent, 1.0)
	st.Colors[int(imgui.Col.resize_grip)] = host_hx(bg3, 1.0)
	st.Colors[int(imgui.Col.resize_grip_hovered)] = host_hx(accent, 1.0)
	st.Colors[int(imgui.Col.resize_grip_active)] = host_hx(accent_hov, 1.0)
	st.Colors[int(imgui.Col.plot_lines)] = host_hx(accent, 1.0)
	st.Colors[int(imgui.Col.plot_lines_hovered)] = host_hx(accent_hov, 1.0)
	st.Colors[int(imgui.Col.plot_histogram)] = host_hx(accent, 1.0)
	st.Colors[int(imgui.Col.plot_histogram_hovered)] = host_hx(accent_hov, 1.0)
	st.Colors[int(imgui.Col.text_selected_bg)] = host_hx(sel_text, 1.0)
	st.Colors[int(imgui.Col.tab)] = host_hx(bg2, 1.0)
	// HOVER YOU CAN SEE (net#155). At 1.32:1 over the resting tab the old hover was invisible,
	// which is a shame because hover is exactly when a cue is useful: the pointer is already on
	// the thing, and nothing else in this GUI says a tab can be dragged. Accent-family, so it
	// reads as the same "this is interactive" language as the overline below and the docking
	// preview the drag itself produces.
	st.Colors[int(imgui.Col.tab_hovered)] = host_hx(0x0E639C, 1.0)
	st.Colors[int(imgui.Col.tab_selected)] = host_hx(bg0, 1.0)
	st.Colors[int(imgui.Col.tab_dimmed)] = host_hx(bg1, 1.0)
	st.Colors[int(imgui.Col.tab_dimmed_selected)] = host_hx(bg0, 1.0)
	// THE DOCKED HALF OF THE FOCUS CUE. TabSelected and TabDimmedSelected are both bg0 on
	// purpose -- the VS Code look, where the active tab merges into the pane under it -- so a
	// dock node looked the same whether it had focus or not, and changing the fills to fix that
	// would trade one deliberate thing for another. The overline is a separate slot: it marks the
	// focused node's active tab without touching a single fill.
	st.Colors[int(imgui.Col.tab_selected_overline)] = host_hx(accent, 1.0)
	// TRANSPARENT, as every built-in ImGui style sets it -- and here it is the point rather than
	// a convention followed. The overline IS the focus cue, so an unfocused node carrying a
	// faint one of its own weakens exactly the distinction it exists to draw. Present or absent
	// reads faster than bright or dim.
	st.Colors[int(imgui.Col.tab_dimmed_selected_overline)] = host_hx(0, 0.0)
	st.Colors[int(imgui.Col.docking_preview)] = host_hx(accent, 0.4)
	st.Colors[int(imgui.Col.docking_empty_bg)] = host_hx(bg0, 1.0)
	st.Colors[int(imgui.Col.table_header_bg)] = host_hx(bg1, 1.0)
	st.Colors[int(imgui.Col.table_border_strong)] = host_hx(border, 1.0)
	st.Colors[int(imgui.Col.table_border_light)] = host_hx(border_lt, 1.0)
}

fn vgui_set_theme(dark int) {
	if dark != 0 {
		host_style_vscode_dark()
	} else {
		C.igStyleColorsLight(unsafe { nil })
	}
	host_apply_style_tweaks()
}

// scale ALL UI text (1.0 = the loaded font's native size). imgui 1.92 moved this from
// io.FontGlobalScale to style.FontScaleMain.
fn vgui_set_font_scale(s f32) {
	mut st := C.igGetStyle()
	st.FontScaleMain = s
}

// jump to an absolute column. TableNextColumn-only navigation forces callers that skip columns
// to count them — a count that silently lands text in the wrong column when a column is added.
fn vgui_table_set_col(n int) {
	C.igTableSetColumnIndex(i32(n))
}

fn vgui_init(title &char, w_in int, h_in int, event_driven int) int {
	mut s := unsafe { host_st }
	s.event_driven = event_driven != 0
	if C.glfwInit() == 0 {
		return 1
	}
	C.glfwWindowHint(host_glfw_context_version_major, 3)
	$if macos {
		// macOS's Cocoa GLFW backend offers only the legacy context (<3.2, no hints) or a 3.2+
		// CORE, FORWARD-COMPATIBLE one — it refuses a bare "3.0" request outright (glfwCreateWindow
		// returns NULL), unlike Linux/Windows where 3.0 quietly hands back whatever the driver's
		// compatibility profile supports. imgui's GL3 backend runs equally well on the core profile.
		C.glfwWindowHint(host_glfw_context_version_minor, 2)
		C.glfwWindowHint(host_glfw_opengl_profile, host_glfw_opengl_core_profile)
		C.glfwWindowHint(host_glfw_opengl_forward_compat, host_glfw_true)
	} $else {
		C.glfwWindowHint(host_glfw_context_version_minor, 0)
	}
	// A FIXED size, exactly as asked — no maximize, no clamping. Both were tried and both
	// created failures worse than the one they solved: the maximized first frame scrambled
	// dock layouts persisted at the old size (panels in a corner, the rest black), and a
	// "helpful" work-area clamp made the headless screenshot geometry depend on the monitor
	// it rendered on, planted windows under docked taskbars by discarding the work-area
	// origin, and went negative on tiny displays. The caller states a size; it gets it.
	mut w := i32(w_in)
	mut h := i32(h_in)
	if w <= 0 {
		w = 1500
	}
	if h <= 0 {
		h = 850
	}
	s.win = C.glfwCreateWindow(w, h, title, unsafe { nil }, unsafe { nil })
	if s.win == unsafe { nil } {
		return 2
	}
	C.glfwSetWindowPos(s.win, 60, 80)
	C.glfwMakeContextCurrent(s.win)
	C.glfwSwapInterval(1)
	// IMGUI_CHECKVERSION()
	C.igDebugCheckVersionAndDataLayout(C.igGetVersion(), sizeof(C.ImGuiIO), sizeof(C.ImGuiStyle),
		sizeof(C.ImVec2_c), sizeof(C.ImVec4_c), sizeof(C.ImDrawVert), sizeof(u16))
	C.igCreateContext(unsafe { nil })
	C.ImPlot_CreateContext()
	mut io := C.igGetIO_Nil()
	io.ConfigFlags = io.ConfigFlags | .docking_enable | .viewports_enable
	C.ImFontAtlas_SetFontLoader(io.Fonts, C.ImGuiFreeType_GetFontLoader()) // crisp text (hinting + AA)
	vgui_set_theme(1)
	C.ImGui_ImplGlfw_InitForOpenGL(s.win, true)
	$if macos {
		// Matches the 3.2 core context requested above — GLSL 1.30 (used elsewhere) is a GL 3.0
		// compatibility-profile shading language version and macOS's core-profile driver refuses it.
		C.ImGui_ImplOpenGL3_Init(c'#version 150')
	} $else {
		C.ImGui_ImplOpenGL3_Init(c'#version 130')
	}
	return 0
}

// vgui_set_window_icon sets the OS window / taskbar icon from a w×h RGBA8 buffer (the caller
// owns the pixels; GLFW copies them). Call after vgui_init. On macOS GLFW ignores this (uses
// the .app bundle icon), which is fine.
fn vgui_set_window_icon(w int, h int, rgba &u8) {
	if host_st.win == unsafe { nil } || rgba == unsafe { nil } || w <= 0 || h <= 0 {
		return
	}
	img := C.GLFWimage{
		width:  i32(w)
		height: i32(h)
		pixels: rgba
	}
	C.glfwSetWindowIcon(host_st.win, 1, &img)
}

// vgui_set_window_icons is set_window_icon with several candidate sizes in one call, so the
// OS picks the native one per context (Windows: taskbar 32, title bar 16) instead of scaling
// a single bitmap. One call replaces the whole set — GLFW does not accumulate across calls.
fn vgui_set_window_icons(count_in int, w &i32, h &i32, rgba &voidptr) {
	if host_st.win == unsafe { nil } || w == unsafe { nil } || h == unsafe { nil }
		|| rgba == unsafe { nil } || count_in <= 0 {
		return
	}
	mut count := count_in
	if count > 8 {
		count = 8 // keep the best 8 rather than dropping the whole set
	}
	mut imgs := [8]C.GLFWimage{}
	mut n := 0
	for i := 0; i < count; i++ {
		px := unsafe { rgba[i] }
		wi := unsafe { w[i] }
		hi := unsafe { h[i] }
		if px == unsafe { nil } || wi <= 0 || hi <= 0 {
			continue
		}
		imgs[n].width = wi
		imgs[n].height = hi
		imgs[n].pixels = unsafe { &u8(px) }
		n++
	}
	if n != 0 {
		C.glfwSetWindowIcon(host_st.win, i32(n), &imgs[0])
	}
}

// vgui_create_texture uploads a w×h RGBA8 buffer as a GL texture and returns its id (0 on
// failure). GL 1.1 calls only — no loader needed on Windows, where GLFW's header gives us
// nothing newer. Needs the GL context, so call after vgui_init; the caller keeps the id for
// the process lifetime (nothing here ever frees one).
fn vgui_create_texture(w int, h int, rgba &u8) u32 {
	if host_st.win == unsafe { nil } || rgba == unsafe { nil } || w <= 0 || h <= 0 {
		return 0
	}
	mut tex := u32(0)
	C.glGenTextures(1, &tex)
	if tex == 0 {
		return 0
	}
	C.glBindTexture(host_gl_texture_2d, tex)
	C.glTexParameteri(host_gl_texture_2d, host_gl_texture_min_filter, host_gl_linear)
	C.glTexParameteri(host_gl_texture_2d, host_gl_texture_mag_filter, host_gl_linear)
	// Clamp, or GL_REPEAT bleeds the opposite edge into border texels under linear
	// filtering — the wordmark's ink touches all four borders.
	C.glTexParameteri(host_gl_texture_2d, host_gl_texture_wrap_s, host_gl_clamp_to_edge)
	C.glTexParameteri(host_gl_texture_2d, host_gl_texture_wrap_t, host_gl_clamp_to_edge)
	C.glPixelStorei(host_gl_unpack_alignment, 1)
	C.glTexImage2D(host_gl_texture_2d, 0, i32(host_gl_rgba), i32(w), i32(h), 0, host_gl_rgba,
		host_gl_unsigned_byte, rgba)
	return tex
}

// vgui_menu_image draws a texture as a menu-bar item: current font size tall, width from the
// texture's aspect ratio, multiplied by the theme's text color — a white-on-transparent mark
// is the theme's ink by construction, and follows a theme switch with no caller involvement.
fn vgui_menu_image(tex u32, aspect f32) {
	if tex == 0 || aspect <= 0.0 {
		return
	}
	// Painted straight into the draw list, centered in the menu-bar rect; the layout only
	// sees a zero-HEIGHT spacer for the width. An ImGui::Image item here would instead set
	// the bar's line height from the image's own y, and every menu after it drops lower —
	// the item path and the text path disagree about where a line starts.
	dl := C.igGetWindowDrawList()
	// BeginMenuBar's clip rect IS the bar; center in that rather than trusting window
	// fields, whose height the pushed menu FramePadding does not reach.
	cmin := C.ImDrawList_GetClipRectMin(dl)
	cmax := C.ImDrawList_GetClipRectMax(dl)
	h := C.igGetFontSize()
	w := h * aspect
	p := C.igGetCursorScreenPos()
	y := cmin.y + (cmax.y - cmin.y - h) * 0.5
	C.ImDrawList_AddImage(dl, C.ImTextureRef_c{
		_TexData: unsafe { nil }
		_TexID:   u64(tex)
	}, C.ImVec2_c{p.x, y}, C.ImVec2_c{p.x + w, y + h}, C.ImVec2_c{0, 0}, C.ImVec2_c{1, 1},
		C.igGetColorU32_Col(.text, 1.0))
	C.igDummy(C.ImVec2_c{w, 0.0})
}

fn vgui_running() int {
	if C.glfwWindowShouldClose(host_st.win) != 0 {
		return 0
	}
	if host_st.event_driven {
		// Busy (recent input / active item / animation) → ~60fps; truly idle → 0.5s wait.
		if host_st.busy_frames > 0 {
			C.glfwWaitEventsTimeout(1.0 / 60.0)
		} else {
			C.glfwWaitEventsTimeout(0.5)
		}
	} else {
		C.glfwPollEvents()
	}
	return 1
}

// frame_begin opens a full-work-area HOST window with a menu bar; the app then draws the
// menu bar, an activity bar (a fixed-width child), and vgui_dockspace() which fills the
// rest. frame_end closes the host window. This is the VS Code shell layout.
fn vgui_frame_begin() {
	C.ImGui_ImplOpenGL3_NewFrame()
	C.ImGui_ImplGlfw_NewFrame()
	C.igNewFrame()
	vp := C.igGetMainViewport()
	C.igSetNextWindowPos(vp.WorkPos, .none, C.ImVec2_c{0, 0})
	C.igSetNextWindowSize(vp.WorkSize, .none)
	C.igSetNextWindowViewport(vp.ID)
	C.igPushStyleVar_Float(.window_rounding, 0.0)
	C.igPushStyleVar_Float(.window_border_size, 0.0)
	C.igPushStyleVar_Vec2(.window_padding, C.ImVec2_c{0.0, 0.0})
	// taller menu bar: MenuBarHeight = FontSize + 2*FramePadding.y, computed in Begin()
	C.igPushStyleVar_Vec2(.frame_padding, C.ImVec2_c{C.igGetStyle().FramePadding.x, host_st.menu_pad_y})
	f := imgui.WindowFlags.menu_bar | .no_docking | .no_title_bar | .no_collapse | .no_resize | .no_move | .no_bring_to_front_on_focus | .no_nav_focus
	C.igBegin(c'##host', unsafe { nil }, f)
	C.igPopStyleVar(4)
}

// dockspace creates the dockspace filling the remaining content region of the host window
// (call it AFTER the activity-bar child + SameLine).
fn vgui_dockspace() {
	mut s := unsafe { host_st }
	s.dockspace_id = C.igGetID_Str(c'##dockspace')
	C.igDockSpace(s.dockspace_id, C.ImVec2_c{0.0, 0.0}, unsafe { imgui.DockNodeFlags(0) },
		unsafe { nil })
	// into the window the dockspace draws its bars in, which the panels cover
	root := C.igDockBuilderGetNode(s.dockspace_id)
	if root != unsafe { nil } && root.HostWindow != unsafe { nil } {
		dl := root.HostWindow.DrawList
		C.ImDrawList_PushClipRect(dl, root.Pos, C.ImVec2_c{root.Pos.x + root.Size.x, root.Pos.y +
			root.Size.y}, false)
		host_dock_grips(dl, root)
		C.ImDrawList_PopClipRect(dl)
	}
}

// vgui_dock_2col builds a one-time 2-column docked layout in the main dockspace: window
// `left` gets `ratio` of the width, `right` the rest. Both start DOCKED inside the main
// window (no stray OS windows); the user can still drag a tab out later. Idempotent — only
// builds when the node has no existing split (first run / fresh imgui.ini).
fn vgui_dock_2col(left &char, right &char, ratio f32) {
	if host_st.dockspace_id == 0 {
		return
	}
	node := C.igDockBuilderGetNode(host_st.dockspace_id)
	if node != unsafe { nil } && C.ImGuiDockNode_IsSplitNode(node) {
		return // layout already set (persisted in imgui.ini)
	}
	C.igDockBuilderRemoveNode(host_st.dockspace_id)
	C.igDockBuilderAddNode(host_st.dockspace_id, .dock_space)
	C.igDockBuilderSetNodeSize(host_st.dockspace_id, C.igGetMainViewport().WorkSize)
	mut right_id := u32(0)
	left_id := C.igDockBuilderSplitNode(host_st.dockspace_id, .left, ratio, unsafe { nil },
		&right_id)
	C.igDockBuilderDockWindow(left, left_id)
	C.igDockBuilderDockWindow(right, right_id)
	C.igDockBuilderFinish(host_st.dockspace_id)
}

// frame_end is frame_render then frame_present: the split lets a caller measure the frame's work
// without the swap, which blocks for vsync.
fn vgui_frame_end() {
	vgui_frame_render()
	vgui_frame_present()
}

// frame_render closes the frame and draws it into the back buffer.
fn vgui_frame_render() {
	mut s := unsafe { host_st }
	C.igEnd() // host window (opened in frame_begin)
	C.igRender()
	mut w := i32(0)
	mut h := i32(0)
	C.glfwGetFramebufferSize(s.win, &w, &h)
	C.glViewport(0, 0, w, h)
	C.glClearColor(0.11, 0.12, 0.14, 1)
	C.glClear(host_gl_color_buffer_bit)
	C.ImGui_ImplOpenGL3_RenderDrawData(C.igGetDrawData())
	if s.dump != unsafe { nil } { // GL_BACK pre-swap (WSLg-proof capture)
		px := unsafe { &u8(C.malloc(uint(w * h * 3))) }
		C.glReadBuffer(host_gl_back)
		C.glPixelStorei(host_gl_pack_alignment, 1)
		C.glReadPixels(0, 0, w, h, host_gl_rgb, host_gl_unsigned_byte, px)
		f := C.fopen(s.dump, c'wb')
		if f != unsafe { nil } {
			C.fprintf(f, c'P6\n%d %d\n255\n', w, h)
			for y := h - 1; y >= 0; y-- {
				C.fwrite(unsafe { px + y * w * 3 }, 1, uint(w * 3), f)
			}
			C.fclose(f)
		}
		C.free(px)
		s.dump = unsafe { nil }
	}
	// ImGui::RenderPlatformWindowsDefault in its two halves: the torn-off windows are drawn here,
	// with the frame's work, and swapped in frame_present with the main window's
	io := C.igGetIO_Nil()
	if io.ConfigFlags.has(.viewports_enable) {
		b := C.glfwGetCurrentContext()
		C.igUpdatePlatformWindows()
		pio := C.igGetPlatformIO_Nil()
		for i := 1; i < pio.Viewports.Size; i++ {
			v := unsafe { pio.Viewports.Data[i] }
			if v.Flags.has(.is_minimized) {
				continue
			}
			if pio.Platform_RenderWindow != unsafe { nil } {
				render := unsafe { HostViewportFn(pio.Platform_RenderWindow) }
				render(v, unsafe { nil })
			}
			if pio.Renderer_RenderWindow != unsafe { nil } {
				render := unsafe { HostViewportFn(pio.Renderer_RenderWindow) }
				render(v, unsafe { nil })
			}
		}
		C.glfwMakeContextCurrent(b)
	}
}

// frame_present shows it: every window's swap, which blocks for vsync.
fn vgui_frame_present() {
	mut s := unsafe { host_st }
	io := C.igGetIO_Nil()
	if io.ConfigFlags.has(.viewports_enable) {
		b := C.glfwGetCurrentContext()
		pio := C.igGetPlatformIO_Nil()
		for i := 1; i < pio.Viewports.Size; i++ {
			v := unsafe { pio.Viewports.Data[i] }
			if v.Flags.has(.is_minimized) {
				continue
			}
			if pio.Platform_SwapBuffers != unsafe { nil } {
				swap := unsafe { HostViewportFn(pio.Platform_SwapBuffers) }
				swap(v, unsafe { nil })
			}
			if pio.Renderer_SwapBuffers != unsafe { nil } {
				swap := unsafe { HostViewportFn(pio.Renderer_SwapBuffers) }
				swap(v, unsafe { nil })
			}
		}
		C.glfwMakeContextCurrent(b)
	}
	C.glfwSwapBuffers(s.win)
	// Keep rendering at full rate for a short burst after any UI activity so imgui's
	// close/reflow/hover animations settle smoothly (otherwise they play at the 0.5s idle
	// rate → a window takes ~1-2s to visibly close). True idle falls back to the cheap wait.
	active := io.MouseDown[0] || io.MouseDown[1] || io.MouseDown[2] || io.MouseWheel != 0.0
		|| io.MouseWheelH != 0.0 || io.MouseDelta.x != 0.0 || io.MouseDelta.y != 0.0
		|| io.WantTextInput || C.igIsAnyItemActive()
	if active {
		s.busy_frames = 45 // ~0.75s of smooth frames after the last input
	} else if s.busy_frames > 0 {
		s.busy_frames--
	}
}

// vgui_keep_busy: render the next frames at full rate even with no input — for a view that
// changes every frame on its own (a live plot). Call it each frame the view is shown.
fn vgui_keep_busy() {
	mut s := unsafe { host_st }
	if s.busy_frames < 2 {
		s.busy_frames = 2
	}
}

fn vgui_shutdown() {
	C.ImGui_ImplOpenGL3_Shutdown()
	C.ImGui_ImplGlfw_Shutdown()
	C.ImPlot_DestroyContext(unsafe { nil })
	C.igDestroyContext(unsafe { nil })
	if host_st.win != unsafe { nil } {
		C.glfwDestroyWindow(host_st.win)
	}
	C.glfwTerminate()
}

fn vgui_time() f64 {
	return C.glfwGetTime()
}

// vgui_add_font loads a TTF as the default UI font (call after vgui_init, before the loop).
// Returns 1 on success. Caller should verify the file exists first (imgui asserts on a bad
// path). Rebuilds the atlas so the GL backend re-uploads it.
fn vgui_add_font(path &char, size_px f32) int {
	mut io := C.igGetIO_Nil()
	f := C.ImFontAtlas_AddFontFromFileTTF(io.Fonts, path, size_px, unsafe { nil }, unsafe { nil })
	if f == unsafe { nil } {
		return 0
	}
	io.FontDefault = f
	C.ImGui_ImplOpenGL3_DestroyDeviceObjects() // force the font texture to rebuild next frame
	return 1
}

// vgui_add_font_merge merges a second face INTO the current default font: glyphs the main face
// lacks are taken from this one. The class fix for a symbol drawn as `?` (#306: Consolas has no
// ↻ or ⚠) — one fallback face with the symbols, rather than a label rule enforced by nothing.
// NO GLYPH RANGES, on purpose: this is ImGui 1.92, where ImFontConfig::GlyphRanges is marked
// *LEGACY* (imgui.h) and glyphs are loaded on demand from every source of a font — the main
// face already draws U+2014 with no ranges, and the merged face is another source of the same
// font.
fn vgui_add_font_merge(path &char, size_px f32) int {
	io := C.igGetIO_Nil()
	// cimgui constructs the config on the heap; the atlas copies it
	mut cfg := C.ImFontConfig_ImFontConfig()
	cfg.MergeMode = true
	f := C.ImFontAtlas_AddFontFromFileTTF(io.Fonts, path, size_px, cfg, unsafe { nil })
	C.ImFontConfig_destroy(cfg)
	if f == unsafe { nil } {
		return 0
	}
	C.ImGui_ImplOpenGL3_DestroyDeviceObjects()
	return 1
}

// An empty path disables the file both ways: nothing is read, nothing is written -- a headless
// render must not depend on a layout an earlier run left in the working directory.
fn vgui_set_ini_path(path &char) {
	mut s := unsafe { host_st }
	s.ini_path = unsafe { cstring_to_vstring(path) }
	mut io := C.igGetIO_Nil()
	io.IniFilename = unsafe { nil }
	if s.ini_path != '' {
		C.igLoadIniSettingsFromDisk(&char(s.ini_path.str))
	}
}

// vgui_ini_dirty: ImGui raises this when the layout has changed and has settled -- at most once
// every io.IniSavingRate (5 s), so asking every frame is not a write every frame.
fn vgui_ini_dirty() int {
	return if C.igGetIO_Nil().WantSaveIniSettings { 1 } else { 0 }
}

// vgui_ini_data: the layout as ImGui would have written it. The pointer is ImGui's own buffer,
// valid until the next call -- copy it before the next frame.
fn vgui_ini_data() &char {
	return C.igSaveIniSettingsToMemory(unsafe { nil })
}

// vgui_ini_saved: the app has dealt with it. Cleared by the app whatever the write did, so a
// failing disk raises one warning rather than one per settling period.
fn vgui_ini_saved() {
	mut io := C.igGetIO_Nil()
	io.WantSaveIniSettings = false
}

// vgui_wake posts an empty event to unblock glfwWaitEvents from ANOTHER thread — the
// event-driven equivalent of gui's queue_command. glfwPostEmptyEvent is one of the few
// thread-safe GLFW calls, so an RX/sim thread can call this to request a repaint.
fn vgui_wake() {
	C.glfwPostEmptyEvent()
}

fn vgui_dump_ppm(path &char) {
	mut s := unsafe { host_st }
	s.dump = path
}

// --- widgets the app calls by scalar arguments ---
fn vgui_set_next_window(x f32, y f32, w f32, h f32) {
	// x/y are MAIN-WINDOW-relative: with multi-viewport enabled, ImGui window coords are
	// absolute DESKTOP coords, so a bare (x,y) lands on the primary monitor even when the
	// app runs on another one. Offset by the main viewport pos.
	// FirstUseEver, NOT Once: Once re-applies on the first Begin of EVERY SESSION and
	// overrides the rect imgui.ini saved, so a persistent window (the floating DBC editor)
	// snapped back to its hardcoded default on every launch. FirstUseEver yields to the ini —
	// the caller's values are only the seed for a window the user has never placed.
	vp := C.igGetMainViewport()
	C.igSetNextWindowPos(C.ImVec2_c{vp.Pos.x + x, vp.Pos.y + y}, .first_use_ever, C.ImVec2_c{0, 0})
	C.igSetNextWindowSize(C.ImVec2_c{w, h}, .first_use_ever)
}

// vgui_set_window_focus brings a docked window's tab to the front by name.
fn vgui_set_window_focus(name &char) {
	C.igSetWindowFocus_Str(name)
}

// --- menu bar (sits above the dockspace) ---
// match the item height to the taller bar (pushed in frame_begin) so File/View/Settings
// fill it and are hit-able across the full height.
fn vgui_menu_bar_begin() int {
	C.igPushStyleVar_Vec2(.frame_padding, C.ImVec2_c{C.igGetStyle().FramePadding.x, host_st.menu_pad_y})
	if C.igBeginMenuBar() {
		return 1
	}
	C.igPopStyleVar(1)
	return 0
}

fn vgui_menu_bar_end() {
	C.igEndMenuBar()
	C.igPopStyleVar(1)
}

fn vgui_menu_begin(label &char) int {
	return if C.igBeginMenu(label, true) { 1 } else { 0 }
}

fn vgui_menu_end() {
	C.igEndMenu()
}

// right-click context menu on the LAST-submitted item: returns 1 if open (render menu_items
// then call vgui_end_popup). `id` keeps each row's menu distinct.
fn vgui_begin_popup_context_item(id &char) int {
	return if C.igBeginPopupContextItem(id, unsafe { imgui.PopupFlags(0) }) { 1 } else { 0 }
}

// right-click context menu for the CURRENT WINDOW/child (no prior item needed) — the
// scrollback consoles use it for copy actions. Pair with vgui_end_popup.
fn vgui_begin_popup_context_window() int {
	return if C.igBeginPopupContextWindow(unsafe { nil }, unsafe { imgui.PopupFlags(0) }) {
		1
	} else {
		0
	}
}

// put text on the OS clipboard (GLFW backend bridges it; WSLg bridges to Windows).
fn vgui_clipboard_set(s &char) {
	C.igSetClipboardText(s)
}

fn vgui_end_popup() {
	C.igEndPopup()
}

fn vgui_menu_item(label &char) int {
	return if C.igMenuItem_Bool(label, unsafe { nil }, false, true) { 1 } else { 0 }
}

fn vgui_menu_item_shortcut(label &char, shortcut &char) int {
	return if C.igMenuItem_Bool(label, shortcut, false, true) { 1 } else { 0 }
}

fn vgui_menu_item_check(label &char, checked int) int {
	mut b := checked != 0
	C.igMenuItem_BoolPtr(label, unsafe { nil }, &b, true)
	return if b { 1 } else { 0 }
}

// ImMax / ImMin (imgui_internal.h): `lhs >= rhs ? lhs : rhs` and `lhs < rhs ? lhs : rhs`.
fn host_im_max(lhs f32, rhs f32) f32 {
	return if lhs >= rhs { lhs } else { rhs }
}

fn host_im_min(lhs f32, rhs f32) f32 {
	return if lhs < rhs { lhs } else { rhs }
}

// draw_grip is how a drag bar is seen before it is hovered — a pane's splitter and the bar between
// panels docked in the main window alike: a hairline along the bar (a..b) and a grip at its middle,
// in the text colour half seen, so it reads on a panel and on the grey between panels in either
// theme. Both stay inside the bar: on a bar shorter than the grip, the grip is left out. Hovered or
// dragged, the bar's own highlight shows it instead.
fn host_draw_grip(dl &C.ImDrawList, a C.ImVec2_c, b C.ImVec2_c, horizontal bool) {
	line := C.igGetColorU32_Col(.separator, 0.6)
	knob := C.igGetColorU32_Col(.text, 0.45)
	len := if horizontal { b.x - a.x } else { b.y - a.y }
	t := host_im_max(2.0, C.igImFloor_Float((if horizontal { b.y - a.y } else { b.x - a.x }) / 2)) // the grip's thickness
	half := host_im_min(C.igGetFontSize() * 1.25, len * 0.5 - t) // and half its length
	if horizontal {
		y := C.igImFloor_Float((a.y + b.y) * 0.5) + 0.5
		cx := (a.x + b.x) * 0.5
		C.ImDrawList_AddLine(dl, C.ImVec2_c{a.x, y}, C.ImVec2_c{b.x, y}, line, 1.0)
		if half >= t {
			C.ImDrawList_AddRectFilled(dl, C.ImVec2_c{cx - half, y - t / 2}, C.ImVec2_c{cx + half, y +
				t / 2}, knob, t / 2, unsafe { imgui.DrawFlags(0) })
		}
	} else {
		x := C.igImFloor_Float((a.x + b.x) * 0.5) + 0.5
		cy := (a.y + b.y) * 0.5
		C.ImDrawList_AddLine(dl, C.ImVec2_c{x, a.y}, C.ImVec2_c{x, b.y}, line, 1.0)
		if half >= t {
			C.ImDrawList_AddRectFilled(dl, C.ImVec2_c{x - t / 2, cy - half}, C.ImVec2_c{x + t / 2, cy +
				half}, knob, t / 2, unsafe { imgui.DrawFlags(0) })
		}
	}
}

// whether ImGui is showing n's bar itself: hovered (within its hover padding) or dragged. The id is
// the one DockNodeTreeUpdateSplitter gives it: "##Splitter" under the node's id, in its host window.
fn host_dock_bar_hot(n &C.ImGuiDockNode) bool {
	g := C.igGetCurrentContext()
	id := C.igImHashStr(c'##Splitter', 0, C.ImGuiWindow_GetID_Int(n.HostWindow, i32(n.ID)))
	return g.HoveredId == id || g.ActiveId == id
}

// dock_grips draws a grip on every bar between two visible docked panels under `n`, into the
// window the dockspace draws its bars in. A floating window holding docked panels gets none: its
// host is drawn later in the frame, after this.
fn host_dock_grips(dl &C.ImDrawList, n &C.ImGuiDockNode) {
	if n == unsafe { nil } || !C.ImGuiDockNode_IsSplitNode(n) {
		return
	}
	c0 := n.ChildNodes[0]
	c1 := n.ChildNodes[1]
	if C.vimgui_ImGuiDockNode_get_IsVisible(c0) && C.vimgui_ImGuiDockNode_get_IsVisible(c1) {
		horizontal := n.SplitAxis == .y // stacked: a bar across
		a := if horizontal {
			C.ImVec2_c{n.Pos.x, c0.Pos.y + c0.Size.y}
		} else {
			C.ImVec2_c{c0.Pos.x + c0.Size.x, n.Pos.y}
		}
		b := if horizontal {
			C.ImVec2_c{n.Pos.x + n.Size.x, c1.Pos.y}
		} else {
			C.ImVec2_c{c1.Pos.x, n.Pos.y + n.Size.y}
		}
		bar := C.ImRect_c{a, b}
		if C.ImRect_GetWidth(&bar) > 0.0 && C.ImRect_GetHeight(&bar) > 0.0 && !host_dock_bar_hot(n) {
			host_draw_grip(dl, a, b, horizontal)
		}
	}
	host_dock_grips(dl, c0)
	host_dock_grips(dl, c1)
}

// ONE splitter body for both axes. The guarantee "neither pane can be squeezed out" is a
// property of the WIDGET, not a discipline for call sites: max is floored at min here, because
// the first horizontal call site re-derived the sibling's clamp and dropped exactly that floor
// — a short pane then inverted the clamp, drove the stored size negative, and the caller's
// "<= 0 means default" seed reset the user's dragged height every frame.
fn host_splitter_axis(id &char, pos_in f32, min_v f32, max_in f32, horizontal bool) f32 {
	mut pos := pos_in
	mut max_v := max_in
	if max_v < min_v {
		max_v = min_v
	}
	C.igPushStyleColor_Vec4(.button, C.ImVec4_c{0, 0, 0, 0})
	C.igPushStyleColor_Vec4(.button_hovered, *C.igGetStyleColorVec4(.separator_hovered))
	C.igPushStyleColor_Vec4(.button_active, *C.igGetStyleColorVec4(.separator_active))
	grip := f32(6.0)
	mut span := if horizontal {
		C.igGetContentRegionAvail().x
	} else {
		C.igGetContentRegionAvail().y
	}
	if span < 1.0 {
		span = 1.0
	}
	C.igButton(id, if horizontal { C.ImVec2_c{span, grip} } else { C.ImVec2_c{grip, span} })
	C.igPopStyleColor(3)
	hot := C.igIsItemHovered(unsafe { imgui.HoveredFlags(0) }) || C.igIsItemActive()
	if hot {
		C.igSetMouseCursor(if horizontal {
			imgui.MouseCursor.resize_ns
		} else {
			imgui.MouseCursor.resize_ew
		})
	} else {
		host_draw_grip(C.igGetWindowDrawList(), C.igGetItemRectMin(), C.igGetItemRectMax(),
			horizontal)
	}
	if C.igIsItemActive() {
		pos += if horizontal { C.igGetIO_Nil().MouseDelta.y } else { C.igGetIO_Nil().MouseDelta.x }
	}
	if pos < min_v {
		pos = min_v
	}
	if pos > max_v {
		pos = max_v
	}
	return pos
}

// A thin draggable divider between two side-by-side panes. Place it (with same_line) after the
// left child_end and before the right child. Drag it to grow/shrink the left pane; returns the
// new width, clamped to [min_w, max_w]. Its grip shows until it is hovered, then its highlight.
fn vgui_splitter_v(id &char, w f32, min_w f32, max_w f32) f32 {
	return host_splitter_axis(id, w, min_w, max_w, false)
}

// horizontal counterpart: a draggable divider between two stacked panes; returns the
// new height of the pane ABOVE it.
fn vgui_splitter_h(id &char, h f32, min_h f32, max_h f32) f32 {
	return host_splitter_axis(id, h, min_h, max_h, true)
}

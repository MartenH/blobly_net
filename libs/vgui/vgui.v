// vgui — a small V binding for Dear ImGui + ImPlot (docking / multi-viewport, GLFW/GL3).
// Clean V API over a curated scalar C ABI (vgui_glue.cpp) sitting on cimgui/cimplot — the
// same wrap-C-in-a-facade pattern blobly_net uses for Lua/SocketCAN, so the V<->C surface
// stays small and stable (unlike a raw ~800-fn cimgui binding). Reusable across projects.
module vgui

#flag -I@VMODROOT
// Link the prebuilt C++ archive. LINUX keeps the validated positional path. WINDOWS must pass
// it as a LINKER input (-l:), NOT a positional file: on Windows V compiles+links in ONE
// `-x c <src>` command, and a bare `@VMODROOT/libvgui_c.a` path is then swept up by the sticky
// `-x c` → gcc tries to *compile the archive as C* → a multi-GB "stray byte" error storm that
// overflows V's output capture and surfaces as a V panic
// (`array.push_many: new len exceeds max_int` in os__windows_execute_command_line). `-l:` is a
// linker option, immune to `-x c`. (Linux links separately, so the positional path is fine there.)
#flag linux @VMODROOT/libvgui_c.a
#flag windows -L@VMODROOT
#flag windows -l:libvgui_c.a
#flag macos @VMODROOT/libvgui_c.a
// Linux/WSL: GLFW (X11) + GL + the C++ runtime the imgui/implot objects need.
#flag linux -lglfw -lGL -lstdc++ -ldl -lm -lfreetype
// macOS: GLFW + FreeType come from Homebrew, which is not on the default linker search path the
// way apt's libglfw3-dev/libfreetype6-dev are on Linux, so this line names its library folders:
// /opt/homebrew (Apple Silicon) and /usr/local (Intel). A `#flag` cannot run `brew --prefix`, so a
// Homebrew installed elsewhere (a custom HOMEBREW_PREFIX) is not found here; add its lib folder
// with `-ldflags -L<prefix>/lib` or `LIBRARY_PATH=<prefix>/lib`. The headers come from
// pkg-config in build_deps.sh, which does follow the prefix.
// No -lGL: macOS has no libGL; GL lives in OpenGL.framework. -lstdc++ is libc++'s alias, for the
// imgui/implot C++ objects. The frameworks are what Cocoa GLFW needs: Cocoa (windows), IOKit
// (input), CoreVideo (the display link for vsync), OpenGL (the GL entry points).
#flag macos -L/opt/homebrew/lib -L/opt/homebrew/opt/freetype/lib -L/usr/local/lib -L/usr/local/opt/freetype/lib
#flag macos -lglfw -lstdc++ -lfreetype
#flag macos -framework Cocoa -framework OpenGL -framework IOKit -framework CoreVideo
// Windows (mingw): link GLFW3 *statically* (-l:libglfw3.a, so no glfw3.dll/winpthread
// to ship) + its Win32 deps (gdi32/imm32/shell32/user32) + opengl32; -lstdc++ for the
// imgui/implot C++ objects, static libstdc++/libgcc so the exe carries no MinGW runtime
// DLLs (deps end up: kernel32/user32/gdi32/shell32/opengl32 and the UCRT, api-ms-win-crt-*). Multi-viewport
// is native Win32 (no X11). Verified: mingw-w64 gcc 16.1.0, self-contained exe, GL 4.6.
// FreeType (crisp text): needs `pacman -S mingw-w64-ucrt-x86_64-freetype`. mingw's libfreetype.a
// is built WITH HarfBuzz, so the chain below is `pkg-config --static --libs freetype2`
// verbatim (harfbuzz→glib/dwrite/usp10/pcre2/intl/graphite2, png→z, brotli, bz2). HarfBuzz +
// graphite2 are C++, so `-lstdc++` MUST come LAST (after them) or you get `undefined
// reference to __cxa_*`. If your toolchain differs, regenerate the middle chain with
// `pkg-config --static --libs freetype2`.
//
// NO BARE `-static`, DELIBERATELY (#318). With it, that whole chain is absorbed into the exe —
// including GLib, which HarfBuzz pulls in and which is LGPL-2.1+. Statically incorporating an
// LGPL library into a distributed binary asks the distributor for relink materials or a written
// offer (LGPL-2.1 §6); a link to the upstream project is not that. It also made
// THIRD-PARTY-NOTICES.txt untrue, which says the Windows components are "DYNAMICALLY linked, so
// the LGPL components remain replaceable by the recipient" — while the published bundle
// contained no DLLs at all, so nothing was replaceable. Verified by downloading it: the exe's
// imports were Windows system DLLs only, and `g_malloc`/`g_free` were inside it.
//
// Without it the chain resolves to import libraries, scripts/bundle_dlls.sh copies what ldd
// reports next to the exe, and the zip stays self-contained in the sense that matters: it runs
// from any shell without MSYS2 on PATH. `-l:libglfw3.a` still names GLFW's static archive by
// path — zlib/libpng licence, permissive, and genuinely one fewer DLL: no glfw3.dll is bundled.
//
// `-l:libstdc++.a` BY PATH, not `-lstdc++`: with the C driver (`-cc gcc`) `-static-libstdc++`
// does NOT make an explicit `-lstdc++` static — gcc passes it through as a plain `-lstdc++` and
// the linker takes the import library if one is there. Under the old bare `-static` that did not
// matter, because everything after it was static anyway; removing `-static` is what exposed it
// (codex round 2 on #318).
//
// THAT DOES NOT KEEP THE GCC RUNTIME OUT OF THE BUNDLE, and an earlier version of this comment
// claimed it did. The EXE carries its own copy, but HarfBuzz and graphite2 are C++ and their DLLs
// need libstdc++-6.dll and libgcc_s_seh-1.dll, so ldd pulls both in and bundle_dlls.sh ships
// them — verified in the published v2026.09.00 zip. The licences travel with them (gcc-libs),
// which is the part that matters; what the flag buys is that the exe does not ALSO depend on
// them, so it is not an extra failure mode, just not the saving the comment described.
// -mwindows: link as a GUI-subsystem exe so Windows does NOT spawn a console window
// alongside the app (mingw defaults to the console subsystem; the old MSVC build used the
// equivalent /SUBSYSTEM:WINDOWS). V's main() is still the entry point (that's -municode, not
// -mwindows). startup prints just have no console to land in — fine for a shipped GUI app.
#flag windows -mwindows -l:libglfw3.a -lopengl32 -lgdi32 -limm32 -lshell32 -luser32 -static-libstdc++ -static-libgcc -lfreetype -lbz2 -lpng16 -lz -lharfbuzz -lusp10 -ldwrite -lglib-2.0 -lintl -lole32 -lwinmm -lshlwapi -luuid -latomic -lpcre2-8 -lgraphite2 -lbrotlidec -lbrotlicommon -lrpcrt4 -lws2_32 -ladvapi32 -l:libstdc++.a -l:libgdi32.a
#include "vgui.h"

// Bar mirrors the C `VBar` (SoA-free struct passed by pointer; C-compatible layout, so C's
// `int` is `i32` here: V's `int` is 64-bit under V3).
pub struct Bar {
pub:
	t0        f32 // start, µs (relative to capture start)
	dur       f32 // cpu_us
	lane      i32
	color     u32 // packed IM_COL32 (RGBA, little-endian ABGR in memory)
	warn      i32 // overran/saturated -> red outline
	preempted i32 // torn-edge mark at the slice's end (an involuntary cut)
	style     i32 // 0 = running; 1 = ready-but-waiting (thin + dim)
}

// Link is one preemption cut: a vertical connector at time x from the victim's lane to the
// preemptor's lane (the dot end).
pub struct Link {
pub mut:
	x         f32
	lane_from i32
	lane_to   i32
}

fn C.vgui_init(&char, int, int, int) int
fn C.vgui_set_window_icon(int, int, &u8)
fn C.vgui_set_window_icons(int, &i32, &i32, &voidptr)
fn C.vgui_create_texture(int, int, &u8) u32
fn C.vgui_menu_image(u32, f32)
fn C.vgui_plot_begin_x(&char, f32, f64, f64) int
fn C.vgui_is_item_clicked_right() int
fn C.vgui_running() int
fn C.vgui_frame_begin()
fn C.vgui_dockspace()
fn C.vgui_frame_end()
fn C.vgui_frame_render()
fn C.vgui_frame_present()
fn C.vgui_shutdown()
fn C.vgui_time() f64
fn C.vgui_wake()
fn C.vgui_add_font(&char, f32) int
fn C.vgui_set_theme(int)
fn C.vgui_set_font_scale(f32)
fn C.vgui_dump_ppm(&char)
fn C.vgui_swimlane(&char, int, &&char, voidptr, int, voidptr, int, f32, &f64, &f64, i32) i32
fn C.vgui_set_next_window(f32, f32, f32, f32)
fn C.vgui_set_window_focus(&char)
fn C.vgui_indent_x(f32)
fn C.vgui_indent_y(f32)
fn C.vgui_push_frame_padding(f32, f32)
fn C.vgui_push_window_padding(f32, f32)
fn C.vgui_pop_style_var(int)
fn C.vgui_push_alpha(f32)
fn C.vgui_activity_style_push()
fn C.vgui_activity_style_pop()
fn C.vgui_dock_2col(&char, &char, f32)
fn C.vgui_dock_3(&char, &char, &char, f32, f32)
fn C.vgui_menu_bar_begin() int
fn C.vgui_menu_bar_end()
fn C.vgui_menu_begin(&char) int
fn C.vgui_menu_end()
fn C.vgui_menu_item(&char) int
fn C.vgui_menu_item_shortcut(&char, &char) int
fn C.vgui_begin_popup_context_item(&char) int
fn C.vgui_begin_popup_context_window() int
fn C.vgui_clipboard_set(&char)
fn C.vgui_end_popup()
fn C.vgui_menu_item_check(&char, int) int
fn C.vgui_checkbox(&char, int) int
fn C.vgui_text_colored(int, int, int, &char)
fn C.vgui_small_button(&char) int
fn C.vgui_spacing()
fn C.vgui_separator()
fn C.vgui_quit()
fn C.vgui_plot_begin(&char, f32) int
fn C.vgui_sparkline(&char, &f32, int, f32, f32, f32)
fn C.vgui_cells(&u32, i32, f32, f32)
fn C.vgui_plot_line(&char, &f32, &f32, int)
fn C.vgui_plot_begin2(&char, f32, f64, f64, int) int
fn C.vgui_plot_line_axis(&char, &f32, &f32, int, int)
fn C.vgui_plot_is_hovered() int
fn C.vgui_plot_mouse_x() f64
fn C.vgui_plot_vlines(&char, &f32, int)
fn C.vgui_plot_begin_lim(&char, f32, f64, f64, int, f64, f64) int
fn C.vgui_keep_busy()
fn C.vgui_plot_end()
fn C.vgui_selectable(&char, int) int
fn C.vgui_selectable_row(&char, int) int
fn C.vgui_tab_bar_begin(&char) int
fn C.vgui_tab_bar_end()
fn C.vgui_tab_item_begin(&char, int) int
fn C.vgui_tab_item_end()
fn C.vgui_open_popup(&char)
fn C.vgui_begin_popup_modal(&char) int
fn C.vgui_close_current_popup()
fn C.vgui_child_begin(&char, f32)
fn C.vgui_child_fill(&char)
fn C.vgui_toggle_button(&char, int, f32) int
fn C.vgui_child_wh(&char, f32, f32)
fn C.vgui_child_end()
fn C.vgui_input_text(&char, &char, int) int
fn C.vgui_console_input(&char, &char, int) int
fn C.vgui_scroll_bottom()
fn C.vgui_scroll_at_bottom() int
fn C.vgui_console_text(&char, &char, int, int)
fn C.vgui_text_edit(&char, &char, int, f32) int
fn C.vgui_text_edit_code(&char, &char, int, f32) int
fn C.vgui_input_double(&char, &f64) int
fn C.vgui_input_int(&char, &i32) int
fn C.vgui_progress(f32, &char)
fn C.vgui_slider_f(&char, &f32, f32, f32, &char) int
fn C.vgui_set_next_item_width(f32)
fn C.vgui_tree_node(&char) int
fn C.vgui_tree_node_open(&char) int
fn C.vgui_tree_pop()
fn C.vgui_dock_root() u32
fn C.vgui_dock_split(u32, int, f32, &u32) u32
fn C.vgui_dock_window(&char, u32)
fn C.vgui_dock_reset()
fn C.vgui_dock_finish(u32)
fn C.vgui_begin(&char) int
fn C.vgui_begin_closable(&char, &i32) int
fn C.vgui_begin_dialog(&char, &i32) int
fn C.vgui_pin_next_window_within(&char)
fn C.vgui_add_font_merge(&char, f32) int
fn C.vgui_set_ini_path(&char)
fn C.vgui_ini_dirty() int
fn C.vgui_ini_data() &char
fn C.vgui_ini_saved()
fn C.vgui_set_item_tooltip(&char)
fn C.vgui_help_marker(&char)
fn C.vgui_end()
fn C.vgui_text(&char)
fn C.vgui_text_dim(&char)
fn C.vgui_button(&char) int
fn C.vgui_button_big(&char, int, int, int, f32, f32) int
fn C.vgui_theme_icon(int, f32) int
fn C.vgui_splitter_v(&char, f32, f32, f32) f32
fn C.vgui_splitter_h(&char, f32, f32, f32) f32
fn C.vgui_content_avail_w() f32
fn C.vgui_content_avail_h() f32
fn C.vgui_is_item_deactivated_after_edit() int
fn C.vgui_same_line()
fn C.vgui_same_line_at(f32)
fn C.vgui_text_dim_wrapped(&char)
fn C.vgui_text_wrapped(&char)
fn C.vgui_canvas(&char, f32, f32, &f32)
fn C.vgui_dl_line(f32, f32, f32, f32, u32, f32)
fn C.vgui_dl_rect(f32, f32, f32, f32, u32, f32, f32)
fn C.vgui_dl_rect_filled(f32, f32, f32, f32, u32, f32)
fn C.vgui_dl_circle_filled(f32, f32, f32, u32)
fn C.vgui_dl_text(f32, f32, u32, &char)
fn C.vgui_tooltip(&char)
fn C.vgui_text_h() f32
fn C.vgui_style_color(i32) u32
fn C.vgui_child_view(&char, f32, f32, f32, f32, f32, &f32)
fn C.vgui_dl_text_sized(f32, f32, f32, u32, &char)
fn C.vgui_text_w_at(&char, f32) f32
fn C.vgui_set_cursor(int)
fn C.vgui_view_insets(&f32)
fn C.vgui_text_colored_wrapped(int, int, int, &char)
fn C.vgui_text_w(&char) f32
fn C.vgui_button_w(&char) f32
fn C.vgui_cell_pad_w() f32
fn C.vgui_align_text_to_frame_padding()
fn C.vgui_separator_text(&char)
fn C.vgui_table_begin(&char, int) int
fn C.vgui_table_col(&char)
fn C.vgui_table_headers()
fn C.vgui_table_row()
fn C.vgui_table_cell(&char)
fn C.vgui_table_set_col(int)
fn C.vgui_table_next_col()
fn C.vgui_tree_node_table(&char) int
fn C.vgui_is_item_clicked() int
fn C.vgui_table_setup_col(&char, f32)
fn C.vgui_table_freeze_top()
fn C.vgui_table_end()
fn C.vgui_fps() f32
fn C.vgui_want_text_input() int
fn C.vgui_any_item_active() int
fn C.vgui_key_pressed(int) int
fn C.vgui_is_item_double_clicked() int
fn C.vgui_mouse_press_count() int
fn C.vgui_key_enter_pressed() int
fn C.vgui_line_height() f32
fn C.vgui_frame_height() f32
fn C.vgui_table_begin_flat(&char, int) int
fn C.vgui_table_begin_wide(&char, int, f32) int
fn C.vgui_table_cell_dim(&char)
fn C.vgui_input_text_enter(&char, &char, int) int
fn C.vgui_window_focused() int
fn C.vgui_key_ctrl() int
fn C.vgui_key_ctrl_only() int
fn C.vgui_combo(&char, &&char, int, int) int
fn C.vgui_combo_grouped(&char, &char, &&char, &&char, int, int) int

// --- lifecycle ---
// init creates the OS window + GL context, at EXACTLY w x h (a non-positive value falls back
// to 1500x850). No maximize and no clamping-to-monitor: both were tried, and both traded one
// visible problem for quieter ones — a scrambled persisted dock layout, and screenshot
// geometry that depended on the machine. Callers that need to fit a monitor query it and ask.
pub fn init(title string, w int, h int, event_driven bool) bool {
	return C.vgui_init(title.str, w, h, if event_driven { 1 } else { 0 }) == 0
}

// set_window_icon sets the OS window / taskbar icon from a w×h RGBA8 buffer (row-major,
// top-left origin, 4 bytes/pixel). Call after init(). `rgba.len` must be w*h*4.
pub fn set_window_icon(w int, h int, rgba []u8) {
	if rgba.len < w * h * 4 {
		return
	}
	C.vgui_set_window_icon(w, h, &u8(rgba.data))
}

// IconImage is one candidate size for set_window_icons: a w×h RGBA8 buffer, same layout as
// set_window_icon.
pub struct IconImage {
pub:
	w    int
	h    int
	rgba []u8
}

// set_window_icons hands the OS several sizes of the window/taskbar icon in one call, so each
// context (taskbar, title bar, alt-tab) gets its native size instead of a scaled one. Call
// after init(). Entries whose buffer is shorter than w*h*4 are dropped; one call replaces the
// whole set.
pub fn set_window_icons(icons []IconImage) {
	// C's int: an []int is 64-bit under V3, and C would read each width as two
	mut ws := []i32{cap: icons.len}
	mut hs := []i32{cap: icons.len}
	mut ps := []voidptr{cap: icons.len}
	for ic in icons {
		if ic.w <= 0 || ic.h <= 0 || i64(ic.rgba.len) < i64(ic.w) * i64(ic.h) * 4 {
			continue
		}
		ws << i32(ic.w)
		hs << i32(ic.h)
		ps << voidptr(ic.rgba.data)
	}
	if ps.len == 0 {
		return
	}
	C.vgui_set_window_icons(ps.len, unsafe { &i32(ws.data) }, unsafe { &i32(hs.data) },
		unsafe { &voidptr(ps.data) })
}

// create_texture uploads a w×h RGBA8 buffer (same layout as set_window_icon) as a GL texture
// and returns its id, 0 on failure. Call after init(); the texture lives until shutdown.
pub fn create_texture(w int, h int, rgba []u8) u32 {
	if w <= 0 || h <= 0 || i64(rgba.len) < i64(w) * i64(h) * 4 {
		return 0
	}
	return C.vgui_create_texture(w, h, &u8(rgba.data))
}

// menu_image draws a texture as a menu-bar item, font-size tall and `aspect` times as wide,
// multiplied by the theme's text color — a white-on-transparent mark becomes the theme ink.
pub fn menu_image(tex u32, aspect f32) {
	C.vgui_menu_image(tex, aspect)
}

pub fn running() bool {
	return C.vgui_running() == 1
}

pub fn frame_begin() {
	C.vgui_frame_begin()
}

// dockspace fills the host window's remaining region with the dockspace (call it after the
// menu bar + activity bar, before build_layout / panels).
pub fn dockspace() {
	C.vgui_dockspace()
}

pub fn frame_end() {
	C.vgui_frame_end()
}

// frame_render and frame_present are frame_end in two halves, for a caller that measures the
// frame's work: render draws it, present swaps — and the swap blocks for vsync.
pub fn frame_render() {
	C.vgui_frame_render()
}

pub fn frame_present() {
	C.vgui_frame_present()
}

pub fn shutdown() {
	C.vgui_shutdown()
}

// wake requests a repaint from another thread (unblocks the event-driven loop). Thread-safe.
pub fn wake() {
	C.vgui_wake()
}

// add_font loads a TTF as the UI font (call after init(), before the first frame). Returns
// true on success. imgui asserts on a bad path, so the caller must verify the file exists.
pub fn add_font(path string, size f32) bool {
	return C.vgui_add_font(path.str, size) == 1
}

// set_theme switches the palette (true = dark, false = light) and re-applies the style.
pub fn set_theme(dark bool) {
	C.vgui_set_theme(if dark { 1 } else { 0 })
}

// set_font_scale scales all UI text (1.0 = native). Cheap zoom.
pub fn set_font_scale(s f32) {
	C.vgui_set_font_scale(s)
}

pub fn time() f64 {
	return C.vgui_time()
}

pub fn dump_ppm(path string) {
	C.vgui_dump_ppm(path.str)
}

pub fn fps() f32 {
	return C.vgui_fps()
}

// want_text_input is true while a text field is focused (imgui owns the keyboard) — check it
// before acting on single-key shortcuts so typing doesn't trigger them.
pub fn want_text_input() bool {
	return C.vgui_want_text_input() != 0
}

// any_item_active is true while some widget holds the keyboard -- including a READ-ONLY text
// box the user has clicked into, which want_text_input does not report. Pair the two before
// acting on a raw keypress.
pub fn any_item_active() bool {
	return C.vgui_any_item_active() != 0
}

// key_ctrl reports whether a Ctrl key is held this frame: `key_ctrl() && key_pressed(`s`)` is
// the Ctrl+S chord. Unlike the generator hotkeys, a chord is safe to honour while a text field
// has the keyboard — the modifier is what says it is a command and not typing.
pub fn key_ctrl() bool {
	return C.vgui_key_ctrl() != 0
}

// key_ctrl_only is the chord's modifier half EXACTLY: Ctrl and no Alt, Shift or Super. AltGr
// is Ctrl+Alt on Windows layouts, and AltGr+S is a character there, not Save (codex round 3
// on #250). key_ctrl (any Ctrl) is what the generator hotkeys stand down for.
pub fn key_ctrl_only() bool {
	return C.vgui_key_ctrl_only() != 0
}

// key_pressed reports whether the printable key `ch` (A-Z / a-z / 0-9) was pressed this frame
// (no auto-repeat). Returns false for keys it can't map.
pub fn key_pressed(ch u8) bool {
	return C.vgui_key_pressed(int(ch)) != 0
}

// combo draws a dropdown of `items` and returns the selected index (== current when unchanged).
pub fn combo(label string, items []string, current int) int {
	if items.len == 0 {
		return current
	}
	mut ip := []&char{cap: items.len}
	for it in items {
		ip << it.str
	}
	return C.vgui_combo(label.str, unsafe { &&char(ip.data) }, items.len, current)
}

// combo_grouped draws a dropdown of `items` under a heading per run of equal `groups` (the caller
// keeps each heading's items together), shows `preview` while closed, and returns the selected
// index (== current when unchanged).
pub fn combo_grouped(label string, preview string, items []string, groups []string, current int) int {
	if items.len == 0 || groups.len != items.len {
		return current
	}
	mut ip := []&char{cap: items.len}
	for it in items {
		ip << it.str
	}
	mut gp := []&char{cap: groups.len}
	for g in groups {
		gp << g.str
	}
	return C.vgui_combo_grouped(label.str, preview.str, unsafe { &&char(ip.data) }, unsafe { &&char(gp.data) },
		items.len, current)
}

// --- widgets ---
pub fn set_next_window(x f32, y f32, w f32, h f32) {
	C.vgui_set_next_window(x, y, w, h)
}

// set_window_focus brings a docked window's tab to the front by name.
pub fn set_window_focus(name string) {
	C.vgui_set_window_focus(name.str)
}

// indent_x advances the cursor horizontally on the current line (left inset / spacer).
pub fn indent_x(w f32) {
	C.vgui_indent_x(w)
}

// indent_y nudges the cursor down (small top gap).
pub fn indent_y(h f32) {
	C.vgui_indent_y(h)
}

// push_frame_padding / push_window_padding + pop_style_var: scoped style overrides.
pub fn push_frame_padding(x f32, y f32) {
	C.vgui_push_frame_padding(x, y)
}

pub fn push_window_padding(x f32, y f32) {
	C.vgui_push_window_padding(x, y)
}

pub fn pop_style_var(n int) {
	C.vgui_pop_style_var(n)
}

// push_alpha dims what follows (alpha times `a`) WITHOUT disabling it — a dimmed button still
// reports its click, so the caller can answer with why nothing was done. Pop with
// pop_style_var(1).
pub fn push_alpha(a f32) {
	C.vgui_push_alpha(a)
}

// activity_style_push/pop wrap the activity bar in fixed dark colours (theme-independent,
// VS Code style). Push before the child begins, pop after it ends.
pub fn activity_style_push() {
	C.vgui_activity_style_push()
}

pub fn activity_style_pop() {
	C.vgui_activity_style_pop()
}

// dock_2col docks `left` and `right` side-by-side in the main window (one-time layout).
pub fn dock_2col(left string, right string, ratio f32) {
	C.vgui_dock_2col(left.str, right.str, ratio)
}

// dock_3 docks a | b | c across the main window (a=left aw, c=right cw, b=middle rest).
pub fn dock_3(a string, b string, c string, aw f32, cw f32) {
	C.vgui_dock_3(a.str, b.str, c.str, aw, cw)
}

// --- menu bar (above the dockspace) ---
pub fn menu_bar_begin() bool {
	return C.vgui_menu_bar_begin() == 1
}

pub fn menu_bar_end() {
	C.vgui_menu_bar_end()
}

pub fn menu_begin(label string) bool {
	return C.vgui_menu_begin(label.str) == 1
}

pub fn menu_end() {
	C.vgui_menu_end()
}

// begin_popup_context_item opens a right-click context menu on the last-submitted item.
// Returns true while open — render menu_item()s inside, then call end_popup(). `id` keeps
// each row's menu distinct.
pub fn begin_popup_context_item(id string) bool {
	return C.vgui_begin_popup_context_item(id.str) == 1
}

// begin_popup_context_window opens a right-click context menu anywhere in the current
// window or child (unlike _item, it needs no preceding widget) — console copy menus.
pub fn begin_popup_context_window() bool {
	return C.vgui_begin_popup_context_window() == 1
}

// clipboard_set puts text on the OS clipboard.
pub fn clipboard_set(s string) {
	C.vgui_clipboard_set(s.str)
}

// end_popup closes a begin_popup_context_item()/popup block.
pub fn end_popup() {
	C.vgui_end_popup()
}

// menu_item returns true the frame it is clicked.
pub fn menu_item(label string) bool {
	return C.vgui_menu_item(label.str) == 1
}

// menu_item_shortcut is menu_item with the chord shown right-aligned ("Ctrl+S"). The label is
// display only: ImGui does not bind it; the caller polls the keys itself.
pub fn menu_item_shortcut(label string, shortcut string) bool {
	return C.vgui_menu_item_shortcut(label.str, shortcut.str) == 1
}

// menu_item_check renders a checkable item; returns the new checked state.
pub fn menu_item_check(label string, checked bool) bool {
	return C.vgui_menu_item_check(label.str, if checked { 1 } else { 0 }) == 1
}

// checkbox renders a checkbox with the current state; returns the (possibly toggled) state.
pub fn checkbox(label string, cur bool) bool {
	return C.vgui_checkbox(label.str, if cur { 1 } else { 0 }) == 1
}

pub fn text_colored(r u8, g u8, b u8, s string) {
	C.vgui_text_colored(int(r), int(g), int(b), s.str)
}

pub fn small_button(label string) bool {
	return C.vgui_small_button(label.str) == 1
}

pub fn spacing() {
	C.vgui_spacing()
}

pub fn separator() {
	C.vgui_separator()
}

// quit requests the main window to close (ends the run loop).
pub fn quit() {
	C.vgui_quit()
}

// --- ImPlot line plots (native pan/zoom/legend; auto-fit axes) ---
// plot_begin opens a plot of the given pixel height; returns false if not visible.
// sparkline draws `ys` (each in 0..y_max) as a tiny frameless strip of `w` x `h` pixels — a
// bus-load history on a Buses row, nothing to click, nothing to read but the shape.
pub fn sparkline(id string, ys []f32, y_max f32, w f32, h f32) {
	if ys.len < 2 {
		return
	}
	C.vgui_sparkline(id.str, &ys[0], ys.len, y_max, w, h)
}

// cells draws `cols` as equal cells across a `w` x `h` strip, each a packed RGBA color (rgba()),
// 0 leaving the strip's background: a state timeline, nothing to click.
pub fn cells(cols []u32, w f32, h f32) {
	if cols.len == 0 {
		return
	}
	C.vgui_cells(&cols[0], i32(cols.len), w, h)
}

pub fn plot_begin(title string, height f32) bool {
	return C.vgui_plot_begin(title.str, height) == 1
}

// plot_begin_x opens a plot with a FIXED x (time) window [x_min,x_max] — a scrolling strip
// chart rather than the whole-history autofit; y still autofits. x_max<=x_min = x-autofit (full).
pub fn plot_begin_x(title string, height f32, x_min f64, x_max f64) bool {
	return C.vgui_plot_begin_x(title.str, height, x_min, x_max) == 1
}

// plot_line adds one series (x = time ms, y = value). Call between plot_begin/plot_end.
pub fn plot_line(name string, xs []f32, ys []f32) {
	n := if xs.len < ys.len { xs.len } else { ys.len }
	if n == 0 {
		return
	}
	C.vgui_plot_line(name.str, unsafe { &xs[0] }, unsafe { &ys[0] }, n)
}

// plot_begin_multi opens a plot with a fixed x-window and up to 3 real y-axes (n_yaxes 1..3),
// each auto-fitting to its own series, plus crosshairs. Add series with plot_line_axis.
pub fn plot_begin_multi(title string, height f32, x_min f64, x_max f64, n_yaxes int) bool {
	return C.vgui_plot_begin2(title.str, height, x_min, x_max, n_yaxes) == 1
}

// plot_line_axis adds a series bound to y-axis `axis` (0=Y1, 1=Y2, 2=Y3).
pub fn plot_line_axis(name string, xs []f32, ys []f32, axis int) {
	n := if xs.len < ys.len { xs.len } else { ys.len }
	if n == 0 {
		return
	}
	C.vgui_plot_line_axis(name.str, unsafe { &xs[0] }, unsafe { &ys[0] }, n, axis)
}

// plot_is_hovered reports whether the mouse is over the plot area (call between begin/end).
pub fn plot_is_hovered() bool {
	return C.vgui_plot_is_hovered() == 1
}

// plot_mouse_x returns the mouse position in x-axis (data) coordinates (call between begin/end).
pub fn plot_mouse_x() f64 {
	return C.vgui_plot_mouse_x()
}

// plot_begin_lim opens a plot with a fixed x-window and a fixed y range [0, y_max[i]] per axis
// (a second axis, on the right, only when y2_max > 0) — for data whose range the caller knows,
// where auto-fit would lag or keep an old extent. Add series with plot_line_axis.
pub fn plot_begin_lim(title string, height f32, x_min f64, x_max f64, y1_max f64, y2_max f64) bool {
	return C.vgui_plot_begin_lim(title.str, height, x_min, x_max, if y2_max > 0 { 2 } else { 1 },
		y1_max, y2_max) == 1
}

// keep_busy keeps the event-driven loop rendering at full rate with no input, for a view that
// changes by itself. Call it every frame the view is visible.
pub fn keep_busy() {
	C.vgui_keep_busy()
}

// plot_vlines draws a vertical line across the plot at each x — events on the time axis.
pub fn plot_vlines(name string, xs []f32) {
	if xs.len == 0 {
		return
	}
	C.vgui_plot_vlines(name.str, unsafe { &xs[0] }, xs.len)
}

pub fn plot_end() {
	C.vgui_plot_end()
}

// selectable renders a clickable row; returns true the frame it is clicked.
pub fn selectable(label string, selected bool) bool {
	return C.vgui_selectable(label.str, if selected { 1 } else { 0 }) == 1
}

// selectable_row is a selectable in a table's first column that highlights and takes clicks
// across the whole row.
pub fn selectable_row(label string, selected bool) bool {
	return C.vgui_selectable_row(label.str, if selected { 1 } else { 0 }) == 1
}

// tab_bar_begin opens a tab bar; call tab_bar_end only when it returned true.
pub fn tab_bar_begin(id string) bool {
	return C.vgui_tab_bar_begin(id.str) == 1
}

pub fn tab_bar_end() {
	C.vgui_tab_bar_end()
}

// tab_item_begin draws one tab and returns true while it is the selected one — then draw its
// content and call tab_item_end. `sel` makes it the selected tab this frame.
pub fn tab_item_begin(label string, sel bool) bool {
	return C.vgui_tab_item_begin(label.str, if sel { 1 } else { 0 }) == 1
}

pub fn tab_item_end() {
	C.vgui_tab_item_end()
}

// open_popup asks for the modal `id` to open; begin_popup_modal(id) then draws it each frame
// while it is open (pair a true return with end_popup), close_current_popup closes it from inside.
pub fn open_popup(id string) {
	C.vgui_open_popup(id.str)
}

pub fn begin_popup_modal(title string) bool {
	return C.vgui_begin_popup_modal(title.str) == 1
}

pub fn close_current_popup() {
	C.vgui_close_current_popup()
}

// child_begin opens a scrollable bordered sub-region of the given pixel height (0 = fill).
// ALWAYS pair with child_end.
// child_fill is a borderless child filling the remaining content region.
pub fn child_fill(id string) {
	C.vgui_child_fill(id.str)
}

pub fn child_begin(id string, height f32) {
	C.vgui_child_begin(id.str, height)
}

// child_wh opens a fixed-size bordered child (w/h <= 0 = fill that axis). Pair with child_end.
pub fn child_wh(id string, w f32, h f32) {
	C.vgui_child_wh(id.str, w, h)
}

// toggle_button renders a button tinted when active (activity bar). w < 0 = stretch.
pub fn toggle_button(label string, active bool, w f32) bool {
	return C.vgui_toggle_button(label.str, if active { 1 } else { 0 }, w) == 1
}

pub fn child_end() {
	C.vgui_child_end()
}

// input_text edits `buf` (a persistent, NUL-terminated []u8 the caller owns) in place;
// returns true the frame the text changed. Read the value back with buf_str(buf).
pub fn input_text(label string, mut buf []u8) bool {
	if buf.len == 0 {
		return false
	}
	return C.vgui_input_text(label.str, unsafe { &char(&buf[0]) }, buf.len) == 1
}

pub fn console_input(label string, mut buf []u8) bool {
	if buf.len == 0 {
		return false
	}
	return C.vgui_console_input(label.str, unsafe { &char(&buf[0]) }, buf.len) == 1
}

// text_edit renders an EDITABLE multiline box `h` pixels high, writing into `buf` in place.
// Returns true on the frames where the text changed; false for an empty buffer, which ImGui
// cannot be handed.
pub fn text_edit(id string, mut buf []u8, h f32) bool {
	if buf.len == 0 {
		// InputTextMultiline writes into the caller's storage and requires a writable,
		// NUL-terminated buffer; a zero-length slice is a null pointer with no room, which
		// asserts inside ImGui rather than doing nothing.
		return false
	}
	return C.vgui_text_edit(id.str, &char(buf.data), buf.len, h) == 1
}

// text_edit_code is text_edit for a language where Tab is indentation (Lua): it inserts a tab
// rather than moving focus. text_edit keeps Tab as focus on purpose — its YAML caller rejects
// a literal tab outright.
pub fn text_edit_code(id string, mut buf []u8, h f32) bool {
	if buf.len == 0 {
		return false
	}
	return C.vgui_text_edit_code(id.str, &char(buf.data), buf.len, h) == 1
}

// console_text renders s as read-only but SELECTABLE console text (native mouse marking,
// Ctrl+A/Ctrl+C), sized to content so the enclosing child scrolls it. nlines = line count.
pub fn console_text(id string, s string, nlines int) {
	C.vgui_console_text(id.str, s.str, s.len, nlines)
}

// scroll_bottom pins the current child's scroll to the bottom (console output follows).
pub fn scroll_bottom() {
	C.vgui_scroll_bottom()
}

// scroll_at_bottom reports whether the current child was scrolled to its end when this frame
// began — ask it before laying out new content, and follow only if it says yes: a user who has
// scrolled up to read is not to be yanked down by the next line.
pub fn scroll_at_bottom() bool {
	return C.vgui_scroll_at_bottom() != 0
}

// input_text_enter is a single-line field that returns true on the frame Enter SUBMITS it, and
// only then — input_text reports every keystroke, and is_item_deactivated_after_edit fires on
// any loss of focus (Tab, a click elsewhere), which is not a submit. The path field of the file
// picker; a field whose Enter means "go".
pub fn input_text_enter(label string, mut buf []u8) bool {
	if buf.len == 0 {
		return false // ImGui cannot be handed a zero-capacity buffer (see input_text)
	}
	return C.vgui_input_text_enter(label.str, &char(buf.data), buf.len) == 1
}

// window_focused reports whether the current window (or a child of it) holds keyboard focus.
// A key read through key_pressed / key_enter_pressed is global: a window acting on one asks this
// first, or the key pressed anywhere in the app lands in it.
pub fn window_focused() bool {
	return C.vgui_window_focused() == 1
}

// buf_len is the length of the text in a NUL-terminated buffer, without buf_str's copy of it —
// for a fill-level check drawn every frame.
pub fn buf_len(buf []u8) int {
	for i, b in buf {
		if b == 0 {
			return i
		}
	}
	return buf.len
}

// input_double edits *v in place (numeric input, e.g. a signal value). Returns true on change.
pub fn input_double(label string, v &f64) bool {
	return C.vgui_input_double(label.str, v) == 1
}

// input_int edits *v in place (integer input with +/- steps). Returns true on change.
pub fn input_int(label string, v &int) bool {
	// through a C int: ImGui writes 32 bits, and *v is 64 under V3
	mut x := i32(*v)
	changed := C.vgui_input_int(label.str, &x) == 1
	if changed {
		unsafe {
			*v = int(x)
		}
	}
	return changed
}

// buf_str reads a NUL-terminated input buffer as a V string.
pub fn buf_str(buf []u8) string {
	mut n := 0
	for n < buf.len && buf[n] != 0 {
		n++
	}
	return buf[..n].bytestr()
}

pub fn set_next_item_width(w f32) {
	C.vgui_set_next_item_width(w)
}

// tree_node renders a collapsible header; if it returns true, render children and then
// call tree_pop().
pub fn tree_node(label string) bool {
	return C.vgui_tree_node(label.str) == 1
}

// tree_node_open is like tree_node but expanded by default (ImGuiCond_Once — the user can
// still collapse it). Good for overview trees like the Network panel.
pub fn tree_node_open(label string) bool {
	return C.vgui_tree_node_open(label.str) == 1
}

pub fn tree_pop() {
	C.vgui_tree_pop()
}

// --- DockBuilder: build a custom N-pane layout (see dock_left/right/up/down consts) ---
pub const dock_left = 0
pub const dock_right = 1
pub const dock_up = 2
pub const dock_down = 3

// dock_root resets the main dockspace; returns 0 if a layout is already persisted (skip).
pub fn dock_root() u32 {
	return C.vgui_dock_root()
}

// dock_split splits `node` in `dir`, giving the new pane `ratio` of it; `remainder`
// receives the opposite pane. Returns the new pane's node id.
pub fn dock_split(node u32, dir int, ratio f32, remainder &u32) u32 {
	return C.vgui_dock_split(node, dir, ratio, remainder)
}

pub fn dock_window(name string, node u32) {
	C.vgui_dock_window(name.str, node)
}

pub fn dock_finish(root u32) {
	C.vgui_dock_finish(root)
}

// dock_reset discards the persisted dock layout; the next dock_root() rebuilds the default.
// The builder is idempotent against imgui.ini by design, so a scrambled layout would otherwise
// persist forever — this is the way back. Call it any time after the first frame (it no-ops
// before the dockspace exists); the same frame's layout builder completes the rebuild.
pub fn dock_reset() {
	C.vgui_dock_reset()
}

// begin opens a window; returns true if it is visible (active dock tab / not collapsed).
// Skip the content when false, but ALWAYS call end().
pub fn begin(title string) bool {
	return C.vgui_begin(title.str) == 1
}

// begin_closable is begin() with a close [X] in the title bar. Returns (visible, open):
// `open` goes false the frame the user clicks the X — the caller stores it back into its
// show-flag. Skip the content when `visible` is false, but ALWAYS call end().
pub fn begin_closable(title string, open bool) (bool, bool) {
	mut o := i32(if open { 1 } else { 0 })
	vis := C.vgui_begin_closable(title.str, &o) == 1
	return vis, o != 0
}

// begin_dialog is begin_closable for a DIALOG: a window opened for a moment's task — a picker,
// a discovery, a preferences sheet, the project editor — which must not be docked (#306) and
// CANNOT LEAVE THE MAIN WINDOW, the way VS Code's dialogs cannot: pinned to the main viewport,
// so a drag past the edge never spawns an OS window of its own, and parked at the edge it was
// dragged past, sized no larger than the main window (vgui_pin_next_window_within). A dialog
// carries a Close (or Cancel) button; a panel (begin_closable) keeps the title-bar X alone, as
// dock tabs do, and a panel torn off onto another monitor is the point of multi-viewport. THIS
// COMMENT IS THE RULE; the callers are the list. The DBC editor is a panel on purpose: it is
// used beside the trace for as long as a database is being read, and docking it there is the
// point. Same contract: (visible, open), and ALWAYS call end().
pub fn begin_dialog(title string, open bool) (bool, bool) {
	C.vgui_pin_next_window_within(title.str)
	mut o := i32(if open { 1 } else { 0 })
	vis := C.vgui_begin_dialog(title.str, &o) == 1
	return vis, o != 0
}

// add_font_merge merges a fallback face into the default font, for the glyphs it lacks. After
// add_font, before the loop. Returns false when the file cannot be read.
pub fn add_font_merge(path string, size_px f32) bool {
	return C.vgui_add_font_merge(path.str, size_px) == 1
}

// set_ini_path is where ImGui keeps window rects and the dock tree (default: imgui.ini in the
// working directory); '' disables the file both ways. Call right after init, before the first
// frame — it READS the file. The APP writes it (#308): ImGui's own writer is left disabled, so
// ask ini_dirty each frame and write ini_data through a temp and a rename, then ini_saved.
pub fn set_ini_path(path string) {
	C.vgui_set_ini_path(path.str)
}

// ini_dirty reports that the layout changed and has settled — at most once every 5 s
// (io.IniSavingRate), so asking every frame is not a write every frame.
pub fn ini_dirty() bool {
	return C.vgui_ini_dirty() == 1
}

// ini_data is the layout as ImGui would have written it, copied out of ImGui's own buffer.
pub fn ini_data() string {
	return unsafe { cstring_to_vstring(C.vgui_ini_data()) }
}

// ini_saved tells ImGui the app has dealt with the change. Call it whatever the write did, or a
// failing disk asks again every settling period.
pub fn ini_saved() {
	C.vgui_ini_saved()
}

pub fn end() {
	C.vgui_end()
}

// set_item_tooltip attaches a hover tooltip to the widget on the previous line.
pub fn set_item_tooltip(text string) {
	C.vgui_set_item_tooltip(text.str)
}

// help_marker draws a dim "(?)" that reveals `text` on hover — inline field help.
pub fn help_marker(text string) {
	C.vgui_help_marker(text.str)
}

pub fn text(s string) {
	C.vgui_text(s.str)
}

pub fn text_dim(s string) {
	C.vgui_text_dim(s.str)
}

// text_dim_wrapped is text_dim wrapped at the window's right edge.
pub fn text_dim_wrapped(s string) {
	C.vgui_text_dim_wrapped(&char(s.str))
}

// text_wrapped is text wrapped at the region's edge, every line from where the first began.
pub fn text_wrapped(s string) {
	C.vgui_text_wrapped(&char(s.str))
}

// Canvas is an area of the window drawn on in screen coordinates (the dl_* calls), from (x, y).
pub struct Canvas {
pub:
	x       f32 // its top-left on screen
	y       f32
	mx      f32 // the mouse on screen
	my      f32
	hovered bool
	pressed bool // the left button went down over it this frame, at (mx, my)
	active  bool // held since a press on it
	wheel   f32  // the mouse wheel this frame, > 0 away from the user
	ctrl    bool // a Ctrl key held
	dx      f32  // how far the mouse moved since the last frame
	dy      f32
}

// canvas reserves w x h at the cursor as one item that takes the mouse.
pub fn canvas(id string, w f32, h f32) Canvas {
	mut out := [11]f32{}
	C.vgui_canvas(&char(id.str), w, h, &out[0])
	return Canvas{
		x:       out[0]
		y:       out[1]
		mx:      out[2]
		my:      out[3]
		hovered: out[4] != 0
		pressed: out[5] != 0
		active:  out[6] != 0
		wheel:   out[7]
		ctrl:    out[8] != 0
		dx:      out[9]
		dy:      out[10]
	}
}

// dl_line draws a line in screen coordinates into the current window.
pub fn dl_line(x0 f32, y0 f32, x1 f32, y1 f32, col u32, thick f32) {
	C.vgui_dl_line(x0, y0, x1, y1, col, thick)
}

// dl_rect draws a rectangle's outline in screen coordinates.
pub fn dl_rect(x0 f32, y0 f32, x1 f32, y1 f32, col u32, rounding f32, thick f32) {
	C.vgui_dl_rect(x0, y0, x1, y1, col, rounding, thick)
}

// dl_rect_filled draws a filled rectangle in screen coordinates.
pub fn dl_rect_filled(x0 f32, y0 f32, x1 f32, y1 f32, col u32, rounding f32) {
	C.vgui_dl_rect_filled(x0, y0, x1, y1, col, rounding)
}

// dl_circle_filled draws a filled circle in screen coordinates.
pub fn dl_circle_filled(x f32, y f32, r f32, col u32) {
	C.vgui_dl_circle_filled(x, y, r, col)
}

// dl_text draws `s` with its top-left at (x, y) in screen coordinates.
pub fn dl_text(x f32, y f32, col u32, s string) {
	C.vgui_dl_text(x, y, col, &char(s.str))
}

// tooltip shows `s` by the mouse this frame.
pub fn tooltip(s string) {
	C.vgui_tooltip(&char(s.str))
}

// text_h is the height of a line of text in the current font, without the spacing below it.
pub fn text_h() f32 {
	return C.vgui_text_h()
}

// Tone is a colour of the current theme, as style_color gives it.
pub enum Tone {
	text
	text_dim
	frame
	frame_hovered
	header // a selected row's background
	border
	accent
}

// style_color is the current theme's colour for `t`, packed as rgba packs one.
pub fn style_color(t Tone) u32 {
	return C.vgui_style_color(i32(t))
}

// View is what a child_view shows: its scroll, and the size of the content it shows (inside its
// padding and scrollbars).
pub struct View {
pub:
	sx f32
	sy f32
	w  f32
	h  f32
}

// child_view opens a bordered child as wide as the region and `h` px tall, scrolling both ways
// over content of `cw` x `ch` px, scrolled to (sx, sy) first where sx >= 0. Pair with child_end.
pub fn child_view(id string, h f32, cw f32, ch f32, sx f32, sy f32) View {
	mut out := [4]f32{}
	C.vgui_child_view(&char(id.str), h, cw, ch, sx, sy, &out[0])
	return View{out[0], out[1], out[2], out[3]}
}

// dl_text_sized draws `s` at `size` px in the current font, screen coordinates, into the current
// window.
pub fn dl_text_sized(x f32, y f32, size f32, col u32, s string) {
	C.vgui_dl_text_sized(x, y, size, col, &char(s.str))
}

// text_w_at is the width `s` takes at `size` px in the current font.
pub fn text_w_at(s string, size f32) f32 {
	return C.vgui_text_w_at(&char(s.str), size)
}

// view_insets is what a child_view takes from its size before its content: its padding (x, y)
// and the width of a scrollbar, px.
pub fn view_insets() (f32, f32, f32) {
	mut out := [3]f32{}
	C.vgui_view_insets(&out[0])
	return out[0], out[1], out[2]
}

pub enum Cursor {
	arrow
	hand
	move
}

// set_cursor sets the mouse cursor for this frame.
pub fn set_cursor(c Cursor) {
	C.vgui_set_cursor(int(c))
}

// text_w is the width `s` takes in the current font, in px.
pub fn text_w(s string) f32 {
	return C.vgui_text_w(&char(s.str))
}

// button_w is the width a button labelled `s` takes (the `##id` part excluded), padding included.
pub fn button_w(s string) f32 {
	return C.vgui_button_w(&char(s.str))
}

// cell_pad_w is what a table cell adds either side of its content, both sides together.
pub fn cell_pad_w() f32 {
	return C.vgui_cell_pad_w()
}

// text_colored_wrapped is text_colored wrapped at the window's right edge.
pub fn text_colored_wrapped(r u8, g u8, b u8, s string) {
	C.vgui_text_colored_wrapped(int(r), int(g), int(b), &char(s.str))
}

pub fn button(label string) bool {
	return C.vgui_button(label.str) == 1
}

// button_big is a prominent coloured button at an explicit pixel size (w/h; 0 = auto),
// for a primary action like Start/Stop. r,g,b are 0-255.
pub fn button_big(label string, r int, g int, b int, w f32, h f32) bool {
	return C.vgui_button_big(label.str, r, g, b, w, h) == 1
}

// theme_icon is the theme switch as an icon `side` px square: a sun while `dark` (a click
// goes light), a crescent moon otherwise, framed only on hover. True when clicked.
pub fn theme_icon(dark bool, side f32) bool {
	return C.vgui_theme_icon(if dark { 1 } else { 0 }, side) == 1
}

// splitter_v: a draggable vertical divider between two side-by-side panes. Call it with
// same_line() after the left child_end and before the right child; pass the current left
// width and its min/max (px). Returns the updated width to store and reuse next frame.
pub fn splitter_v(id string, w f32, min_w f32, max_w f32) f32 {
	return C.vgui_splitter_v(id.str, w, min_w, max_w)
}

// splitter_h: a draggable horizontal divider between two stacked panes. Call it with the
// current height of the pane ABOVE; returns the dragged/clamped height for next frame.
pub fn splitter_h(id string, h f32, min_h f32, max_h f32) f32 {
	return C.vgui_splitter_h(id.str, h, min_h, max_h)
}

// content_avail_w is the width still available in the current window or child, in px. Use it
// to clamp a width you persisted against a panel that has since been docked or resized
// narrower — otherwise a pane sized in a big window can consume a small one entirely.
pub fn content_avail_w() f32 {
	return C.vgui_content_avail_w()
}

// content_avail_h: the height still available in the current window or child, in px.
pub fn content_avail_h() f32 {
	return C.vgui_content_avail_h()
}

// line_height is one text line plus the spacing below it; frame_height one widget row (a
// button, an input) plus its spacing. Reserve N of them under a child you size to what is left,
// rather than a hand-typed pixel count that drifts from the font.
pub fn line_height() f32 {
	return C.vgui_line_height()
}

pub fn frame_height() f32 {
	return C.vgui_frame_height()
}

// is_item_deactivated_after_edit reports whether the PREVIOUS item stopped being edited this
// frame with a changed value — i.e. the edit is finished, not in progress.
//
// This matters whenever a handler derives one field from another. An input field commits on
// every keystroke, so typing "16" commits 1 and then 16; if the handler re-derives an anchor
// from each commit, the second keystroke is measured against an anchor the first already
// moved. Applying on deactivation instead sees only the final value.
pub fn is_item_deactivated_after_edit() bool {
	return C.vgui_is_item_deactivated_after_edit() != 0
}

// progress renders a full-width progress bar (frac 0..1) with an overlay label.
pub fn progress(frac f32, overlay string) {
	C.vgui_progress(frac, overlay.str)
}

// slider_f drags a float in [min, max]; returns true while the value is CHANGING. For an
// action that should fire once — a seek, a commit — gate on is_item_deactivated_after_edit
// instead of the return value, or the action runs per pixel of drag.
pub fn slider_f(label string, v &f32, min_v f32, max_v f32, fmt string) bool {
	return C.vgui_slider_f(label.str, v, min_v, max_v, fmt.str) != 0
}

pub fn same_line() {
	C.vgui_same_line()
}

// same_line_at puts the next item on this line at `x` from the window's left edge — a column
// that does not move with the width of what came before it.
pub fn same_line_at(x f32) {
	C.vgui_same_line_at(x)
}

// align_text_to_frame_padding lowers the next text to a framed widget's baseline, so a label
// drawn before an input sits level with it.
pub fn align_text_to_frame_padding() {
	C.vgui_align_text_to_frame_padding()
}

pub fn separator_text(s string) {
	C.vgui_separator_text(s.str)
}

// table: begin -> col×N -> headers -> (row -> cell×N)… -> end
pub fn table_begin(id string, cols int) bool {
	return C.vgui_table_begin(id.str, cols) == 1
}

// table_begin_wide is table_begin that scrolls sideways once the region is narrower than `min_w`
// px: its stretch columns fill a wider region, and are not squeezed to nothing in a narrow one.
pub fn table_begin_wide(id string, cols int, min_w f32) bool {
	return C.vgui_table_begin_wide(id.str, cols, min_w) == 1
}

// table_begin_flat is a table sized to its rows that leaves the scrolling to the window or
// child around it. Use it for any table that has something BELOW it — table_begin's scrolling
// table with no height fills whatever is left in the window, and the sibling under it lands out
// of reach (#270). table_begin is for a table that is the last thing in its region.
pub fn table_begin_flat(id string, cols int) bool {
	return C.vgui_table_begin_flat(id.str, cols) == 1
}

// table_cell_dim is table_cell in dim text: a row that is listed but not offered.
pub fn table_cell_dim(s string) {
	C.vgui_table_cell_dim(s.str)
}

pub fn table_col(name string) {
	C.vgui_table_col(name.str)
}

pub fn table_headers() {
	C.vgui_table_headers()
}

pub fn table_row() {
	C.vgui_table_row()
}

pub fn table_cell(s string) {
	C.vgui_table_cell(s.str)
}

pub fn table_end() {
	C.vgui_table_end()
}

// table_next_col advances to the next column without emitting text (for arbitrary widgets).
pub fn table_next_col() {
	C.vgui_table_next_col()
}

// table_set_col jumps to the absolute column `n` of the current row. Use this — not a counted
// run of table_next_col — whenever a row skips columns: a count is relative to whatever the
// column list happens to be today, and lands in the wrong column the day one is inserted.
pub fn table_set_col(n int) {
	C.vgui_table_set_col(n)
}

// tree_node_table is a tree node inside a table cell (spans all columns for the click).
pub fn tree_node_table(label string) bool {
	return C.vgui_tree_node_table(label.str) == 1
}

// is_item_clicked reports whether the last-submitted item was clicked this frame.
pub fn is_item_clicked() bool {
	return C.vgui_is_item_clicked() == 1
}

// is_item_double_clicked reports whether the last-submitted item was double-clicked this frame.
// The first click of the pair still reports through selectable/is_item_clicked, so a caller
// that selects on click and acts on double-click sees both, in that order.
pub fn is_item_double_clicked() bool {
	return C.vgui_is_item_double_clicked() == 1
}

// mouse_press_count is how many presses the left button's current burst has made, ON THE FRAME
// IT WENT DOWN — 1 for a lone click, 2 for a double — and 0 on any other frame. A selectable
// fires on the release, so a list that must tell the second click of a double from a click of
// its own keeps the count it was last told (pickrule.Burst); is_item_double_clicked answers on
// the press frame only.
pub fn mouse_press_count() int {
	return C.vgui_mouse_press_count()
}

// key_enter_pressed reports whether Enter (main or keypad) went down this frame, no repeat.
// Check any_item_active first: a focused text field is the one that owns its Enter.
pub fn key_enter_pressed() bool {
	return C.vgui_key_enter_pressed() == 1
}

// is_item_clicked_right reports whether the last-submitted item was RIGHT-clicked this frame.
pub fn is_item_clicked_right() bool {
	return C.vgui_is_item_clicked_right() == 1
}

// table_setup_col declares a column: width > 0 = fixed pixels, width <= 0 = stretch.
// Call for every column (after table_begin, before table_headers), then table_freeze_top.
pub fn table_setup_col(name string, width f32) {
	C.vgui_table_setup_col(name.str, width)
}

// table_freeze_top keeps the header row visible while the table body scrolls.
pub fn table_freeze_top() {
	C.vgui_table_freeze_top()
}

// swimlane draws a handler/task gantt in an ImPlot plot with native pan/zoom/time-axis. cursor_a
// / cursor_b are the two draggable measurement markers (µs); the widget mutates them (drag or the
// a/b keys) and the caller reads them back for the Δt readout. `refit` puts the time axis back over
// the whole span — a new dump; otherwise the view keeps what was panned and zoomed to. Returns
// whether the plot was drawn: one ImGui clipped away applied no refit.
pub fn swimlane(id string, labels []string, bars []Bar, links []Link, full_span_us f32, cursor_a &f64, cursor_b &f64, refit bool) bool {
	if bars.len == 0 {
		return false
	}
	mut lp := []&char{cap: labels.len}
	for l in labels {
		lp << l.str
	}
	mut lnp := unsafe { voidptr(nil) }
	if links.len > 0 {
		lnp = unsafe { voidptr(&links[0]) }
	}
	return C.vgui_swimlane(id.str, labels.len, unsafe { &&char(lp.data) }, unsafe { &bars[0] },
		bars.len, lnp, links.len, full_span_us, cursor_a, cursor_b, i32(refit)) != 0
}

// rgba packs a colour into IM_COL32 order (ABGR in memory).
pub fn rgba(r u8, g u8, b u8, a u8) u32 {
	return (u32(a) << 24) | (u32(b) << 16) | (u32(g) << 8) | u32(r)
}

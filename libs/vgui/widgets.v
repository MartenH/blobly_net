module vgui

import hash.fnv1a
import imgui

// widgets.v — the widgets over v-imgui's raw C layer: checkbox .. quit, dock_3, tabs, popups,
// toggle button, children, text input (the console input and its history), text edit,
// scrolling, numeric input, progress, slider, item width, indents, style pushes, activity
// style, tree nodes, combos, keyboard and mouse queries, line and frame height.

// wid_flt_min is C's FLT_MIN, the smallest normal f32: ImVec2(-FLT_MIN, h) is "up to the
// right edge" for a widget width.
const wid_flt_min = f32(1.17549435082228750796873653722224568e-38)

const wid_console_hist = 32 // CONSOLE_HIST
const wid_console_line = 128 // the length of one history line, s_con_hist[i]

// WidState holds the console input's history.
struct WidState {
mut:
	con_hist [wid_console_hist][wid_console_line]char
	con_n    i32 // lines stored (grows to CONSOLE_HIST, then the oldest is dropped)
	con_pos  i32 = -1 // -1 = editing a fresh line, else index into s_con_hist
}

const wid_st = &WidState{}

// --- more widgets ---
// checkbox square side = FontSize + 2*FramePadding.y; our theme padding (7) makes chunky boxes,
// so shrink just the checkbox's vertical padding for a smaller tick box (keeps the label height).
fn vgui_checkbox(label &char, cur int) int {
	mut b := cur != 0
	px := C.igGetStyle().FramePadding.x
	py := C.igGetStyle().FramePadding.y
	C.igPushStyleVar_Vec2(.frame_padding, C.ImVec2_c{ x: px, y: py * f32(0.4) })
	C.igCheckbox(label, &b)
	C.igPopStyleVar(1)
	return if b { 1 } else { 0 }
}

fn vgui_text_colored(r int, g int, b int, s &char) {
	C.igTextColored(C.ImVec4_c{ x: f32(r) / f32(255), y: f32(g) / f32(255), z: f32(b) / f32(255), w: f32(1) },
		c'%s', s)
}

// NB: a normal-height Button, NOT ImGui::SmallButton — SmallButton zeroes vertical
// padding, so it sits shorter than the inputs/combos beside it. Uniform frame height
// (buttons == inputs == selects) matches vlang/gui and reads far cleaner in toolbars.
fn vgui_small_button(label &char) int {
	return if C.igButton(label, C.ImVec2_c{ x: 0, y: 0 }) { 1 } else { 0 }
}

fn vgui_line_button(label &char) int {
	return if C.igSmallButton(label) { 1 } else { 0 }
}

fn vgui_spacing() {
	C.igSpacing()
}

fn vgui_separator() {
	C.igSeparator()
}

fn vgui_quit() {
	if host_st.win != unsafe { nil } {
		C.glfwSetWindowShouldClose(host_st.win, 1)
	}
}

// vgui_dock_3 builds a one-time 3-column docked layout: `a` (left, aw fraction) | `b`
// (middle, rest) | `c` (right, cw fraction). All start docked inside the one main window.
fn vgui_dock_3(a &char, b &char, c &char, aw f32, cw f32) {
	if host_st.dockspace_id == 0 {
		return
	}
	node := C.igDockBuilderGetNode(host_st.dockspace_id)
	if node != unsafe { nil } && C.ImGuiDockNode_IsSplitNode(node) {
		return
	}
	C.igDockBuilderRemoveNode(host_st.dockspace_id)
	C.igDockBuilderAddNode(host_st.dockspace_id, .dock_space)
	C.igDockBuilderSetNodeSize(host_st.dockspace_id, C.igGetMainViewport().WorkSize)
	mut rest := u32(0)
	mut mid := u32(0)
	left := C.igDockBuilderSplitNode(host_st.dockspace_id, .left, aw, unsafe { nil }, &rest)
	right := C.igDockBuilderSplitNode(rest, .right, cw / (f32(1) - aw), unsafe { nil }, &mid)
	C.igDockBuilderDockWindow(a, left)
	C.igDockBuilderDockWindow(b, mid)
	C.igDockBuilderDockWindow(c, right)
	C.igDockBuilderFinish(host_st.dockspace_id)
}

// selectable row/label; returns 1 the frame it is clicked.
fn vgui_selectable(label &char, selected int) int {
	return if C.igSelectable_Bool(label, selected != 0, unsafe { imgui.SelectableFlags(0) },
		C.ImVec2_c{ x: 0, y: 0 })
	{
		1
	} else {
		0
	}
}

// a selectable in a table's first column that highlights and takes clicks across the whole row
fn vgui_selectable_row(label &char, selected int) int {
	return if C.igSelectable_Bool(label, selected != 0, .span_all_columns, C.ImVec2_c{ x: 0, y: 0 }) {
		1
	} else {
		0
	}
}

// tabs: pair vgui_tab_bar_begin with vgui_tab_bar_end only when it returned 1, and
// vgui_tab_item_begin with vgui_tab_item_end only when it returned 1 (ImGui's own rule).
// `select` (`sel` here: a V keyword) makes that tab the selected one this frame.
fn vgui_tab_bar_begin(id &char) int {
	return if C.igBeginTabBar(id, unsafe { imgui.TabBarFlags(0) }) { 1 } else { 0 }
}

fn vgui_tab_bar_end() {
	C.igEndTabBar()
}

fn vgui_tab_item_begin(label &char, sel int) int {
	flags := if sel != 0 {
		imgui.TabItemFlags.set_selected
	} else {
		unsafe { imgui.TabItemFlags(0) }
	}
	return if C.igBeginTabItem(label, unsafe { nil }, flags) { 1 } else { 0 }
}

fn vgui_tab_item_end() {
	C.igEndTabItem()
}

// a modal confirmation: vgui_open_popup(id) once, then each frame vgui_begin_popup_modal(id) and,
// when it returned 1, vgui_end_popup. Centred on the main viewport, sized to its content.
fn vgui_open_popup(id &char) {
	C.igOpenPopup_Str(id, unsafe { imgui.PopupFlags(0) })
}

fn vgui_begin_popup(id &char) int {
	return if C.igBeginPopup(id, unsafe { imgui.WindowFlags(0) }) { 1 } else { 0 }
}

fn vgui_begin_popup_modal(title &char) int {
	C.igSetNextWindowViewport(C.igGetMainViewport().ID) // never an OS window of its own
	C.igSetNextWindowPos(C.ImGuiViewport_GetCenter(C.igGetMainViewport()), .appearing,
		C.ImVec2_c{ x: 0.5, y: 0.5 })
	return if C.igBeginPopupModal(title, unsafe { nil }, .always_auto_resize) { 1 } else { 0 }
}

fn vgui_close_current_popup() {
	C.igCloseCurrentPopup()
}

// toggle_button: a button tinted with the active colour when `active` (activity bar).
// w<0 stretches to the content width.
fn vgui_toggle_button(label &char, active int, w f32) int {
	if active != 0 {
		C.igPushStyleColor_Vec4(.button, *C.igGetStyleColorVec4(.button_active))
	}
	c := C.igButton(label, C.ImVec2_c{ x: w, y: 0 })
	if active != 0 {
		C.igPopStyleColor(1)
	}
	return if c { 1 } else { 0 }
}

// fixed-size bordered child (for the activity bar). w/h <= 0 = fill that axis.
fn vgui_child_wh(id &char, w f32, h f32) {
	C.igBeginChild_Str(id, C.ImVec2_c{ x: w, y: h }, .borders, unsafe { imgui.WindowFlags(0) })
}

// scrollable bordered child region of fixed pixel height (0 = fill). ALWAYS pair with
// vgui_child_end (imgui requires EndChild even when begin returns false/clipped).
fn vgui_child_begin(id &char, height f32) {
	C.igBeginChild_Str(id, C.ImVec2_c{ x: 0, y: height }, .borders, unsafe { imgui.WindowFlags(0) })
}

// borderless child filling the remaining content region (the right pane next to the
// full-height activity bar: toolbar on top, dockspace below).
fn vgui_child_fill(id &char) {
	C.igBeginChild_Str(id, C.ImVec2_c{ x: 0, y: 0 }, unsafe { imgui.ChildFlags(0) }, unsafe { imgui.WindowFlags(0) })
}

fn vgui_child_end() {
	C.igEndChild()
}

// single-line text input editing buf in place (caller owns a persistent NUL-terminated
// buffer of bufsize). Returns 1 the frame the text changed.
fn vgui_input_text(label &char, buf &char, bufsize int) int {
	return if C.igInputText(label, buf, uint(bufsize), unsafe { imgui.InputTextFlags(0) },
		unsafe { nil }, unsafe { nil })
	{
		1
	} else {
		0
	}
}

// console-style input (the Shell panel): Enter submits (returns 1) and refocuses the field so
// the user keeps typing; Up/Down recall submitted lines (the imgui demo-console pattern --
// history must be edited INSIDE the InputText callback, so it lives here, not in V). One
// fixed-size history: the app has a single console.
fn wid_console_cb(d &C.ImGuiInputTextCallbackData) i32 {
	mut s := unsafe { wid_st }
	if d.EventFlag != .callback_history || s.con_n == 0 {
		return 0
	}
	prev := s.con_pos
	if d.EventKey == .up_arrow {
		if s.con_pos == -1 {
			s.con_pos = s.con_n - 1
		} else if s.con_pos > 0 {
			s.con_pos--
		}
	} else if d.EventKey == .down_arrow {
		if s.con_pos != -1 {
			s.con_pos++
			if s.con_pos >= s.con_n {
				s.con_pos = -1
			}
		}
	}
	if prev != s.con_pos {
		C.ImGuiInputTextCallbackData_DeleteChars(d, 0, d.BufTextLen)
		C.ImGuiInputTextCallbackData_InsertChars(d, 0, if s.con_pos == -1 {
			c''
		} else {
			unsafe { &char(&s.con_hist[s.con_pos]) }
		}, unsafe { nil })
	}
	return 0
}

fn vgui_console_input(label &char, buf &char, bufsize int) int {
	enter := C.igInputText(label, buf, uint(bufsize), imgui.InputTextFlags.enter_returns_true | .callback_history,
		voidptr(wid_console_cb), unsafe { nil })
	if enter {
		mut s := unsafe { wid_st }
		if unsafe { buf[0] } != 0 && (s.con_n == 0
			|| unsafe { C.strcmp(&char(&s.con_hist[s.con_n - 1]), buf) } != 0) {
			if s.con_n == wid_console_hist { // full: drop the oldest line
				unsafe { C.memmove(&s.con_hist[0], &s.con_hist[1], sizeof(s.con_hist[0]) * (wid_console_hist - 1)) }
				s.con_n--
			}
			unsafe { C.snprintf(&char(&s.con_hist[s.con_n]), sizeof(s.con_hist[0]), c'%s', buf) }
			s.con_n++
		}
		s.con_pos = -1
		C.igSetKeyboardFocusHere(-1) // re-grab the field the user just submitted
	}
	return if enter { 1 } else { 0 }
}

// read-only, SELECTABLE console text: an InputTextMultiline sized to its content, so the
// caller's own child does the scrolling (vgui_scroll_bottom keeps working) and the inner
// widget never grows a scrollbar. Native mouse selection + Ctrl+A / Ctrl+C for free.
// Transparent frame so it reads as plain console text, not a text box.
fn vgui_console_text(id &char, text &char, len int, nlines int) {
	C.igPushStyleColor_Vec4(.frame_bg, C.ImVec4_c{ x: 0, y: 0, z: 0, w: 0 })
	h := C.igGetTextLineHeight() * f32(nlines + 1) + C.igGetStyle().FramePadding.y * f32(2)
	C.igInputTextMultiline(id, text, uint(len) + 1, C.ImVec2_c{ x: -wid_flt_min, y: h },
		.read_only, unsafe { nil }, unsafe { nil })
	C.igPopStyleColor(1)
}

// EDITABLE multiline text — the project-file editor. Fixed capacity, because ImGui writes
// into the caller's buffer: the caller sizes it with headroom and is told when it is nearly
// full, rather than silently truncating what someone typed.
fn vgui_text_edit(id &char, buf &char, cap int, h f32) int {
	// NO AllowTabInput: the only caller edits YAML, and a literal tab is rejected outright by
	// the parser ("tabs are not supported for indentation") — so the shortcut guaranteed the
	// very error the editor reports. Tab keeps its normal focus behaviour.
	return if C.igInputTextMultiline(id, buf, uint(cap), C.ImVec2_c{ x: -wid_flt_min, y: h },
		unsafe { imgui.InputTextFlags(0) }, unsafe { nil }, unsafe { nil })
	{
		1
	} else {
		0
	}
}

// vgui_text_edit_code: vgui_text_edit for a language where a tab is indentation (Lua, the
// Script panel's editor): Tab inserts one rather than moving focus.
fn vgui_text_edit_code(id &char, buf &char, cap int, h f32) int {
	return if C.igInputTextMultiline(id, buf, uint(cap), C.ImVec2_c{ x: -wid_flt_min, y: h },
		.allow_tab_input, unsafe { nil }, unsafe { nil })
	{
		1
	} else {
		0
	}
}

// pin the current child's scroll to the bottom (call after emitting console output lines).
fn vgui_scroll_bottom() {
	C.igSetScrollHereY(1.0)
}

// vgui_scroll_at_bottom: whether the current child is scrolled to (within a line of) its end —
// asked BEFORE new content is laid out, so it reports where the user left it last frame.
fn vgui_scroll_at_bottom() int {
	return if C.igGetScrollY() >= C.igGetScrollMaxY() - C.igGetTextLineHeight() { 1 } else { 0 }
}

// numeric input editing *v in place (for signal values). Returns 1 when changed.
fn vgui_input_double(label &char, v &f64) int {
	return if C.igInputDouble(label, v, 0.0, 0.0, c'%.3f', unsafe { imgui.InputTextFlags(0) }) {
		1
	} else {
		0
	}
}

fn vgui_input_int(label &char, v &i32) int {
	// step=0, step_fast=0 -> no +/- stepper buttons: they clutter every numeric field
	// (id / dlc / cycle / bit positions) and add nothing over typing the value.
	return if C.igInputInt(label, v, 0, 0, unsafe { imgui.InputTextFlags(0) }) { 1 } else { 0 }
}

// remaining content-region extent in the current window/child — pane-budget arithmetic for
// splitter clamps and fill-minus-N layouts.
fn vgui_content_avail_w() f32 {
	return C.igGetContentRegionAvail().x
}

fn vgui_content_avail_h() f32 {
	return C.igGetContentRegionAvail().y
}

fn vgui_is_item_deactivated_after_edit() int {
	return if C.igIsItemDeactivatedAfterEdit() { 1 } else { 0 }
}

// progress bar with an overlay label; frac is 0..1.
fn vgui_progress(frac f32, overlay &char) {
	C.igProgressBar(frac, C.ImVec2_c{ x: -1.0, y: 0.0 }, overlay)
}

// float slider. Writes through v; returns 1 while the value is being changed. Pair with
// vgui_is_item_deactivated_after_edit to act once, on release, rather than per pixel of drag.
fn vgui_slider_f(label &char, v &f32, min_v f32, max_v f32, fmt &char) int {
	return if C.igSliderFloat(label, v, min_v, max_v, fmt, unsafe { imgui.SliderFlags(0) }) {
		1
	} else {
		0
	}
}

fn vgui_set_next_item_width(w f32) {
	C.igSetNextItemWidth(w)
}

// advance the cursor horizontally on the current line (a left inset / spacer).
fn vgui_indent_x(w f32) {
	C.igSetCursorPosX(C.igGetCursorPosX() + w)
}

// nudge the cursor down (small top gap).
fn vgui_indent_y(h f32) {
	C.igSetCursorPosY(C.igGetCursorPosY() + h)
}

// scoped style overrides (e.g. tighter padding for the activity-bar buttons).
fn vgui_push_frame_padding(x f32, y f32) {
	C.igPushStyleVar_Vec2(.frame_padding, C.ImVec2_c{ x: x, y: y })
}

fn vgui_push_window_padding(x f32, y f32) {
	C.igPushStyleVar_Vec2(.window_padding, C.ImVec2_c{ x: x, y: y })
}

fn vgui_pop_style_var(n int) {
	C.igPopStyleVar(i32(n))
}

// dim what follows (alpha multiplied by `a`) without disabling it: still clickable, so a caller
// can answer a click with why it did nothing. Pop with vgui_pop_style_var(1).
fn vgui_push_alpha(a f32) {
	C.igPushStyleVar_Float(.alpha, C.igGetStyle().Alpha * a)
}

// Fixed dark colours for the activity bar so it looks identical in light AND dark themes
// (VS Code keeps its activity bar dark regardless of the editor theme). Push before the
// child, pop after. Inactive buttons blend into the strip; the active one gets the accent.
fn vgui_activity_style_push() {
	C.igPushStyleColor_Vec4(.child_bg, C.ImVec4_c{ x: f32(0x2b) / f32(255), y: f32(0x2b) / f32(255), z: f32(0x2b) / f32(255), w: f32(1) })
	C.igPushStyleColor_Vec4(.button, C.ImVec4_c{ x: f32(0x2b) / f32(255), y: f32(0x2b) / f32(255), z: f32(0x2b) / f32(255), w: f32(0) })
	C.igPushStyleColor_Vec4(.button_hovered, C.ImVec4_c{ x: f32(0x3a) / f32(255), y: f32(0x3a) / f32(255), z: f32(0x3a) / f32(255), w: f32(1) })
	C.igPushStyleColor_Vec4(.button_active, C.ImVec4_c{ x: f32(0x09) / f32(255), y: f32(0x47) / f32(255), z: f32(0x71) / f32(255), w: f32(1) })
	C.igPushStyleColor_Vec4(.text, C.ImVec4_c{ x: f32(0xcf) / f32(255), y: f32(0xcf) / f32(255), z: f32(0xcf) / f32(255), w: f32(1) })
}

fn vgui_activity_style_pop() {
	C.igPopStyleColor(5)
}

// collapsible tree node (grouped trace rows). If open, render children then call tree_pop.
fn vgui_tree_node(label &char) int {
	return if C.igTreeNode_Str(label) { 1 } else { 0 }
}

fn vgui_tree_node_open(label &char) int {
	return if C.igTreeNodeEx_Str(label, .default_open) { 1 } else { 0 }
}

fn vgui_tree_pop() {
	C.igTreePop()
}

fn vgui_fps() f32 {
	return C.igGetIO_Nil().Framerate
}

// vgui_combo draws a dropdown of `n` items and returns the selected index (== current if the
// user didn't pick a different one this frame). preview shows the current selection when closed.
fn vgui_combo(label &char, items &&char, n int, current int) int {
	mut sel := current
	preview := if current >= 0 && current < n { unsafe { items[current] } } else { c'' }
	if C.igBeginCombo(label, preview, unsafe { imgui.ComboFlags(0) }) {
		for i := 0; i < n; i++ {
			is_sel := i == current
			if C.igSelectable_Bool(unsafe { items[i] }, is_sel, unsafe { imgui.SelectableFlags(0) },
				C.ImVec2_c{ x: 0, y: 0 })
			{
				sel = i
			}
			if is_sel {
				C.igSetItemDefaultFocus()
			}
		}
		C.igEndCombo()
	}
	return sel
}

// vgui_combo_grouped is vgui_combo with a heading over each run of items sharing `groups[i]`
// (contiguous: the caller orders them) and `preview` shown closed. Each item is its own ID, since
// one name may appear under two headings.
fn vgui_combo_grouped(label &char, preview &char, items &&char, groups &&char, n int, current int) int {
	mut sel := current
	if C.igBeginCombo(label, preview, unsafe { imgui.ComboFlags(0) }) {
		mut last := &char(unsafe { nil })
		for i := 0; i < n; i++ {
			if last == unsafe { nil } || unsafe { C.strcmp(groups[i], last) } != 0 {
				C.igSeparatorText(unsafe { groups[i] })
				last = unsafe { groups[i] }
			}
			is_sel := i == current
			C.igPushID_Int(i32(i))
			if C.igSelectable_Bool(unsafe { items[i] }, is_sel, unsafe { imgui.SelectableFlags(0) },
				C.ImVec2_c{ x: 0, y: 0 })
			{
				sel = i
			}
			C.igPopID()
			if is_sel {
				C.igSetItemDefaultFocus()
			}
		}
		C.igEndCombo()
	}
	return sel
}

// true while a text field is focused / imgui wants the keyboard — callers use this to suppress
// their own single-key shortcuts so typing in an input box doesn't trigger them.
fn vgui_want_text_input() int {
	return if C.igGetIO_Nil().WantTextInput { 1 } else { 0 }
}

// Is any widget holding the keyboard right now? WantTextInput is set only for EDITABLE inputs
// (imgui_widgets.cpp gates it on !is_readonly), so a read-only console the user has clicked
// into -- which owns ActiveId, and Ctrl+A / Ctrl+C -- does not raise it. Callers that must not
// steal keys from a focused widget need this one as well.
fn vgui_any_item_active() int {
	return if C.igIsAnyItemActive() { 1 } else { 0 }
}

// vgui_key_ctrl reports whether a Ctrl key (either side; Cmd on macOS is NOT folded in — ImGui
// keeps that as KeySuper) is held this frame — the modifier half of a Ctrl+<letter> chord, the
// letter half being vgui_key_pressed.
fn vgui_key_ctrl() int {
	return if C.igGetIO_Nil().KeyCtrl { 1 } else { 0 }
}

// vgui_key_ctrl_only: Ctrl held and NO other modifier — what a Ctrl+<letter> chord means. On
// Windows layouts AltGr arrives as Ctrl+Alt, so "Ctrl is down" alone would make AltGr+S, a
// character on those layouts, into Save.
fn vgui_key_ctrl_only() int {
	io := C.igGetIO_Nil()
	return if io.KeyCtrl && !io.KeyAlt && !io.KeyShift && !io.KeySuper { 1 } else { 0 }
}

// vgui_key_pressed reports whether the printable key `ch` (A-Z / a-z / 0-9) went down THIS frame
// (no auto-repeat). Used for generator hotkeys. Returns 0 for anything it can't map.
fn vgui_key_pressed(ch int) int {
	mut k := imgui.Key.none
	if ch >= int(`a`) && ch <= int(`z`) {
		k = unsafe { imgui.Key(i32(imgui.Key.a) + i32(ch - int(`a`))) }
	} else if ch >= int(`A`) && ch <= int(`Z`) {
		k = unsafe { imgui.Key(i32(imgui.Key.a) + i32(ch - int(`A`))) }
	} else if ch >= int(`0`) && ch <= int(`9`) {
		k = unsafe { imgui.Key(i32(imgui.Key.key_0) + i32(ch - int(`0`))) }
	} else {
		return 0
	}
	return if C.igIsKeyPressed_Bool(k, false) { 1 } else { 0 }
}

// vgui_is_item_double_clicked: the last-submitted item was double-clicked (left button) this
// frame. ImGui has no per-item double-click query -- IsItemClicked answers the first click of a
// pair too -- so this pairs the hover test with the mouse's double-click state, the way ImGui's
// own examples do. A list that ENTERS on a single click sends a hand that double-clicks (every
// native picker) into the next folder's listing, where the second click lands on whatever row
// is under the mouse (#270).
fn vgui_is_item_double_clicked() int {
	return if C.igIsItemHovered(unsafe { imgui.HoveredFlags(0) })
		&& C.igIsMouseDoubleClicked_Nil(.left) {
		1
	} else {
		0
	}
}

// vgui_mouse_press_count: how many presses the left button's CURRENT burst has made, on the
// frame it went down -- 1 for a lone click, 2 for a double -- and 0 on every other frame. A
// burst is what ImGui says it is: presses within MouseDoubleClickTime and MouseDoubleClickMaxDist
// of the last. A selectable fires on the RELEASE, where IsMouseDoubleClicked (the press frame
// only) is already false, so a list that must tell the second click of a double from a click
// of its own keeps the last count it was told (pickrule.Burst) rather than asking per frame.
fn vgui_mouse_press_count() int {
	return int(C.igGetMouseClickedCount(.left))
}

// vgui_key_enter_pressed: Enter or keypad Enter went down THIS frame (no auto-repeat). The
// caller decides whether a focused text field owns it (vgui_any_item_active).
fn vgui_key_enter_pressed() int {
	return if C.igIsKeyPressed_Bool(.enter, false) || C.igIsKeyPressed_Bool(.keypad_enter, false) {
		1
	} else {
		0
	}
}

// vgui_line_height / vgui_frame_height: one text line, one widget row, each WITH the spacing
// below it. What a caller needs to reserve room for N lines or N button rows beneath a child
// it is about to size -- a hand-typed 18*scale drifts from the font the moment the style does.
fn vgui_line_height() f32 {
	return C.igGetTextLineHeightWithSpacing()
}

fn vgui_frame_height() f32 {
	return C.igGetFrameHeightWithSpacing()
}

// vgui_input_text_enter: a single-line field that reports 1 on the frame ENTER submits it (and
// only then), leaving the text as typed. What a path field wants -- vgui_input_text reports
// every keystroke, and "deactivated after edit" fires on any loss of focus (Tab, a click on a
// row), which would navigate under a click aimed at the list (#270). The head of
// vgui_console_input, without the history and the refocus.
fn vgui_input_text_enter(label &char, buf &char, bufsize int) int {
	return if C.igInputText(label, buf, uint(bufsize), .enter_returns_true, unsafe { nil },
		unsafe { nil })
	{
		1
	} else {
		0
	}
}

// vgui_window_focused: the current window, or one of its children, has keyboard focus. A key
// read with IsKeyPressed is global; a window that acts on Enter asks this first, or Enter
// pressed anywhere in the app lands in it.
fn vgui_window_focused() int {
	// ImGuiFocusedFlags_RootAndChildWindows
	return if C.igIsWindowFocused(imgui.FocusedFlags.root_window | .child_windows) { 1 } else { 0 }
}

// color_button is a square of colour `col` (packed as rgba) the frame's height, ringed when
// `active`; true when clicked.
pub fn color_button(id string, col u32, active bool) bool {
	if active {
		C.igPushStyleVar_Float(.frame_border_size, 2)
		C.igPushStyleColor_Vec4(.border, *C.igGetStyleColorVec4(.text))
	}
	c := imgui.color_button(id, imgui.color_convert_u32_to_float4(col), flags: .no_tooltip | .no_drag_drop)
	if active {
		C.igPopStyleColor(1)
		C.igPopStyleVar(1)
	}
	return c
}

// color_pick is a colour square that opens a picker for `col` (packed as rgba, opaque): the colour
// picked, none while it is unchanged.
pub fn color_pick(id string, col u32) ?u32 {
	v := imgui.color_convert_u32_to_float4(col)
	rgb := [v.x, v.y, v.z]!
	if imgui.color_edit3(id, &rgb, flags: .no_inputs | .no_label | .no_drag_drop) {
		return imgui.Vec4{rgb[0], rgb[1], rgb[2], 1}.u32()
	}
	return none
}

// Clipper draws only the visible lines of a long list of lines of one height:
//
//   mut c := vgui.Clipper.new(lines)
//   for c.step() {
//       for i in c.start() .. c.end() { draw(i) }
//   }
//   c.free()
pub struct Clipper {
mut:
	c imgui.ListClipper
}

pub fn Clipper.new(lines int) Clipper {
	return Clipper{imgui.ListClipper.new(lines)}
}

// step is true while there are lines to draw, start() .. end().
pub fn (mut c Clipper) step() bool {
	return c.c.step()
}

pub fn (c &Clipper) start() int {
	return c.c.start()
}

pub fn (c &Clipper) end() int {
	return c.c.end()
}

// push_id_text scopes the widgets after it, to pop_id, by a text taken whole: a `###` in it is
// part of the text, where push_id reads it as ImGui's id reset.
pub fn push_id_text(s string) {
	imgui.push_id_int(int(fnv1a.sum32_string(s)))
}

pub fn pop_id() {
	imgui.pop_id()
}

// include draws line `line` too, wherever the view is; called before the first step().
pub fn (mut c Clipper) include(line int) {
	c.c.include_item_by_index(line)
}

pub fn (mut c Clipper) free() {
	c.c.free()
}

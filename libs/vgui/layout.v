// layout.v — the dock builder, windows, text, the canvas and draw list, buttons and tables,
// over v-imgui's raw C layer.
module vgui

import imgui
import math

fn C.acosf(x f32) f32

// --- general DockBuilder (build an N-pane layout from V) ---
// vgui_dock_root resets the main dockspace and returns its node id (0 if a layout is
// already persisted, so the caller skips rebuilding). dir: 0=left 1=right 2=up 3=down.
fn vgui_dock_root() u32 {
	if host_st.dockspace_id == 0 {
		return 0
	}
	node := C.igDockBuilderGetNode(host_st.dockspace_id)
	if node != unsafe { nil } && C.ImGuiDockNode_IsSplitNode(node) {
		return 0
	}
	C.igDockBuilderRemoveNode(host_st.dockspace_id)
	C.igDockBuilderAddNode(host_st.dockspace_id, imgui.DockNodeFlags.dock_space)
	C.igDockBuilderSetNodeSize(host_st.dockspace_id, C.igGetMainViewport().WorkSize)
	return host_st.dockspace_id
}

fn vgui_dock_split(node u32, dir int, ratio f32, remainder &u32) u32 {
	mut rem := u32(0)
	a := C.igDockBuilderSplitNode(node, unsafe { imgui.Dir(dir) }, ratio, unsafe { nil },
		&rem)
	if remainder != unsafe { nil } {
		unsafe {
			*remainder = rem
		}
	}
	return a
}

fn vgui_dock_window(name &char, node u32) {
	C.igDockBuilderDockWindow(name, node)
}

fn vgui_dock_finish(root u32) {
	C.igDockBuilderFinish(root)
}

// vgui_dock_reset throws the persisted dock layout away; the caller's next dock_root()
// rebuilds the default. Just the RemoveNode: the first version also Add'd and sized a fresh
// node, which dock_root deletes and redoes unread — a fourth copy of that triple, kept in
// sync with the other three by nothing. Windows the layout builder does not name pop out
// floating (their dock ref is cleared); that is what "reset to the DEFAULT layout" means.
fn vgui_dock_reset() {
	if host_st.dockspace_id == 0 {
		return
	}
	C.igDockBuilderRemoveNode(host_st.dockspace_id)
}

// Returns 1 if the window is visible (active tab / not collapsed). Callers must skip the
// content when it returns 0 but ALWAYS call vgui_end (imgui pairs Begin/End unconditionally).
fn vgui_begin(title &char) int {
	return if C.igBegin(title, unsafe { nil }, unsafe { imgui.WindowFlags(0) }) { 1 } else { 0 }
}

// begin with a close [X] in the title bar. *p_open (1/0) is updated when the user clicks it.
fn vgui_begin_closable(title &char, p_open &i32) int {
	mut open := unsafe { *p_open } != 0
	vis := C.igBegin(title, &open, unsafe { imgui.WindowFlags(0) })
	unsafe {
		*p_open = if open { 1 } else { 0 }
	}
	return if vis { 1 } else { 0 }
}

// vgui_begin_dialog: vgui_begin_closable for a DIALOG -- a picker, a discovery, an editor of
// something other than the measurement -- which must not be docked: dropped into the dock as
// a tab it outlives the moment it was opened for, and a picker docked beside the trace is a
// mistake nobody made on purpose (#306).
fn vgui_begin_dialog(title &char, p_open &i32) int {
	mut open := unsafe { *p_open } != 0
	vis := C.igBegin(title, &open, imgui.WindowFlags.no_docking)
	unsafe {
		*p_open = if open { 1 } else { 0 }
	}
	return if vis { 1 } else { 0 }
}

// vgui_pin_next_window_within: the NEXT window CANNOT LEAVE THE MAIN WINDOW, as VS Code's
// dialogs cannot (ours since the single-click revisit of #270; every vgui_begin_dialog since
// the same review). Called before the dialog's Begin. Two things keep it there. It is PINNED
// to the main viewport, so ImGui never gives it an OS window of its own when it is dragged
// past the edge -- multi-viewport is on, and every other floating window becomes one out
// there -- and its position is CLAMPED to the viewport's work area, since ImGui's own clamp
// keeps only a corner visible (DisplayWindowPadding), whereas a drag past the edge should park
// it at the edge. The clamp is asked BEFORE Begin, from the size the window had last frame:
// clamped after Begin, the title bar would draw where the mouse put it and the body where the
// clamp did, for every frame of a drag past the edge. The FIRST frame of a session has no
// window to read, so it is not clamped: a position imgui.ini remembers from a session where
// the picker floated on another monitor draws it off-screen -- clipped, invisible -- for that
// one frame, and the second frame parks it. Its size is bounded by the work area first, or a
// window wider than the main window could satisfy neither edge; the same bound is what a
// main-window resize shrinks it by.
fn vgui_pin_next_window_within(title &char) {
	vp := C.igGetMainViewport()
	C.igSetNextWindowViewport(vp.ID)
	C.igSetNextWindowSizeConstraints(imgui.vec2(0.0, 0.0).c(), vp.WorkSize, unsafe { nil },
		unsafe { nil })
	w := C.igFindWindowByName(title)
	if w != unsafe { nil } {
		mut hx := vp.WorkPos.x + vp.WorkSize.x - w.Size.x
		mut hy := vp.WorkPos.y + vp.WorkSize.y - w.Size.y
		if hx < vp.WorkPos.x {
			hx = vp.WorkPos.x // larger than the area: pin the near edge
		}
		if hy < vp.WorkPos.y {
			hy = vp.WorkPos.y
		}
		want := imgui.vec2(if w.Pos.x < vp.WorkPos.x {
			vp.WorkPos.x
		} else {
			if w.Pos.x > hx { hx } else { w.Pos.x }
		}, if w.Pos.y < vp.WorkPos.y {
			vp.WorkPos.y
		} else {
			if w.Pos.y > hy { hy } else { w.Pos.y }
		}).c()
		if want.x != w.Pos.x || want.y != w.Pos.y {
			C.igSetNextWindowPos(want, imgui.Cond.always, imgui.vec2(0.0, 0.0).c())
		}
	}
}

fn vgui_end() {
	C.igEnd()
}

// set_item_tooltip attaches a hover tooltip to the PREVIOUS item (call right after it).
fn vgui_set_item_tooltip(text &char) {
	if C.igIsItemHovered(imgui.HoveredFlags.for_tooltip) {
		C.igSetTooltip(c'%s', text)
	}
}

// help_marker draws a dim "(?)" that shows `text` (wrapped) on hover — inline field help.
fn vgui_help_marker(text &char) {
	C.igTextDisabled(c'(?)')
	if C.igIsItemHovered(imgui.HoveredFlags.for_tooltip) {
		C.igBeginTooltip()
		C.igPushTextWrapPos(C.igGetFontSize() * 30.0)
		C.igTextUnformatted(text, unsafe { nil })
		C.igPopTextWrapPos()
		C.igEndTooltip()
	}
}

fn vgui_text(s &char) {
	C.igTextUnformatted(s, unsafe { nil })
}

fn vgui_text_dim(s &char) {
	C.igTextDisabled(c'%s', s)
}

fn vgui_text_in(col u32, s &char) {
	C.igPushStyleColor_U32(imgui.Col.text, col)
	C.igTextUnformatted(s, unsafe { nil })
	C.igPopStyleColor(1)
}

// vgui_swatch: a square about two thirds of the font's size, centred on the line's text (where
// the widgets before it on the line put it; first on its line, a framed widget's after it), half
// its size before what follows.
fn vgui_swatch(col u32, filled bool, framed bool) {
	h := if framed { C.igGetFrameHeight() } else { C.igGetTextLineHeight() }
	s := C.igImFloor_Float(C.igGetFontSize() * 0.62)
	p := C.igGetCursorScreenPos()
	w := C.igGetCurrentWindowRead()
	off := unsafe {
		if framed && !w.DC.IsSameLine { C.igGetStyle().FramePadding.y } else { w.DC.CurrLineTextBaseOffset }
	}
	x0 := C.igImFloor_Float(p.x)
	y0 := C.igImFloor_Float(p.y + off + (C.igGetTextLineHeight() - s) * 0.5)
	dl := C.igGetWindowDrawList()
	if filled {
		C.ImDrawList_AddRectFilled(dl, imgui.vec2(x0, y0).c(), imgui.vec2(x0 + s, y0 + s).c(),
			col, 2.0, unsafe { imgui.DrawFlags(0) })
	} else {
		C.ImDrawList_AddRect(dl, imgui.vec2(x0 + 0.5, y0 + 0.5).c(), imgui.vec2(x0 + s - 0.5,
			y0 + s - 0.5).c(), col, 2.0, 1.0, unsafe { imgui.DrawFlags(0) })
	}
	C.igDummy(imgui.vec2(s, h).c())
	C.igSameLine(0, C.igImFloor_Float(s * 0.5))
}

// coloured text wrapped at the window's right edge.
fn vgui_text_colored_wrapped(r int, g int, b int, s &char) {
	C.igPushStyleColor_Vec4(imgui.Col.text, imgui.vec4(f32(r) / 255.0, f32(g) / 255.0,
		f32(b) / 255.0, 1.0).c())
	C.igTextWrapped(c'%s', s)
	C.igPopStyleColor(1)
}

// the width `s` takes in the current font, in px.
fn vgui_text_w(s &char) f32 {
	return C.igCalcTextSize(s, unsafe { nil }, false, -1.0).x
}

// the width a button labelled `s` takes: its text and the frame padding either side.
fn vgui_button_w(s &char) f32 {
	return C.igCalcTextSize(s, unsafe { nil }, true, -1.0).x +
		2.0 * C.igGetStyle().FramePadding.x
}

// the padding a table cell adds either side of its content.
fn vgui_cell_pad_w() f32 {
	return 2.0 * C.igGetStyle().CellPadding.x
}

// dim text wrapped at the window's right edge, for a sentence longer than the dialog is wide.
fn vgui_text_dim_wrapped(s &char) {
	C.igPushStyleColor_Vec4(imgui.Col.text, C.igGetStyle().Colors[int(imgui.Col.text_disabled)])
	C.igTextWrapped(c'%s', s)
	C.igPopStyleColor(1)
}

// vgui_text_wrapped: text wrapped at the region's edge, every line from where the first began.
fn vgui_text_wrapped(s &char) {
	C.igTextWrapped(c'%s', s)
}

// --- a canvas: an area of the window drawn on in screen coordinates, taking the mouse ---
// vgui_canvas reserves w x h at the cursor; out: its top-left on screen (0, 1), the mouse (2, 3),
// hovered (4), pressed — the left button went down over it this frame, where the mouse is (5),
// active — held since a press on it (6), the wheel this frame (7), Ctrl held (8), and how far the
// mouse moved since the last frame (9, 10).
fn vgui_canvas(id &char, w f32, h f32, out &f32) {
	p := C.igGetCursorScreenPos()
	C.igInvisibleButton(id, imgui.vec2(if w > 1.0 { w } else { 1.0 }, if h > 1.0 {
		h
	} else {
		1.0
	}).c(), unsafe { imgui.ButtonFlags(0) })
	io := C.igGetIO_Nil()
	unsafe {
		out[0] = p.x
		out[1] = p.y
		out[2] = io.MousePos.x
		out[3] = io.MousePos.y
		out[4] = if C.igIsItemHovered(imgui.HoveredFlags(0)) { f32(1.0) } else { f32(0.0) }
		out[5] = if C.igIsItemClicked(imgui.MouseButton.left) { f32(1.0) } else { f32(0.0) }
		out[6] = if C.igIsItemActive() { f32(1.0) } else { f32(0.0) }
		out[7] = io.MouseWheel
		out[8] = if io.KeyCtrl { f32(1.0) } else { f32(0.0) }
		out[9] = io.MouseDelta.x
		out[10] = io.MouseDelta.y
	}
}

// vgui_dl_text_sized: text at `size` px in the current font, crisp at any size (1.92 bakes each).
fn vgui_dl_text_sized(x f32, y f32, size f32, col u32, s &char) {
	C.ImDrawList_AddText_FontPtr(C.igGetWindowDrawList(), C.igGetFont(), size, imgui.vec2(x,
		y).c(), col, s, unsafe { nil }, 0.0, unsafe { nil })
}

// vgui_text_w_at: the width of `s` at `size` px in the current font.
fn vgui_text_w_at(s &char, size f32) f32 {
	return C.ImFont_CalcTextSizeA(C.igGetFont(), size, math.max_f32, 0.0, s, unsafe { nil },
		unsafe { nil }).x
}

// vgui_view_insets: what a scrolling child takes from its size before its content: its padding
// (x, y) and the width of a scrollbar (2).
fn vgui_view_insets(out &f32) {
	st := C.igGetStyle()
	unsafe {
		out[0] = st.WindowPadding.x
		out[1] = st.WindowPadding.y
		out[2] = st.ScrollbarSize
	}
}

// vgui_set_cursor: the mouse cursor this frame — 0 the arrow, 1 a hand, 2 the four-way move.
fn vgui_set_cursor(which int) {
	C.igSetMouseCursor(if which == 1 {
		imgui.MouseCursor.hand
	} else if which == 2 {
		imgui.MouseCursor.resize_all
	} else {
		imgui.MouseCursor.arrow
	})
}

fn vgui_dl_line(x0 f32, y0 f32, x1 f32, y1 f32, col u32, thick f32) {
	C.ImDrawList_AddLine(C.igGetWindowDrawList(), imgui.vec2(x0, y0).c(), imgui.vec2(x1,
		y1).c(), col, thick)
}

fn vgui_dl_rect(x0 f32, y0 f32, x1 f32, y1 f32, col u32, rounding f32, thick f32) {
	C.ImDrawList_AddRect(C.igGetWindowDrawList(), imgui.vec2(x0, y0).c(), imgui.vec2(x1,
		y1).c(), col, rounding, thick, unsafe { imgui.DrawFlags(0) })
}

fn vgui_dl_rect_filled(x0 f32, y0 f32, x1 f32, y1 f32, col u32, rounding f32) {
	C.ImDrawList_AddRectFilled(C.igGetWindowDrawList(), imgui.vec2(x0, y0).c(), imgui.vec2(x1,
		y1).c(), col, rounding, unsafe { imgui.DrawFlags(0) })
}

fn vgui_dl_circle_filled(x f32, y f32, r f32, col u32) {
	C.ImDrawList_AddCircleFilled(C.igGetWindowDrawList(), imgui.vec2(x, y).c(), r, col,
		0)
}

fn vgui_dl_text(x f32, y f32, col u32, s &char) {
	C.ImDrawList_AddText_Vec2(C.igGetWindowDrawList(), imgui.vec2(x, y).c(), col, s,
		unsafe { nil })
}

// vgui_tooltip: a tooltip by the mouse this frame, `s` as it is (lines split at \n).
fn vgui_tooltip(s &char) {
	C.igSetTooltip(c'%s', s)
}

// vgui_text_h: the height of a line of text in the current font, no spacing.
fn vgui_text_h() f32 {
	return C.igGetTextLineHeight()
}

// vgui_style_color: a colour of the current theme, by vgui's own numbering (vgui.v's Tone).
fn vgui_style_color(which i32) u32 {
	c := match which {
		0 { imgui.Col.text }
		1 { imgui.Col.text_disabled }
		2 { imgui.Col.frame_bg }
		3 { imgui.Col.frame_bg_hovered }
		4 { imgui.Col.header }
		5 { imgui.Col.border }
		6 { imgui.Col.check_mark }
		else { imgui.Col.text }
	}
	return C.igGetColorU32_Col(c, 1.0)
}

// vgui_child_view: a bordered child as wide as the region and `h` tall, scrolling both ways over
// content of `cw` x `ch` (stated, so a change of size clamps the scroll this frame rather than
// the next), scrolled to (sx, sy) first where sx >= 0. out: its scroll (0, 1) and the size of
// what it shows of the content, inside its padding and scrollbars (2, 3).
fn vgui_child_view(id &char, h f32, cw f32, ch f32, sx f32, sy f32, out &f32) {
	C.igSetNextWindowContentSize(imgui.vec2(cw, ch).c())
	if sx >= 0.0 {
		C.igSetNextWindowScroll(imgui.vec2(sx, sy).c())
	}
	C.igBeginChild_Str(id, imgui.vec2(0, h).c(), imgui.ChildFlags.borders, imgui.WindowFlags.horizontal_scrollbar)
	w := C.igGetCurrentWindow()
	st := C.igGetStyle()
	unsafe {
		out[0] = C.igGetScrollX()
		out[1] = C.igGetScrollY()
		out[2] = C.ImRect_GetWidth(&w.InnerRect) - 2.0 * st.WindowPadding.x
		out[3] = C.ImRect_GetHeight(&w.InnerRect) - 2.0 * st.WindowPadding.y
	}
}

fn vgui_button(label &char) int {
	return if C.igButton(label, imgui.vec2(0.0, 0.0).c()) { 1 } else { 0 }
}

// a prominent coloured button at an explicit size (for the Start/Stop primary action).
// r,g,b are 0-255; w/h are pixels (0 = auto for that axis).
fn vgui_button_big(label &char, r int, g int, b int, w f32, h f32) int {
	base := imgui.vec4(f32(r) / 255.0, f32(g) / 255.0, f32(b) / 255.0, 1.0)
	hov := imgui.vec4(base.x * 1.18, base.y * 1.18, base.z * 1.18, 1.0)
	act := imgui.vec4(base.x * 0.85, base.y * 0.85, base.z * 0.85, 1.0)
	C.igPushStyleColor_Vec4(imgui.Col.button, base.c())
	C.igPushStyleColor_Vec4(imgui.Col.button_hovered, hov.c())
	C.igPushStyleColor_Vec4(imgui.Col.button_active, act.c())
	C.igPushStyleColor_Vec4(imgui.Col.text, imgui.vec4(1.0, 1.0, 1.0, 1.0).c())
	c := C.igButton(label, imgui.vec2(w, h).c())
	C.igPopStyleColor(4)
	return if c { 1 } else { 0 }
}

// vgui_theme_icon is the theme switch: a square of `side` px drawn as the theme a click
// switches TO — a sun while dark, a crescent moon while light — in the text colour, with a
// button background only while hovered. Drawn, not a glyph, so no font has to carry one.
fn vgui_theme_icon(dark int, side f32) int {
	clicked := C.igInvisibleButton(c'##theme_icon', imgui.vec2(side, side).c(), unsafe { imgui.ButtonFlags(0) })
	a := C.igGetItemRectMin()
	b := C.igGetItemRectMax()
	dl := C.igGetWindowDrawList()
	if C.igIsItemHovered(unsafe { imgui.HoveredFlags(0) }) {
		C.ImDrawList_AddRectFilled(dl, a, b, C.igGetColorU32_Col(if C.igIsItemActive() {
			imgui.Col.button_active
		} else {
			imgui.Col.button_hovered
		}, 1.0), C.igGetStyle().FrameRounding, unsafe { imgui.DrawFlags(0) })
	}
	col := C.igGetColorU32_Col(imgui.Col.text, 1.0)
	c := imgui.vec2((a.x + b.x) * 0.5, (a.y + b.y) * 0.5)
	r := side * f32(0.32)
	pi := f32(3.14159265)
	if dark != 0 {
		// sun: a disc and eight rays
		C.ImDrawList_AddCircleFilled(dl, c.c(), r * f32(0.48), col, 0)
		th := if side * f32(0.06) > 1.5 { side * f32(0.06) } else { f32(1.5) }
		for i := 0; i < 8; i++ {
			t := f32(i) * pi / f32(4.0)
			C.ImDrawList_AddLine(dl, imgui.vec2(c.x + math.cosf(t) * r * f32(0.72), c.y +
				math.sinf(t) * r * f32(0.72)).c(), imgui.vec2(c.x + math.cosf(t) * r, c.y +
				math.sinf(t) * r).c(), col, th)
		}
	} else {
		// crescent: the disc less an equal disc offset towards the upper right — the outer
		// arc the long way round between the two intersections, then the inner arc back
		big_r := r * f32(0.9)
		d := big_r * f32(0.6)
		u := -pi / f32(4.0)
		al := C.acosf(d / (f32(2.0) * big_r))
		ic := imgui.vec2(c.x + math.cosf(u) * d, c.y + math.sinf(u) * d)
		// built point by point: the arcs meet at the intersections, and a point given twice
		// there is a zero-length edge the concave fill does not survive
		mut pts := [48]C.ImVec2_c{}
		mut n := 0
		for i := 0; i <= 31; i++ {
			t := u + al + (f32(2.0) * pi - f32(2.0) * al) * f32(i) / f32(31.0)
			pts[n] = imgui.vec2(c.x + math.cosf(t) * big_r, c.y + math.sinf(t) * big_r).c()
			n++
		}
		for i := 1; i < 16; i++ {
			t := u + pi + al - f32(2.0) * al * f32(i) / f32(16.0)
			pts[n] = imgui.vec2(ic.x + math.cosf(t) * big_r, ic.y + math.sinf(t) * big_r).c()
			n++
		}
		C.ImDrawList_AddConcavePolyFilled(dl, &pts[0], i32(n), col)
	}
	return if clicked { 1 } else { 0 }
}

fn vgui_same_line() {
	C.igSameLine(0.0, -1.0)
}

// the next item on this line, starting at `x` from the window's left edge (a column).
fn vgui_same_line_at(x f32) {
	C.igSameLine(x, -1.0)
}

// lower the next text to a framed widget's baseline, so a label lines up with its input.
fn vgui_align_text_to_frame_padding() {
	C.igAlignTextToFramePadding()
}

fn vgui_separator_text(s &char) {
	C.igSeparatorText(s)
}

fn vgui_table_begin(id &char, cols int) int {
	// no RowBg (no zebra striping) — borders + scroll + resizable columns only.
	return if C.igBeginTable(id, i32(cols), imgui.table_flags_borders | .scroll_y | .resizable,
		imgui.vec2(0.0, 0.0).c(), 0.0)
	{
		1
	} else {
		0
	}
}

// vgui_table_begin_wide: vgui_table_begin that scrolls sideways once the region is narrower than
// `min_w` — its stretch columns fill the region when it is wider, and keep `min_w` between them
// when it is not, rather than being squeezed to nothing beside the fixed ones.
fn vgui_table_begin_wide(id &char, cols int, min_w f32) int {
	avail := C.igGetContentRegionAvail().x
	return if C.igBeginTable(id, i32(cols), imgui.table_flags_borders | .scroll_y | .scroll_x | .resizable,
		imgui.vec2(0, 0).c(), if avail > min_w { avail } else { min_w })
	{
		1
	} else {
		0
	}
}

// vgui_table_begin_flat: a table sized to its rows, with NO scrolling of its own -- the window
// or child around it scrolls. The plain vgui_table_begin cannot do that: its ScrollY flag with
// no outer height makes ImGui size the table to everything LEFT in the window (CalcItemSize
// with a zero height takes the remaining region), so a table followed by anything pushed that
// sibling below the visible area -- the System panel's id allocation under its matrix (#270).
fn vgui_table_begin_flat(id &char, cols int) int {
	return if C.igBeginTable(id, i32(cols), imgui.table_flags_borders | .resizable, imgui.vec2(0.0,
		0.0).c(), 0.0)
	{
		1
	} else {
		0
	}
}

// vgui_table_cell_dim: the next cell, dim text -- vgui_table_cell's twin for a row that is
// listed but not offered.
fn vgui_table_cell_dim(s &char) {
	C.igTableNextColumn()
	C.igTextDisabled(c'%s', s)
}

// tree node inside a table cell (spans all columns for the click/arrow), pushing no tree level,
// drawn `open`. Returns open.
fn vgui_tree_node_table(label &char, open bool) int {
	imgui.set_next_item_open(open, cond: .always)
	return if C.igTreeNodeEx_Str(label, imgui.TreeNodeFlags.span_all_columns | .no_tree_push_on_open) {
		1
	} else {
		0
	}
}

// true the frame the last-submitted item was clicked (for row selection).
fn vgui_is_item_clicked() int {
	return if C.igIsItemClicked(imgui.MouseButton.left) { 1 } else { 0 }
}

fn vgui_is_item_clicked_right() int {
	return if C.igIsItemClicked(imgui.MouseButton.right) { 1 } else { 0 }
}

fn vgui_table_col(c &char) {
	C.igTableSetupColumn(c, unsafe { imgui.TableColumnFlags(0) }, 0.0, 0)
}

fn vgui_table_headers() {
	C.igTableHeadersRow()
}

fn vgui_table_row() {
	C.igTableNextRow(unsafe { imgui.TableRowFlags(0) }, 0.0)
}

fn vgui_table_row_bg(col u32) {
	C.igTableSetBgColor(.row_bg1, col, -1)
}

fn vgui_table_cell(s &char) {
	C.igTableNextColumn()
	C.igTextUnformatted(s, unsafe { nil })
}

// advance without text (arbitrary widget)
fn vgui_table_next_col() {
	C.igTableNextColumn()
}

// setup a column with a fixed pixel width (width > 0) or stretch (width <= 0).
fn vgui_table_setup_col(name &char, width f32) {
	C.igTableSetupColumn(name, if width > 0.0 {
		imgui.TableColumnFlags.width_fixed
	} else {
		imgui.TableColumnFlags.width_stretch
	}, width, 0)
}

// header stays on scroll
fn vgui_table_freeze_top() {
	C.igTableSetupScrollFreeze(0, 1)
}

fn vgui_table_end() {
	C.igEndTable()
}

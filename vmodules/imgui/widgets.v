module imgui

// Windows, layout and widgets. Labels and ids are V strings; '##' and '###' work as in
// Dear ImGui (the part after '##' is only used for the id).

// ---- windows

// WindowCfg holds the options of the functions that begin a window: begin(),
// begin_closable(), begin_popup(), begin_popup_modal() and begin_popup_modal_closable().
@[params]
pub struct WindowCfg {
pub:
	flags WindowFlags
}

// begin starts window `name`. Always call end(), even when it returns false (the window
// is collapsed or clipped).
pub fn begin(name string, cfg WindowCfg) bool {
	return C.igBegin(cstr(name), unsafe { nil }, cfg.flags)
}

// begin_closable is begin() with a close button that sets `open` to false.
pub fn begin_closable(name string, open &bool, cfg WindowCfg) bool {
	return C.igBegin(cstr(name), open, cfg.flags)
}

// end ends the window started by begin() or begin_closable(); call it whatever begin
// returned.
pub fn end() {
	C.igEnd()
}

// ChildCfg holds the options of begin_child() and begin_child_id().
@[params]
pub struct ChildCfg {
pub:
	size         Vec2 // 0: fill the remaining space on that axis
	child_flags  ChildFlags
	window_flags WindowFlags
}

// begin_child starts a scrolling region. Always call end_child().
pub fn begin_child(id string, cfg ChildCfg) bool {
	return C.igBeginChild_Str(cstr(id), cfg.size.c(), cfg.child_flags, cfg.window_flags)
}

// end_child ends the child window started by begin_child(); call it whatever
// begin_child returned.
pub fn end_child() {
	C.igEndChild()
}

// SetNextWindowPosCfg holds the options of set_next_window_pos().
@[params]
pub struct SetNextWindowPosCfg {
pub:
	cond  Cond // when to apply it; .none is .always
	pivot Vec2 // the point of the window placed at `pos`: (0,0) top-left .. (1,1) bottom-right
}

// set_next_window_pos places the next window at `pos` (screen coordinates).
pub fn set_next_window_pos(pos Vec2, cfg SetNextWindowPosCfg) {
	C.igSetNextWindowPos(pos.c(), cfg.cond, cfg.pivot.c())
}

// SetNextWindowSizeCfg holds the options of set_next_window_size().
@[params]
pub struct SetNextWindowSizeCfg {
pub:
	cond Cond // when to apply it; .none is .always
}

// set_next_window_size sets the size of the next window (0 on an axis: fit the contents
// on that axis).
pub fn set_next_window_size(size Vec2, cfg SetNextWindowSizeCfg) {
	C.igSetNextWindowSize(size.c(), cfg.cond)
}

// set_next_window_focus brings the next window to the front and focuses it.
pub fn set_next_window_focus() {
	C.igSetNextWindowFocus()
}

// set_next_window_fullscreen makes the next window cover the main viewport's work area
// (below the main menu bar); combine with WindowFlags for a borderless app window.
pub fn set_next_window_fullscreen() {
	vp := C.igGetMainViewport()
	C.igSetNextWindowPos(vp.WorkPos, .always, C.ImVec2_c{})
	C.igSetNextWindowSize(vp.WorkSize, .always)
}

// fullscreen_window_flags are the flags for a window that is the whole app.
pub const fullscreen_window_flags = WindowFlags.no_title_bar | .no_resize | .no_move | .no_collapse | .no_bring_to_front_on_focus | .no_saved_settings

// window_size is the size of the current window.
pub fn window_size() Vec2 {
	return Vec2.from_c(C.igGetWindowSize())
}

// window_pos is the screen position of the current window's top-left corner.
pub fn window_pos() Vec2 {
	return Vec2.from_c(C.igGetWindowPos())
}

// FocusedCfg holds the options of is_window_focused().
@[params]
pub struct FocusedCfg {
pub:
	flags FocusedFlags
}

// HoveredCfg holds the options of is_window_hovered() and is_item_hovered().
@[params]
pub struct HoveredCfg {
pub:
	flags HoveredFlags
}

// is_window_focused reports whether the current window (with cfg.flags: a parent, child
// or any window) has the keyboard focus.
pub fn is_window_focused(cfg FocusedCfg) bool {
	return C.igIsWindowFocused(cfg.flags)
}

// is_window_hovered reports whether the mouse is over the current window (see
// HoveredFlags for children, popups and blocked windows).
pub fn is_window_hovered(cfg HoveredCfg) bool {
	return C.igIsWindowHovered(cfg.flags)
}

// ---- layout

// SameLineCfg holds the options of same_line().
@[params]
pub struct SameLineCfg {
pub:
	offset_from_start_x f32
	spacing             f32 = -1
}

// same_line puts the next item on the same line as the previous one.
pub fn same_line(cfg SameLineCfg) {
	C.igSameLine(cfg.offset_from_start_x, cfg.spacing)
}

// new_line ends the line, also after same_line(), or adds an empty line.
pub fn new_line() {
	C.igNewLine()
}

// separator draws a horizontal line (vertical in a horizontal menu bar).
pub fn separator() {
	C.igSeparator()
}

// spacing adds vertical space (the style's item spacing).
pub fn spacing() {
	C.igSpacing()
}

// dummy reserves `size` pixels of layout space without drawing anything.
pub fn dummy(size Vec2) {
	C.igDummy(size.c())
}

// IndentCfg holds the options of indent() and unindent().
@[params]
pub struct IndentCfg {
pub:
	indent_w f32 // the distance in pixels; 0: the style's indent spacing
}

// indent moves following items right by cfg.indent_w (default: the style's indent
// spacing).
pub fn indent(cfg IndentCfg) {
	C.igIndent(cfg.indent_w)
}

// unindent moves following items left by cfg.indent_w (default: the style's indent
// spacing); undoes indent().
pub fn unindent(cfg IndentCfg) {
	C.igUnindent(cfg.indent_w)
}

// begin_group starts a group: the items until end_group() are laid out and queried
// (is_item_hovered(), item_rect_*) as one item.
pub fn begin_group() {
	C.igBeginGroup()
}

// end_group ends the group started by begin_group().
pub fn end_group() {
	C.igEndGroup()
}

// align_text_to_frame_padding lines text up with framed widgets on the same line.
pub fn align_text_to_frame_padding() {
	C.igAlignTextToFramePadding()
}

// push_item_width sets the width of following widgets (>0 pixels, <0 from the right
// edge). Pair with pop_item_width().
pub fn push_item_width(w f32) {
	C.igPushItemWidth(w)
}

// pop_item_width undoes the last push_item_width().
pub fn pop_item_width() {
	C.igPopItemWidth()
}

// set_next_item_width sets the width of the next widget (>0 pixels, <0 from the right
// edge).
pub fn set_next_item_width(w f32) {
	C.igSetNextItemWidth(w)
}

// content_region_avail is the space left in the current window or column.
pub fn content_region_avail() Vec2 {
	return Vec2.from_c(C.igGetContentRegionAvail())
}

// cursor_pos is the layout cursor in window coordinates (relative to the window's
// top-left, scrolling included).
pub fn cursor_pos() Vec2 {
	return Vec2.from_c(C.igGetCursorPos())
}

// set_cursor_pos moves the layout cursor to `p` in window coordinates.
pub fn set_cursor_pos(p Vec2) {
	C.igSetCursorPos(p.c())
}

// cursor_screen_pos is the layout cursor in screen coordinates, as draw lists use them.
pub fn cursor_screen_pos() Vec2 {
	return Vec2.from_c(C.igGetCursorScreenPos())
}

// set_cursor_screen_pos moves the layout cursor to `p` in screen coordinates.
pub fn set_cursor_screen_pos(p Vec2) {
	C.igSetCursorScreenPos(p.c())
}

// frame_height is the height of a framed widget: the font size plus twice the vertical
// frame padding.
pub fn frame_height() f32 {
	return C.igGetFrameHeight()
}

// frame_height_with_spacing is frame_height() plus the vertical item spacing: the
// distance between two rows of framed widgets.
pub fn frame_height_with_spacing() f32 {
	return C.igGetFrameHeightWithSpacing()
}

// push_id scopes the ids of following widgets (for rows with equal labels).
pub fn push_id(id string) {
	C.igPushID_StrStr(cstr(id), cend(id))
}

// push_id_int scopes the ids of following widgets with the integer `id` (a C int: only
// its low 32 bits count). Pair with pop_id().
pub fn push_id_int(id int) {
	C.igPushID_Int(i32(id))
}

// pop_id undoes the last push_id*().
pub fn pop_id() {
	C.igPopID()
}

// get_id returns the id that `id` gets within the current id stack (a hash of the stack
// and the string).
pub fn get_id(id string) u32 {
	return C.igGetID_StrStr(cstr(id), cend(id))
}

// ---- style

// push_style_color changes style colour `idx` until pop_style_color().
pub fn push_style_color(idx Col, col Vec4) {
	C.igPushStyleColor_Vec4(idx, col.c())
}

// PopCfg holds the options of pop_style_color() and pop_style_var().
@[params]
pub struct PopCfg {
pub:
	count int = 1 // how many pushes to undo
}

// pop_style_color undoes the last cfg.count (default 1) push_style_color*() calls.
pub fn pop_style_color(cfg PopCfg) {
	C.igPopStyleColor(i32(cfg.count))
}

// push_style_var changes the float style variable `idx` until pop_style_var(); Dear
// ImGui asserts that `idx` is a float variable.
pub fn push_style_var(idx StyleVar, v f32) {
	C.igPushStyleVar_Float(idx, v)
}

// push_style_var_vec2 changes the Vec2 style variable `idx` until pop_style_var(); Dear
// ImGui asserts that `idx` is a Vec2 variable.
pub fn push_style_var_vec2(idx StyleVar, v Vec2) {
	C.igPushStyleVar_Vec2(idx, v.c())
}

// pop_style_var undoes the last cfg.count (default 1) push_style_var*() calls.
pub fn pop_style_var(cfg PopCfg) {
	C.igPopStyleVar(i32(cfg.count))
}

// BeginDisabledCfg holds the options of begin_disabled().
@[params]
pub struct BeginDisabledCfg {
pub:
	disabled bool = true // false: the block is enabled (it still needs end_disabled())
}

// begin_disabled greys out and disables following widgets until end_disabled() (when
// cfg.disabled, the default).
pub fn begin_disabled(cfg BeginDisabledCfg) {
	C.igBeginDisabled(cfg.disabled)
}

// end_disabled ends the block started by begin_disabled().
pub fn end_disabled() {
	C.igEndDisabled()
}

// ---- widgets

// ButtonCfg holds the options of button().
@[params]
pub struct ButtonCfg {
pub:
	size Vec2 // 0: fit the label
}

// button returns true on the frame the button is clicked (mouse released over it).
pub fn button(label string, cfg ButtonCfg) bool {
	return C.igButton(cstr(label), cfg.size.c())
}

// small_button is button() without vertical frame padding, to fit in text; returns true
// when clicked.
pub fn small_button(label string) bool {
	return C.igSmallButton(cstr(label))
}

// InvisibleButtonCfg holds the options of invisible_button().
@[params]
pub struct InvisibleButtonCfg {
pub:
	flags ButtonFlags // the mouse buttons it reacts to (none: the left button)
}

// invisible_button is a button that draws nothing, of `size` pixels, for custom widgets
// (see is_item_active(), is_item_hovered()); returns true when clicked. cfg.flags
// selects the mouse buttons it reacts to.
pub fn invisible_button(id string, size Vec2, cfg InvisibleButtonCfg) bool {
	return C.igInvisibleButton(cstr(id), size.c(), cfg.flags)
}

// arrow_button draws a square button with an arrow pointing to `dir`; returns true when
// clicked.
pub fn arrow_button(id string, dir Dir) bool {
	return C.igArrowButton(cstr(id), dir)
}

// checkbox toggles `v` when clicked and returns true then.
pub fn checkbox(label string, v &bool) bool {
	return C.igCheckbox(cstr(label), v)
}

// radio_button draws a radio button, filled when `active`; returns true when clicked
// (the caller then makes it the active one).
pub fn radio_button(label string, active bool) bool {
	return C.igRadioButton_Bool(cstr(label), active)
}

// SelectableCfg holds the options of selectable().
@[params]
pub struct SelectableCfg {
pub:
	selected bool // drawn highlighted
	flags    SelectableFlags
	size     Vec2 // 0 on an axis: the remaining width, or the label's height
}

// selectable draws a selectable row, highlighted when cfg.selected; returns true when
// clicked.
pub fn selectable(label string, cfg SelectableCfg) bool {
	return C.igSelectable_Bool(cstr(label), cfg.selected, cfg.flags, cfg.size.c())
}

// SelectableToggleCfg holds the options of selectable_toggle().
@[params]
pub struct SelectableToggleCfg {
pub:
	flags SelectableFlags
	size  Vec2 // 0 on an axis: the remaining width, or the label's height
}

// selectable_toggle flips `selected` when clicked, and returns true then.
pub fn selectable_toggle(label string, selected &bool, cfg SelectableToggleCfg) bool {
	return C.igSelectable_BoolPtr(cstr(label), selected, cfg.flags, cfg.size.c())
}

// flt_min is C's FLT_MIN, the smallest normal f32: Dear ImGui's default widths use
// -FLT_MIN for "up to the right edge".
const flt_min = f32(1.17549435082228750796873653722224568e-38)

// ProgressBarCfg holds the options of progress_bar().
@[params]
pub struct ProgressBarCfg {
pub:
	size    Vec2 = Vec2{-flt_min, 0} // x < 0: up to that far from the right edge; 0: the default
	overlay string // the text in the bar; '': the percentage
}

// progress_bar draws a bar filled to `fraction` (0..1), by default as wide as the
// window, with cfg.overlay or the percentage in it. A negative fraction animates it as
// "busy" (indeterminate).
pub fn progress_bar(fraction f32, cfg ProgressBarCfg) {
	C.igProgressBar(fraction, cfg.size.c(), opt_cstr(cfg.overlay))
}

// bullet draws a bullet point and keeps the cursor on the same line.
pub fn bullet() {
	C.igBullet()
}

// slider_float edits `v` with a slider between `min` and `max`; returns true when it
// changed. cfg.format is a printf format for one number (never from untrusted input).
pub fn slider_float(label string, v &f32, min f32, max f32, cfg SliderFloatCfg) bool {
	return C.igSliderFloat(cstr(label), v, min, max, cstr(cfg.format), cfg.flags)
}

// slider_int edits `v` with a slider between `min` and `max` (C ints); returns true
// when it changed. cfg.format is a printf format for one number (never from untrusted
// input).
pub fn slider_int(label string, v &int, min int, max int, cfg SliderIntCfg) bool {
	mut x := i32(*v)
	changed := C.igSliderInt(cstr(label), &x, i32(min), i32(max), cstr(cfg.format), cfg.flags)
	unsafe {
		*v = int(x)
	}
	return changed
}

// drag_float edits `v` by dragging (cfg.speed per pixel) within cfg.min..cfg.max (min
// >= max: no limit); returns true when it changed. cfg.format is a printf format for
// one number (never from untrusted input).
pub fn drag_float(label string, v &f32, cfg DragFloatCfg) bool {
	return C.igDragFloat(cstr(label), v, cfg.speed, cfg.min, cfg.max, cstr(cfg.format),
		cfg.flags)
}

// InputIntCfg holds the options of input_int().
@[params]
pub struct InputIntCfg {
pub:
	step      int = 1   // 0: no - and + buttons
	step_fast int = 100 // the step with Ctrl held
	flags     InputTextFlags
}

// input_int edits `v` (a C int) in a text field with - and + buttons that step by
// cfg.step (cfg.step_fast with Ctrl); returns true when it changed.
pub fn input_int(label string, v &int, cfg InputIntCfg) bool {
	mut x := i32(*v)
	changed := C.igInputInt(cstr(label), &x, i32(cfg.step), i32(cfg.step_fast), cfg.flags)
	if x != i32(*v) {
		unsafe {
			*v = int(x)
		}
	}
	return changed
}

// InputFloatCfg holds the options of input_float().
@[params]
pub struct InputFloatCfg {
pub:
	step      f32 // 0: no - and + buttons
	step_fast f32 // the step with Ctrl held
	format    string = '%.3f'
	flags     InputTextFlags
}

// input_float edits `v` in a text field, with - and + buttons when cfg.step > 0;
// returns true when it changed. cfg.format is a printf format for one number (never
// from untrusted input).
pub fn input_float(label string, v &f32, cfg InputFloatCfg) bool {
	return C.igInputFloat(cstr(label), v, cfg.step, cfg.step_fast, cstr(cfg.format), cfg.flags)
}

// color_edit4 edits an RGBA colour (Vec4 has the layout of float[4]) with drag inputs,
// a colour square that opens a picker, and the label; returns true when it changed.
pub fn color_edit4(label string, col &Vec4, cfg ColorEditNCfg) bool {
	return C.igColorEdit4(cstr(label), unsafe { &f32(col) }, cfg.flags)
}

// ---- combo

// ComboCfg holds the options of begin_combo().
@[params]
pub struct ComboCfg {
pub:
	flags ComboFlags
}

// begin_combo opens a combo box showing `preview`; add selectable() items, then
// end_combo() (only when it returned true).
pub fn begin_combo(label string, preview string, cfg ComboCfg) bool {
	return C.igBeginCombo(cstr(label), cstr(preview), cfg.flags)
}

// end_combo ends the combo popup; call it only when begin_combo() returned true.
pub fn end_combo() {
	C.igEndCombo()
}

// combo picks one of `items` into `current` (an index; out of range shows no
// selection); returns true when it changed. See combo_list.v for ComboItemsCfg.
pub fn combo(label string, current &int, items []string, cfg ComboItemsCfg) bool {
	ptrs := item_cstrs(items)
	mut cur := i32(*current)
	changed := C.igCombo_Str_arr(cstr(label), &cur, ptrs.data, i32(items.len), i32(cfg.popup_max_height_in_items))
	unsafe {
		*current = int(cur)
	}
	return changed
}

// ---- trees and headers

// tree_node draws a tree node; returns true when it is open, then draw its children and
// call tree_pop().
pub fn tree_node(label string) bool {
	return C.igTreeNode_Str(cstr(label))
}

// TreeCfg holds the options of tree_node_ex(), tree_node_ex_id(), tree_node_ex_ptr(),
// collapsing_header() and collapsing_header_closable().
@[params]
pub struct TreeCfg {
pub:
	flags TreeNodeFlags
}

// tree_node_ex is tree_node() with flags (open by default, leaf, framed, ...); call
// tree_pop() when it returns true (unless .no_tree_push_on_open).
pub fn tree_node_ex(label string, cfg TreeCfg) bool {
	return C.igTreeNodeEx_Str(cstr(label), cfg.flags)
}

// tree_pop ends the children of an open tree node and undoes its indent and id scope.
pub fn tree_pop() {
	C.igTreePop()
}

// collapsing_header draws a header that shows its contents when open; returns true when
// it is open. It does not need tree_pop().
pub fn collapsing_header(label string, cfg TreeCfg) bool {
	return C.igCollapsingHeader_TreeNodeFlags(cstr(label), cfg.flags)
}

// SetNextItemOpenCfg holds the options of set_next_item_open().
@[params]
pub struct SetNextItemOpenCfg {
pub:
	cond Cond // when to apply it; .none is .always
}

// set_next_item_open opens or closes the next tree node or collapsing header.
pub fn set_next_item_open(open bool, cfg SetNextItemOpenCfg) {
	C.igSetNextItemOpen(open, cfg.cond)
}

// ---- tooltips

// set_item_tooltip shows `s` as a tooltip when the last item is hovered.
pub fn set_item_tooltip(s string) {
	if C.igBeginItemTooltip() {
		C.igTextUnformatted(cstr(s), cend(s))
		C.igEndTooltip()
	}
}

// begin_tooltip starts a tooltip window; end it with end_tooltip() when it returns true.
pub fn begin_tooltip() bool {
	return C.igBeginTooltip()
}

// begin_item_tooltip starts a tooltip when the last item is hovered (with the style's
// tooltip delay); call end_tooltip() when it returns true.
pub fn begin_item_tooltip() bool {
	return C.igBeginItemTooltip()
}

// end_tooltip ends the tooltip started by begin_tooltip() or begin_item_tooltip().
pub fn end_tooltip() {
	C.igEndTooltip()
}

// ---- item and mouse queries

// is_item_hovered reports whether the mouse is over the last item and it is not blocked
// (see HoveredFlags).
pub fn is_item_hovered(cfg HoveredCfg) bool {
	return C.igIsItemHovered(cfg.flags)
}

// IsItemClickedCfg holds the options of is_item_clicked().
@[params]
pub struct IsItemClickedCfg {
pub:
	mouse_button MouseButton // .left by default
}

// is_item_clicked reports whether the last item was hovered and cfg.mouse_button (the
// left one by default) was clicked on this frame.
pub fn is_item_clicked(cfg IsItemClickedCfg) bool {
	return C.igIsItemClicked(cfg.mouse_button)
}

// is_item_active reports whether the last item is active (a button held down, a field
// being edited).
pub fn is_item_active() bool {
	return C.igIsItemActive()
}

// is_item_focused reports whether the last item has the keyboard or gamepad focus.
pub fn is_item_focused() bool {
	return C.igIsItemFocused()
}

// is_item_visible reports whether the last item is not clipped (scrolled out or in a
// collapsed window).
pub fn is_item_visible() bool {
	return C.igIsItemVisible()
}

// is_item_edited reports whether the last item changed its value on this frame.
pub fn is_item_edited() bool {
	return C.igIsItemEdited()
}

// is_item_deactivated_after_edit reports whether the last item stopped being active on
// this frame after it changed the value (for undo).
pub fn is_item_deactivated_after_edit() bool {
	return C.igIsItemDeactivatedAfterEdit()
}

// item_rect_min is the top-left corner of the last item in screen coordinates.
pub fn item_rect_min() Vec2 {
	return Vec2.from_c(C.igGetItemRectMin())
}

// item_rect_max is the bottom-right corner of the last item in screen coordinates.
pub fn item_rect_max() Vec2 {
	return Vec2.from_c(C.igGetItemRectMax())
}

// item_rect_size is the size of the last item.
pub fn item_rect_size() Vec2 {
	return Vec2.from_c(C.igGetItemRectSize())
}

// set_item_default_focus makes the last item the default focus of a window or popup
// that just appeared.
pub fn set_item_default_focus() {
	C.igSetItemDefaultFocus()
}

// SetKeyboardFocusHereCfg holds the options of set_keyboard_focus_here().
@[params]
pub struct SetKeyboardFocusHereCfg {
pub:
	offset int // 0: the next widget, 1: the one after it, ...; -1: the previous widget
}

// set_keyboard_focus_here focuses the next widget (or the one cfg.offset widgets
// later).
pub fn set_keyboard_focus_here(cfg SetKeyboardFocusHereCfg) {
	C.igSetKeyboardFocusHere(i32(cfg.offset))
}

// IsMouseClickedCfg holds the options of is_mouse_clicked().
@[params]
pub struct IsMouseClickedCfg {
pub:
	repeat bool // also true at the key-repeat rate while the button is held
}

// is_mouse_clicked reports whether `button` was pressed on this frame (anywhere), or
// with cfg.repeat also repeated while held.
pub fn is_mouse_clicked(button MouseButton, cfg IsMouseClickedCfg) bool {
	return C.igIsMouseClicked_Bool(button, cfg.repeat)
}

// is_mouse_double_clicked reports whether `button` was double-clicked on this frame.
pub fn is_mouse_double_clicked(button MouseButton) bool {
	return C.igIsMouseDoubleClicked_Nil(button)
}

// mouse_pos is the mouse position in screen coordinates.
pub fn mouse_pos() Vec2 {
	return Vec2.from_c(C.igGetMousePos())
}

// ---- keyboard

// chord combines modifier keys and a key: chord(.mod_ctrl, .s) is Ctrl+S.
pub fn chord(keys ...Key) i32 {
	mut c := i32(0)
	for k in keys {
		c |= i32(k)
	}
	return c
}

// IsKeyPressedCfg holds the options of is_key_pressed().
@[params]
pub struct IsKeyPressedCfg {
pub:
	repeat bool = true // also true at the key-repeat rate while the key is held
}

// is_key_pressed reports whether `key` was pressed on this frame, or (unless
// cfg.repeat is false) repeated while held.
pub fn is_key_pressed(key Key, cfg IsKeyPressedCfg) bool {
	return C.igIsKeyPressed_Bool(key, cfg.repeat)
}

// is_key_down reports whether `key` is held down.
pub fn is_key_down(key Key) bool {
	return C.igIsKeyDown_Nil(key)
}

// ShortcutCfg holds the options of shortcut() and set_next_item_shortcut().
@[params]
pub struct ShortcutCfg {
pub:
	flags InputFlags // e.g. .route_global to fire from anywhere in the app
}

// shortcut returns true when `key_chord` (see chord()) is pressed and routed to the
// current window (or anywhere, with flags: .route_global).
pub fn shortcut(key_chord i32, cfg ShortcutCfg) bool {
	return C.igShortcut_Nil(key_chord, cfg.flags)
}

// ---- scrolling

// scroll_y is the vertical scroll position of the current window, 0..scroll_max_y().
pub fn scroll_y() f32 {
	return C.igGetScrollY()
}

// scroll_max_y is the largest vertical scroll position of the current window (0: no
// scrolling).
pub fn scroll_max_y() f32 {
	return C.igGetScrollMaxY()
}

// set_scroll_y scrolls the current window to `y` (0..scroll_max_y()).
pub fn set_scroll_y(y f32) {
	C.igSetScrollY_Float(y)
}

// SetScrollHereYCfg holds the options of set_scroll_here_y().
@[params]
pub struct SetScrollHereYCfg {
pub:
	center_y_ratio f32 = 0.5 // 0: the cursor at the top of the view, 0.5: centered, 1: at the bottom
}

// set_scroll_here_y scrolls vertically so the cursor is at cfg.center_y_ratio of the
// view.
pub fn set_scroll_here_y(cfg SetScrollHereYCfg) {
	C.igSetScrollHereY(cfg.center_y_ratio)
}

// ---- clipboard

// set_clipboard_text puts `s` on the clipboard (through the platform backend).
pub fn set_clipboard_text(s string) {
	C.igSetClipboardText(cstr(s))
}

// clipboard_text returns the clipboard text ('' when empty or not text).
pub fn clipboard_text() string {
	return vstring(C.igGetClipboardText())
}

// ---- list clipper

// ListClipper lays out only the visible rows of a long list:
//
//   mut clip := imgui.ListClipper.new(items.len)
//   for clip.step() {
//       for i in clip.start() .. clip.end() { imgui.text(items[i]) }
//   }
//   clip.free()
pub struct ListClipper {
mut:
	ptr &C.ImGuiListClipper
}

// ListClipperNewCfg holds the options of ListClipper.new().
@[params]
pub struct ListClipperNewCfg {
pub:
	items_height f32 = -1 // the height of a row; <= 0: measured from the first row
}

// ListClipper.new starts clipping `count` rows (ImGuiListClipper::Begin).
pub fn ListClipper.new(count int, cfg ListClipperNewCfg) ListClipper {
	ptr := C.ImGuiListClipper_ImGuiListClipper()
	C.ImGuiListClipper_Begin(ptr, i32(count), cfg.items_height)
	return ListClipper{ptr}
}

// raw returns the ImGuiListClipper, for calling cimgui directly.
pub fn (l &ListClipper) raw() &C.ImGuiListClipper {
	return l.ptr
}

// step advances the clipper; returns false when every visible row is done (start() ..
// end() are the rows to draw).
pub fn (mut l ListClipper) step() bool {
	return C.ImGuiListClipper_Step(l.ptr)
}

// start is the first row to draw in this step.
pub fn (l &ListClipper) start() int {
	return int(l.ptr.DisplayStart)
}

// end is the row after the last one to draw in this step.
pub fn (l &ListClipper) end() int {
	return int(l.ptr.DisplayEnd)
}

// free ends the clipper and frees it.
pub fn (mut l ListClipper) free() {
	if l.ptr != unsafe { nil } {
		C.ImGuiListClipper_End(l.ptr)
		C.ImGuiListClipper_destroy(l.ptr)
		l.ptr = unsafe { nil }
	}
}

module imgui

// Style colours and variables (the GetColorU32 and PushStyle* variants), style colour
// names, V-owned ImGuiStyle copies, and Dear ImGui's style editor and selector.

// ---- colours

// ColorU32Cfg holds the options of the GetColorU32 functions that take an alpha factor.
@[params]
pub struct ColorU32Cfg {
pub:
	alpha_mul f32 = 1 // multiplies the alpha, after the style's global alpha
}

// color_u32_vec4 packs `col` as ImU32 with its alpha multiplied by the style's global
// alpha (style().Alpha), like the colours Dear ImGui draws (GetColorU32(ImVec4)).
pub fn color_u32_vec4(col Vec4) u32 {
	return C.igGetColorU32_Vec4(col.c())
}

// color_u32_u32 returns the packed colour `col` with its alpha multiplied by the style's
// global alpha and `alpha_mul` (GetColorU32(ImU32)). Without either it is `col` unchanged.
pub fn color_u32_u32(col u32, cfg ColorU32Cfg) u32 {
	return C.igGetColorU32_U32(col, cfg.alpha_mul)
}

// push_style_color_u32 is push_style_color with a packed ImU32 colour (0xAABBGGRR); undo
// it with pop_style_color().
pub fn push_style_color_u32(idx Col, col u32) {
	C.igPushStyleColor_U32(idx, col)
}

// style_color_name returns the name of style colour `idx`, e.g. 'WindowBg' for
// .window_bg (as shown by the style editor).
pub fn style_color_name(idx Col) string {
	return vstring(C.igGetStyleColorName(idx))
}

// ---- variables

// push_style_var_x changes only the x component of the Vec2 style variable `idx` (e.g.
// .frame_padding); undo it with pop_style_var().
pub fn push_style_var_x(idx StyleVar, val_x f32) {
	C.igPushStyleVarX(idx, val_x)
}

// push_style_var_y changes only the y component of the Vec2 style variable `idx`; undo
// it with pop_style_var().
pub fn push_style_var_y(idx StyleVar, val_y f32) {
	C.igPushStyleVarY(idx, val_y)
}

// ---- ImGuiStyle owned by V

// Style is an ImGuiStyle created by V code, e.g. to save the current style and restore it
// later, or as the reference style of show_style_editor(). Free it with free().
// The context's own ImGuiStyle (style()) is owned by Dear ImGui and used as a
// `&C.ImGuiStyle`; ImGuiStyle methods take that type, so call them on Style.raw() too.
pub struct Style {
mut:
	ptr &C.ImGuiStyle = unsafe { nil }
}

// Style.new creates Dear ImGui's default style: the default sizes and the dark colours
// (the ImGuiStyle constructor). It does not need a context.
pub fn Style.new() Style {
	return Style{
		ptr: C.ImGuiStyle_ImGuiStyle()
	}
}

// Style.from_current creates a copy of the current context's style().
pub fn Style.from_current() Style {
	mut s := Style.new()
	s.save()
	return s
}

// raw returns the ImGuiStyle, for raw calls and for show_style_editor(ref: ...).
pub fn (s &Style) raw() &C.ImGuiStyle {
	return s.ptr
}

// save copies the current context's style() into `s`.
pub fn (mut s Style) save() {
	unsafe {
		*s.ptr = *C.igGetStyle()
	}
}

// restore copies `s` into the current context's style(). Do not call it between a
// push_style_* and its pop: the pop would write the pushed variable's old value back.
pub fn (s &Style) restore() {
	mut cur := C.igGetStyle()
	unsafe {
		*cur = *s.ptr
	}
}

// free destroys the ImGuiStyle; calling it again does nothing.
pub fn (mut s Style) free() {
	if s.ptr != unsafe { nil } {
		C.ImGuiStyle_destroy(s.ptr)
		s.ptr = unsafe { nil }
	}
}

// ---- editor and selector

// ShowStyleEditorCfg holds the options of show_style_editor.
@[params]
pub struct ShowStyleEditorCfg {
pub:
	// ref is the reference style that the editor compares with, saves to ('Save Ref') and
	// reverts to ('Revert Ref'), e.g. a Style's raw(). nil: a copy the editor keeps itself.
	ref &C.ImGuiStyle = unsafe { nil }
}

// show_style_editor draws Dear ImGui's style editor into the current window; it edits
// style() directly.
pub fn show_style_editor(cfg ShowStyleEditorCfg) {
	C.igShowStyleEditor(cfg.ref)
}

// show_style_selector draws a combo box that applies one of the built-in colour themes
// (Dark, Light, Classic); returns true when one was picked.
pub fn show_style_selector(label string) bool {
	return C.igShowStyleSelector(cstr(label))
}

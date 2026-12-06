module imgui

// Colour widgets (edit, picker, button), colour conversions and the ImColor helpers.
// Colours are Vec4 (RGBA, components 0..1; it has the layout of float[4]) or packed u32
// (ImU32, IM_COL32 order 0xAABBGGRR). ImColor is not a V type: its constructors are
// rgba(), hex(), hsv() and Vec4 literals, and ImColor::SetHSV is Vec4.set_hsv().

// ---- widgets

// ColorEditNCfg holds the options of color_edit3 and color_edit4.
@[params]
pub struct ColorEditNCfg {
pub:
	flags ColorEditFlags
}

// color_edit3 edits an RGB colour (`col` is red, green, blue in 0..1) with drag inputs, a
// colour square that opens a picker, and the label; returns true when it changed.
pub fn color_edit3(label string, col &[3]f32, cfg ColorEditNCfg) bool {
	return C.igColorEdit3(cstr(label), unsafe { &f32(col) }, cfg.flags)
}

// ColorPicker3Cfg holds the options of color_picker3.
@[params]
pub struct ColorPicker3Cfg {
pub:
	flags ColorEditFlags
}

// color_picker3 edits an RGB colour (red, green, blue in 0..1) with a saturation/value
// square and a hue bar (or wheel); returns true when it changed.
pub fn color_picker3(label string, col &[3]f32, cfg ColorPicker3Cfg) bool {
	return C.igColorPicker3(cstr(label), unsafe { &f32(col) }, cfg.flags)
}

// ColorPicker4Cfg holds the options of color_picker4.
@[params]
pub struct ColorPicker4Cfg {
pub:
	flags ColorEditFlags
	// ref_col is the original colour, shown next to the current one in the side preview;
	// clicking it reverts `col` to it. none: no original colour.
	ref_col ?Vec4
}

// color_picker4 edits an RGBA colour with a saturation/value square, a hue bar (or wheel)
// and, with ColorEditFlags.alpha_bar, an alpha bar; returns true when it changed.
pub fn color_picker4(label string, col &Vec4, cfg ColorPicker4Cfg) bool {
	mut ref_col := Vec4{}
	return C.igColorPicker4(cstr(label), unsafe { &f32(col) }, cfg.flags, opt_ptr(cfg.ref_col, mut
		ref_col))
}

// ColorButtonCfg holds the options of color_button.
@[params]
pub struct ColorButtonCfg {
pub:
	flags ColorEditFlags
	size  Vec2 // 0: a square of the frame height
}

// color_button draws a colour square (`desc_id` is its id; the part before '##' is shown
// in its tooltip); returns true when it was clicked.
pub fn color_button(desc_id string, col Vec4, cfg ColorButtonCfg) bool {
	return C.igColorButton(cstr(desc_id), col.c(), cfg.flags, cfg.size.c())
}

// set_color_edit_options sets the default display, data type, picker and input options of
// the colour widgets (the options a user can also pick from their context menu), e.g.
// `.display_hsv | .float`. Each group (display, data type, picker, input) that `flags`
// leaves unset is reset to Dear ImGui's default, replacing an earlier call's choice; set at
// most one flag per group. ColorEditFlags.no_options hides the context menu.
pub fn set_color_edit_options(flags ColorEditFlags) {
	C.igSetColorEditOptions(flags)
}

// ---- conversions

// color_convert_u32_to_float4 unpacks an ImU32 colour (0xAABBGGRR) into RGBA in 0..1; the
// inverse of Vec4.u32().
pub fn color_convert_u32_to_float4(col u32) Vec4 {
	return Vec4.from_c(C.igColorConvertU32ToFloat4(col))
}

// color_convert_rgb_to_hsv converts red, green, blue (0..1) to hue, saturation, value
// (0..1; a hue of 1 is the same as 0).
pub fn color_convert_rgb_to_hsv(r f32, g f32, b f32) (f32, f32, f32) {
	mut h, mut s, mut v := f32(0), f32(0), f32(0)
	C.igColorConvertRGBtoHSV(r, g, b, &h, &s, &v)
	return h, s, v
}

// color_convert_hsv_to_rgb converts hue, saturation, value (0..1) to red, green, blue
// (0..1).
pub fn color_convert_hsv_to_rgb(h f32, s f32, v f32) (f32, f32, f32) {
	mut r, mut g, mut b := f32(0), f32(0), f32(0)
	C.igColorConvertHSVtoRGB(h, s, v, &r, &g, &b)
	return r, g, b
}

// ---- ImColor

// HsvCfg holds the alpha of hsv() and Vec4.set_hsv().
@[params]
pub struct HsvCfg {
pub:
	a f32 = 1 // alpha, 0..1
}

// hsv returns a colour from hue, saturation and value in 0..1 (ImColor::HSV).
pub fn hsv(h f32, s f32, v f32, cfg HsvCfg) Vec4 {
	return Vec4.from_c(C.ImColor_HSV(h, s, v, cfg.a).Value)
}

// set_hsv sets the colour from hue, saturation and value in 0..1 (ImColor::SetHSV).
pub fn (mut c Vec4) set_hsv(h f32, s f32, v f32, cfg HsvCfg) {
	mut col := C.ImColor_c{
		Value: c.c()
	}
	C.ImColor_SetHSV(&col, h, s, v, cfg.a)
	c = Vec4.from_c(col.Value)
}

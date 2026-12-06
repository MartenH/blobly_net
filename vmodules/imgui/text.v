module imgui

// Text. Every function here draws V strings as plain text: they are passed to Dear
// ImGui as (begin, end) pointers or as the argument of a constant "%.*s" format, never
// as a format string, so '%' in user data is printed as is.

// text draws `s` (may contain newlines).
pub fn text(s string) {
	C.igTextUnformatted(cstr(s), cend(s))
}

// text_wrapped draws `s` wrapped at the right edge of the window or column.
pub fn text_wrapped(s string) {
	C.igPushTextWrapPos(0)
	C.igTextUnformatted(cstr(s), cend(s))
	C.igPopTextWrapPos()
}

// text_wrapped_at draws `s` wrapped at local x position `wrap_x` (0: the window edge).
pub fn text_wrapped_at(s string, wrap_x f32) {
	C.igPushTextWrapPos(wrap_x)
	C.igTextUnformatted(cstr(s), cend(s))
	C.igPopTextWrapPos()
}

// text_colored draws `s` in colour `col`.
pub fn text_colored(col Vec4, s string) {
	C.igPushStyleColor_Vec4(.text, col.c())
	C.igTextUnformatted(cstr(s), cend(s))
	C.igPopStyleColor(1)
}

// text_disabled draws `s` in the style's disabled-text colour.
pub fn text_disabled(s string) {
	C.igPushStyleColor_Vec4(.text, *C.igGetStyleColorVec4(.text_disabled))
	C.igTextUnformatted(cstr(s), cend(s))
	C.igPopStyleColor(1)
}

// label_text draws `value` with `label` on the right, like a read-only field.
pub fn label_text(label string, value string) {
	C.igLabelText(cstr(label), c'%.*s', i32(value.len), value.str)
}

// bullet_text draws a bullet and `s`.
pub fn bullet_text(s string) {
	C.igBulletText(c'%.*s', i32(s.len), s.str)
}

// separator_text draws a horizontal line with `label` in it.
pub fn separator_text(label string) {
	C.igSeparatorText(cstr(label))
}

// text_link draws `label` as a hyperlink-styled text and returns true when clicked.
pub fn text_link(label string) bool {
	return C.igTextLink(cstr(label))
}

// TextLinkOpenUrlCfg holds the options of text_link_open_url().
@[params]
pub struct TextLinkOpenUrlCfg {
pub:
	url string // '': `label`
}

// text_link_open_url draws a link that opens cfg.url (default: `label`) in the browser
// through the platform backend (GLFW: xdg-open on Linux); returns true when clicked.
pub fn text_link_open_url(label string, cfg TextLinkOpenUrlCfg) bool {
	return C.igTextLinkOpenURL(cstr(label), opt_cstr(cfg.url))
}

// PushTextWrapPosCfg holds the options of push_text_wrap_pos().
@[params]
pub struct PushTextWrapPosCfg {
pub:
	wrap_local_pos_x f32 // local x to wrap at; 0: the window edge, < 0: no wrapping
}

// push_text_wrap_pos makes following text wrap at local x cfg.wrap_local_pos_x (default:
// the window edge). Pair with pop_text_wrap_pos().
pub fn push_text_wrap_pos(cfg PushTextWrapPosCfg) {
	C.igPushTextWrapPos(cfg.wrap_local_pos_x)
}

// pop_text_wrap_pos undoes the last push_text_wrap_pos().
pub fn pop_text_wrap_pos() {
	C.igPopTextWrapPos()
}

// CalcTextSizeCfg holds the options of calc_text_size().
@[params]
pub struct CalcTextSizeCfg {
pub:
	hide_text_after_double_hash bool // measure only the part before '##', as a label is drawn
	wrap_width                  f32 = -1 // > 0: wrap at this width; otherwise no wrapping
}

// calc_text_size measures `s` in the current font.
pub fn calc_text_size(s string, cfg CalcTextSizeCfg) Vec2 {
	return Vec2.from_c(C.igCalcTextSize(cstr(s), cend(s), cfg.hide_text_after_double_hash,
		cfg.wrap_width))
}

// text_line_height is the height of one line of text in the current font.
pub fn text_line_height() f32 {
	return C.igGetTextLineHeight()
}

// text_line_height_with_spacing is text_line_height plus the item spacing.
pub fn text_line_height_with_spacing() f32 {
	return C.igGetTextLineHeightWithSpacing()
}

// font_size is the current font size in pixels (DPI scale included).
pub fn font_size() f32 {
	return C.igGetFontSize()
}

// push_font makes `font` current at `size` (0: keep the current size). Pair with
// pop_font(). Fonts come from App.fonts or add_font_file().
pub fn push_font(font &C.ImFont, size f32) {
	C.igPushFont(font, size)
}

// pop_font undoes the last push_font().
pub fn pop_font() {
	C.igPopFont()
}

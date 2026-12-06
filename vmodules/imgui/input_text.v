module imgui

// Text input into V-owned buffers. TextBuffer grows on demand (Dear ImGui's resize
// callback), so there is no length limit; the text is read back with str().

// TextBuffer is an editable, growable, NUL-terminated text buffer.
pub struct TextBuffer {
mut:
	buf []u8
}

// TextBuffer.new returns a buffer holding `s`.
pub fn TextBuffer.new(s string) TextBuffer {
	mut b := TextBuffer{}
	b.set(s)
	return b
}

// set replaces the contents with `s`.
pub fn (mut b TextBuffer) set(s string) {
	b.buf = []u8{len: s.len + 1, cap: s.len + 64}
	unsafe { vmemcpy(b.buf.data, s.str, s.len) }
	b.buf[s.len] = 0
}

// clear empties the buffer.
pub fn (mut b TextBuffer) clear() {
	b.set('')
}

// str returns a copy of the text.
pub fn (b &TextBuffer) str() string {
	if b.buf.len == 0 {
		return ''
	}
	return unsafe { cstring_to_vstring(&char(b.buf.data)) }
}

// len is the text length in bytes.
pub fn (b &TextBuffer) len() int {
	if b.buf.len == 0 {
		return 0
	}
	return int(unsafe { C.strlen(&char(b.buf.data)) })
}

fn (mut b TextBuffer) ensure(size int) {
	if b.buf.len < size {
		b.buf << []u8{len: size - b.buf.len}
	}
}

fn C.strlen(s &char) uint

// input_text_resize grows the TextBuffer passed as user data when Dear ImGui needs a
// bigger buffer (ImGuiInputTextFlags_CallbackResize).
fn input_text_resize(mut data C.ImGuiInputTextCallbackData) i32 {
	if data.EventFlag.has(.callback_resize) {
		mut b := unsafe { &TextBuffer(data.UserData) }
		b.ensure(int(data.BufSize))
		data.Buf = &char(b.buf.data)
	}
	return 0
}

// InputTextCfg holds the options of input_text().
@[params]
pub struct InputTextCfg {
pub:
	flags InputTextFlags
	hint  string // greyed-out text shown while empty (single-line only)
	// callback is called for the events selected by the callback flags; see
	// input_text_callback.v.
	callback  InputTextCallback = unsafe { nil }
	user_data voidptr // data.UserData in the callback
}

// input_text edits `buf` in a single-line field; returns true when the text changed
// (with .enter_returns_true: when Enter is pressed).
pub fn input_text(label string, mut buf TextBuffer, cfg InputTextCfg) bool {
	buf.ensure(1)
	flags := cfg.flags | .callback_resize
	cb, ud := input_text_callback_args(buf, cfg.callback, cfg.user_data)
	if cfg.hint != '' {
		return C.igInputTextWithHint(cstr(label), cstr(cfg.hint), &char(buf.buf.data),
			uint(buf.buf.len), flags, cb, ud)
	}
	return C.igInputText(cstr(label), &char(buf.buf.data), uint(buf.buf.len), flags, cb, ud)
}

// InputMultilineCfg holds the options of input_text_multiline().
@[params]
pub struct InputMultilineCfg {
pub:
	flags InputTextFlags
	size  Vec2 // 0: default width and about 8 lines
	// callback is called for the events selected by the callback flags; see
	// input_text_callback.v.
	callback  InputTextCallback = unsafe { nil }
	user_data voidptr // data.UserData in the callback
}

// input_text_multiline edits `buf` in a multi-line box.
pub fn input_text_multiline(label string, mut buf TextBuffer, cfg InputMultilineCfg) bool {
	buf.ensure(1)
	cb, ud := input_text_callback_args(buf, cfg.callback, cfg.user_data)
	return C.igInputTextMultiline(cstr(label), &char(buf.buf.data), uint(buf.buf.len),
		cfg.size.c(), cfg.flags | .callback_resize, cb, ud)
}

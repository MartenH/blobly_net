module imgui

// ImGuiTextFilter (a search field with "include,-exclude" patterns), ImGuiTextRange
// (a slice of a C string) and ImGuiTextBuffer (a growable text buffer, GuiTextBuffer in
// V since TextBuffer is the input_text() buffer).

// ---- ImGuiTextFilter

// TextFilterNewCfg holds the options of TextFilter.new().
@[params]
pub struct TextFilterNewCfg {
pub:
	default_filter string // the initial filter text (at most 255 bytes are kept)
}

// TextFilter is a V-owned ImGuiTextFilter. Its text is a comma-separated list of
// patterns, matched as case-insensitive substrings in order: the first that matches
// decides (`-x` excludes, `x` includes); a text no pattern matches passes only when
// there are no include patterns. So "-test,net" passes "network" but not "nettest";
// an empty filter passes everything. Free it with free():
//
//	mut f := imgui.TextFilter.new()
//	f.draw()
//	for line in lines { if f.pass_filter(line) { imgui.text(line) } }
pub struct TextFilter {
mut:
	ptr &C.ImGuiTextFilter
}

// TextFilter.new creates a filter with the text cfg.default_filter.
pub fn TextFilter.new(cfg TextFilterNewCfg) TextFilter {
	return TextFilter{C.ImGuiTextFilter_ImGuiTextFilter(cstr(cfg.default_filter))}
}

// raw returns the ImGuiTextFilter, for calling cimgui directly.
pub fn (f &TextFilter) raw() &C.ImGuiTextFilter {
	return f.ptr
}

// free frees the filter; calling it again does nothing.
pub fn (mut f TextFilter) free() {
	if f.ptr != unsafe { nil } {
		C.ImGuiTextFilter_destroy(f.ptr)
		f.ptr = unsafe { nil }
	}
}

// TextFilterDrawCfg holds the options of TextFilter.draw().
@[params]
pub struct TextFilterDrawCfg {
pub:
	label string = 'Filter(inc,-exc)'
	width f32 // 0: the item width
}

// draw shows an input field that edits the filter; returns true when it changed.
pub fn (mut f TextFilter) draw(cfg TextFilterDrawCfg) bool {
	return C.ImGuiTextFilter_Draw(f.ptr, cstr(cfg.label), cfg.width)
}

// pass_filter reports whether `text` passes the filter.
pub fn (f &TextFilter) pass_filter(text string) bool {
	return C.ImGuiTextFilter_PassFilter(f.ptr, cstr(text), cend(text))
}

// build parses the filter text again; call it after changing `raw().InputBuf`
// directly (draw() and set_text() do it themselves).
pub fn (mut f TextFilter) build() {
	C.ImGuiTextFilter_Build(f.ptr)
}

// clear empties the filter text, so everything passes.
pub fn (mut f TextFilter) clear() {
	C.ImGuiTextFilter_Clear(f.ptr)
}

// is_active reports whether the filter has any pattern (an empty one passes all).
pub fn (f &TextFilter) is_active() bool {
	return C.ImGuiTextFilter_IsActive(f.ptr)
}

// text returns a copy of the filter text.
pub fn (f &TextFilter) text() string {
	return vstring(&char(&f.ptr.InputBuf[0]))
}

// set_text replaces the filter text with `s` (cut to 255 bytes) and parses it
// (ImGuiTextFilter::Build).
pub fn (mut f TextFilter) set_text(s string) {
	n := if s.len < 255 { s.len } else { 255 }
	unsafe {
		vmemcpy(&f.ptr.InputBuf[0], s.str, n)
		f.ptr.InputBuf[n] = 0
	}
	C.ImGuiTextFilter_Build(f.ptr)
}

// ---- ImGuiTextRange

// text_range returns an ImGuiTextRange over the bytes of `s`, without a copy: it is
// valid as long as `s` is. ImGuiTextRange is a plain value (its constructors are not
// wrapped).
pub fn text_range(s string) C.ImGuiTextRange {
	return C.ImGuiTextRange{
		b: cstr(s)
		e: cend(s)
	}
}

// str returns a copy of the text of the range ('' when empty or unset).
pub fn (r &C.ImGuiTextRange) str() string {
	if r.b == unsafe { nil } || u64(r.e) <= u64(r.b) {
		return ''
	}
	return unsafe { (&u8(r.b)).vstring_with_len(int(u64(r.e) - u64(r.b))) }.clone()
}

// empty reports whether the range has no bytes.
pub fn (r &C.ImGuiTextRange) empty() bool {
	return C.ImGuiTextRange_empty(r)
}

// split cuts the range at every `separator` byte; returns the parts, which point into
// the same text as `r` ("a,,b," gives "a", "", "b": a trailing empty part is dropped).
pub fn (r &C.ImGuiTextRange) split(separator u8) []C.ImGuiTextRange {
	// The parts are written to an ImVector that Dear ImGui allocates; a temporary
	// ImGuiTextFilter owns it (as its Filters) and frees it in its destructor.
	tmp := C.ImGuiTextFilter_ImGuiTextFilter(c'')
	C.ImGuiTextRange_split(r, char(separator), &tmp.Filters)
	mut out := []C.ImGuiTextRange{cap: int(tmp.Filters.Size)}
	for i in 0 .. int(tmp.Filters.Size) {
		out << unsafe { tmp.Filters.Data[i] }
	}
	C.ImGuiTextFilter_destroy(tmp)
	return out
}

// ---- ImGuiTextBuffer

// GuiTextBuffer is a V-owned ImGuiTextBuffer, a growable NUL-terminated text buffer
// in Dear ImGui's memory (for text appended piece by piece, e.g. a log). Free it with
// free(). For text input use TextBuffer.
pub struct GuiTextBuffer {
mut:
	ptr &C.ImGuiTextBuffer
}

// GuiTextBuffer.new creates an empty buffer.
pub fn GuiTextBuffer.new() GuiTextBuffer {
	return GuiTextBuffer{C.ImGuiTextBuffer_ImGuiTextBuffer()}
}

// raw returns the ImGuiTextBuffer, for calling cimgui directly.
pub fn (b &GuiTextBuffer) raw() &C.ImGuiTextBuffer {
	return b.ptr
}

// free frees the buffer; calling it again does nothing.
pub fn (mut b GuiTextBuffer) free() {
	if b.ptr != unsafe { nil } {
		C.ImGuiTextBuffer_destroy(b.ptr)
		b.ptr = unsafe { nil }
	}
}

// begin returns a pointer to the first byte of the text (an empty C string when the
// buffer is empty). It is valid until the buffer changes.
pub fn (b &GuiTextBuffer) begin() &char {
	return C.ImGuiTextBuffer_begin(b.ptr)
}

// end returns a pointer one past the last byte of the text (to its NUL).
pub fn (b &GuiTextBuffer) end() &char {
	return C.ImGuiTextBuffer_end(b.ptr)
}

// size is the text length in bytes, without the NUL.
pub fn (b &GuiTextBuffer) size() int {
	return int(C.ImGuiTextBuffer_size(b.ptr))
}

// empty reports whether the buffer has no text.
pub fn (b &GuiTextBuffer) empty() bool {
	return C.ImGuiTextBuffer_empty(b.ptr)
}

// clear empties the buffer and frees its memory.
pub fn (mut b GuiTextBuffer) clear() {
	C.ImGuiTextBuffer_clear(b.ptr)
}

// resize sets the text length to `size` bytes (cutting the text, or growing it with
// zero bytes). `size` must be in 0..max_i32 - 1; it panics otherwise (Dear ImGui would
// write before the buffer).
pub fn (mut b GuiTextBuffer) resize(size int) {
	if size < 0 || size >= max_i32 {
		panic('imgui.GuiTextBuffer.resize: bad size ${size}')
	}
	C.ImGuiTextBuffer_resize(b.ptr, i32(size))
}

// reserve makes room for `capacity` bytes (with the NUL) without changing the text.
// `capacity` must be in 0..max_i32; it panics otherwise.
pub fn (mut b GuiTextBuffer) reserve(capacity int) {
	if capacity < 0 || capacity > max_i32 {
		panic('imgui.GuiTextBuffer.reserve: bad capacity ${capacity}')
	}
	C.ImGuiTextBuffer_reserve(b.ptr, i32(capacity))
}

// c_str returns the text as a NUL-terminated C string, valid until the buffer
// changes.
pub fn (b &GuiTextBuffer) c_str() &char {
	return C.ImGuiTextBuffer_c_str(b.ptr)
}

// append adds `s` to the end of the text (as is: it is not a format string).
pub fn (mut b GuiTextBuffer) append(s string) {
	C.ImGuiTextBuffer_append(b.ptr, cstr(s), cend(s))
}

// str returns a copy of the text (ImGuiTextBuffer::begin and size).
pub fn (b &GuiTextBuffer) str() string {
	n := int(C.ImGuiTextBuffer_size(b.ptr))
	if n == 0 {
		return ''
	}
	return unsafe { C.ImGuiTextBuffer_begin(b.ptr).vstring_with_len(n) }.clone()
}

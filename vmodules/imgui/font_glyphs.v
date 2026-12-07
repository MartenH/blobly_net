module imgui

// Glyph ranges and ImFontGlyphRangesBuilder.
//
// A glyph range list is pairs of inclusive [first, last] code points: [0x20, 0x7E,
// 0xA0, 0xFF] is printable ASCII and Latin-1. In V it is a []u16 without Dear ImGui's
// terminating 0 (the wrappers add it), so a 0 in it is code point U+0000, not the end;
// an incomplete last pair is ignored. U+0000 is never drawn and no font has a glyph for
// it: the font configuration drops it from its lists (a 0 would end them in C). Since
// Dear ImGui 1.92 glyphs are loaded on demand, so ranges only matter for renderers
// without dynamic textures (BackendFlags.renderer_has_textures), and for building lists
// of characters.
//
// ImWchar is 16 bits in this build: code points above U+FFFF cannot be stored in a
// range, and Dear ImGui's text functions show them as U+FFFD.

// unicode_codepoint_max is the largest code point Dear ImGui handles in this build
// (IM_UNICODE_CODEPOINT_MAX, ImWchar is 16 bits).
pub const unicode_codepoint_max = rune(0xFFFF)

// wchar converts a code point to ImWchar; none when it does not fit (above
// unicode_codepoint_max).
@[inline]
fn wchar(c rune) ?u16 {
	if c > unicode_codepoint_max {
		return none
	}
	return u16(c)
}

// wchar_or_replacement converts a code point to ImWchar, mapping the code points that do
// not fit to U+FFFD, as Dear ImGui's UTF-8 decoder does.
@[inline]
fn wchar_or_replacement(c rune) u16 {
	return wchar(c) or { u16(0xFFFD) }
}

// ranges_with_terminator returns the complete pairs of `ranges`, followed by the
// terminating 0 Dear ImGui expects. U+0000 cannot be in a 0-terminated list: a pair that
// starts at 0 starts at 1 instead (and is dropped when it is [0, 0]).
fn ranges_with_terminator(ranges []u16) []u16 {
	mut out := []u16{cap: ranges.len + 1}
	for i := 0; i + 1 < ranges.len; i += 2 {
		first := if ranges[i] == 0 { u16(1) } else { ranges[i] }
		last := ranges[i + 1]
		if ranges[i] == 0 && last == 0 {
			continue
		}
		out << first
		out << last
	}
	out << 0
	return out
}

// has_range_at_zero reports whether a complete pair of `ranges` starts at U+0000.
fn has_range_at_zero(ranges []u16) bool {
	for i := 0; i + 1 < ranges.len; i += 2 {
		if ranges[i] == 0 {
			return true
		}
	}
	return false
}

// ranges_from_c copies a 0-terminated ImWchar range list (without the 0).
fn ranges_from_c(p &u16) []u16 {
	mut out := []u16{}
	if p == unsafe { nil } {
		return out
	}
	mut i := 0
	for {
		v := unsafe { p[i] }
		if v == 0 {
			break
		}
		out << v
		i++
	}
	return out
}

// FontGlyphRangesBuilder (ImFontGlyphRangesBuilder) collects characters, from text or
// ranges, and turns them into a glyph range list. It is a set of the 65536 code points
// of ImWchar (8 KB). Create it with FontGlyphRangesBuilder.new() and release it with
// free().
pub struct FontGlyphRangesBuilder {
mut:
	ptr &C.ImFontGlyphRangesBuilder = unsafe { nil }
}

// FontGlyphRangesBuilder.new creates an empty builder (ImFontGlyphRangesBuilder's
// constructor).
pub fn FontGlyphRangesBuilder.new() FontGlyphRangesBuilder {
	return FontGlyphRangesBuilder{
		ptr: C.ImFontGlyphRangesBuilder_ImFontGlyphRangesBuilder()
	}
}

// raw returns the ImFontGlyphRangesBuilder, for raw calls (nil after free()).
pub fn (b &FontGlyphRangesBuilder) raw() &C.ImFontGlyphRangesBuilder {
	return b.ptr
}

// free destroys the builder; it is safe to call twice.
pub fn (mut b FontGlyphRangesBuilder) free() {
	if b.ptr != unsafe { nil } {
		C.ImFontGlyphRangesBuilder_destroy(b.ptr)
		b.ptr = unsafe { nil }
	}
}

// clear removes every character.
pub fn (mut b FontGlyphRangesBuilder) clear() {
	C.ImFontGlyphRangesBuilder_Clear(b.ptr)
}

// bit reports whether code point `n` is in the set (ImFontGlyphRangesBuilder::GetBit);
// false for `n` outside 0..unicode_codepoint_max.
pub fn (b &FontGlyphRangesBuilder) bit(n int) bool {
	if n < 0 || n > int(unicode_codepoint_max) {
		return false
	}
	return C.ImFontGlyphRangesBuilder_GetBit(b.ptr, uint(n))
}

// set_bit adds code point `n` to the set; `n` outside 0..unicode_codepoint_max is
// ignored.
pub fn (mut b FontGlyphRangesBuilder) set_bit(n int) {
	if n < 0 || n > int(unicode_codepoint_max) {
		return
	}
	C.ImFontGlyphRangesBuilder_SetBit(b.ptr, uint(n))
}

// add_char adds character `c`; characters above unicode_codepoint_max are ignored.
pub fn (mut b FontGlyphRangesBuilder) add_char(c rune) {
	if w := wchar(c) {
		C.ImFontGlyphRangesBuilder_AddChar(b.ptr, w)
	}
}

// add_text adds every character of the UTF-8 text `text` (characters above
// unicode_codepoint_max as U+FFFD).
pub fn (mut b FontGlyphRangesBuilder) add_text(text string) {
	C.ImFontGlyphRangesBuilder_AddText(b.ptr, cstr(text), cend(text))
}

// add_ranges adds every character of the glyph range list `ranges` (pairs of inclusive
// [first, last] code points, e.g. FontAtlas glyph_ranges_default() or build_ranges();
// an incomplete last pair is ignored).
pub fn (mut b FontGlyphRangesBuilder) add_ranges(ranges []u16) {
	if has_range_at_zero(ranges) {
		// a 0 ends the list in C: add U+0000 here, the rest of the pair from 1
		C.ImFontGlyphRangesBuilder_SetBit(b.ptr, 0)
	}
	r := ranges_with_terminator(ranges)
	C.ImFontGlyphRangesBuilder_AddRanges(b.ptr, r.data)
}

// build_ranges returns the set as a glyph range list: pairs of inclusive [first, last]
// code points, in ascending order, without a terminating 0. When U+0000 is in the set
// (add_text() adds it for a 0 byte), the list starts with 0.
pub fn (b &FontGlyphRangesBuilder) build_ranges() []u16 {
	mut v := C.ImVector_ImWchar{
		Data: unsafe { nil }
	}
	C.ImVector_ImWchar_Init(&v)
	C.ImFontGlyphRangesBuilder_BuildRanges(b.ptr, &v)
	// every value but the terminating 0: a pair may start at U+0000
	mut out := []u16{len: int(v.Size) - 1}
	if out.len > 0 {
		unsafe { vmemcpy(out.data, v.Data, out.len * 2) }
	}
	C.ImVector_ImWchar_UnInit(&v)
	return out
}

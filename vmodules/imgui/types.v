module imgui

// Vec2 is a 2D vector (a position or a size), laid out like ImVec2.
pub struct Vec2 {
pub mut:
	x f32
	y f32
}

// Vec4 is a 4D vector, mostly an RGBA colour with components in 0..1, laid out like ImVec4.
pub struct Vec4 {
pub mut:
	x f32
	y f32
	z f32
	w f32
}

// vec2 returns Vec2{x, y}.
pub fn vec2(x f32, y f32) Vec2 {
	return Vec2{x, y}
}

// vec4 returns Vec4{x, y, z, w}.
pub fn vec4(x f32, y f32, z f32, w f32) Vec4 {
	return Vec4{x, y, z, w}
}

// rgba returns a colour from 0..255 components.
pub fn rgba(r u8, g u8, b u8, a u8) Vec4 {
	return Vec4{f32(r) / 255, f32(g) / 255, f32(b) / 255, f32(a) / 255}
}

// hex returns a colour from 0xRRGGBB (opaque) or, when `alpha` is set, 0xRRGGBBAA.
pub fn hex(v u32, alpha bool) Vec4 {
	if alpha {
		return rgba(u8(v >> 24), u8(v >> 16), u8(v >> 8), u8(v))
	}
	return rgba(u8(v >> 16), u8(v >> 8), u8(v), 255)
}

// c converts to cimgui's ImVec2.
pub fn (v Vec2) c() C.ImVec2_c {
	return C.ImVec2_c{
		x: v.x
		y: v.y
	}
}

// c converts to cimgui's ImVec4.
pub fn (v Vec4) c() C.ImVec4_c {
	return C.ImVec4_c{
		x: v.x
		y: v.y
		z: v.z
		w: v.w
	}
}

// from_c converts an ImVec2.
pub fn Vec2.from_c(v C.ImVec2_c) Vec2 {
	return Vec2{v.x, v.y}
}

// from_c converts an ImVec4.
pub fn Vec4.from_c(v C.ImVec4_c) Vec4 {
	return Vec4{v.x, v.y, v.z, v.w}
}

pub fn (a Vec2) + (b Vec2) Vec2 {
	return Vec2{a.x + b.x, a.y + b.y}
}

pub fn (a Vec2) - (b Vec2) Vec2 {
	return Vec2{a.x - b.x, a.y - b.y}
}

// u32 packs the colour as Dear ImGui's ImU32 (IM_COL32: 0xAABBGGRR).
pub fn (v Vec4) u32() u32 {
	return C.igColorConvertFloat4ToU32(v.c())
}

// with_alpha returns the colour with alpha `a`.
pub fn (v Vec4) with_alpha(a f32) Vec4 {
	return Vec4{v.x, v.y, v.z, a}
}

// cstr returns the C view of a V string. V strings are NUL-terminated (literals,
// concatenations and slices are all copies with a trailing 0), so this is free; it is
// used for labels and ids, which Dear ImGui only reads during the call.
@[inline]
fn cstr(s string) &char {
	return &char(s.str)
}

// cend returns a pointer one past the last byte of `s`, for Dear ImGui's (begin, end)
// string pairs. Text drawn that way never needs a NUL and is never parsed as a format.
@[inline]
fn cend(s string) &char {
	return unsafe { &char(s.str + s.len) }
}

// opt_cstr is nil for '' (Dear ImGui's "no string").
@[inline]
fn opt_cstr(s string) &char {
	if s.len == 0 {
		return unsafe { nil }
	}
	return &char(s.str)
}

// vstring copies a C string into a V string ('' for nil).
fn vstring(p &char) string {
	if p == unsafe { nil } {
		return ''
	}
	return unsafe { cstring_to_vstring(p) }
}

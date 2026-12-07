module imgui

// Sliders: click or drag in the frame to set a value between `min` and `max`
// (Ctrl+click to type one). Dear ImGui asserts that int, i64, f32 and f64 bounds are
// within half of the type's range.
//
// `format` is a printf format applied to the one number shown, e.g. '%.2f' or
// '%d items'; never pass untrusted input as a format.

// ---- float

// SliderFloatCfg holds the options of slider_float() and slider_float2/3/4().
@[params]
pub struct SliderFloatCfg {
pub:
	format string = '%.3f'
	flags  SliderFlags
}

// slider_float2 edits two floats in [`min`, `max`]; returns true when a value changed.
pub fn slider_float2(label string, v &[2]f32, min f32, max f32, cfg SliderFloatCfg) bool {
	return C.igSliderFloat2(cstr(label), unsafe { &f32(v) }, min, max, cstr(cfg.format),
		cfg.flags)
}

// slider_float3 edits three floats in [`min`, `max`]; returns true when a value changed.
pub fn slider_float3(label string, v &[3]f32, min f32, max f32, cfg SliderFloatCfg) bool {
	return C.igSliderFloat3(cstr(label), unsafe { &f32(v) }, min, max, cstr(cfg.format),
		cfg.flags)
}

// slider_float4 edits four floats in [`min`, `max`]; returns true when a value changed.
pub fn slider_float4(label string, v &[4]f32, min f32, max f32, cfg SliderFloatCfg) bool {
	return C.igSliderFloat4(cstr(label), unsafe { &f32(v) }, min, max, cstr(cfg.format),
		cfg.flags)
}

// SliderAngleCfg holds the options of slider_angle().
@[params]
pub struct SliderAngleCfg {
pub:
	degrees_min f32    = -360
	degrees_max f32    = 360
	format      string = '%.0f deg' // applied to the angle in degrees
	flags       SliderFlags
}

// slider_angle edits the angle `v_rad`, in radians, with a slider in degrees; returns
// true when it changed.
pub fn slider_angle(label string, v_rad &f32, cfg SliderAngleCfg) bool {
	return C.igSliderAngle(cstr(label), v_rad, cfg.degrees_min, cfg.degrees_max, cstr(cfg.format),
		cfg.flags)
}

// ---- int

// SliderIntCfg holds the options of slider_int() and slider_int2/3/4().
@[params]
pub struct SliderIntCfg {
pub:
	format string = '%d'
	flags  SliderFlags
}

// slider_int2 edits two ints in [`min`, `max`]; returns true when a value changed.
pub fn slider_int2(label string, v &[2]int, min int, max int, cfg SliderIntCfg) bool {
	p := unsafe { &int(v) }
	mut x := ints_in(p, 2)
	changed := C.igSliderInt2(cstr(label), &x[0], i32(min), i32(max), cstr(cfg.format),
		cfg.flags)
	ints_out(x, p, 2)
	return changed
}

// slider_int3 edits three ints in [`min`, `max`]; returns true when a value changed.
pub fn slider_int3(label string, v &[3]int, min int, max int, cfg SliderIntCfg) bool {
	p := unsafe { &int(v) }
	mut x := ints_in(p, 3)
	changed := C.igSliderInt3(cstr(label), &x[0], i32(min), i32(max), cstr(cfg.format),
		cfg.flags)
	ints_out(x, p, 3)
	return changed
}

// slider_int4 edits four ints in [`min`, `max`]; returns true when a value changed.
pub fn slider_int4(label string, v &[4]int, min int, max int, cfg SliderIntCfg) bool {
	p := unsafe { &int(v) }
	mut x := ints_in(p, 4)
	changed := C.igSliderInt4(cstr(label), &x[0], i32(min), i32(max), cstr(cfg.format),
		cfg.flags)
	ints_out(x, p, 4)
	return changed
}

// ---- any number type

// SliderScalarCfg holds the options of slider_scalar(), slider_scalar_n() and
// v_slider_scalar().
@[params]
pub struct SliderScalarCfg {
pub:
	format string // '': the default of the type ('%d', '%u', '%.3f', ...)
	flags  SliderFlags
}

// slider_scalar edits a number of any type T (see data_type_of) in [`min`, `max`];
// returns true when it changed.
pub fn slider_scalar[T](label string, v &T, min T, max T, cfg SliderScalarCfg) bool {
	lo := min
	hi := max
	return C.igSliderScalar(cstr(label), data_type_of[T](), voidptr(v), voidptr(&lo),
		voidptr(&hi), opt_cstr(cfg.format), cfg.flags)
}

// slider_scalar_n edits the numbers of `v` (one slider each, on one line) in [`min`,
// `max`]; returns true when a value changed. An empty `v` draws nothing.
pub fn slider_scalar_n[T](label string, mut v []T, min T, max T, cfg SliderScalarCfg) bool {
	if v.len == 0 {
		return false
	}
	lo := min
	hi := max
	return C.igSliderScalarN(cstr(label), data_type_of[T](), voidptr(v.data), i32(v.len),
		voidptr(&lo), voidptr(&hi), opt_cstr(cfg.format), cfg.flags)
}

// ---- vertical

// VSliderFloatCfg holds the options of v_slider_float().
@[params]
pub struct VSliderFloatCfg {
pub:
	format string = '%.3f'
	flags  SliderFlags
}

// v_slider_float is a vertical slider of `size` pixels for a float in [`min`, `max`]
// (the top is `max`); returns true when it changed.
pub fn v_slider_float(label string, size Vec2, v &f32, min f32, max f32, cfg VSliderFloatCfg) bool {
	return C.igVSliderFloat(cstr(label), size.c(), v, min, max, cstr(cfg.format), cfg.flags)
}

// VSliderIntCfg holds the options of v_slider_int().
@[params]
pub struct VSliderIntCfg {
pub:
	format string = '%d'
	flags  SliderFlags
}

// v_slider_int is a vertical slider of `size` pixels for an int in [`min`, `max`] (the
// top is `max`); returns true when it changed.
pub fn v_slider_int(label string, size Vec2, v &int, min int, max int, cfg VSliderIntCfg) bool {
	mut x := ints_in(v, 1)
	changed := C.igVSliderInt(cstr(label), size.c(), &x[0], i32(min), i32(max), cstr(cfg.format),
		cfg.flags)
	ints_out(x, v, 1)
	return changed
}

// v_slider_scalar is a vertical slider of `size` pixels for a number of any type T (see
// data_type_of) in [`min`, `max`]; returns true when it changed.
pub fn v_slider_scalar[T](label string, size Vec2, v &T, min T, max T, cfg SliderScalarCfg) bool {
	lo := min
	hi := max
	return C.igVSliderScalar(cstr(label), size.c(), data_type_of[T](), voidptr(v), voidptr(&lo),
		voidptr(&hi), opt_cstr(cfg.format), cfg.flags)
}

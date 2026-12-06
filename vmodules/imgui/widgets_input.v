module imgui

// Number fields: type a value (Enter or leaving the field applies it). With a step,
// "-" and "+" buttons next to the field add or subtract it (Ctrl: the fast step).
//
// `format` is a printf format applied to the one number shown, e.g. '%.2f'; never pass
// untrusted input as a format. Of InputTextFlags, mostly .chars_*, .read_only,
// .parse_empty_ref_val and .display_empty_ref_val apply to number fields.

// ---- float

// InputFloatNCfg holds the options of input_float2(), input_float3() and input_float4().
@[params]
pub struct InputFloatNCfg {
pub:
	format string = '%.3f'
	flags  InputTextFlags
}

// input_float2 edits two floats in text fields; returns true when a value changed.
pub fn input_float2(label string, v &[2]f32, cfg InputFloatNCfg) bool {
	return C.igInputFloat2(cstr(label), unsafe { &f32(v) }, cstr(cfg.format), cfg.flags)
}

// input_float3 edits three floats in text fields; returns true when a value changed.
pub fn input_float3(label string, v &[3]f32, cfg InputFloatNCfg) bool {
	return C.igInputFloat3(cstr(label), unsafe { &f32(v) }, cstr(cfg.format), cfg.flags)
}

// input_float4 edits four floats in text fields; returns true when a value changed.
pub fn input_float4(label string, v &[4]f32, cfg InputFloatNCfg) bool {
	return C.igInputFloat4(cstr(label), unsafe { &f32(v) }, cstr(cfg.format), cfg.flags)
}

// ---- int

// InputIntNCfg holds the options of input_int2(), input_int3() and input_int4().
@[params]
pub struct InputIntNCfg {
pub:
	flags InputTextFlags
}

// input_int2 edits two ints in text fields; returns true when a value changed.
pub fn input_int2(label string, v &[2]int, cfg InputIntNCfg) bool {
	p := unsafe { &int(v) }
	mut x := ints_in(p, 2)
	changed := C.igInputInt2(cstr(label), &x[0], cfg.flags)
	ints_out(x, p, 2)
	return changed
}

// input_int3 edits three ints in text fields; returns true when a value changed.
pub fn input_int3(label string, v &[3]int, cfg InputIntNCfg) bool {
	p := unsafe { &int(v) }
	mut x := ints_in(p, 3)
	changed := C.igInputInt3(cstr(label), &x[0], cfg.flags)
	ints_out(x, p, 3)
	return changed
}

// input_int4 edits four ints in text fields; returns true when a value changed.
pub fn input_int4(label string, v &[4]int, cfg InputIntNCfg) bool {
	p := unsafe { &int(v) }
	mut x := ints_in(p, 4)
	changed := C.igInputInt4(cstr(label), &x[0], cfg.flags)
	ints_out(x, p, 4)
	return changed
}

// ---- double

// InputDoubleCfg holds the options of input_double().
@[params]
pub struct InputDoubleCfg {
pub:
	step      f64 // > 0: show -/+ buttons that add this
	step_fast f64 // the step with Ctrl held
	format    string = '%.6f'
	flags     InputTextFlags
}

// input_double edits an f64 in a text field; returns true when it changed.
pub fn input_double(label string, v &f64, cfg InputDoubleCfg) bool {
	return C.igInputDouble(cstr(label), v, cfg.step, cfg.step_fast, cstr(cfg.format),
		cfg.flags)
}

// ---- any number type

// InputScalarCfg holds the options of input_scalar() and input_scalar_n().
@[params]
pub struct InputScalarCfg[T] {
pub:
	step      ?T     // some value: show -/+ buttons that add it
	step_fast ?T     // the step with Ctrl held (none: `step`)
	format    string // '': the default of the type ('%d', '%u', '%.3f', ...)
	flags     InputTextFlags
}

// input_scalar edits a number of any type T (see data_type_of) in a text field;
// returns true when it changed.
pub fn input_scalar[T](label string, v &T, cfg InputScalarCfg[T]) bool {
	mut step := T(0)
	mut step_fast := T(0)
	return C.igInputScalar(cstr(label), data_type_of[T](), voidptr(v), opt_ptr(cfg.step, mut
		step), opt_ptr(cfg.step_fast, mut step_fast), opt_cstr(cfg.format), cfg.flags)
}

// input_scalar_n edits the numbers of `v` in text fields on one line; returns true when
// a value changed. An empty `v` draws nothing.
pub fn input_scalar_n[T](label string, mut v []T, cfg InputScalarCfg[T]) bool {
	if v.len == 0 {
		return false
	}
	mut step := T(0)
	mut step_fast := T(0)
	return C.igInputScalarN(cstr(label), data_type_of[T](), voidptr(v.data), i32(v.len),
		opt_ptr(cfg.step, mut step), opt_ptr(cfg.step_fast, mut step_fast), opt_cstr(cfg.format),
		cfg.flags)
}

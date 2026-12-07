module imgui

// Drag widgets: click and drag horizontally to change a value, Ctrl+click or
// double-click to type one. `speed` is the change per pixel of mouse movement (Shift
// drags faster, Alt slower). When `min` >= `max` the value has no bound.
//
// `format` (and `format_max`) is a printf format applied to the one number shown,
// e.g. '%.2f' or '%d items'; never pass untrusted input as a format. It may have a
// prefix and suffix around the conversion.

// ---- float

// DragFloatCfg holds the options of drag_float() and drag_float2/3/4().
@[params]
pub struct DragFloatCfg {
pub:
	speed  f32 = 1 // change per pixel of mouse movement
	min    f32
	max    f32
	format string = '%.3f'
	flags  SliderFlags
}

// drag_float2 edits two floats by dragging; returns true when a value changed.
pub fn drag_float2(label string, v &[2]f32, cfg DragFloatCfg) bool {
	return C.igDragFloat2(cstr(label), unsafe { &f32(v) }, cfg.speed, cfg.min, cfg.max,
		cstr(cfg.format), cfg.flags)
}

// drag_float3 edits three floats by dragging; returns true when a value changed.
pub fn drag_float3(label string, v &[3]f32, cfg DragFloatCfg) bool {
	return C.igDragFloat3(cstr(label), unsafe { &f32(v) }, cfg.speed, cfg.min, cfg.max,
		cstr(cfg.format), cfg.flags)
}

// drag_float4 edits four floats by dragging; returns true when a value changed.
pub fn drag_float4(label string, v &[4]f32, cfg DragFloatCfg) bool {
	return C.igDragFloat4(cstr(label), unsafe { &f32(v) }, cfg.speed, cfg.min, cfg.max,
		cstr(cfg.format), cfg.flags)
}

// DragFloatRange2Cfg holds the options of drag_float_range2().
@[params]
pub struct DragFloatRange2Cfg {
pub:
	speed      f32 = 1 // change per pixel of mouse movement
	min        f32
	max        f32
	format     string = '%.3f'
	format_max string // format of the upper value ('': `format`)
	flags      SliderFlags
}

// drag_float_range2 edits a range [`current_min`, `current_max`] with two drag boxes;
// the lower value cannot pass the upper one. Returns true when a value changed.
pub fn drag_float_range2(label string, current_min &f32, current_max &f32, cfg DragFloatRange2Cfg) bool {
	return C.igDragFloatRange2(cstr(label), current_min, current_max, cfg.speed, cfg.min,
		cfg.max, cstr(cfg.format), opt_cstr(cfg.format_max), cfg.flags)
}

// ---- int

// DragIntCfg holds the options of drag_int(), drag_int2(), drag_int3() and drag_int4().
@[params]
pub struct DragIntCfg {
pub:
	speed  f32 = 1 // change per pixel of mouse movement
	min    int
	max    int
	format string = '%d'
	flags  SliderFlags
}

// drag_int edits an int by dragging; returns true when it changed. The value is a C
// int (32 bits) while it is edited.
pub fn drag_int(label string, v &int, cfg DragIntCfg) bool {
	mut x := ints_in(v, 1)
	changed := C.igDragInt(cstr(label), &x[0], cfg.speed, i32(cfg.min), i32(cfg.max),
		cstr(cfg.format), cfg.flags)
	ints_out(x, v, 1)
	return changed
}

// drag_int2 edits two ints by dragging; returns true when a value changed.
pub fn drag_int2(label string, v &[2]int, cfg DragIntCfg) bool {
	p := unsafe { &int(v) }
	mut x := ints_in(p, 2)
	changed := C.igDragInt2(cstr(label), &x[0], cfg.speed, i32(cfg.min), i32(cfg.max),
		cstr(cfg.format), cfg.flags)
	ints_out(x, p, 2)
	return changed
}

// drag_int3 edits three ints by dragging; returns true when a value changed.
pub fn drag_int3(label string, v &[3]int, cfg DragIntCfg) bool {
	p := unsafe { &int(v) }
	mut x := ints_in(p, 3)
	changed := C.igDragInt3(cstr(label), &x[0], cfg.speed, i32(cfg.min), i32(cfg.max),
		cstr(cfg.format), cfg.flags)
	ints_out(x, p, 3)
	return changed
}

// drag_int4 edits four ints by dragging; returns true when a value changed.
pub fn drag_int4(label string, v &[4]int, cfg DragIntCfg) bool {
	p := unsafe { &int(v) }
	mut x := ints_in(p, 4)
	changed := C.igDragInt4(cstr(label), &x[0], cfg.speed, i32(cfg.min), i32(cfg.max),
		cstr(cfg.format), cfg.flags)
	ints_out(x, p, 4)
	return changed
}

// DragIntRange2Cfg holds the options of drag_int_range2().
@[params]
pub struct DragIntRange2Cfg {
pub:
	speed      f32 = 1 // change per pixel of mouse movement
	min        int
	max        int
	format     string = '%d'
	format_max string // format of the upper value ('': `format`)
	flags      SliderFlags
}

// drag_int_range2 edits a range [`current_min`, `current_max`] with two drag boxes;
// the lower value cannot pass the upper one. Returns true when a value changed.
pub fn drag_int_range2(label string, current_min &int, current_max &int, cfg DragIntRange2Cfg) bool {
	mut lo := ints_in(current_min, 1)
	mut hi := ints_in(current_max, 1)
	changed := C.igDragIntRange2(cstr(label), &lo[0], &hi[0], cfg.speed, i32(cfg.min),
		i32(cfg.max), cstr(cfg.format), opt_cstr(cfg.format_max), cfg.flags)
	ints_out(lo, current_min, 1)
	ints_out(hi, current_max, 1)
	return changed
}

// ---- any number type

// DragScalarCfg holds the options of drag_scalar() and drag_scalar_n().
@[params]
pub struct DragScalarCfg[T] {
pub:
	speed  f32 = 1 // change per pixel of mouse movement
	min    ?T     // none: the smallest value of T
	max    ?T     // none: the largest value of T
	format string // '': the default of the type ('%d', '%u', '%.3f', ...)
	flags  SliderFlags
}

// drag_scalar edits a number of any type T (see data_type_of) by dragging; returns
// true when it changed. Without bounds the value stays within the range of T.
pub fn drag_scalar[T](label string, v &T, cfg DragScalarCfg[T]) bool {
	mut lo := T(0)
	mut hi := T(0)
	return C.igDragScalar(cstr(label), data_type_of[T](), voidptr(v), cfg.speed, opt_ptr(cfg.min, mut
		lo), opt_ptr(cfg.max, mut hi), opt_cstr(cfg.format), cfg.flags)
}

// drag_scalar_n edits the numbers of `v` (one drag box each, on one line) by dragging;
// returns true when a value changed. An empty `v` draws nothing.
pub fn drag_scalar_n[T](label string, mut v []T, cfg DragScalarCfg[T]) bool {
	if v.len == 0 {
		return false
	}
	mut lo := T(0)
	mut hi := T(0)
	return C.igDragScalarN(cstr(label), data_type_of[T](), voidptr(v.data), i32(v.len),
		cfg.speed, opt_ptr(cfg.min, mut lo), opt_ptr(cfg.max, mut hi), opt_cstr(cfg.format),
		cfg.flags)
}

module plot

import math

// The plot items whose C++ functions are templates. Each V function is generic over
// the element type T of its slices and calls the instance of that type:
// f32, f64, i8, u8, i16, u16, i32, u32, i64, u64, and int (64-bit in V, plotted as
// i64). The number of points is the length of the shortest slice; Spec.offset and
// Spec.stride (bytes) select the values, and never read past the end of a slice.
// Labels are ids as in Dear ImGui (`label##id`); every option struct embeds Spec.

// value_range is the min..max of the first `n` values of `a`, `stride` bytes apart
// (-1: the element size).
fn value_range[T](a []T, n int, stride int) Range {
	if n <= 0 {
		return Range{}
	}
	step := if stride == -1 { int(sizeof(T)) } else { stride }
	mut r := Range{math.inf(1), math.inf(-1)}
	for i in 0 .. n {
		v := f64(unsafe { *(&T(&u8(a.data) + i * step)) })
		if v < r.min {
			r.min = v
		}
		if v > r.max {
			r.max = v
		}
	}
	return r
}

// imin is the smaller of a and b.
fn imin(a int, b int) int {
	return if a < b { a } else { b }
}

// gather copies the `n` values that ImPlot reads from `a` with `offset` and `stride`
// (bytes; -1: the element size) into a contiguous array, in the order it reads them.
fn gather[T](a []T, n int, offset int, stride int) []T {
	if n <= 0 {
		return []T{}
	}
	step := if stride == -1 { int(sizeof(T)) } else { stride }
	first := (offset % n + n) % n
	mut out := []T{len: n}
	for i in 0 .. n {
		out[i] = unsafe { *(&T(&u8(a.data) + ((first + i) % n) * step)) }
	}
	return out
}

// plot_line draws `values` as a line, at x = xstart + index * xscale.
pub fn plot_line[T](label_id string, values []T, cfg PlotLineCfg) {
	n := item_count(values.len, int(sizeof(T)), cfg.stride)
	$if T is f32 {
		C.ImPlot_PlotLine_FloatPtrInt(cstr(label_id), &f32(values.data), i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is f64 {
		C.ImPlot_PlotLine_doublePtrInt(cstr(label_id), &f64(values.data), i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i8 {
		C.ImPlot_PlotLine_S8PtrInt(cstr(label_id), &i8(values.data), i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u8 {
		C.ImPlot_PlotLine_U8PtrInt(cstr(label_id), &u8(values.data), i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i16 {
		C.ImPlot_PlotLine_S16PtrInt(cstr(label_id), &i16(values.data), i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u16 {
		C.ImPlot_PlotLine_U16PtrInt(cstr(label_id), &u16(values.data), i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i32 {
		C.ImPlot_PlotLine_S32PtrInt(cstr(label_id), &i32(values.data), i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u32 {
		C.ImPlot_PlotLine_U32PtrInt(cstr(label_id), &u32(values.data), i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i64 {
		C.ImPlot_PlotLine_S64PtrInt(cstr(label_id), values.data, i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u64 {
		C.ImPlot_PlotLine_U64PtrInt(cstr(label_id), values.data, i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is int {
		C.ImPlot_PlotLine_S64PtrInt(cstr(label_id), values.data, i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else {
		$compile_error('imgui.plot: plot_line takes []f32, []f64, []i8, []u8, []i16, []u16, []i32, []u32, []i64, []u64 or []int')
	}
}

// plot_line_xy draws a line through the points (xs[i], ys[i]).
pub fn plot_line_xy[T](label_id string, xs []T, ys []T, cfg PlotLineXyCfg) {
	n := item_count(imin(xs.len, ys.len), int(sizeof(T)), cfg.stride)
	$if T is f32 {
		C.ImPlot_PlotLine_FloatPtrFloatPtr(cstr(label_id), &f32(xs.data), &f32(ys.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is f64 {
		C.ImPlot_PlotLine_doublePtrdoublePtr(cstr(label_id), &f64(xs.data), &f64(ys.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i8 {
		C.ImPlot_PlotLine_S8PtrS8Ptr(cstr(label_id), &i8(xs.data), &i8(ys.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u8 {
		C.ImPlot_PlotLine_U8PtrU8Ptr(cstr(label_id), &u8(xs.data), &u8(ys.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i16 {
		C.ImPlot_PlotLine_S16PtrS16Ptr(cstr(label_id), &i16(xs.data), &i16(ys.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u16 {
		C.ImPlot_PlotLine_U16PtrU16Ptr(cstr(label_id), &u16(xs.data), &u16(ys.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i32 {
		C.ImPlot_PlotLine_S32PtrS32Ptr(cstr(label_id), &i32(xs.data), &i32(ys.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u32 {
		C.ImPlot_PlotLine_U32PtrU32Ptr(cstr(label_id), &u32(xs.data), &u32(ys.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i64 {
		C.ImPlot_PlotLine_S64PtrS64Ptr(cstr(label_id), xs.data, ys.data, i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u64 {
		C.ImPlot_PlotLine_U64PtrU64Ptr(cstr(label_id), xs.data, ys.data, i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is int {
		C.ImPlot_PlotLine_S64PtrS64Ptr(cstr(label_id), xs.data, ys.data, i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else {
		$compile_error('imgui.plot: plot_line_xy takes []f32, []f64, []i8, []u8, []i16, []u16, []i32, []u32, []i64, []u64 or []int')
	}
}

// plot_scatter draws a marker (default: circle) at each value, at x = xstart + index * xscale.
pub fn plot_scatter[T](label_id string, values []T, cfg PlotScatterCfg) {
	n := item_count(values.len, int(sizeof(T)), cfg.stride)
	$if T is f32 {
		C.ImPlot_PlotScatter_FloatPtrInt(cstr(label_id), &f32(values.data), i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is f64 {
		C.ImPlot_PlotScatter_doublePtrInt(cstr(label_id), &f64(values.data), i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i8 {
		C.ImPlot_PlotScatter_S8PtrInt(cstr(label_id), &i8(values.data), i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u8 {
		C.ImPlot_PlotScatter_U8PtrInt(cstr(label_id), &u8(values.data), i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i16 {
		C.ImPlot_PlotScatter_S16PtrInt(cstr(label_id), &i16(values.data), i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u16 {
		C.ImPlot_PlotScatter_U16PtrInt(cstr(label_id), &u16(values.data), i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i32 {
		C.ImPlot_PlotScatter_S32PtrInt(cstr(label_id), &i32(values.data), i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u32 {
		C.ImPlot_PlotScatter_U32PtrInt(cstr(label_id), &u32(values.data), i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i64 {
		C.ImPlot_PlotScatter_S64PtrInt(cstr(label_id), values.data, i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u64 {
		C.ImPlot_PlotScatter_U64PtrInt(cstr(label_id), values.data, i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is int {
		C.ImPlot_PlotScatter_S64PtrInt(cstr(label_id), values.data, i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else {
		$compile_error('imgui.plot: plot_scatter takes []f32, []f64, []i8, []u8, []i16, []u16, []i32, []u32, []i64, []u64 or []int')
	}
}

// plot_scatter_xy draws a marker at each point (xs[i], ys[i]).
pub fn plot_scatter_xy[T](label_id string, xs []T, ys []T, cfg PlotScatterXyCfg) {
	n := item_count(imin(xs.len, ys.len), int(sizeof(T)), cfg.stride)
	$if T is f32 {
		C.ImPlot_PlotScatter_FloatPtrFloatPtr(cstr(label_id), &f32(xs.data), &f32(ys.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is f64 {
		C.ImPlot_PlotScatter_doublePtrdoublePtr(cstr(label_id), &f64(xs.data), &f64(ys.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i8 {
		C.ImPlot_PlotScatter_S8PtrS8Ptr(cstr(label_id), &i8(xs.data), &i8(ys.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u8 {
		C.ImPlot_PlotScatter_U8PtrU8Ptr(cstr(label_id), &u8(xs.data), &u8(ys.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i16 {
		C.ImPlot_PlotScatter_S16PtrS16Ptr(cstr(label_id), &i16(xs.data), &i16(ys.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u16 {
		C.ImPlot_PlotScatter_U16PtrU16Ptr(cstr(label_id), &u16(xs.data), &u16(ys.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i32 {
		C.ImPlot_PlotScatter_S32PtrS32Ptr(cstr(label_id), &i32(xs.data), &i32(ys.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u32 {
		C.ImPlot_PlotScatter_U32PtrU32Ptr(cstr(label_id), &u32(xs.data), &u32(ys.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i64 {
		C.ImPlot_PlotScatter_S64PtrS64Ptr(cstr(label_id), xs.data, ys.data, i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u64 {
		C.ImPlot_PlotScatter_U64PtrU64Ptr(cstr(label_id), xs.data, ys.data, i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is int {
		C.ImPlot_PlotScatter_S64PtrS64Ptr(cstr(label_id), xs.data, ys.data, i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else {
		$compile_error('imgui.plot: plot_scatter_xy takes []f32, []f64, []i8, []u8, []i16, []u16, []i32, []u32, []i64, []u64 or []int')
	}
}

// plot_bubbles draws a bubble of radius szs[i] (plot units) at each value, at x = xstart + index * xscale.
pub fn plot_bubbles[T](label_id string, values []T, szs []T, cfg PlotBubblesCfg) {
	n := item_count(imin(values.len, szs.len), int(sizeof(T)), cfg.stride)
	$if T is f32 {
		C.ImPlot_PlotBubbles_FloatPtrFloatPtrInt(cstr(label_id), &f32(values.data), &f32(szs.data), i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is f64 {
		C.ImPlot_PlotBubbles_doublePtrdoublePtrInt(cstr(label_id), &f64(values.data), &f64(szs.data), i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i8 {
		C.ImPlot_PlotBubbles_S8PtrS8PtrInt(cstr(label_id), &i8(values.data), &i8(szs.data), i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u8 {
		C.ImPlot_PlotBubbles_U8PtrU8PtrInt(cstr(label_id), &u8(values.data), &u8(szs.data), i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i16 {
		C.ImPlot_PlotBubbles_S16PtrS16PtrInt(cstr(label_id), &i16(values.data), &i16(szs.data), i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u16 {
		C.ImPlot_PlotBubbles_U16PtrU16PtrInt(cstr(label_id), &u16(values.data), &u16(szs.data), i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i32 {
		C.ImPlot_PlotBubbles_S32PtrS32PtrInt(cstr(label_id), &i32(values.data), &i32(szs.data), i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u32 {
		C.ImPlot_PlotBubbles_U32PtrU32PtrInt(cstr(label_id), &u32(values.data), &u32(szs.data), i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i64 {
		C.ImPlot_PlotBubbles_S64PtrS64PtrInt(cstr(label_id), values.data, szs.data, i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u64 {
		C.ImPlot_PlotBubbles_U64PtrU64PtrInt(cstr(label_id), values.data, szs.data, i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is int {
		C.ImPlot_PlotBubbles_S64PtrS64PtrInt(cstr(label_id), values.data, szs.data, i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else {
		$compile_error('imgui.plot: plot_bubbles takes []f32, []f64, []i8, []u8, []i16, []u16, []i32, []u32, []i64, []u64 or []int')
	}
}

// plot_bubbles_xy draws a bubble of radius szs[i] (plot units) at each point (xs[i], ys[i]).
pub fn plot_bubbles_xy[T](label_id string, xs []T, ys []T, szs []T, cfg PlotBubblesXyCfg) {
	n := item_count(imin(imin(xs.len, ys.len), szs.len), int(sizeof(T)), cfg.stride)
	$if T is f32 {
		C.ImPlot_PlotBubbles_FloatPtrFloatPtrFloatPtr(cstr(label_id), &f32(xs.data), &f32(ys.data), &f32(szs.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is f64 {
		C.ImPlot_PlotBubbles_doublePtrdoublePtrdoublePtr(cstr(label_id), &f64(xs.data), &f64(ys.data), &f64(szs.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i8 {
		C.ImPlot_PlotBubbles_S8PtrS8PtrS8Ptr(cstr(label_id), &i8(xs.data), &i8(ys.data), &i8(szs.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u8 {
		C.ImPlot_PlotBubbles_U8PtrU8PtrU8Ptr(cstr(label_id), &u8(xs.data), &u8(ys.data), &u8(szs.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i16 {
		C.ImPlot_PlotBubbles_S16PtrS16PtrS16Ptr(cstr(label_id), &i16(xs.data), &i16(ys.data), &i16(szs.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u16 {
		C.ImPlot_PlotBubbles_U16PtrU16PtrU16Ptr(cstr(label_id), &u16(xs.data), &u16(ys.data), &u16(szs.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i32 {
		C.ImPlot_PlotBubbles_S32PtrS32PtrS32Ptr(cstr(label_id), &i32(xs.data), &i32(ys.data), &i32(szs.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u32 {
		C.ImPlot_PlotBubbles_U32PtrU32PtrU32Ptr(cstr(label_id), &u32(xs.data), &u32(ys.data), &u32(szs.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i64 {
		C.ImPlot_PlotBubbles_S64PtrS64PtrS64Ptr(cstr(label_id), xs.data, ys.data, szs.data, i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u64 {
		C.ImPlot_PlotBubbles_U64PtrU64PtrU64Ptr(cstr(label_id), xs.data, ys.data, szs.data, i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is int {
		C.ImPlot_PlotBubbles_S64PtrS64PtrS64Ptr(cstr(label_id), xs.data, ys.data, szs.data, i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else {
		$compile_error('imgui.plot: plot_bubbles_xy takes []f32, []f64, []i8, []u8, []i16, []u16, []i32, []u32, []i64, []u64 or []int')
	}
}

// plot_polygon draws the polygon with corners (xs[i], ys[i]) in counter-clockwise order (flags: .concave for concave ones).
pub fn plot_polygon[T](label_id string, xs []T, ys []T, cfg PlotPolygonCfg) {
	n := item_count(imin(xs.len, ys.len), int(sizeof(T)), cfg.stride)
	$if T is f32 {
		C.ImPlot_PlotPolygon_FloatPtr(cstr(label_id), &f32(xs.data), &f32(ys.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is f64 {
		C.ImPlot_PlotPolygon_doublePtr(cstr(label_id), &f64(xs.data), &f64(ys.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i8 {
		C.ImPlot_PlotPolygon_S8Ptr(cstr(label_id), &i8(xs.data), &i8(ys.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u8 {
		C.ImPlot_PlotPolygon_U8Ptr(cstr(label_id), &u8(xs.data), &u8(ys.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i16 {
		C.ImPlot_PlotPolygon_S16Ptr(cstr(label_id), &i16(xs.data), &i16(ys.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u16 {
		C.ImPlot_PlotPolygon_U16Ptr(cstr(label_id), &u16(xs.data), &u16(ys.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i32 {
		C.ImPlot_PlotPolygon_S32Ptr(cstr(label_id), &i32(xs.data), &i32(ys.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u32 {
		C.ImPlot_PlotPolygon_U32Ptr(cstr(label_id), &u32(xs.data), &u32(ys.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i64 {
		C.ImPlot_PlotPolygon_S64Ptr(cstr(label_id), xs.data, ys.data, i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u64 {
		C.ImPlot_PlotPolygon_U64Ptr(cstr(label_id), xs.data, ys.data, i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is int {
		C.ImPlot_PlotPolygon_S64Ptr(cstr(label_id), xs.data, ys.data, i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else {
		$compile_error('imgui.plot: plot_polygon takes []f32, []f64, []i8, []u8, []i16, []u16, []i32, []u32, []i64, []u64 or []int')
	}
}

// plot_stairs draws `values` as a staircase (each value holds until the next x), at x = xstart + index * xscale.
pub fn plot_stairs[T](label_id string, values []T, cfg PlotStairsCfg) {
	n := item_count(values.len, int(sizeof(T)), cfg.stride)
	$if T is f32 {
		C.ImPlot_PlotStairs_FloatPtrInt(cstr(label_id), &f32(values.data), i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is f64 {
		C.ImPlot_PlotStairs_doublePtrInt(cstr(label_id), &f64(values.data), i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i8 {
		C.ImPlot_PlotStairs_S8PtrInt(cstr(label_id), &i8(values.data), i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u8 {
		C.ImPlot_PlotStairs_U8PtrInt(cstr(label_id), &u8(values.data), i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i16 {
		C.ImPlot_PlotStairs_S16PtrInt(cstr(label_id), &i16(values.data), i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u16 {
		C.ImPlot_PlotStairs_U16PtrInt(cstr(label_id), &u16(values.data), i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i32 {
		C.ImPlot_PlotStairs_S32PtrInt(cstr(label_id), &i32(values.data), i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u32 {
		C.ImPlot_PlotStairs_U32PtrInt(cstr(label_id), &u32(values.data), i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i64 {
		C.ImPlot_PlotStairs_S64PtrInt(cstr(label_id), values.data, i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u64 {
		C.ImPlot_PlotStairs_U64PtrInt(cstr(label_id), values.data, i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is int {
		C.ImPlot_PlotStairs_S64PtrInt(cstr(label_id), values.data, i32(n), cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else {
		$compile_error('imgui.plot: plot_stairs takes []f32, []f64, []i8, []u8, []i16, []u16, []i32, []u32, []i64, []u64 or []int')
	}
}

// plot_stairs_xy draws a staircase through the points (xs[i], ys[i]).
pub fn plot_stairs_xy[T](label_id string, xs []T, ys []T, cfg PlotStairsXyCfg) {
	n := item_count(imin(xs.len, ys.len), int(sizeof(T)), cfg.stride)
	$if T is f32 {
		C.ImPlot_PlotStairs_FloatPtrFloatPtr(cstr(label_id), &f32(xs.data), &f32(ys.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is f64 {
		C.ImPlot_PlotStairs_doublePtrdoublePtr(cstr(label_id), &f64(xs.data), &f64(ys.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i8 {
		C.ImPlot_PlotStairs_S8PtrS8Ptr(cstr(label_id), &i8(xs.data), &i8(ys.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u8 {
		C.ImPlot_PlotStairs_U8PtrU8Ptr(cstr(label_id), &u8(xs.data), &u8(ys.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i16 {
		C.ImPlot_PlotStairs_S16PtrS16Ptr(cstr(label_id), &i16(xs.data), &i16(ys.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u16 {
		C.ImPlot_PlotStairs_U16PtrU16Ptr(cstr(label_id), &u16(xs.data), &u16(ys.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i32 {
		C.ImPlot_PlotStairs_S32PtrS32Ptr(cstr(label_id), &i32(xs.data), &i32(ys.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u32 {
		C.ImPlot_PlotStairs_U32PtrU32Ptr(cstr(label_id), &u32(xs.data), &u32(ys.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i64 {
		C.ImPlot_PlotStairs_S64PtrS64Ptr(cstr(label_id), xs.data, ys.data, i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u64 {
		C.ImPlot_PlotStairs_U64PtrU64Ptr(cstr(label_id), xs.data, ys.data, i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is int {
		C.ImPlot_PlotStairs_S64PtrS64Ptr(cstr(label_id), xs.data, ys.data, i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else {
		$compile_error('imgui.plot: plot_stairs_xy takes []f32, []f64, []i8, []u8, []i16, []u16, []i32, []u32, []i64, []u64 or []int')
	}
}

// plot_shaded fills the region between `values` (at x = xstart + index * xscale) and y = yref.
pub fn plot_shaded[T](label_id string, values []T, cfg PlotShadedCfg) {
	n := item_count(values.len, int(sizeof(T)), cfg.stride)
	$if T is f32 {
		C.ImPlot_PlotShaded_FloatPtrInt(cstr(label_id), &f32(values.data), i32(n), cfg.yref, cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is f64 {
		C.ImPlot_PlotShaded_doublePtrInt(cstr(label_id), &f64(values.data), i32(n), cfg.yref, cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i8 {
		C.ImPlot_PlotShaded_S8PtrInt(cstr(label_id), &i8(values.data), i32(n), cfg.yref, cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u8 {
		C.ImPlot_PlotShaded_U8PtrInt(cstr(label_id), &u8(values.data), i32(n), cfg.yref, cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i16 {
		C.ImPlot_PlotShaded_S16PtrInt(cstr(label_id), &i16(values.data), i32(n), cfg.yref, cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u16 {
		C.ImPlot_PlotShaded_U16PtrInt(cstr(label_id), &u16(values.data), i32(n), cfg.yref, cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i32 {
		C.ImPlot_PlotShaded_S32PtrInt(cstr(label_id), &i32(values.data), i32(n), cfg.yref, cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u32 {
		C.ImPlot_PlotShaded_U32PtrInt(cstr(label_id), &u32(values.data), i32(n), cfg.yref, cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i64 {
		C.ImPlot_PlotShaded_S64PtrInt(cstr(label_id), values.data, i32(n), cfg.yref, cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u64 {
		C.ImPlot_PlotShaded_U64PtrInt(cstr(label_id), values.data, i32(n), cfg.yref, cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is int {
		C.ImPlot_PlotShaded_S64PtrInt(cstr(label_id), values.data, i32(n), cfg.yref, cfg.xscale, cfg.xstart, cfg.item_spec(n, u32(cfg.flags)))
	} $else {
		$compile_error('imgui.plot: plot_shaded takes []f32, []f64, []i8, []u8, []i16, []u16, []i32, []u32, []i64, []u64 or []int')
	}
}

// plot_shaded_xy fills the region between the points (xs[i], ys[i]) and y = yref.
pub fn plot_shaded_xy[T](label_id string, xs []T, ys []T, cfg PlotShadedXyCfg) {
	n := item_count(imin(xs.len, ys.len), int(sizeof(T)), cfg.stride)
	$if T is f32 {
		C.ImPlot_PlotShaded_FloatPtrFloatPtrInt(cstr(label_id), &f32(xs.data), &f32(ys.data), i32(n), cfg.yref, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is f64 {
		C.ImPlot_PlotShaded_doublePtrdoublePtrInt(cstr(label_id), &f64(xs.data), &f64(ys.data), i32(n), cfg.yref, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i8 {
		C.ImPlot_PlotShaded_S8PtrS8PtrInt(cstr(label_id), &i8(xs.data), &i8(ys.data), i32(n), cfg.yref, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u8 {
		C.ImPlot_PlotShaded_U8PtrU8PtrInt(cstr(label_id), &u8(xs.data), &u8(ys.data), i32(n), cfg.yref, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i16 {
		C.ImPlot_PlotShaded_S16PtrS16PtrInt(cstr(label_id), &i16(xs.data), &i16(ys.data), i32(n), cfg.yref, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u16 {
		C.ImPlot_PlotShaded_U16PtrU16PtrInt(cstr(label_id), &u16(xs.data), &u16(ys.data), i32(n), cfg.yref, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i32 {
		C.ImPlot_PlotShaded_S32PtrS32PtrInt(cstr(label_id), &i32(xs.data), &i32(ys.data), i32(n), cfg.yref, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u32 {
		C.ImPlot_PlotShaded_U32PtrU32PtrInt(cstr(label_id), &u32(xs.data), &u32(ys.data), i32(n), cfg.yref, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i64 {
		C.ImPlot_PlotShaded_S64PtrS64PtrInt(cstr(label_id), xs.data, ys.data, i32(n), cfg.yref, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u64 {
		C.ImPlot_PlotShaded_U64PtrU64PtrInt(cstr(label_id), xs.data, ys.data, i32(n), cfg.yref, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is int {
		C.ImPlot_PlotShaded_S64PtrS64PtrInt(cstr(label_id), xs.data, ys.data, i32(n), cfg.yref, cfg.item_spec(n, u32(cfg.flags)))
	} $else {
		$compile_error('imgui.plot: plot_shaded_xy takes []f32, []f64, []i8, []u8, []i16, []u16, []i32, []u32, []i64, []u64 or []int')
	}
}

// plot_shaded_between fills the region between the lines (xs[i], ys1[i]) and (xs[i], ys2[i]).
pub fn plot_shaded_between[T](label_id string, xs []T, ys1 []T, ys2 []T, cfg PlotShadedBetweenCfg) {
	n := item_count(imin(imin(xs.len, ys1.len), ys2.len), int(sizeof(T)), cfg.stride)
	$if T is f32 {
		C.ImPlot_PlotShaded_FloatPtrFloatPtrFloatPtr(cstr(label_id), &f32(xs.data), &f32(ys1.data), &f32(ys2.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is f64 {
		C.ImPlot_PlotShaded_doublePtrdoublePtrdoublePtr(cstr(label_id), &f64(xs.data), &f64(ys1.data), &f64(ys2.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i8 {
		C.ImPlot_PlotShaded_S8PtrS8PtrS8Ptr(cstr(label_id), &i8(xs.data), &i8(ys1.data), &i8(ys2.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u8 {
		C.ImPlot_PlotShaded_U8PtrU8PtrU8Ptr(cstr(label_id), &u8(xs.data), &u8(ys1.data), &u8(ys2.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i16 {
		C.ImPlot_PlotShaded_S16PtrS16PtrS16Ptr(cstr(label_id), &i16(xs.data), &i16(ys1.data), &i16(ys2.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u16 {
		C.ImPlot_PlotShaded_U16PtrU16PtrU16Ptr(cstr(label_id), &u16(xs.data), &u16(ys1.data), &u16(ys2.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i32 {
		C.ImPlot_PlotShaded_S32PtrS32PtrS32Ptr(cstr(label_id), &i32(xs.data), &i32(ys1.data), &i32(ys2.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u32 {
		C.ImPlot_PlotShaded_U32PtrU32PtrU32Ptr(cstr(label_id), &u32(xs.data), &u32(ys1.data), &u32(ys2.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i64 {
		C.ImPlot_PlotShaded_S64PtrS64PtrS64Ptr(cstr(label_id), xs.data, ys1.data, ys2.data, i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u64 {
		C.ImPlot_PlotShaded_U64PtrU64PtrU64Ptr(cstr(label_id), xs.data, ys1.data, ys2.data, i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is int {
		C.ImPlot_PlotShaded_S64PtrS64PtrS64Ptr(cstr(label_id), xs.data, ys1.data, ys2.data, i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else {
		$compile_error('imgui.plot: plot_shaded_between takes []f32, []f64, []i8, []u8, []i16, []u16, []i32, []u32, []i64, []u64 or []int')
	}
}

// plot_bars draws a bar for each value, at x = index + shift (flags: .horizontal for horizontal bars).
pub fn plot_bars[T](label_id string, values []T, cfg PlotBarsCfg) {
	n := item_count(values.len, int(sizeof(T)), cfg.stride)
	$if T is f32 {
		C.ImPlot_PlotBars_FloatPtrInt(cstr(label_id), &f32(values.data), i32(n), cfg.bar_size, cfg.shift, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is f64 {
		C.ImPlot_PlotBars_doublePtrInt(cstr(label_id), &f64(values.data), i32(n), cfg.bar_size, cfg.shift, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i8 {
		C.ImPlot_PlotBars_S8PtrInt(cstr(label_id), &i8(values.data), i32(n), cfg.bar_size, cfg.shift, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u8 {
		C.ImPlot_PlotBars_U8PtrInt(cstr(label_id), &u8(values.data), i32(n), cfg.bar_size, cfg.shift, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i16 {
		C.ImPlot_PlotBars_S16PtrInt(cstr(label_id), &i16(values.data), i32(n), cfg.bar_size, cfg.shift, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u16 {
		C.ImPlot_PlotBars_U16PtrInt(cstr(label_id), &u16(values.data), i32(n), cfg.bar_size, cfg.shift, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i32 {
		C.ImPlot_PlotBars_S32PtrInt(cstr(label_id), &i32(values.data), i32(n), cfg.bar_size, cfg.shift, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u32 {
		C.ImPlot_PlotBars_U32PtrInt(cstr(label_id), &u32(values.data), i32(n), cfg.bar_size, cfg.shift, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i64 {
		C.ImPlot_PlotBars_S64PtrInt(cstr(label_id), values.data, i32(n), cfg.bar_size, cfg.shift, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u64 {
		C.ImPlot_PlotBars_U64PtrInt(cstr(label_id), values.data, i32(n), cfg.bar_size, cfg.shift, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is int {
		C.ImPlot_PlotBars_S64PtrInt(cstr(label_id), values.data, i32(n), cfg.bar_size, cfg.shift, cfg.item_spec(n, u32(cfg.flags)))
	} $else {
		$compile_error('imgui.plot: plot_bars takes []f32, []f64, []i8, []u8, []i16, []u16, []i32, []u32, []i64, []u64 or []int')
	}
}

// plot_bars_xy draws a bar of height ys[i] and width `bar_size` (plot units) at each xs[i].
pub fn plot_bars_xy[T](label_id string, xs []T, ys []T, bar_size f64, cfg PlotBarsXyCfg) {
	n := item_count(imin(xs.len, ys.len), int(sizeof(T)), cfg.stride)
	$if T is f32 {
		C.ImPlot_PlotBars_FloatPtrFloatPtr(cstr(label_id), &f32(xs.data), &f32(ys.data), i32(n), bar_size, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is f64 {
		C.ImPlot_PlotBars_doublePtrdoublePtr(cstr(label_id), &f64(xs.data), &f64(ys.data), i32(n), bar_size, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i8 {
		C.ImPlot_PlotBars_S8PtrS8Ptr(cstr(label_id), &i8(xs.data), &i8(ys.data), i32(n), bar_size, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u8 {
		C.ImPlot_PlotBars_U8PtrU8Ptr(cstr(label_id), &u8(xs.data), &u8(ys.data), i32(n), bar_size, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i16 {
		C.ImPlot_PlotBars_S16PtrS16Ptr(cstr(label_id), &i16(xs.data), &i16(ys.data), i32(n), bar_size, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u16 {
		C.ImPlot_PlotBars_U16PtrU16Ptr(cstr(label_id), &u16(xs.data), &u16(ys.data), i32(n), bar_size, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i32 {
		C.ImPlot_PlotBars_S32PtrS32Ptr(cstr(label_id), &i32(xs.data), &i32(ys.data), i32(n), bar_size, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u32 {
		C.ImPlot_PlotBars_U32PtrU32Ptr(cstr(label_id), &u32(xs.data), &u32(ys.data), i32(n), bar_size, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i64 {
		C.ImPlot_PlotBars_S64PtrS64Ptr(cstr(label_id), xs.data, ys.data, i32(n), bar_size, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u64 {
		C.ImPlot_PlotBars_U64PtrU64Ptr(cstr(label_id), xs.data, ys.data, i32(n), bar_size, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is int {
		C.ImPlot_PlotBars_S64PtrS64Ptr(cstr(label_id), xs.data, ys.data, i32(n), bar_size, cfg.item_spec(n, u32(cfg.flags)))
	} $else {
		$compile_error('imgui.plot: plot_bars_xy takes []f32, []f64, []i8, []u8, []i16, []u16, []i32, []u32, []i64, []u64 or []int')
	}
}

// plot_bar_groups draws `group_count` groups of bars, one bar per item: `values` is row-major, a row of group_count values for each of the items named by `label_ids`.
pub fn plot_bar_groups[T](label_ids []string, values []T, group_count int, cfg PlotBarGroupsCfg) {
	items := label_ids.len
	size := int(sizeof(T))
	step := if cfg.stride == -1 { size } else { cfg.stride }
	// Without .stacked, ImPlot reads item i from &values[i * group_count] (elements, not
	// strides apart), group_count values `step` bytes apart.
	last := if cfg.flags.has(.stacked) || items == 0 || group_count == 0 {
		0
	} else {
		(items - 1) * group_count * size + (group_count - 1) * step + size
	}
	if group_count < 0 || item_count(values.len, size, cfg.stride) < items * group_count
		|| last > values.len * size {
		panic('imgui.plot: plot_bar_groups needs ${items} x ${group_count} values, got ${values.len}')
	}
	ids := c_strings(label_ids)
	$if T is f32 {
		C.ImPlot_PlotBarGroups_FloatPtr(ids.data, &f32(values.data), i32(items), i32(group_count), cfg.group_size, cfg.shift, cfg.item_spec(group_count, u32(cfg.flags)))
	} $else $if T is f64 {
		C.ImPlot_PlotBarGroups_doublePtr(ids.data, &f64(values.data), i32(items), i32(group_count), cfg.group_size, cfg.shift, cfg.item_spec(group_count, u32(cfg.flags)))
	} $else $if T is i8 {
		C.ImPlot_PlotBarGroups_S8Ptr(ids.data, &i8(values.data), i32(items), i32(group_count), cfg.group_size, cfg.shift, cfg.item_spec(group_count, u32(cfg.flags)))
	} $else $if T is u8 {
		C.ImPlot_PlotBarGroups_U8Ptr(ids.data, &u8(values.data), i32(items), i32(group_count), cfg.group_size, cfg.shift, cfg.item_spec(group_count, u32(cfg.flags)))
	} $else $if T is i16 {
		C.ImPlot_PlotBarGroups_S16Ptr(ids.data, &i16(values.data), i32(items), i32(group_count), cfg.group_size, cfg.shift, cfg.item_spec(group_count, u32(cfg.flags)))
	} $else $if T is u16 {
		C.ImPlot_PlotBarGroups_U16Ptr(ids.data, &u16(values.data), i32(items), i32(group_count), cfg.group_size, cfg.shift, cfg.item_spec(group_count, u32(cfg.flags)))
	} $else $if T is i32 {
		C.ImPlot_PlotBarGroups_S32Ptr(ids.data, &i32(values.data), i32(items), i32(group_count), cfg.group_size, cfg.shift, cfg.item_spec(group_count, u32(cfg.flags)))
	} $else $if T is u32 {
		C.ImPlot_PlotBarGroups_U32Ptr(ids.data, &u32(values.data), i32(items), i32(group_count), cfg.group_size, cfg.shift, cfg.item_spec(group_count, u32(cfg.flags)))
	} $else $if T is i64 {
		C.ImPlot_PlotBarGroups_S64Ptr(ids.data, values.data, i32(items), i32(group_count), cfg.group_size, cfg.shift, cfg.item_spec(group_count, u32(cfg.flags)))
	} $else $if T is u64 {
		C.ImPlot_PlotBarGroups_U64Ptr(ids.data, values.data, i32(items), i32(group_count), cfg.group_size, cfg.shift, cfg.item_spec(group_count, u32(cfg.flags)))
	} $else $if T is int {
		C.ImPlot_PlotBarGroups_S64Ptr(ids.data, values.data, i32(items), i32(group_count), cfg.group_size, cfg.shift, cfg.item_spec(group_count, u32(cfg.flags)))
	} $else {
		$compile_error('imgui.plot: plot_bar_groups takes []f32, []f64, []i8, []u8, []i16, []u16, []i32, []u32, []i64, []u64 or []int')
	}
}

// plot_error_bars draws an error bar from ys[i] - err[i] to ys[i] + err[i] at each xs[i]. Give it the label of the line or bars it belongs to.
pub fn plot_error_bars[T](label_id string, xs []T, ys []T, err []T, cfg PlotErrorBarsCfg) {
	n := item_count(imin(imin(xs.len, ys.len), err.len), int(sizeof(T)), cfg.stride)
	$if T is f32 {
		C.ImPlot_PlotErrorBars_FloatPtrFloatPtrFloatPtrInt(cstr(label_id), &f32(xs.data), &f32(ys.data), &f32(err.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is f64 {
		C.ImPlot_PlotErrorBars_doublePtrdoublePtrdoublePtrInt(cstr(label_id), &f64(xs.data), &f64(ys.data), &f64(err.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i8 {
		C.ImPlot_PlotErrorBars_S8PtrS8PtrS8PtrInt(cstr(label_id), &i8(xs.data), &i8(ys.data), &i8(err.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u8 {
		C.ImPlot_PlotErrorBars_U8PtrU8PtrU8PtrInt(cstr(label_id), &u8(xs.data), &u8(ys.data), &u8(err.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i16 {
		C.ImPlot_PlotErrorBars_S16PtrS16PtrS16PtrInt(cstr(label_id), &i16(xs.data), &i16(ys.data), &i16(err.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u16 {
		C.ImPlot_PlotErrorBars_U16PtrU16PtrU16PtrInt(cstr(label_id), &u16(xs.data), &u16(ys.data), &u16(err.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i32 {
		C.ImPlot_PlotErrorBars_S32PtrS32PtrS32PtrInt(cstr(label_id), &i32(xs.data), &i32(ys.data), &i32(err.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u32 {
		C.ImPlot_PlotErrorBars_U32PtrU32PtrU32PtrInt(cstr(label_id), &u32(xs.data), &u32(ys.data), &u32(err.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i64 {
		C.ImPlot_PlotErrorBars_S64PtrS64PtrS64PtrInt(cstr(label_id), xs.data, ys.data, err.data, i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u64 {
		C.ImPlot_PlotErrorBars_U64PtrU64PtrU64PtrInt(cstr(label_id), xs.data, ys.data, err.data, i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is int {
		C.ImPlot_PlotErrorBars_S64PtrS64PtrS64PtrInt(cstr(label_id), xs.data, ys.data, err.data, i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else {
		$compile_error('imgui.plot: plot_error_bars takes []f32, []f64, []i8, []u8, []i16, []u16, []i32, []u32, []i64, []u64 or []int')
	}
}

// plot_error_bars_neg_pos draws an error bar from ys[i] - neg[i] to ys[i] + pos[i] at each xs[i] (PlotErrorBars).
pub fn plot_error_bars_neg_pos[T](label_id string, xs []T, ys []T, neg []T, pos []T, cfg PlotErrorBarsCfg) {
	n := item_count(imin(imin(xs.len, ys.len), imin(neg.len, pos.len)), int(sizeof(T)), cfg.stride)
	$if T is f32 {
		C.ImPlot_PlotErrorBars_FloatPtrFloatPtrFloatPtrFloatPtr(cstr(label_id), &f32(xs.data), &f32(ys.data), &f32(neg.data), &f32(pos.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is f64 {
		C.ImPlot_PlotErrorBars_doublePtrdoublePtrdoublePtrdoublePtr(cstr(label_id), &f64(xs.data), &f64(ys.data), &f64(neg.data), &f64(pos.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i8 {
		C.ImPlot_PlotErrorBars_S8PtrS8PtrS8PtrS8Ptr(cstr(label_id), &i8(xs.data), &i8(ys.data), &i8(neg.data), &i8(pos.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u8 {
		C.ImPlot_PlotErrorBars_U8PtrU8PtrU8PtrU8Ptr(cstr(label_id), &u8(xs.data), &u8(ys.data), &u8(neg.data), &u8(pos.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i16 {
		C.ImPlot_PlotErrorBars_S16PtrS16PtrS16PtrS16Ptr(cstr(label_id), &i16(xs.data), &i16(ys.data), &i16(neg.data), &i16(pos.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u16 {
		C.ImPlot_PlotErrorBars_U16PtrU16PtrU16PtrU16Ptr(cstr(label_id), &u16(xs.data), &u16(ys.data), &u16(neg.data), &u16(pos.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i32 {
		C.ImPlot_PlotErrorBars_S32PtrS32PtrS32PtrS32Ptr(cstr(label_id), &i32(xs.data), &i32(ys.data), &i32(neg.data), &i32(pos.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u32 {
		C.ImPlot_PlotErrorBars_U32PtrU32PtrU32PtrU32Ptr(cstr(label_id), &u32(xs.data), &u32(ys.data), &u32(neg.data), &u32(pos.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i64 {
		C.ImPlot_PlotErrorBars_S64PtrS64PtrS64PtrS64Ptr(cstr(label_id), xs.data, ys.data, neg.data, pos.data, i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u64 {
		C.ImPlot_PlotErrorBars_U64PtrU64PtrU64PtrU64Ptr(cstr(label_id), xs.data, ys.data, neg.data, pos.data, i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is int {
		C.ImPlot_PlotErrorBars_S64PtrS64PtrS64PtrS64Ptr(cstr(label_id), xs.data, ys.data, neg.data, pos.data, i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else {
		$compile_error('imgui.plot: plot_error_bars_neg_pos takes []f32, []f64, []i8, []u8, []i16, []u16, []i32, []u32, []i64, []u64 or []int')
	}
}

// plot_stems draws a stem from y = ref to each value, at x = start + index * scale.
pub fn plot_stems[T](label_id string, values []T, cfg PlotStemsCfg) {
	n := item_count(values.len, int(sizeof(T)), cfg.stride)
	$if T is f32 {
		C.ImPlot_PlotStems_FloatPtrInt(cstr(label_id), &f32(values.data), i32(n), cfg.ref, cfg.scale, cfg.start, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is f64 {
		C.ImPlot_PlotStems_doublePtrInt(cstr(label_id), &f64(values.data), i32(n), cfg.ref, cfg.scale, cfg.start, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i8 {
		C.ImPlot_PlotStems_S8PtrInt(cstr(label_id), &i8(values.data), i32(n), cfg.ref, cfg.scale, cfg.start, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u8 {
		C.ImPlot_PlotStems_U8PtrInt(cstr(label_id), &u8(values.data), i32(n), cfg.ref, cfg.scale, cfg.start, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i16 {
		C.ImPlot_PlotStems_S16PtrInt(cstr(label_id), &i16(values.data), i32(n), cfg.ref, cfg.scale, cfg.start, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u16 {
		C.ImPlot_PlotStems_U16PtrInt(cstr(label_id), &u16(values.data), i32(n), cfg.ref, cfg.scale, cfg.start, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i32 {
		C.ImPlot_PlotStems_S32PtrInt(cstr(label_id), &i32(values.data), i32(n), cfg.ref, cfg.scale, cfg.start, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u32 {
		C.ImPlot_PlotStems_U32PtrInt(cstr(label_id), &u32(values.data), i32(n), cfg.ref, cfg.scale, cfg.start, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i64 {
		C.ImPlot_PlotStems_S64PtrInt(cstr(label_id), values.data, i32(n), cfg.ref, cfg.scale, cfg.start, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u64 {
		C.ImPlot_PlotStems_U64PtrInt(cstr(label_id), values.data, i32(n), cfg.ref, cfg.scale, cfg.start, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is int {
		C.ImPlot_PlotStems_S64PtrInt(cstr(label_id), values.data, i32(n), cfg.ref, cfg.scale, cfg.start, cfg.item_spec(n, u32(cfg.flags)))
	} $else {
		$compile_error('imgui.plot: plot_stems takes []f32, []f64, []i8, []u8, []i16, []u16, []i32, []u32, []i64, []u64 or []int')
	}
}

// plot_stems_xy draws a stem from y = ref to each point (xs[i], ys[i]).
pub fn plot_stems_xy[T](label_id string, xs []T, ys []T, cfg PlotStemsXyCfg) {
	n := item_count(imin(xs.len, ys.len), int(sizeof(T)), cfg.stride)
	$if T is f32 {
		C.ImPlot_PlotStems_FloatPtrFloatPtr(cstr(label_id), &f32(xs.data), &f32(ys.data), i32(n), cfg.ref, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is f64 {
		C.ImPlot_PlotStems_doublePtrdoublePtr(cstr(label_id), &f64(xs.data), &f64(ys.data), i32(n), cfg.ref, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i8 {
		C.ImPlot_PlotStems_S8PtrS8Ptr(cstr(label_id), &i8(xs.data), &i8(ys.data), i32(n), cfg.ref, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u8 {
		C.ImPlot_PlotStems_U8PtrU8Ptr(cstr(label_id), &u8(xs.data), &u8(ys.data), i32(n), cfg.ref, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i16 {
		C.ImPlot_PlotStems_S16PtrS16Ptr(cstr(label_id), &i16(xs.data), &i16(ys.data), i32(n), cfg.ref, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u16 {
		C.ImPlot_PlotStems_U16PtrU16Ptr(cstr(label_id), &u16(xs.data), &u16(ys.data), i32(n), cfg.ref, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i32 {
		C.ImPlot_PlotStems_S32PtrS32Ptr(cstr(label_id), &i32(xs.data), &i32(ys.data), i32(n), cfg.ref, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u32 {
		C.ImPlot_PlotStems_U32PtrU32Ptr(cstr(label_id), &u32(xs.data), &u32(ys.data), i32(n), cfg.ref, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i64 {
		C.ImPlot_PlotStems_S64PtrS64Ptr(cstr(label_id), xs.data, ys.data, i32(n), cfg.ref, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u64 {
		C.ImPlot_PlotStems_U64PtrU64Ptr(cstr(label_id), xs.data, ys.data, i32(n), cfg.ref, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is int {
		C.ImPlot_PlotStems_S64PtrS64Ptr(cstr(label_id), xs.data, ys.data, i32(n), cfg.ref, cfg.item_spec(n, u32(cfg.flags)))
	} $else {
		$compile_error('imgui.plot: plot_stems_xy takes []f32, []f64, []i8, []u8, []i16, []u16, []i32, []u32, []i64, []u64 or []int')
	}
}

// plot_inf_lines draws an infinite vertical line at each x in `values` (flags: .horizontal for horizontal lines at y values).
pub fn plot_inf_lines[T](label_id string, values []T, cfg PlotInfLinesCfg) {
	n := item_count(values.len, int(sizeof(T)), cfg.stride)
	$if T is f32 {
		C.ImPlot_PlotInfLines_FloatPtr(cstr(label_id), &f32(values.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is f64 {
		C.ImPlot_PlotInfLines_doublePtr(cstr(label_id), &f64(values.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i8 {
		C.ImPlot_PlotInfLines_S8Ptr(cstr(label_id), &i8(values.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u8 {
		C.ImPlot_PlotInfLines_U8Ptr(cstr(label_id), &u8(values.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i16 {
		C.ImPlot_PlotInfLines_S16Ptr(cstr(label_id), &i16(values.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u16 {
		C.ImPlot_PlotInfLines_U16Ptr(cstr(label_id), &u16(values.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i32 {
		C.ImPlot_PlotInfLines_S32Ptr(cstr(label_id), &i32(values.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u32 {
		C.ImPlot_PlotInfLines_U32Ptr(cstr(label_id), &u32(values.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i64 {
		C.ImPlot_PlotInfLines_S64Ptr(cstr(label_id), values.data, i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u64 {
		C.ImPlot_PlotInfLines_U64Ptr(cstr(label_id), values.data, i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is int {
		C.ImPlot_PlotInfLines_S64Ptr(cstr(label_id), values.data, i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else {
		$compile_error('imgui.plot: plot_inf_lines takes []f32, []f64, []i8, []u8, []i16, []u16, []i32, []u32, []i64, []u64 or []int')
	}
}

// plot_pie_chart draws a pie chart centred at (x, y) with `radius` (plot units), a slice per value named by `label_ids`. With label_fmt '' the slices have no labels.
pub fn plot_pie_chart[T](label_ids []string, values []T, x f64, y f64, radius f64, cfg PlotPieChartCfg) {
	n := imin(label_ids.len, item_count(values.len, int(sizeof(T)), cfg.stride))
	ids := c_strings(label_ids)
	if cfg.label_fmt == '' {
		// The format instances give their format to snprintf even when it is NULL; ImPlot
		// skips the labels for a NULL formatter.
		pie_chart_formatter(ids, values, n, x, y, radius, unsafe { nil }, unsafe { nil }, cfg.angle0, cfg.item_spec(n, u32(cfg.flags)))
		return
	}
	$if T is f32 {
		C.ImPlot_PlotPieChart_FloatPtrStr(ids.data, &f32(values.data), i32(n), x, y, radius, cstr(cfg.label_fmt), cfg.angle0, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is f64 {
		C.ImPlot_PlotPieChart_doublePtrStr(ids.data, &f64(values.data), i32(n), x, y, radius, cstr(cfg.label_fmt), cfg.angle0, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i8 {
		C.ImPlot_PlotPieChart_S8PtrStr(ids.data, &i8(values.data), i32(n), x, y, radius, cstr(cfg.label_fmt), cfg.angle0, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u8 {
		C.ImPlot_PlotPieChart_U8PtrStr(ids.data, &u8(values.data), i32(n), x, y, radius, cstr(cfg.label_fmt), cfg.angle0, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i16 {
		C.ImPlot_PlotPieChart_S16PtrStr(ids.data, &i16(values.data), i32(n), x, y, radius, cstr(cfg.label_fmt), cfg.angle0, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u16 {
		C.ImPlot_PlotPieChart_U16PtrStr(ids.data, &u16(values.data), i32(n), x, y, radius, cstr(cfg.label_fmt), cfg.angle0, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i32 {
		C.ImPlot_PlotPieChart_S32PtrStr(ids.data, &i32(values.data), i32(n), x, y, radius, cstr(cfg.label_fmt), cfg.angle0, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u32 {
		C.ImPlot_PlotPieChart_U32PtrStr(ids.data, &u32(values.data), i32(n), x, y, radius, cstr(cfg.label_fmt), cfg.angle0, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i64 {
		C.ImPlot_PlotPieChart_S64PtrStr(ids.data, values.data, i32(n), x, y, radius, cstr(cfg.label_fmt), cfg.angle0, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u64 {
		C.ImPlot_PlotPieChart_U64PtrStr(ids.data, values.data, i32(n), x, y, radius, cstr(cfg.label_fmt), cfg.angle0, cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is int {
		C.ImPlot_PlotPieChart_S64PtrStr(ids.data, values.data, i32(n), x, y, radius, cstr(cfg.label_fmt), cfg.angle0, cfg.item_spec(n, u32(cfg.flags)))
	} $else {
		$compile_error('imgui.plot: plot_pie_chart takes []f32, []f64, []i8, []u8, []i16, []u16, []i32, []u32, []i64, []u64 or []int')
	}
}

// plot_pie_chart_formatter is plot_pie_chart() with the slice labels written by `formatter` (PlotPieChart with an ImPlotFormatter).
pub fn plot_pie_chart_formatter[T](label_ids []string, values []T, x f64, y f64, radius f64, formatter Formatter, cfg PlotPieChartFormatterCfg) {
	n := imin(label_ids.len, item_count(values.len, int(sizeof(T)), cfg.stride))
	ids := c_strings(label_ids)
	pie_chart_formatter(ids, values, n, x, y, radius, fn_ptr(formatter), cfg.fmt_data, cfg.angle0, cfg.item_spec(n, u32(cfg.flags)))
}

// pie_chart_formatter draws a pie chart with the PlotPieChart instance of T that takes
// an ImPlotFormatter (`formatter` nil: no labels).
fn pie_chart_formatter[T](ids []&char, values []T, n int, x f64, y f64, radius f64, formatter voidptr, fmt_data voidptr, angle0 f64, spec C.ImPlotSpec_c) {
	$if T is f32 {
		C.ImPlot_PlotPieChart_FloatPtrPlotFormatter(ids.data, &f32(values.data), i32(n), x, y, radius, formatter, fmt_data, angle0, spec)
	} $else $if T is f64 {
		C.ImPlot_PlotPieChart_doublePtrPlotFormatter(ids.data, &f64(values.data), i32(n), x, y, radius, formatter, fmt_data, angle0, spec)
	} $else $if T is i8 {
		C.ImPlot_PlotPieChart_S8PtrPlotFormatter(ids.data, &i8(values.data), i32(n), x, y, radius, formatter, fmt_data, angle0, spec)
	} $else $if T is u8 {
		C.ImPlot_PlotPieChart_U8PtrPlotFormatter(ids.data, &u8(values.data), i32(n), x, y, radius, formatter, fmt_data, angle0, spec)
	} $else $if T is i16 {
		C.ImPlot_PlotPieChart_S16PtrPlotFormatter(ids.data, &i16(values.data), i32(n), x, y, radius, formatter, fmt_data, angle0, spec)
	} $else $if T is u16 {
		C.ImPlot_PlotPieChart_U16PtrPlotFormatter(ids.data, &u16(values.data), i32(n), x, y, radius, formatter, fmt_data, angle0, spec)
	} $else $if T is i32 {
		C.ImPlot_PlotPieChart_S32PtrPlotFormatter(ids.data, &i32(values.data), i32(n), x, y, radius, formatter, fmt_data, angle0, spec)
	} $else $if T is u32 {
		C.ImPlot_PlotPieChart_U32PtrPlotFormatter(ids.data, &u32(values.data), i32(n), x, y, radius, formatter, fmt_data, angle0, spec)
	} $else $if T is i64 {
		C.ImPlot_PlotPieChart_S64PtrPlotFormatter(ids.data, values.data, i32(n), x, y, radius, formatter, fmt_data, angle0, spec)
	} $else $if T is u64 {
		C.ImPlot_PlotPieChart_U64PtrPlotFormatter(ids.data, values.data, i32(n), x, y, radius, formatter, fmt_data, angle0, spec)
	} $else $if T is int {
		C.ImPlot_PlotPieChart_S64PtrPlotFormatter(ids.data, values.data, i32(n), x, y, radius, formatter, fmt_data, angle0, spec)
	} $else {
		$compile_error('imgui.plot: plot_pie_chart_formatter takes []f32, []f64, []i8, []u8, []i16, []u16, []i32, []u32, []i64, []u64 or []int')
	}
}

// plot_heatmap draws `values` (`rows` x `cols`, row-major unless flags has .col_major) as a heatmap coloured by the current colormap, filling bounds_min..bounds_max.
pub fn plot_heatmap[T](label_id string, values []T, rows int, cols int, cfg PlotHeatmapCfg) {
	if rows < 0 || cols < 0 || item_count(values.len, int(sizeof(T)), cfg.stride) < rows * cols {
		panic('imgui.plot: plot_heatmap needs ${rows} x ${cols} values, got ${values.len}')
	}
	$if T is f32 {
		C.ImPlot_PlotHeatmap_FloatPtr(cstr(label_id), &f32(values.data), i32(rows), i32(cols), cfg.scale_min, cfg.scale_max, opt_cstr(cfg.label_fmt), cfg.bounds_min.c(), cfg.bounds_max.c(), cfg.item_spec(rows * cols, u32(cfg.flags)))
	} $else $if T is f64 {
		C.ImPlot_PlotHeatmap_doublePtr(cstr(label_id), &f64(values.data), i32(rows), i32(cols), cfg.scale_min, cfg.scale_max, opt_cstr(cfg.label_fmt), cfg.bounds_min.c(), cfg.bounds_max.c(), cfg.item_spec(rows * cols, u32(cfg.flags)))
	} $else $if T is i8 {
		C.ImPlot_PlotHeatmap_S8Ptr(cstr(label_id), &i8(values.data), i32(rows), i32(cols), cfg.scale_min, cfg.scale_max, opt_cstr(cfg.label_fmt), cfg.bounds_min.c(), cfg.bounds_max.c(), cfg.item_spec(rows * cols, u32(cfg.flags)))
	} $else $if T is u8 {
		C.ImPlot_PlotHeatmap_U8Ptr(cstr(label_id), &u8(values.data), i32(rows), i32(cols), cfg.scale_min, cfg.scale_max, opt_cstr(cfg.label_fmt), cfg.bounds_min.c(), cfg.bounds_max.c(), cfg.item_spec(rows * cols, u32(cfg.flags)))
	} $else $if T is i16 {
		C.ImPlot_PlotHeatmap_S16Ptr(cstr(label_id), &i16(values.data), i32(rows), i32(cols), cfg.scale_min, cfg.scale_max, opt_cstr(cfg.label_fmt), cfg.bounds_min.c(), cfg.bounds_max.c(), cfg.item_spec(rows * cols, u32(cfg.flags)))
	} $else $if T is u16 {
		C.ImPlot_PlotHeatmap_U16Ptr(cstr(label_id), &u16(values.data), i32(rows), i32(cols), cfg.scale_min, cfg.scale_max, opt_cstr(cfg.label_fmt), cfg.bounds_min.c(), cfg.bounds_max.c(), cfg.item_spec(rows * cols, u32(cfg.flags)))
	} $else $if T is i32 {
		C.ImPlot_PlotHeatmap_S32Ptr(cstr(label_id), &i32(values.data), i32(rows), i32(cols), cfg.scale_min, cfg.scale_max, opt_cstr(cfg.label_fmt), cfg.bounds_min.c(), cfg.bounds_max.c(), cfg.item_spec(rows * cols, u32(cfg.flags)))
	} $else $if T is u32 {
		C.ImPlot_PlotHeatmap_U32Ptr(cstr(label_id), &u32(values.data), i32(rows), i32(cols), cfg.scale_min, cfg.scale_max, opt_cstr(cfg.label_fmt), cfg.bounds_min.c(), cfg.bounds_max.c(), cfg.item_spec(rows * cols, u32(cfg.flags)))
	} $else $if T is i64 {
		C.ImPlot_PlotHeatmap_S64Ptr(cstr(label_id), values.data, i32(rows), i32(cols), cfg.scale_min, cfg.scale_max, opt_cstr(cfg.label_fmt), cfg.bounds_min.c(), cfg.bounds_max.c(), cfg.item_spec(rows * cols, u32(cfg.flags)))
	} $else $if T is u64 {
		C.ImPlot_PlotHeatmap_U64Ptr(cstr(label_id), values.data, i32(rows), i32(cols), cfg.scale_min, cfg.scale_max, opt_cstr(cfg.label_fmt), cfg.bounds_min.c(), cfg.bounds_max.c(), cfg.item_spec(rows * cols, u32(cfg.flags)))
	} $else $if T is int {
		C.ImPlot_PlotHeatmap_S64Ptr(cstr(label_id), values.data, i32(rows), i32(cols), cfg.scale_min, cfg.scale_max, opt_cstr(cfg.label_fmt), cfg.bounds_min.c(), cfg.bounds_max.c(), cfg.item_spec(rows * cols, u32(cfg.flags)))
	} $else {
		$compile_error('imgui.plot: plot_heatmap takes []f32, []f64, []i8, []u8, []i16, []u16, []i32, []u32, []i64, []u64 or []int')
	}
}

// plot_histogram draws the histogram of `values` and returns the largest bin count (or density).
pub fn plot_histogram[T](label_id string, values []T, cfg PlotHistogramCfg) f64 {
	n := item_count(values.len, int(sizeof(T)), cfg.stride)
	check_bins(cfg.Spec, cfg.bins)
	// ImPlot draws the bins with PlotBars and this Spec, whose offset and stride would
	// then apply to its own arrays of bin centres and counts: select the values here.
	data := if cfg.offset == 0 && (cfg.stride == -1 || cfg.stride == int(sizeof(T))) {
		values
	} else {
		gather(values, n, cfg.offset, cfg.stride)
	}
	mut spec := cfg.item_spec(0, u32(cfg.flags))
	spec.Offset = 0
	spec.Stride = -1
	$if T is f32 {
		return C.ImPlot_PlotHistogram_FloatPtr(cstr(label_id), &f32(data.data), i32(n), i32(cfg.bins), cfg.bar_scale, cfg.range.c(), spec)
	} $else $if T is f64 {
		return C.ImPlot_PlotHistogram_doublePtr(cstr(label_id), &f64(data.data), i32(n), i32(cfg.bins), cfg.bar_scale, cfg.range.c(), spec)
	} $else $if T is i8 {
		return C.ImPlot_PlotHistogram_S8Ptr(cstr(label_id), &i8(data.data), i32(n), i32(cfg.bins), cfg.bar_scale, cfg.range.c(), spec)
	} $else $if T is u8 {
		return C.ImPlot_PlotHistogram_U8Ptr(cstr(label_id), &u8(data.data), i32(n), i32(cfg.bins), cfg.bar_scale, cfg.range.c(), spec)
	} $else $if T is i16 {
		return C.ImPlot_PlotHistogram_S16Ptr(cstr(label_id), &i16(data.data), i32(n), i32(cfg.bins), cfg.bar_scale, cfg.range.c(), spec)
	} $else $if T is u16 {
		return C.ImPlot_PlotHistogram_U16Ptr(cstr(label_id), &u16(data.data), i32(n), i32(cfg.bins), cfg.bar_scale, cfg.range.c(), spec)
	} $else $if T is i32 {
		return C.ImPlot_PlotHistogram_S32Ptr(cstr(label_id), &i32(data.data), i32(n), i32(cfg.bins), cfg.bar_scale, cfg.range.c(), spec)
	} $else $if T is u32 {
		return C.ImPlot_PlotHistogram_U32Ptr(cstr(label_id), &u32(data.data), i32(n), i32(cfg.bins), cfg.bar_scale, cfg.range.c(), spec)
	} $else $if T is i64 {
		return C.ImPlot_PlotHistogram_S64Ptr(cstr(label_id), data.data, i32(n), i32(cfg.bins), cfg.bar_scale, cfg.range.c(), spec)
	} $else $if T is u64 {
		return C.ImPlot_PlotHistogram_U64Ptr(cstr(label_id), data.data, i32(n), i32(cfg.bins), cfg.bar_scale, cfg.range.c(), spec)
	} $else $if T is int {
		return C.ImPlot_PlotHistogram_S64Ptr(cstr(label_id), data.data, i32(n), i32(cfg.bins), cfg.bar_scale, cfg.range.c(), spec)
	} $else {
		$compile_error('imgui.plot: plot_histogram takes []f32, []f64, []i8, []u8, []i16, []u16, []i32, []u32, []i64, []u64 or []int')
	}
	return 0
}

// plot_histogram_2d draws the bivariate histogram of the points (xs[i], ys[i]) as a heatmap and returns the largest bin count (or density) (PlotHistogram2D).
pub fn plot_histogram_2d[T](label_id string, xs []T, ys []T, cfg PlotHistogram2dCfg) f64 {
	n := item_count(imin(xs.len, ys.len), int(sizeof(T)), cfg.stride)
	mut range := cfg.range
	if range.x.min == 0 && range.x.max == 0 {
		// ImPlot 1351ab2 gets the automatic x range wrong (it stores the minimum twice).
		range.x = value_range(xs, n, cfg.stride)
	}
	$if T is f32 {
		return C.ImPlot_PlotHistogram2D_FloatPtr(cstr(label_id), &f32(xs.data), &f32(ys.data), i32(n), i32(cfg.x_bins), i32(cfg.y_bins), range.c(), cfg.item_spec(0, u32(cfg.flags)))
	} $else $if T is f64 {
		return C.ImPlot_PlotHistogram2D_doublePtr(cstr(label_id), &f64(xs.data), &f64(ys.data), i32(n), i32(cfg.x_bins), i32(cfg.y_bins), range.c(), cfg.item_spec(0, u32(cfg.flags)))
	} $else $if T is i8 {
		return C.ImPlot_PlotHistogram2D_S8Ptr(cstr(label_id), &i8(xs.data), &i8(ys.data), i32(n), i32(cfg.x_bins), i32(cfg.y_bins), range.c(), cfg.item_spec(0, u32(cfg.flags)))
	} $else $if T is u8 {
		return C.ImPlot_PlotHistogram2D_U8Ptr(cstr(label_id), &u8(xs.data), &u8(ys.data), i32(n), i32(cfg.x_bins), i32(cfg.y_bins), range.c(), cfg.item_spec(0, u32(cfg.flags)))
	} $else $if T is i16 {
		return C.ImPlot_PlotHistogram2D_S16Ptr(cstr(label_id), &i16(xs.data), &i16(ys.data), i32(n), i32(cfg.x_bins), i32(cfg.y_bins), range.c(), cfg.item_spec(0, u32(cfg.flags)))
	} $else $if T is u16 {
		return C.ImPlot_PlotHistogram2D_U16Ptr(cstr(label_id), &u16(xs.data), &u16(ys.data), i32(n), i32(cfg.x_bins), i32(cfg.y_bins), range.c(), cfg.item_spec(0, u32(cfg.flags)))
	} $else $if T is i32 {
		return C.ImPlot_PlotHistogram2D_S32Ptr(cstr(label_id), &i32(xs.data), &i32(ys.data), i32(n), i32(cfg.x_bins), i32(cfg.y_bins), range.c(), cfg.item_spec(0, u32(cfg.flags)))
	} $else $if T is u32 {
		return C.ImPlot_PlotHistogram2D_U32Ptr(cstr(label_id), &u32(xs.data), &u32(ys.data), i32(n), i32(cfg.x_bins), i32(cfg.y_bins), range.c(), cfg.item_spec(0, u32(cfg.flags)))
	} $else $if T is i64 {
		return C.ImPlot_PlotHistogram2D_S64Ptr(cstr(label_id), xs.data, ys.data, i32(n), i32(cfg.x_bins), i32(cfg.y_bins), range.c(), cfg.item_spec(0, u32(cfg.flags)))
	} $else $if T is u64 {
		return C.ImPlot_PlotHistogram2D_U64Ptr(cstr(label_id), xs.data, ys.data, i32(n), i32(cfg.x_bins), i32(cfg.y_bins), range.c(), cfg.item_spec(0, u32(cfg.flags)))
	} $else $if T is int {
		return C.ImPlot_PlotHistogram2D_S64Ptr(cstr(label_id), xs.data, ys.data, i32(n), i32(cfg.x_bins), i32(cfg.y_bins), range.c(), cfg.item_spec(0, u32(cfg.flags)))
	} $else {
		$compile_error('imgui.plot: plot_histogram_2d takes []f32, []f64, []i8, []u8, []i16, []u16, []i32, []u32, []i64, []u64 or []int')
	}
	return 0
}

// plot_digital draws digital (on/off) data at the bottom of the plot; it does not follow y panning or zooming.
pub fn plot_digital[T](label_id string, xs []T, ys []T, cfg PlotDigitalCfg) {
	n := item_count(imin(xs.len, ys.len), int(sizeof(T)), cfg.stride)
	$if T is f32 {
		C.ImPlot_PlotDigital_FloatPtr(cstr(label_id), &f32(xs.data), &f32(ys.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is f64 {
		C.ImPlot_PlotDigital_doublePtr(cstr(label_id), &f64(xs.data), &f64(ys.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i8 {
		C.ImPlot_PlotDigital_S8Ptr(cstr(label_id), &i8(xs.data), &i8(ys.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u8 {
		C.ImPlot_PlotDigital_U8Ptr(cstr(label_id), &u8(xs.data), &u8(ys.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i16 {
		C.ImPlot_PlotDigital_S16Ptr(cstr(label_id), &i16(xs.data), &i16(ys.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u16 {
		C.ImPlot_PlotDigital_U16Ptr(cstr(label_id), &u16(xs.data), &u16(ys.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i32 {
		C.ImPlot_PlotDigital_S32Ptr(cstr(label_id), &i32(xs.data), &i32(ys.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u32 {
		C.ImPlot_PlotDigital_U32Ptr(cstr(label_id), &u32(xs.data), &u32(ys.data), i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is i64 {
		C.ImPlot_PlotDigital_S64Ptr(cstr(label_id), xs.data, ys.data, i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is u64 {
		C.ImPlot_PlotDigital_U64Ptr(cstr(label_id), xs.data, ys.data, i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else $if T is int {
		C.ImPlot_PlotDigital_S64Ptr(cstr(label_id), xs.data, ys.data, i32(n), cfg.item_spec(n, u32(cfg.flags)))
	} $else {
		$compile_error('imgui.plot: plot_digital takes []f32, []f64, []i8, []u8, []i16, []u16, []i32, []u32, []i64, []u64 or []int')
	}
}

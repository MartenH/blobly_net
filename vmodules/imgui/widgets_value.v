module imgui

import math

// Flag checkboxes, int radio buttons, Value() and the simple built-in plots.

// ---- checkbox flags and int radio buttons

// checkbox_flags is a checkbox that shows whether all bits of `flags_value` are set in
// `flags` (some of them: partially checked) and sets or clears them when clicked;
// returns true when clicked. Only the low 32 bits (a C int) take part; the others are
// kept.
pub fn checkbox_flags(label string, flags &int, flags_value int) bool {
	mut x := i32(*flags)
	clicked := C.igCheckboxFlags_IntPtr(cstr(label), &x, i32(flags_value))
	if clicked {
		unsafe {
			*flags = (*flags & ~int(0xffff_ffff)) | int(u32(x))
		}
	}
	return clicked
}

// checkbox_flags_u32 is checkbox_flags for unsigned flags.
pub fn checkbox_flags_u32(label string, flags &u32, flags_value u32) bool {
	return C.igCheckboxFlags_UintPtr(cstr(label), flags, flags_value)
}

// radio_button_int is a radio button that is active when `v` == `v_button` and sets
// `v` to `v_button` when clicked; returns true when clicked.
pub fn radio_button_int(label string, v &int, v_button int) bool {
	mut x := ints_in(v, 1)
	clicked := C.igRadioButton_IntPtr(cstr(label), &x[0], i32(v_button))
	ints_out(x, v, 1)
	return clicked
}

// ---- Value

// value_bool draws "prefix: true" or "prefix: false".
pub fn value_bool(prefix string, b bool) {
	C.igValue_Bool(cstr(prefix), b)
}

// value_int draws "prefix: v" (`v` as a C int, 32 bits).
pub fn value_int(prefix string, v int) {
	C.igValue_Int(cstr(prefix), i32(v))
}

// value_u32 draws "prefix: v". Dear ImGui prints it with "%d", so values above
// 0x7fffffff show as negative.
pub fn value_u32(prefix string, v u32) {
	C.igValue_Uint(cstr(prefix), v)
}

// ValueF32Cfg holds the options of value_f32().
@[params]
pub struct ValueF32Cfg {
pub:
	format string // printf format of the float, e.g. '%.1f' ('': '%.3f'); never untrusted input
}

// value_f32 draws "prefix: v".
pub fn value_f32(prefix string, v f32, cfg ValueF32Cfg) {
	C.igValue_Float(cstr(prefix), v, opt_cstr(cfg.format))
}

// ---- plots
//
// Dear ImGui draws value `(i + values_offset) % count` at position i; the wrappers take
// `values_offset` modulo the count first (so a negative offset counts from the end, and
// the getter only ever sees an index in 0 .. count-1) and draw at most
// `max_plot_count` values.

// max_plot_count is the most values a plot draws: Dear ImGui adds the offset to an
// index in C int arithmetic, which must not overflow.
pub const max_plot_count = int(max_i32 / 2)

// PlotGetter returns value `idx` (0 .. values_count-1) of a plot; `data` is the
// pointer given to plot_lines_getter / plot_histogram_getter. It must be a top-level
// function (not a closure) and must not panic.
pub type PlotGetter = fn (data voidptr, idx i32) f32

// PlotCfg holds the options of plot_lines() and plot_histogram().
@[params]
pub struct PlotCfg {
pub:
	values_offset int    // index of the first value drawn (for ring buffers), modulo the count
	overlay_text  string // text drawn over the plot
	scale_min     f32 = math.max_f32 // max_f32: the smallest value
	scale_max     f32 = math.max_f32 // max_f32: the largest value
	graph_size    Vec2 // 0: the item width and a default height
	stride        int = 4 // bytes from one value to the next: 4 * n plots every n-th value
}

// PlotGetterCfg holds the options of plot_lines_getter() and plot_histogram_getter().
@[params]
pub struct PlotGetterCfg {
pub:
	values_offset int    // index of the first value drawn (for ring buffers), modulo the count
	overlay_text  string // text drawn over the plot
	scale_min     f32 = math.max_f32 // max_f32: the smallest value
	scale_max     f32 = math.max_f32 // max_f32: the largest value
	graph_size    Vec2 // 0: the item width and a default height
}

// plot_count is the number of values of `values` that a plot with `stride` bytes per
// value reads (the values at 0, step, 2 * step, ... below values.len), at most
// max_plot_count. It panics when `stride` is not a positive multiple of 4 that fits a C
// int.
fn plot_count(values []f32, stride int) int {
	if stride <= 0 || stride % 4 != 0 || stride > max_i32 {
		panic('imgui: plot stride must be a positive multiple of 4, not ${stride}')
	}
	step := stride / 4
	return clamp_plot_count((values.len + step - 1) / step)
}

// clamp_plot_count limits `count` to 0 .. max_plot_count.
fn clamp_plot_count(count int) int {
	return if count < 0 {
		0
	} else if count > max_plot_count {
		max_plot_count
	} else {
		count
	}
}

// plot_offset is `offset` modulo `count`, in 0 .. count-1 (0 when count is 0).
fn plot_offset(offset int, count int) int {
	if count <= 0 {
		return 0
	}
	return ((offset % count) + count) % count
}

// plot_lines draws `values` as a line graph. It panics when `cfg.stride` is not a
// positive multiple of 4.
pub fn plot_lines(label string, values []f32, cfg PlotCfg) {
	n := plot_count(values, cfg.stride)
	C.igPlotLines_FloatPtr(cstr(label), values.data, i32(n), i32(plot_offset(cfg.values_offset,
		n)), opt_cstr(cfg.overlay_text), cfg.scale_min, cfg.scale_max, cfg.graph_size.c(),
		i32(cfg.stride))
}

// plot_lines_getter draws `values_count` values (at most max_plot_count) returned by
// `getter` as a line graph.
pub fn plot_lines_getter(label string, getter PlotGetter, data voidptr, values_count int, cfg PlotGetterCfg) {
	n := clamp_plot_count(values_count)
	C.igPlotLines_FnFloatPtr(cstr(label), voidptr(getter), data, i32(n), i32(plot_offset(cfg.values_offset,
		n)), opt_cstr(cfg.overlay_text), cfg.scale_min, cfg.scale_max, cfg.graph_size.c())
}

// plot_histogram draws `values` as a bar graph (the values are the bar heights). It
// panics when `cfg.stride` is not a positive multiple of 4.
pub fn plot_histogram(label string, values []f32, cfg PlotCfg) {
	n := plot_count(values, cfg.stride)
	C.igPlotHistogram_FloatPtr(cstr(label), values.data, i32(n), i32(plot_offset(cfg.values_offset,
		n)), opt_cstr(cfg.overlay_text), cfg.scale_min, cfg.scale_max, cfg.graph_size.c(),
		i32(cfg.stride))
}

// plot_histogram_getter draws `values_count` values (at most max_plot_count) returned by
// `getter` as a bar graph.
pub fn plot_histogram_getter(label string, getter PlotGetter, data voidptr, values_count int, cfg PlotGetterCfg) {
	n := clamp_plot_count(values_count)
	C.igPlotHistogram_FnFloatPtr(cstr(label), voidptr(getter), data, i32(n), i32(plot_offset(cfg.values_offset,
		n)), opt_cstr(cfg.overlay_text), cfg.scale_min, cfg.scale_max, cfg.graph_size.c())
}

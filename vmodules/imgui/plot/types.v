module plot

import imgui

// Value types (ImPlotPoint, ImPlotRange, ImPlotRect, ImPlotSpec), the special "auto"
// values, the callback types and the string helpers of module imgui.plot.

// auto_col is IMPLOT_AUTO_COL: a colour ImPlot picks itself (the next colormap colour,
// or the style colour a tool defaults to).
pub const auto_col = imgui.Vec4{0, 0, 0, -1}

// axis_auto is IMPLOT_AUTO as an axis: the current x or y axis of the plot.
pub const axis_auto = auto_axis()

// colormap_auto is IMPLOT_AUTO as a colormap: the current colormap.
pub const colormap_auto = auto_colormap()

fn auto_axis() Axis {
	v := i32(-1)
	return unsafe { Axis(v) }
}

fn auto_colormap() Colormap {
	v := i32(-1)
	return unsafe { Colormap(v) }
}

// Point is a position in plot coordinates (ImPlotPoint), laid out like it.
pub struct Point {
pub mut:
	x f64
	y f64
}

// point returns Point{x, y}.
pub fn point(x f64, y f64) Point {
	return Point{x, y}
}

// c converts to cimplot's ImPlotPoint.
pub fn (p Point) c() C.ImPlotPoint_c {
	return C.ImPlotPoint_c{
		x: p.x
		y: p.y
	}
}

// from_c converts an ImPlotPoint.
pub fn Point.from_c(p C.ImPlotPoint_c) Point {
	return Point{p.x, p.y}
}

// Range is a min/max interval (ImPlotRange). The zero Range means "automatic" where
// ImPlot takes one as an option (histograms).
pub struct Range {
pub mut:
	min f64
	max f64
}

// c converts to cimplot's ImPlotRange.
pub fn (r Range) c() C.ImPlotRange_c {
	return C.ImPlotRange_c{
		Min: r.min
		Max: r.max
	}
}

// from_c converts an ImPlotRange.
pub fn Range.from_c(r C.ImPlotRange_c) Range {
	return Range{r.Min, r.Max}
}

// contains reports whether min <= value <= max (ImPlotRange::Contains).
pub fn (r Range) contains(value f64) bool {
	c := r.c()
	return C.ImPlotRange_Contains(&c, value)
}

// size is max - min (ImPlotRange::Size).
pub fn (r Range) size() f64 {
	c := r.c()
	return C.ImPlotRange_Size(&c)
}

// clamp limits `value` to min..max (ImPlotRange::Clamp).
pub fn (r Range) clamp(value f64) f64 {
	c := r.c()
	return C.ImPlotRange_Clamp(&c, value)
}

// Rect is an x range and a y range (ImPlotRect): plot limits, selections, histogram
// ranges. The zero Rect means "automatic" where ImPlot takes one as an option.
pub struct Rect {
pub mut:
	x Range
	y Range
}

// rect returns the Rect x_min..x_max, y_min..y_max.
pub fn rect(x_min f64, x_max f64, y_min f64, y_max f64) Rect {
	return Rect{Range{x_min, x_max}, Range{y_min, y_max}}
}

// c converts to cimplot's ImPlotRect.
pub fn (r Rect) c() C.ImPlotRect_c {
	return C.ImPlotRect_c{
		X: r.x.c()
		Y: r.y.c()
	}
}

// from_c converts an ImPlotRect.
pub fn Rect.from_c(r C.ImPlotRect_c) Rect {
	return Rect{Range.from_c(r.X), Range.from_c(r.Y)}
}

// contains reports whether `p` is inside the rectangle, edges included
// (ImPlotRect::Contains).
pub fn (r Rect) contains(p Point) bool {
	c := r.c()
	return C.ImPlotRect_Contains_PlotPoint(&c, p.c())
}

// contains_f64 is contains() for the point (x, y) (ImPlotRect::Contains).
pub fn (r Rect) contains_f64(x f64, y f64) bool {
	c := r.c()
	return C.ImPlotRect_Contains_double(&c, x, y)
}

// size returns the width (x) and height (y) of the rectangle (ImPlotRect::Size).
pub fn (r Rect) size() Point {
	c := r.c()
	return Point.from_c(C.ImPlotRect_Size(&c))
}

// clamp moves `p` to the nearest point inside the rectangle (ImPlotRect::Clamp).
pub fn (r Rect) clamp(p Point) Point {
	c := r.c()
	return Point.from_c(C.ImPlotRect_Clamp_PlotPoint(&c, p.c()))
}

// clamp_f64 is clamp() for the point (x, y) (ImPlotRect::Clamp).
pub fn (r Rect) clamp_f64(x f64, y f64) Point {
	c := r.c()
	return Point.from_c(C.ImPlotRect_Clamp_double(&c, x, y))
}

// min is the corner (x.min, y.min) (ImPlotRect::Min).
pub fn (r Rect) min() Point {
	c := r.c()
	return Point.from_c(C.ImPlotRect_Min(&c))
}

// max is the corner (x.max, y.max) (ImPlotRect::Max).
pub fn (r Rect) max() Point {
	c := r.c()
	return Point.from_c(C.ImPlotRect_Max(&c))
}

// Spec is the style and data layout of a plot item (ImPlotSpec), with ImPlotSpec's
// defaults. Every plot_* option struct embeds it, so its fields can be given directly:
// `plot.plot_line('y', ys, line_color: red, line_weight: 2, marker: .circle)`.
//
// The per-point arrays (line_colors, fill_colors, marker_sizes, marker_line_colors,
// marker_fill_colors) are optional; when set they must have an entry for every point
// the item draws (the plot functions panic otherwise). Packed colours are ImU32
// (imgui.Vec4.u32()).
pub struct Spec {
pub mut:
	line_color         imgui.Vec4 = auto_col // lines and bar edges; auto_col: from the colormap
	line_colors        []u32 // a colour per line segment (overrides line_color)
	line_weight        f32        = 1        // in pixels: lines, bar edges, marker edges
	fill_color         imgui.Vec4 = auto_col // shaded regions and bar faces
	fill_colors        []u32 // a colour per fill (overrides fill_color)
	fill_alpha         f32    = 1     // alpha multiplier of the fill and marker fill colours
	marker             Marker = .none // .auto: the next unused marker
	marker_size        f32    = 4     // radius in pixels
	marker_sizes       []f32 // a size per marker (overrides marker_size)
	marker_line_color  imgui.Vec4 = auto_col // marker edges; auto_col: line_color
	marker_line_colors []u32 // a colour per marker edge
	marker_fill_color  imgui.Vec4 = auto_col // marker faces; auto_col: line_color
	marker_fill_colors []u32 // a colour per marker face
	size               f32 = 4 // error bar whisker and digital bar size, in pixels
	offset             int // index of the first point (the data wraps around)
	stride             int = -1 // bytes from one value to the next; -1: the element size
	item_flags         ItemFlags // flags of every item kind; each plot_* function adds its own
}

// c converts to cimplot's ImPlotSpec. The arrays are referenced, not copied: the
// result is valid while the Spec's arrays are.
pub fn (s &Spec) c() C.ImPlotSpec_c {
	return C.ImPlotSpec_c{
		LineColor:        s.line_color.c()
		LineColors:       slice_ptr(s.line_colors)
		LineWeight:       s.line_weight
		FillColor:        s.fill_color.c()
		FillColors:       slice_ptr(s.fill_colors)
		FillAlpha:        s.fill_alpha
		Marker:           s.marker
		MarkerSize:       s.marker_size
		MarkerSizes:      unsafe { &f32(slice_ptr(s.marker_sizes)) }
		MarkerLineColor:  s.marker_line_color.c()
		MarkerLineColors: slice_ptr(s.marker_line_colors)
		MarkerFillColor:  s.marker_fill_color.c()
		MarkerFillColors: slice_ptr(s.marker_fill_colors)
		Size:             s.size
		Offset:           i32(s.offset)
		Stride:           i32(s.stride)
		Flags:            s.item_flags
	}
}

// copy_scalars sets the fields of `s` that are not arrays from `c`.
fn (mut s Spec) copy_scalars(c C.ImPlotSpec_c) {
	s.line_color = imgui.Vec4.from_c(c.LineColor)
	s.line_weight = c.LineWeight
	s.fill_color = imgui.Vec4.from_c(c.FillColor)
	s.fill_alpha = c.FillAlpha
	s.marker = c.Marker
	s.marker_size = c.MarkerSize
	s.marker_line_color = imgui.Vec4.from_c(c.MarkerLineColor)
	s.marker_fill_color = imgui.Vec4.from_c(c.MarkerFillColor)
	s.size = c.Size
	s.offset = int(c.Offset)
	s.stride = int(c.Stride)
	s.item_flags = c.Flags
}

// set_prop sets property `prop` from a number, like ImPlotSpec::SetProp(prop, v):
// colours (line_color, ...) take a packed ImU32 colour, marker a Marker value, flags
// the item flags. T is any of f32, f64, i8, u8, i16, u16, i32, u32, i64, u64, int.
// An array property (line_colors, marker_sizes, ...) panics; use set_prop_colors and
// set_prop_sizes for those.
pub fn (mut s Spec) set_prop[T](prop Prop, v T) {
	if prop in [.line_colors, .fill_colors, .marker_sizes, .marker_line_colors, .marker_fill_colors] {
		panic('imgui.plot: Spec.set_prop: ${prop} is an array; use set_prop_colors or set_prop_sizes')
	}
	mut c := s.c()
	$if T is f32 {
		C.ImPlotSpec_SetProp_Float(&c, prop, v)
	} $else $if T is f64 {
		C.ImPlotSpec_SetProp_double(&c, prop, v)
	} $else $if T is i8 {
		C.ImPlotSpec_SetProp_S8(&c, prop, v)
	} $else $if T is u8 {
		C.ImPlotSpec_SetProp_U8(&c, prop, v)
	} $else $if T is i16 {
		C.ImPlotSpec_SetProp_S16(&c, prop, v)
	} $else $if T is u16 {
		C.ImPlotSpec_SetProp_U16(&c, prop, v)
	} $else $if T is i32 {
		C.ImPlotSpec_SetProp_S32(&c, prop, v)
	} $else $if T is u32 {
		C.ImPlotSpec_SetProp_U32(&c, prop, v)
	} $else $if T is i64 {
		C.ImPlotSpec_SetProp_S64(&c, prop, v)
	} $else $if T is u64 {
		C.ImPlotSpec_SetProp_U64(&c, prop, v)
	} $else $if T is int {
		C.ImPlotSpec_SetProp_S64(&c, prop, i64(v))
	} $else {
		$compile_error('imgui.plot: Spec.set_prop takes f32, f64, i8, u8, i16, u16, i32, u32, i64, u64 or int')
	}
	s.copy_scalars(c)
}

// set_prop_vec4 sets the colour property `prop` (line_color, fill_color,
// marker_line_color or marker_fill_color) from a Vec4 (ImPlotSpec::SetProp).
pub fn (mut s Spec) set_prop_vec4(prop Prop, v imgui.Vec4) {
	mut c := s.c()
	C.ImPlotSpec_SetProp_Vec4(&c, prop, v.c())
	s.copy_scalars(c)
}

// set_prop_colors sets the per-point colour array `prop` (line_colors, fill_colors,
// marker_line_colors or marker_fill_colors) to `cols` (ImPlotSpec::SetProp with an
// ImU32 pointer). The Spec keeps a reference to `cols`.
pub fn (mut s Spec) set_prop_colors(prop Prop, cols []u32) {
	mut c := s.c()
	C.ImPlotSpec_SetProp_U32Ptr(&c, prop, slice_ptr(cols)) // asserts that prop is one of them
	match prop {
		.line_colors { s.line_colors = cols }
		.fill_colors { s.fill_colors = cols }
		.marker_line_colors { s.marker_line_colors = cols }
		.marker_fill_colors { s.marker_fill_colors = cols }
		else {}
	}
}

// set_prop_sizes sets the per-marker size array (prop .marker_sizes) to `sizes`
// (ImPlotSpec::SetProp with a float pointer). The Spec keeps a reference to `sizes`.
pub fn (mut s Spec) set_prop_sizes(prop Prop, sizes []f32) {
	mut c := s.c()
	C.ImPlotSpec_SetProp_FloatPtr(&c, prop, unsafe { &f32(slice_ptr(sizes)) }) // asserts prop
	if prop == .marker_sizes {
		s.marker_sizes = sizes
	}
}

// item_spec is the ImPlotSpec of an item with `n` points and the item kind's `flags`.
// It checks that the per-point arrays cover the points.
fn (s &Spec) item_spec(n int, flags u32) C.ImPlotSpec_c {
	check_per_point('line_colors', s.line_colors.len, n)
	check_per_point('fill_colors', s.fill_colors.len, n)
	check_per_point('marker_sizes', s.marker_sizes.len, n)
	check_per_point('marker_line_colors', s.marker_line_colors.len, n)
	check_per_point('marker_fill_colors', s.marker_fill_colors.len, n)
	mut c := s.c()
	c.Flags = unsafe { ItemFlags(u32(s.item_flags) | flags) }
	return c
}

fn check_per_point(name string, len int, n int) {
	if len > 0 && len < n {
		panic('imgui.plot: Spec.${name} has ${len} entries for ${n} points')
	}
}

// slice_ptr is the data of `a`, or nil when it is empty.
fn slice_ptr[T](a []T) &u32 {
	if a.len == 0 {
		return unsafe { nil }
	}
	return unsafe { &u32(a.data) }
}

// item_count is how many values of `size` bytes ImPlot may read from an array of
// `len` of them with `stride` bytes between values (-1: `size`), so that it never
// reads past the end.
fn item_count(len int, size int, stride int) int {
	if stride == -1 || stride == size || len == 0 {
		return len
	}
	if stride < 0 {
		panic('imgui.plot: Spec.stride must be -1 (the element size) or >= 0, not ${stride}')
	}
	if stride == 0 {
		return len
	}
	return (len * size - size) / stride + 1
}

// Getter returns point `idx` of a data set (ImPlotGetter), for the plot_*_g functions.
// It must be a top-level function (not a closure): ImPlot calls it from C. It must not
// panic.
pub type Getter = fn (idx i32, user_data voidptr) Point

// Formatter writes the label of `value` into `buff` (at most `size` bytes, NUL
// included) and returns its length (ImPlotFormatter). See format_into(). It must be a
// top-level function (not a closure) and must not panic.
pub type Formatter = fn (value f64, buff &char, size i32, user_data voidptr) i32

// Transform maps a value to or from an axis scale (ImPlotTransform). It must be a
// top-level function (not a closure) and must not panic.
pub type Transform = fn (value f64, user_data voidptr) f64

// format_into copies `s` into the C buffer `buff` of `size` bytes, truncated to fit,
// with a terminating NUL, and returns the number of bytes copied: the body of a
// Formatter.
pub fn format_into(buff &char, size i32, s string) i32 {
	if size <= 0 || buff == unsafe { nil } {
		return 0
	}
	n := if s.len < int(size) { s.len } else { int(size) - 1 }
	unsafe {
		vmemcpy(buff, s.str, n)
		buff[n] = 0
	}
	return i32(n)
}

// cstr returns the C view of a V string (NUL-terminated), for labels and ids that
// ImPlot only reads during the call.
@[inline]
fn cstr(s string) &char {
	return &char(s.str)
}

// opt_cstr is nil for '' (ImPlot's "no string").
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

// c_strings is the array of C strings of `ss`, for ImPlot's `const char* const[]`.
fn c_strings(ss []string) []&char {
	return ss.map(&char(it.str))
}

// fn_ptr passes a V callback to a C function pointer parameter (declared voidptr in the
// raw binding). V would pass `voidptr(f)` with the callback's own C type, which gcc
// rejects where the return types are distinct structs (plot.Point, ImPlotPoint_c) of
// the same layout.
@[inline]
fn fn_ptr(f voidptr) voidptr {
	return f
}

module plot

import imgui

// Styling, colormaps, input mapping and the built-in tool windows.

// style returns ImPlot's style (ImPlotStyle, owned by the context), for lasting changes
// to sizes and colours (GetStyle).
pub fn style() &C.ImPlotStyle {
	return C.ImPlot_GetStyle()
}

// StyleColorsCfg is for the style_colors_* functions.
@[params]
pub struct StyleColorsCfg {
pub:
	dst &C.ImPlotStyle = unsafe { nil } // nil: the current style
}

// default_style returns a copy of ImPlot's default style (ImPlotStyle::ImPlotStyle()):
// its sizes and the colours of style_colors_auto(). Copy it into style() to reset the
// style, or give it to show_style_editor(ref:).
pub fn default_style() C.ImPlotStyle {
	p := C.ImPlotStyle_ImPlotStyle()
	s := *p
	C.ImPlotStyle_destroy(p)
	return s
}

// style_colors_auto makes the plot colours follow the Dear ImGui style (the default).
pub fn style_colors_auto(cfg StyleColorsCfg) {
	C.ImPlot_StyleColorsAuto(cfg.dst)
}

// style_colors_classic sets plot colours that match Dear ImGui's classic theme.
pub fn style_colors_classic(cfg StyleColorsCfg) {
	C.ImPlot_StyleColorsClassic(cfg.dst)
}

// style_colors_dark sets plot colours that match Dear ImGui's dark theme.
pub fn style_colors_dark(cfg StyleColorsCfg) {
	C.ImPlot_StyleColorsDark(cfg.dst)
}

// style_colors_light sets plot colours that match Dear ImGui's light theme.
pub fn style_colors_light(cfg StyleColorsCfg) {
	C.ImPlot_StyleColorsLight(cfg.dst)
}

// push_style_color changes style colour `idx` until pop_style_color().
pub fn push_style_color(idx Col, col imgui.Vec4) {
	C.ImPlot_PushStyleColor_Vec4(idx, col.c())
}

// push_style_color_u32 is push_style_color() with a packed ImU32 colour.
pub fn push_style_color_u32(idx Col, col u32) {
	C.ImPlot_PushStyleColor_U32(idx, col)
}

// PopCfg is for pop_style_color, pop_style_var and pop_colormap.
@[params]
pub struct PopCfg {
pub:
	count int = 1 // how many pushes to undo
}

// pop_style_color undoes push_style_color() calls.
pub fn pop_style_color(cfg PopCfg) {
	C.ImPlot_PopStyleColor(i32(cfg.count))
}

// push_style_var changes the f32 style variable `idx` until pop_style_var().
pub fn push_style_var(idx StyleVar, v f32) {
	C.ImPlot_PushStyleVar_Float(idx, v)
}

// push_style_var_int changes the int style variable `idx` until pop_style_var().
pub fn push_style_var_int(idx StyleVar, v int) {
	C.ImPlot_PushStyleVar_Int(idx, i32(v))
}

// push_style_var_vec2 changes the Vec2 style variable `idx` until pop_style_var().
pub fn push_style_var_vec2(idx StyleVar, v imgui.Vec2) {
	C.ImPlot_PushStyleVar_Vec2(idx, v.c())
}

// pop_style_var undoes push_style_var*() calls.
pub fn pop_style_var(cfg PopCfg) {
	C.ImPlot_PopStyleVar(i32(cfg.count))
}

// last_item_color is the colour of the last plotted item (its legend icon colour).
pub fn last_item_color() imgui.Vec4 {
	return imgui.Vec4.from_c(C.ImPlot_GetLastItemColor())
}

// style_color_name is the name of style colour `idx` ('FrameBg', ...).
pub fn style_color_name(idx Col) string {
	return vstring(C.ImPlot_GetStyleColorName(idx))
}

// marker_name is the name of marker `m` ('Circle', ...).
pub fn marker_name(m Marker) string {
	return vstring(C.ImPlot_GetMarkerName(m))
}

// next_marker returns the next marker of the current plot and advances to the one
// after it (call it between begin_plot() and end_plot()).
pub fn next_marker() Marker {
	return C.ImPlot_NextMarker()
}

// ---- colormaps

// AddColormapCfg is for add_colormap and add_colormap_u32.
@[params]
pub struct AddColormapCfg {
pub:
	qual bool = true // qualitative (discrete colours); false: interpolated between them
}

// add_colormap adds the colormap `name` (unique) with at least 2 colours and returns
// its index. ImPlot copies the name and the colours.
pub fn add_colormap(name string, cols []imgui.Vec4, cfg AddColormapCfg) Colormap {
	check_colormap(name, cols.len)
	return C.ImPlot_AddColormap_Vec4Ptr(cstr(name), unsafe { &C.ImVec4_c(cols.data) },
		i32(cols.len), cfg.qual)
}

// add_colormap_u32 is add_colormap() with packed ImU32 colours.
pub fn add_colormap_u32(name string, cols []u32, cfg AddColormapCfg) Colormap {
	check_colormap(name, cols.len)
	return C.ImPlot_AddColormap_U32Ptr(cstr(name), unsafe { &u32(cols.data) }, i32(cols.len),
		cfg.qual)
}

fn check_colormap(name string, n int) {
	if n < 2 {
		panic('imgui.plot: colormap `${name}` needs at least 2 colours, not ${n}')
	}
	if C.ImPlot_GetColormapIndex(cstr(name)) != auto_colormap() {
		panic('imgui.plot: a colormap named `${name}` exists already')
	}
}

// colormap_count is the number of colormaps (built-in and added).
pub fn colormap_count() int {
	return C.ImPlot_GetColormapCount()
}

// colormap_name is the name of colormap `cmap` ('' when there is none); colormap_auto
// names the current colormap.
pub fn colormap_name(cmap Colormap) string {
	mut c := cmap
	if c == colormap_auto {
		c = style().Colormap
	}
	if int(c) < 0 {
		return '' // ImPlot only checks the upper bound
	}
	return vstring(C.ImPlot_GetColormapName(c))
}

// colormap_index is the colormap named `name`, or colormap_auto when there is none.
pub fn colormap_index(name string) Colormap {
	return C.ImPlot_GetColormapIndex(cstr(name))
}

// push_colormap makes `cmap` the current colormap until pop_colormap().
pub fn push_colormap(cmap Colormap) {
	C.ImPlot_PushColormap_PlotColormap(cmap)
}

// push_colormap_by_name makes the colormap named `name` current until pop_colormap().
// It panics when there is none.
pub fn push_colormap_by_name(name string) {
	if C.ImPlot_GetColormapIndex(cstr(name)) == auto_colormap() {
		panic('imgui.plot: no colormap named `${name}`')
	}
	C.ImPlot_PushColormap_Str(cstr(name))
}

// pop_colormap undoes push_colormap*() calls.
pub fn pop_colormap(cfg PopCfg) {
	C.ImPlot_PopColormap(i32(cfg.count))
}

// next_colormap_color returns the next colour of the current colormap and advances the
// plot's colour (call it between begin_plot() and end_plot()).
pub fn next_colormap_color() imgui.Vec4 {
	return imgui.Vec4.from_c(C.ImPlot_NextColormapColor())
}

// ColormapCfg selects a colormap; colormap_auto: the current one.
@[params]
pub struct ColormapCfg {
pub:
	cmap Colormap = colormap_auto
}

// colormap_size is the number of colours of the colormap.
pub fn colormap_size(cfg ColormapCfg) int {
	return C.ImPlot_GetColormapSize(cfg.cmap)
}

// colormap_color is colour `idx` (>= 0, taken modulo the size) of the colormap.
pub fn colormap_color(idx int, cfg ColormapCfg) imgui.Vec4 {
	return imgui.Vec4.from_c(C.ImPlot_GetColormapColor(i32(idx), cfg.cmap))
}

// sample_colormap is the colour at `t` (0..1) of the colormap.
pub fn sample_colormap(t f32, cfg ColormapCfg) imgui.Vec4 {
	return imgui.Vec4.from_c(C.ImPlot_SampleColormap(t, cfg.cmap))
}

// ColormapScaleCfg holds the options of colormap_scale().
@[params]
pub struct ColormapScaleCfg {
pub:
	size imgui.Vec2 // 0: automatic
	// format is the printf format of the tick labels, applied to one f64. Never from
	// untrusted input.
	format string = '%g'
	flags  ColormapScaleFlags
	cmap   Colormap = colormap_auto
}

// colormap_scale shows a vertical colour scale for the values scale_min..scale_max.
pub fn colormap_scale(label string, scale_min f64, scale_max f64, cfg ColormapScaleCfg) {
	C.ImPlot_ColormapScale(cstr(label), scale_min, scale_max, cfg.size.c(), cstr(cfg.format),
		cfg.flags, cfg.cmap)
}

// ColormapSliderCfg holds the options of colormap_slider().
@[params]
pub struct ColormapSliderCfg {
pub:
	// format is the printf format of the value, applied to one f32 ('': none). Never
	// from untrusted input.
	format string
	cmap   Colormap = colormap_auto
}

// colormap_slider shows a slider for `t` (0..1) over the colormap's gradient. It
// returns whether `t` changed and the colour at `t`.
pub fn colormap_slider(label string, t &f32, cfg ColormapSliderCfg) (bool, imgui.Vec4) {
	mut out := C.ImVec4_c{}
	changed := C.ImPlot_ColormapSlider(cstr(label), t, &out, cstr(cfg.format), cfg.cmap)
	return changed, imgui.Vec4.from_c(out)
}

// ColormapButtonCfg holds the options of colormap_button().
@[params]
pub struct ColormapButtonCfg {
pub:
	size imgui.Vec2 // 0: automatic
	cmap Colormap = colormap_auto
}

// colormap_button shows a button with the colormap's gradient; true when clicked.
pub fn colormap_button(label string, cfg ColormapButtonCfg) bool {
	return C.ImPlot_ColormapButton(cstr(label), cfg.size.c(), cfg.cmap)
}

// BustColorCacheCfg holds the options of bust_color_cache().
@[params]
pub struct BustColorCacheCfg {
pub:
	plot_title_id string // '': every plot
}

// bust_color_cache makes the items of plot `plot_title_id` (in the current id scope)
// take their colours from the colormap again, after a colormap change.
pub fn bust_color_cache(cfg BustColorCacheCfg) {
	C.ImPlot_BustColorCache(opt_cstr(cfg.plot_title_id))
}

// ---- input mapping

// input_map returns the mouse and modifier mapping of ImPlot's controls (owned by the
// context), for lasting changes (GetInputMap).
pub fn input_map() &C.ImPlotInputMap {
	return C.ImPlot_GetInputMap()
}

// InputMapCfg is for map_input_default and map_input_reverse.
@[params]
pub struct InputMapCfg {
pub:
	dst &C.ImPlotInputMap = unsafe { nil } // nil: the current input map
}

// map_input_default sets the default controls: pan with the left button, box select
// with the right one, fit by double-clicking left, context menus on right click.
pub fn map_input_default(cfg InputMapCfg) {
	C.ImPlot_MapInputDefault(cfg.dst)
}

// map_input_reverse swaps panning and box selection: pan with the right button, box
// select with the left one.
pub fn map_input_reverse(cfg InputMapCfg) {
	C.ImPlot_MapInputReverse(cfg.dst)
}

// ---- miscellaneous

// item_icon draws a legend-like icon of colour `col` (for lists next to plots).
pub fn item_icon(col imgui.Vec4) {
	C.ImPlot_ItemIcon_Vec4(col.c())
}

// item_icon_u32 is item_icon() with a packed ImU32 colour.
pub fn item_icon_u32(col u32) {
	C.ImPlot_ItemIcon_U32(col)
}

// colormap_icon draws an icon with the colours of colormap `cmap`.
pub fn colormap_icon(cmap Colormap) {
	C.ImPlot_ColormapIcon(cmap)
}

// plot_draw_list is the draw list of the current plot, for custom drawing in plot
// coordinates (plot_to_pixels()) (GetPlotDrawList).
pub fn plot_draw_list() &C.ImDrawList {
	return C.ImPlot_GetPlotDrawList()
}

// PushPlotClipRectCfg holds the options of push_plot_clip_rect().
@[params]
pub struct PushPlotClipRectCfg {
pub:
	expand f32 // pixels to grow (> 0) or shrink (< 0) the plot area by
}

// push_plot_clip_rect clips drawing to the plot area until pop_plot_clip_rect().
pub fn push_plot_clip_rect(cfg PushPlotClipRectCfg) {
	C.ImPlot_PushPlotClipRect(cfg.expand)
}

// pop_plot_clip_rect undoes push_plot_clip_rect().
pub fn pop_plot_clip_rect() {
	C.ImPlot_PopPlotClipRect()
}

// show_style_selector shows a combo box of ImPlot's style presets; true when one was
// picked.
pub fn show_style_selector(label string) bool {
	return C.ImPlot_ShowStyleSelector(cstr(label))
}

// show_colormap_selector shows a combo box of the colormaps; true when one was picked
// (it becomes the style's colormap).
pub fn show_colormap_selector(label string) bool {
	return C.ImPlot_ShowColormapSelector(cstr(label))
}

// show_input_map_selector shows a combo box of the input mappings; true when one was
// picked.
pub fn show_input_map_selector(label string) bool {
	return C.ImPlot_ShowInputMapSelector(cstr(label))
}

// ShowStyleEditorCfg holds the options of show_style_editor().
@[params]
pub struct ShowStyleEditorCfg {
pub:
	// ref is the style that "Revert" restores; nil: the style as it was when the editor
	// was first shown (ImPlot saves a copy then).
	ref &C.ImPlotStyle = unsafe { nil }
}

// show_style_editor shows ImPlot's style editor (inside the current window).
pub fn show_style_editor(cfg ShowStyleEditorCfg) {
	C.ImPlot_ShowStyleEditor(cfg.ref)
}

// show_user_guide shows ImPlot's help text for users (inside the current window).
pub fn show_user_guide() {
	C.ImPlot_ShowUserGuide()
}

// show_metrics_window shows ImPlot's metrics and debugging window.
pub fn show_metrics_window() {
	C.ImPlot_ShowMetricsWindow(unsafe { nil })
}

// show_metrics_window_closable is show_metrics_window() with a close button that sets
// `open` to false.
pub fn show_metrics_window_closable(open &bool) {
	C.ImPlot_ShowMetricsWindow(open)
}

// show_demo_window shows ImPlot's demo window.
pub fn show_demo_window() {
	C.ImPlot_ShowDemoWindow(unsafe { nil })
}

// show_demo_window_closable is show_demo_window() with a close button that sets `open`
// to false.
pub fn show_demo_window_closable(open &bool) {
	C.ImPlot_ShowDemoWindow(open)
}

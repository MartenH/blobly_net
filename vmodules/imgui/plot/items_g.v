module plot

import imgui

// Plot items from getter callbacks, images, text and legend-only entries.
//
// The plot_*_g functions take a Getter (a top-level V function, not a closure) that
// returns point `idx` of `count` points, and `data`, passed to it unchanged. cimplot's
// `*G_LJ` variants (the same with an out-parameter getter) are not wrapped: they keep
// the getter in a global variable, and plot_*_g does what they do.

// plot_line_g draws a line through the `count` points of `getter` (PlotLineG).
pub fn plot_line_g(label_id string, getter Getter, data voidptr, count int, cfg PlotLineXyCfg) {
	C.ImPlot_PlotLineG(cstr(label_id), fn_ptr(getter), data, i32(count), cfg.item_spec(count,
		u32(cfg.flags)))
}

// plot_scatter_g draws a marker at each of the `count` points of `getter` (PlotScatterG).
pub fn plot_scatter_g(label_id string, getter Getter, data voidptr, count int, cfg PlotScatterXyCfg) {
	C.ImPlot_PlotScatterG(cstr(label_id), fn_ptr(getter), data, i32(count), cfg.item_spec(count,
		u32(cfg.flags)))
}

// plot_stairs_g draws a staircase through the `count` points of `getter` (PlotStairsG).
pub fn plot_stairs_g(label_id string, getter Getter, data voidptr, count int, cfg PlotStairsXyCfg) {
	C.ImPlot_PlotStairsG(cstr(label_id), fn_ptr(getter), data, i32(count), cfg.item_spec(count,
		u32(cfg.flags)))
}

// plot_shaded_g fills the region between the lines of `getter1` and `getter2` (`count`
// points each) (PlotShadedG).
pub fn plot_shaded_g(label_id string, getter1 Getter, data1 voidptr, getter2 Getter, data2 voidptr, count int, cfg PlotShadedBetweenCfg) {
	C.ImPlot_PlotShadedG(cstr(label_id), fn_ptr(getter1), data1, fn_ptr(getter2), data2,
		i32(count), cfg.item_spec(count, u32(cfg.flags)))
}

// plot_bars_g draws a bar of width `bar_size` (plot units) at each of the `count` points
// of `getter` (PlotBarsG).
pub fn plot_bars_g(label_id string, getter Getter, data voidptr, count int, bar_size f64, cfg PlotBarsXyCfg) {
	C.ImPlot_PlotBarsG(cstr(label_id), fn_ptr(getter), data, i32(count), bar_size,
		cfg.item_spec(count, u32(cfg.flags)))
}

// plot_digital_g draws digital data from the `count` points of `getter` (PlotDigitalG).
pub fn plot_digital_g(label_id string, getter Getter, data voidptr, count int, cfg PlotDigitalCfg) {
	C.ImPlot_PlotDigitalG(cstr(label_id), fn_ptr(getter), data, i32(count), cfg.item_spec(count,
		u32(cfg.flags)))
}

// plot_image draws texture `tex` (as for imgui.image(): a renderer texture id, e.g.
// `imgui.texture_ref(id)` or a host Texture's ref(), or a texture Dear ImGui manages)
// between the plot coordinates bounds_min and bounds_max (y up).
pub fn plot_image(label_id string, tex imgui.TextureRef, bounds_min Point, bounds_max Point, cfg PlotImageCfg) {
	C.ImPlot_PlotImage(cstr(label_id), tex.c(), bounds_min.c(), bounds_max.c(), cfg.uv0.c(),
		cfg.uv1.c(), cfg.tint_col.c(), cfg.item_spec(0, u32(cfg.flags)))
}

// plot_text draws `text` centred at the plot coordinates (x, y), moved by
// cfg.pix_offset pixels. The text is drawn as is (it is not a format). Its colour is
// Col.inlay_text (push_style_color).
pub fn plot_text(text string, x f64, y f64, cfg PlotTextCfg) {
	C.ImPlot_PlotText(cstr(text), x, y, cfg.pix_offset.c(), cfg.item_spec(0, u32(cfg.flags)))
}

// plot_dummy adds a legend entry without data.
pub fn plot_dummy(label_id string, cfg PlotDummyCfg) {
	C.ImPlot_PlotDummy(cstr(label_id), cfg.item_spec(0, u32(cfg.flags)))
}

// check_bins checks the per-point arrays of a histogram's Spec against its bin count:
// with a Bin method the count is not known in advance, so they cannot be used.
fn check_bins(s Spec, bins int) {
	if bins > 0 {
		s.item_spec(bins, 0)
		return
	}
	if s.line_colors.len + s.fill_colors.len + s.marker_sizes.len + s.marker_line_colors.len +
		s.marker_fill_colors.len > 0 {
		panic('imgui.plot: plot_histogram: per-bin arrays in Spec need a bin count > 0')
	}
}

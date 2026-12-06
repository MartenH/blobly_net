module plot

// Plot setup: call the setup_* functions right after begin_plot() returned true and
// before plotting; the first plot_* call (or setup_finish()) locks the setup. The
// set_next_* functions configure the next plot from outside begin_plot/end_plot.

// SetupAxisCfg holds the options of setup_axis().
@[params]
pub struct SetupAxisCfg {
pub:
	label string // '' for no label
	flags AxisFlags
}

// setup_axis enables `axis` (x1 and y1 are enabled by default) and sets its label and
// flags.
pub fn setup_axis(axis Axis, cfg SetupAxisCfg) {
	C.ImPlot_SetupAxis(axis, opt_cstr(cfg.label), cfg.flags)
}

// AxisLimitsCfg holds the options of setup_axis_limits(), setup_axes_limits(),
// set_next_axis_limits() and set_next_axes_limits().
@[params]
pub struct AxisLimitsCfg {
pub:
	cond Cond = .once // .always: set them every frame, which locks them
}

// setup_axis_limits sets the range of `axis` to min..max.
pub fn setup_axis_limits(axis Axis, min f64, max f64, cfg AxisLimitsCfg) {
	C.ImPlot_SetupAxisLimits(axis, min, max, cfg.cond)
}

// setup_axis_links links the range of `axis` to `link_min` and `link_max`: ImPlot reads
// them at the start of the plot and writes the range back at end_plot(). They must stay
// valid until end_plot().
pub fn setup_axis_links(axis Axis, link_min &f64, link_max &f64) {
	C.ImPlot_SetupAxisLinks(axis, link_min, link_max)
}

// setup_axis_format sets the printf format of the tick labels of `axis`, applied to
// one f64 (default '%g'). Never from untrusted input. ImPlot copies it.
pub fn setup_axis_format(axis Axis, fmt string) {
	C.ImPlot_SetupAxisFormat_Str(axis, cstr(fmt))
}

// SetupAxisFormatFormatterCfg holds the options of setup_axis_format_formatter().
@[params]
pub struct SetupAxisFormatFormatterCfg {
pub:
	data voidptr // passed to the formatter
}

// setup_axis_format_formatter labels the ticks of `axis` with `formatter`
// (SetupAxisFormat with an ImPlotFormatter). `data` must stay valid until end_plot().
pub fn setup_axis_format_formatter(axis Axis, formatter Formatter, cfg SetupAxisFormatFormatterCfg) {
	C.ImPlot_SetupAxisFormat_PlotFormatter(axis, fn_ptr(formatter), cfg.data)
}

// SetupAxisTicksCfg holds the options of setup_axis_ticks() and setup_axis_ticks_range().
@[params]
pub struct SetupAxisTicksCfg {
pub:
	labels       []string // a label per tick ([]: numbers); ImPlot copies them
	keep_default bool     // keep the automatic ticks as well
}

// setup_axis_ticks puts the ticks of `axis` at `values`.
pub fn setup_axis_ticks(axis Axis, values []f64, cfg SetupAxisTicksCfg) {
	labels := tick_labels(cfg.labels, values.len)
	C.ImPlot_SetupAxisTicks_doublePtr(axis, values.data, i32(values.len), labels, cfg.keep_default)
}

// setup_axis_ticks_range puts `n_ticks` evenly spaced ticks from min to max on `axis`.
pub fn setup_axis_ticks_range(axis Axis, min f64, max f64, n_ticks int, cfg SetupAxisTicksCfg) {
	labels := tick_labels(cfg.labels, n_ticks)
	C.ImPlot_SetupAxisTicks_double(axis, min, max, i32(n_ticks), labels, cfg.keep_default)
}

// tick_labels returns the C array of `labels` (nil for none); it panics when there are
// fewer labels than ticks.
fn tick_labels(labels []string, n int) voidptr {
	if labels.len == 0 {
		return unsafe { nil }
	}
	if labels.len < n {
		panic('imgui.plot: ${labels.len} tick labels for ${n} ticks')
	}
	return c_strings(labels).data
}

// setup_axis_scale sets the scale of `axis` (linear, time, log10, symmetric log).
pub fn setup_axis_scale(axis Axis, scale Scale) {
	C.ImPlot_SetupAxisScale_PlotScale(axis, scale)
}

// SetupAxisScaleTransformCfg holds the options of setup_axis_scale_transform().
@[params]
pub struct SetupAxisScaleTransformCfg {
pub:
	data voidptr // passed to the transforms
}

// setup_axis_scale_transform gives `axis` a custom scale: `forward` maps a value to the
// linear scale, `inverse` maps it back (SetupAxisScale with ImPlotTransforms). `data`
// must stay valid until end_plot().
pub fn setup_axis_scale_transform(axis Axis, forward Transform, inverse Transform, cfg SetupAxisScaleTransformCfg) {
	C.ImPlot_SetupAxisScale_PlotTransform(axis, fn_ptr(forward), fn_ptr(inverse), cfg.data)
}

// setup_axis_limits_constraints keeps the range of `axis` within min..max.
pub fn setup_axis_limits_constraints(axis Axis, min f64, max f64) {
	C.ImPlot_SetupAxisLimitsConstraints(axis, min, max)
}

// setup_axis_zoom_constraints keeps the size of the range of `axis` within z_min..z_max.
pub fn setup_axis_zoom_constraints(axis Axis, z_min f64, z_max f64) {
	C.ImPlot_SetupAxisZoomConstraints(axis, z_min, z_max)
}

// SetupAxesCfg holds the options of setup_axes().
@[params]
pub struct SetupAxesCfg {
pub:
	x_flags AxisFlags
	y_flags AxisFlags
}

// setup_axes sets the labels ('' for none) and flags of the x1 and y1 axes.
pub fn setup_axes(x_label string, y_label string, cfg SetupAxesCfg) {
	C.ImPlot_SetupAxes(opt_cstr(x_label), opt_cstr(y_label), cfg.x_flags, cfg.y_flags)
}

// setup_axes_limits sets the ranges of the x1 and y1 axes.
pub fn setup_axes_limits(x_min f64, x_max f64, y_min f64, y_max f64, cfg AxisLimitsCfg) {
	C.ImPlot_SetupAxesLimits(x_min, x_max, y_min, y_max, cfg.cond)
}

// SetupLegendCfg holds the options of setup_legend().
@[params]
pub struct SetupLegendCfg {
pub:
	flags LegendFlags
}

// setup_legend places the legend at `location`. Also valid right after
// begin_subplots() with SubplotFlags.share_items.
pub fn setup_legend(location Location, cfg SetupLegendCfg) {
	C.ImPlot_SetupLegend(location, cfg.flags)
}

// SetupMouseTextCfg holds the options of setup_mouse_text().
@[params]
pub struct SetupMouseTextCfg {
pub:
	flags MouseTextFlags
}

// setup_mouse_text places the text that shows the mouse position (default south-east).
pub fn setup_mouse_text(location Location, cfg SetupMouseTextCfg) {
	C.ImPlot_SetupMouseText(location, cfg.flags)
}

// setup_finish ends the setup explicitly (optional: the first plot_* or utility call
// does it).
pub fn setup_finish() {
	C.ImPlot_SetupFinish()
}

// set_next_axis_limits sets the range of `axis` of the next plot.
pub fn set_next_axis_limits(axis Axis, min f64, max f64, cfg AxisLimitsCfg) {
	C.ImPlot_SetNextAxisLimits(axis, min, max, cfg.cond)
}

// set_next_axis_links links the range of `axis` of the next plot to `link_min` and
// `link_max`, which must stay valid until that plot's end_plot().
pub fn set_next_axis_links(axis Axis, link_min &f64, link_max &f64) {
	C.ImPlot_SetNextAxisLinks(axis, link_min, link_max)
}

// set_next_axis_to_fit fits `axis` of the next plot to its data.
pub fn set_next_axis_to_fit(axis Axis) {
	C.ImPlot_SetNextAxisToFit(axis)
}

// set_next_axes_limits sets the ranges of the x1 and y1 axes of the next plot.
pub fn set_next_axes_limits(x_min f64, x_max f64, y_min f64, y_max f64, cfg AxisLimitsCfg) {
	C.ImPlot_SetNextAxesLimits(x_min, x_max, y_min, y_max, cfg.cond)
}

// set_next_axes_to_fit fits all axes of the next plot to their data.
pub fn set_next_axes_to_fit() {
	C.ImPlot_SetNextAxesToFit()
}

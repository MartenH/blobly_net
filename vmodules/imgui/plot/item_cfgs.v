module plot

import imgui

// The option structs of the plot_* functions. Each embeds Spec (style, offset, stride,
// item_flags) and adds the function's own defaulted parameters and its flags, which
// are combined with Spec.item_flags.

// PlotLineCfg holds the options of plot_line().
@[params]
pub struct PlotLineCfg {
	Spec
pub:
	xscale f64 = 1 // x step between values
	xstart f64 // x of the first value
	flags  LineFlags
}

// PlotLineXyCfg is for plot_line_xy and plot_line_g.
@[params]
pub struct PlotLineXyCfg {
	Spec
pub:
	flags LineFlags
}

// PlotScatterCfg holds the options of plot_scatter().
@[params]
pub struct PlotScatterCfg {
	Spec
pub:
	xscale f64 = 1 // x step between values
	xstart f64 // x of the first value
	flags  ScatterFlags
}

// PlotScatterXyCfg is for plot_scatter_xy and plot_scatter_g.
@[params]
pub struct PlotScatterXyCfg {
	Spec
pub:
	flags ScatterFlags
}

// PlotBubblesCfg holds the options of plot_bubbles().
@[params]
pub struct PlotBubblesCfg {
	Spec
pub:
	xscale f64 = 1 // x step between values
	xstart f64 // x of the first value
	flags  BubblesFlags
}

// PlotBubblesXyCfg holds the options of plot_bubbles_xy().
@[params]
pub struct PlotBubblesXyCfg {
	Spec
pub:
	flags BubblesFlags
}

// PlotPolygonCfg holds the options of plot_polygon().
@[params]
pub struct PlotPolygonCfg {
	Spec
pub:
	flags PolygonFlags
}

// PlotStairsCfg holds the options of plot_stairs().
@[params]
pub struct PlotStairsCfg {
	Spec
pub:
	xscale f64 = 1 // x step between values
	xstart f64 // x of the first value
	flags  StairsFlags
}

// PlotStairsXyCfg is for plot_stairs_xy and plot_stairs_g.
@[params]
pub struct PlotStairsXyCfg {
	Spec
pub:
	flags StairsFlags
}

// PlotShadedCfg holds the options of plot_shaded().
@[params]
pub struct PlotShadedCfg {
	Spec
pub:
	yref   f64 // the other edge of the region; +-math.inf(1) for an infinite fill
	xscale f64 = 1 // x step between values
	xstart f64 // x of the first value
	flags  ShadedFlags
}

// PlotShadedXyCfg holds the options of plot_shaded_xy().
@[params]
pub struct PlotShadedXyCfg {
	Spec
pub:
	yref  f64 // the other edge of the region; +-math.inf(1) for an infinite fill
	flags ShadedFlags
}

// PlotShadedBetweenCfg is for plot_shaded_between and plot_shaded_g.
@[params]
pub struct PlotShadedBetweenCfg {
	Spec
pub:
	flags ShadedFlags
}

// PlotBarsCfg holds the options of plot_bars().
@[params]
pub struct PlotBarsCfg {
	Spec
pub:
	bar_size f64 = 0.67 // bar width in plot units
	shift    f64 // added to the x (or y, horizontal) of every bar
	flags    BarsFlags
}

// PlotBarsXyCfg is for plot_bars_xy and plot_bars_g.
@[params]
pub struct PlotBarsXyCfg {
	Spec
pub:
	flags BarsFlags
}

// PlotBarGroupsCfg holds the options of plot_bar_groups().
@[params]
pub struct PlotBarGroupsCfg {
	Spec
pub:
	group_size f64 = 0.67 // width of a group in plot units
	shift      f64 // added to the x (or y, horizontal) of every group
	flags      BarGroupsFlags
}

// PlotErrorBarsCfg is for plot_error_bars and plot_error_bars_neg_pos.
@[params]
pub struct PlotErrorBarsCfg {
	Spec
pub:
	flags ErrorBarsFlags
}

// PlotStemsCfg holds the options of plot_stems().
@[params]
pub struct PlotStemsCfg {
	Spec
pub:
	ref   f64 // y where the stems start
	scale f64 = 1 // x step between values
	start f64 // x of the first value
	flags StemsFlags
}

// PlotStemsXyCfg holds the options of plot_stems_xy().
@[params]
pub struct PlotStemsXyCfg {
	Spec
pub:
	ref   f64 // y where the stems start
	flags StemsFlags
}

// PlotInfLinesCfg holds the options of plot_inf_lines().
@[params]
pub struct PlotInfLinesCfg {
	Spec
pub:
	flags InfLinesFlags
}

// PlotPieChartCfg holds the options of plot_pie_chart().
@[params]
pub struct PlotPieChartCfg {
	Spec
pub:
	// label_fmt is the printf format of the slice labels, applied to one f64 ('': no
	// labels). Never from untrusted input.
	label_fmt string = '%.1f'
	angle0    f64    = 90 // angle of the first slice's start, in degrees
	flags     PieChartFlags
}

// PlotPieChartFormatterCfg holds the options of plot_pie_chart_formatter().
@[params]
pub struct PlotPieChartFormatterCfg {
	Spec
pub:
	fmt_data voidptr // passed to the formatter
	angle0   f64 = 90 // angle of the first slice's start, in degrees
	flags    PieChartFlags
}

// PlotHeatmapCfg holds the options of plot_heatmap().
@[params]
pub struct PlotHeatmapCfg {
	Spec
pub:
	scale_min f64 // the values mapped to the ends of the colormap; both 0: the data's range
	scale_max f64
	// label_fmt is the printf format of the cell labels, applied to one f64 ('': no
	// labels). Never from untrusted input.
	label_fmt  string = '%.1f'
	bounds_min Point // plot coordinates of the heatmap's corners
	bounds_max Point = Point{1, 1}
	flags      HeatmapFlags
}

// PlotHistogramCfg holds the options of plot_histogram().
@[params]
pub struct PlotHistogramCfg {
	Spec
pub:
	bins      int = int(Bin.sturges) // a bin count > 0, or a Bin method: int(plot.Bin.sqrt), ...
	bar_scale f64 = 1                // scale of the bar heights
	range     Range // the binned range; zero: the data's min..max
	flags     HistogramFlags
}

// PlotHistogram2dCfg holds the options of plot_histogram_2d().
@[params]
pub struct PlotHistogram2dCfg {
	Spec
pub:
	x_bins int = int(Bin.sturges) // a bin count > 0, or a Bin method: int(plot.Bin.sqrt), ...
	y_bins int = int(Bin.sturges)
	range  Rect // the binned ranges; zero: the data's ranges
	flags  HistogramFlags
}

// PlotDigitalCfg is for plot_digital and plot_digital_g.
@[params]
pub struct PlotDigitalCfg {
	Spec
pub:
	flags DigitalFlags
}

// PlotImageCfg holds the options of plot_image().
@[params]
pub struct PlotImageCfg {
	Spec
pub:
	uv0      imgui.Vec2 // texture coordinates of bounds_min's corner (y down)
	uv1      imgui.Vec2 = imgui.Vec2{1, 1}
	tint_col imgui.Vec4 = imgui.Vec4{1, 1, 1, 1}
	flags    ImageFlags
}

// PlotTextCfg holds the options of plot_text().
@[params]
pub struct PlotTextCfg {
	Spec
pub:
	pix_offset imgui.Vec2 // offset in pixels
	flags      TextFlags
}

// PlotDummyCfg holds the options of plot_dummy().
@[params]
pub struct PlotDummyCfg {
	Spec
pub:
	flags DummyFlags
}

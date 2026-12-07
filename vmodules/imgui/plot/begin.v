module plot

import imgui

// Plots, subplots and aligned plots. Titles and ids are V strings; '##' hides the part
// after it from the title, as in Dear ImGui.

// BeginPlotCfg holds the options of begin_plot().
@[params]
pub struct BeginPlotCfg {
pub:
	// size of the whole plot frame in pixels; < 0 on an axis: fill the available space,
	// 0: ImPlotStyle.PlotDefaultSize
	size  imgui.Vec2 = imgui.Vec2{-1, 0}
	flags Flags
}

// begin_plot starts plot `title_id`. When it returns true, set it up (setup_*), plot
// items (plot_*) and call end_plot(); when it returns false, call nothing.
pub fn begin_plot(title_id string, cfg BeginPlotCfg) bool {
	return C.ImPlot_BeginPlot(cstr(title_id), cfg.size.c(), cfg.flags)
}

// end_plot ends the plot begun by a begin_plot() that returned true.
pub fn end_plot() {
	C.ImPlot_EndPlot()
}

// BeginSubplotsCfg holds the options of begin_subplots() and begin_subplots_ratios().
@[params]
pub struct BeginSubplotsCfg {
pub:
	flags SubplotFlags
}

// begin_subplots starts a grid of `rows` x `cols` plots of total size `size` (pixels;
// < 0: fill), with rows and columns of equal size until the user resizes them. When it
// returns true, call begin_plot()/end_plot() up to rows*cols times (the plots fill the
// cells in row-major order, their title may be '') and then end_subplots().
pub fn begin_subplots(title_id string, rows int, cols int, size imgui.Vec2, cfg BeginSubplotsCfg) bool {
	check_grid(rows, cols)
	return C.ImPlot_BeginSubplots(cstr(title_id), i32(rows), i32(cols), size.c(), cfg.flags,
		unsafe { nil }, unsafe { nil })
}

// begin_subplots_ratios is begin_subplots() with the relative row heights and column
// widths in `row_ratios` (at least `rows` entries) and `col_ratios` (at least `cols`);
// an empty array leaves that axis to ImPlot. They are in-out values: ImPlot writes the
// new ratios back into them when the user resizes the grid, so keep the arrays between
// frames. It panics when an array is too short.
pub fn begin_subplots_ratios(title_id string, rows int, cols int, size imgui.Vec2, mut row_ratios []f32, mut col_ratios []f32, cfg BeginSubplotsCfg) bool {
	check_grid(rows, cols)
	return C.ImPlot_BeginSubplots(cstr(title_id), i32(rows), i32(cols), size.c(), cfg.flags,
		ratios_ptr('row_ratios', mut row_ratios, rows), ratios_ptr('col_ratios', mut
			col_ratios, cols))
}

fn check_grid(rows int, cols int) {
	if rows <= 0 || cols <= 0 || rows > max_i32 || cols > max_i32 {
		panic('imgui.plot: begin_subplots needs rows > 0 and cols > 0, not ${rows} x ${cols}')
	}
}

fn ratios_ptr(name string, mut a []f32, n int) &f32 {
	if a.len == 0 {
		return unsafe { nil }
	}
	if a.len < n {
		panic('imgui.plot: begin_subplots: ${name} has ${a.len} entries for ${n}')
	}
	return unsafe { &f32(a.data) }
}

// end_subplots ends the grid begun by a begin_subplots() that returned true.
pub fn end_subplots() {
	C.ImPlot_EndSubplots()
}

// BeginAlignedPlotsCfg holds the options of begin_aligned_plots().
@[params]
pub struct BeginAlignedPlotsCfg {
pub:
	vertical bool = true // align the plots of a column (true) or of a row (false)
}

// begin_aligned_plots aligns the axis padding of the plots begun until
// end_aligned_plots(), so that their plot areas line up. `group_id` must be unique.
// Call end_aligned_plots() only when it returns true.
pub fn begin_aligned_plots(group_id string, cfg BeginAlignedPlotsCfg) bool {
	return C.ImPlot_BeginAlignedPlots(cstr(group_id), cfg.vertical)
}

// end_aligned_plots ends the group begun by a begin_aligned_plots() that returned true.
pub fn end_aligned_plots() {
	C.ImPlot_EndAlignedPlots()
}

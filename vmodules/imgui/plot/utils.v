module plot

import imgui

// Utilities for the current plot (call them between begin_plot() and end_plot();
// they lock the setup), legend helpers and drag and drop.

// set_axis makes `axis` the current x or y axis of the following items and tools.
pub fn set_axis(axis Axis) {
	C.ImPlot_SetAxis(axis)
}

// set_axes makes `x_axis` and `y_axis` the current axes of the following items and
// tools.
pub fn set_axes(x_axis Axis, y_axis Axis) {
	C.ImPlot_SetAxes(x_axis, y_axis)
}

// AxesCfg selects the axes of a conversion or query; axis_auto: the current ones.
@[params]
pub struct AxesCfg {
pub:
	x_axis Axis = axis_auto
	y_axis Axis = axis_auto
}

// pixels_to_plot converts the screen position `pix` to plot coordinates.
pub fn pixels_to_plot(pix imgui.Vec2, cfg AxesCfg) Point {
	return Point.from_c(C.ImPlot_PixelsToPlot_Vec2(pix.c(), cfg.x_axis, cfg.y_axis))
}

// pixels_to_plot_f32 converts the screen position (x, y) to plot coordinates
// (PixelsToPlot).
pub fn pixels_to_plot_f32(x f32, y f32, cfg AxesCfg) Point {
	return Point.from_c(C.ImPlot_PixelsToPlot_Float(x, y, cfg.x_axis, cfg.y_axis))
}

// plot_to_pixels converts the plot point `p` to a screen position.
pub fn plot_to_pixels(p Point, cfg AxesCfg) imgui.Vec2 {
	return imgui.Vec2.from_c(C.ImPlot_PlotToPixels_PlotPoint(p.c(), cfg.x_axis, cfg.y_axis))
}

// plot_to_pixels_f64 converts the plot point (x, y) to a screen position (PlotToPixels).
pub fn plot_to_pixels_f64(x f64, y f64, cfg AxesCfg) imgui.Vec2 {
	return imgui.Vec2.from_c(C.ImPlot_PlotToPixels_double(x, y, cfg.x_axis, cfg.y_axis))
}

// plot_pos is the top-left corner of the plot area, in screen pixels (GetPlotPos).
pub fn plot_pos() imgui.Vec2 {
	return imgui.Vec2.from_c(C.ImPlot_GetPlotPos())
}

// plot_size is the size of the plot area in pixels (GetPlotSize).
pub fn plot_size() imgui.Vec2 {
	return imgui.Vec2.from_c(C.ImPlot_GetPlotSize())
}

// plot_mouse_pos is the mouse position in plot coordinates (GetPlotMousePos).
pub fn plot_mouse_pos(cfg AxesCfg) Point {
	return Point.from_c(C.ImPlot_GetPlotMousePos(cfg.x_axis, cfg.y_axis))
}

// plot_limits is the visible range of the axes (GetPlotLimits).
pub fn plot_limits(cfg AxesCfg) Rect {
	return Rect.from_c(C.ImPlot_GetPlotLimits(cfg.x_axis, cfg.y_axis))
}

// is_plot_hovered reports whether the mouse is over the plot area.
pub fn is_plot_hovered() bool {
	return C.ImPlot_IsPlotHovered()
}

// is_axis_hovered reports whether the mouse is over the labels of `axis`.
pub fn is_axis_hovered(axis Axis) bool {
	return C.ImPlot_IsAxisHovered(axis)
}

// is_subplots_hovered reports whether the mouse is over the frame of the current
// subplots.
pub fn is_subplots_hovered() bool {
	return C.ImPlot_IsSubplotsHovered()
}

// is_plot_selected reports whether a box selection exists in the current plot.
pub fn is_plot_selected() bool {
	return C.ImPlot_IsPlotSelected()
}

// plot_selection is the box selection in plot coordinates (GetPlotSelection); the zero
// Rect when there is none.
pub fn plot_selection(cfg AxesCfg) Rect {
	return Rect.from_c(C.ImPlot_GetPlotSelection(cfg.x_axis, cfg.y_axis))
}

// cancel_plot_selection removes the box selection of the current plot.
pub fn cancel_plot_selection() {
	C.ImPlot_CancelPlotSelection()
}

// HideNextItemCfg holds the options of hide_next_item().
@[params]
pub struct HideNextItemCfg {
pub:
	hidden bool = true
	cond   Cond = .once // .always: force it every frame
}

// hide_next_item hides (or shows) the next item, as if its legend entry was clicked.
pub fn hide_next_item(cfg HideNextItemCfg) {
	C.ImPlot_HideNextItem(cfg.hidden, cfg.cond)
}

// ---- legend

// BeginLegendPopupCfg holds the options of begin_legend_popup().
@[params]
pub struct BeginLegendPopupCfg {
pub:
	mouse_button imgui.MouseButton = .right // the button that opens it
}

// begin_legend_popup starts a popup opened by clicking the legend entry of item
// `label_id`. Call it after the item; when it returns true, add widgets and call
// end_legend_popup().
pub fn begin_legend_popup(label_id string, cfg BeginLegendPopupCfg) bool {
	return C.ImPlot_BeginLegendPopup(cstr(label_id), cfg.mouse_button)
}

// end_legend_popup ends a popup begun by a begin_legend_popup() that returned true.
pub fn end_legend_popup() {
	C.ImPlot_EndLegendPopup()
}

// is_legend_entry_hovered reports whether the legend entry of item `label_id` is
// hovered.
pub fn is_legend_entry_hovered(label_id string) bool {
	return C.ImPlot_IsLegendEntryHovered(cstr(label_id))
}

// ---- drag and drop: the payload is Dear ImGui's (SetDragDropPayload,
// AcceptDragDropPayload); these make plot parts sources and targets.

// begin_drag_drop_target_plot makes the plot area a drop target; when it returns true,
// accept the payload and call end_drag_drop_target().
pub fn begin_drag_drop_target_plot() bool {
	return C.ImPlot_BeginDragDropTargetPlot()
}

// begin_drag_drop_target_axis makes the labels of `axis` a drop target; when it returns
// true, accept the payload and call end_drag_drop_target().
pub fn begin_drag_drop_target_axis(axis Axis) bool {
	return C.ImPlot_BeginDragDropTargetAxis(axis)
}

// begin_drag_drop_target_legend makes the legend a drop target; when it returns true,
// accept the payload and call end_drag_drop_target().
pub fn begin_drag_drop_target_legend() bool {
	return C.ImPlot_BeginDragDropTargetLegend()
}

// end_drag_drop_target ends a drop target whose begin_drag_drop_target_* returned true.
pub fn end_drag_drop_target() {
	C.ImPlot_EndDragDropTarget()
}

// DragDropSourceCfg is for the begin_drag_drop_source_* functions.
@[params]
pub struct DragDropSourceCfg {
pub:
	flags imgui.DragDropFlags
}

// begin_drag_drop_source_plot makes the plot area a drag source (dragged with the
// input map's override modifier, Ctrl by default, held). When it returns true, set the
// payload and call end_drag_drop_source().
pub fn begin_drag_drop_source_plot(cfg DragDropSourceCfg) bool {
	return C.ImPlot_BeginDragDropSourcePlot(cfg.flags)
}

// begin_drag_drop_source_axis makes the labels of `axis` a drag source (with Ctrl, as
// above). When it returns true, set the payload and call end_drag_drop_source().
pub fn begin_drag_drop_source_axis(axis Axis, cfg DragDropSourceCfg) bool {
	return C.ImPlot_BeginDragDropSourceAxis(axis, cfg.flags)
}

// begin_drag_drop_source_item makes the legend entry of item `label_id` a drag source.
// When it returns true, set the payload and call end_drag_drop_source().
pub fn begin_drag_drop_source_item(label_id string, cfg DragDropSourceCfg) bool {
	return C.ImPlot_BeginDragDropSourceItem(cstr(label_id), cfg.flags)
}

// end_drag_drop_source ends a drag source whose begin_drag_drop_source_* returned true.
pub fn end_drag_drop_source() {
	C.ImPlot_EndDragDropSource()
}

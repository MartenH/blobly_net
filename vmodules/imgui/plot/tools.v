module plot

import imgui

// Plot tools: draggable points, lines and rectangles, annotations and axis tags. Like
// the items they use the current axes (set_axes()), and they are called between
// begin_plot() and end_plot(). Their colour `col` may be auto_col (the text colour).

// DragToolResult is what a drag tool reports for this frame.
pub struct DragToolResult {
pub:
	changed bool // the user moved the tool: the coordinates were updated
	clicked bool
	hovered bool
	held    bool
}

// DragPointCfg holds the options of drag_point().
@[params]
pub struct DragPointCfg {
pub:
	size  f32 = 4 // radius in pixels
	flags DragToolFlags
}

// drag_point shows a point at (x, y) that the user can drag; it updates `x` and `y`.
// `id` must be unique among the drag tools of the plot.
pub fn drag_point(id int, x &f64, y &f64, col imgui.Vec4, cfg DragPointCfg) DragToolResult {
	mut clicked, mut hovered, mut held := false, false, false
	changed := C.ImPlot_DragPoint(i32(id), x, y, col.c(), cfg.size, cfg.flags, &clicked,
		&hovered, &held)
	return DragToolResult{changed, clicked, hovered, held}
}

// DragLineCfg is for drag_line_x and drag_line_y.
@[params]
pub struct DragLineCfg {
pub:
	thickness f32 = 1 // in pixels
	flags     DragToolFlags
}

// drag_line_x shows a vertical line at `x` that the user can drag; it updates `x`.
pub fn drag_line_x(id int, x &f64, col imgui.Vec4, cfg DragLineCfg) DragToolResult {
	mut clicked, mut hovered, mut held := false, false, false
	changed := C.ImPlot_DragLineX(i32(id), x, col.c(), cfg.thickness, cfg.flags, &clicked,
		&hovered, &held)
	return DragToolResult{changed, clicked, hovered, held}
}

// drag_line_y shows a horizontal line at `y` that the user can drag; it updates `y`.
pub fn drag_line_y(id int, y &f64, col imgui.Vec4, cfg DragLineCfg) DragToolResult {
	mut clicked, mut hovered, mut held := false, false, false
	changed := C.ImPlot_DragLineY(i32(id), y, col.c(), cfg.thickness, cfg.flags, &clicked,
		&hovered, &held)
	return DragToolResult{changed, clicked, hovered, held}
}

// DragRectCfg holds the options of drag_rect().
@[params]
pub struct DragRectCfg {
pub:
	flags DragToolFlags
}

// drag_rect shows the rectangle (x1, y1)..(x2, y2) that the user can move and resize;
// it updates the four coordinates.
pub fn drag_rect(id int, x1 &f64, y1 &f64, x2 &f64, y2 &f64, col imgui.Vec4, cfg DragRectCfg) DragToolResult {
	mut clicked, mut hovered, mut held := false, false, false
	changed := C.ImPlot_DragRect(i32(id), x1, y1, x2, y2, col.c(), cfg.flags, &clicked,
		&hovered, &held)
	return DragToolResult{changed, clicked, hovered, held}
}

// AnnotationCfg is for annotation, tag_x and tag_y.
@[params]
pub struct AnnotationCfg {
pub:
	round bool // round the value shown
}

// annotation shows a callout with the coordinates of the plot point (x, y) (formatted
// like the axes' tick labels) at that point, moved by `pix_offset` pixels; `clamp`
// keeps it inside the plot area.
pub fn annotation(x f64, y f64, col imgui.Vec4, pix_offset imgui.Vec2, clamp bool, cfg AnnotationCfg) {
	C.ImPlot_Annotation_Bool(x, y, col.c(), pix_offset.c(), clamp, cfg.round)
}

// annotation_text shows a callout with `text` (drawn as is, never as a format) at the
// plot point (x, y), moved by `pix_offset` pixels; `clamp` keeps it inside the plot
// area (Annotation with a constant format).
pub fn annotation_text(x f64, y f64, col imgui.Vec4, pix_offset imgui.Vec2, clamp bool, text string) {
	C.ImPlot_Annotation_Str(x, y, col.c(), pix_offset.c(), clamp, c'%.*s', i32(text.len),
		text.str)
}

// tag_x shows the value `x` (formatted like the axis' tick labels) in a tag on the x
// axis.
pub fn tag_x(x f64, col imgui.Vec4, cfg AnnotationCfg) {
	C.ImPlot_TagX_Bool(x, col.c(), cfg.round)
}

// tag_x_text shows `text` (drawn as is) in a tag at `x` on the x axis (TagX with a
// constant format).
pub fn tag_x_text(x f64, col imgui.Vec4, text string) {
	C.ImPlot_TagX_Str(x, col.c(), c'%.*s', i32(text.len), text.str)
}

// tag_y shows the value `y` (formatted like the axis' tick labels) in a tag on the y
// axis.
pub fn tag_y(y f64, col imgui.Vec4, cfg AnnotationCfg) {
	C.ImPlot_TagY_Bool(y, col.c(), cfg.round)
}

// tag_y_text shows `text` (drawn as is) in a tag at `y` on the y axis (TagY with a
// constant format).
pub fn tag_y_text(y f64, col imgui.Vec4, text string) {
	C.ImPlot_TagY_Str(y, col.c(), c'%.*s', i32(text.len), text.str)
}

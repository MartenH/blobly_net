module imgui

// Custom drawing with draw lists (ImDrawList). Every window has one
// (window_draw_list()); the background and foreground lists of a viewport are drawn
// behind and over all windows. The methods are on Dear ImGui's &C.ImDrawList:
//
//	dl := imgui.window_draw_list()
//	p := imgui.cursor_screen_pos()
//	dl.add_rect_filled(p, p + imgui.vec2(100, 20), imgui.rgba(40, 120, 200, 255).u32(), rounding: 4)
//	dl.add_text(p + imgui.vec2(4, 2), 0xFFFFFFFF, 'drawn text')
//
// Positions are screen coordinates in pixels; colours are packed ImU32 (Vec4.u32(),
// 0xAABBGGRR). Filled shapes must be wound clockwise (the anti-aliasing fringe
// depends on it). `num_segments` 0 lets Dear ImGui tessellate curves and circles.

// DrawCallback is a C-compatible draw callback (ImDrawCallback). The renderer calls it
// instead of drawing the command's triangles, with the draw list and the command whose
// UserCallbackData holds the user data. It must be a top-level V function (not a
// closure) and must not panic.
pub type DrawCallback = fn (parent_list &C.ImDrawList, cmd &C.ImDrawCmd)

// ---- draw lists of the current window and viewport

// window_draw_list returns the draw list of the current window, for drawing on top
// of its widgets. Call it between begin() and end().
pub fn window_draw_list() &C.ImDrawList {
	return C.igGetWindowDrawList()
}

// BackgroundDrawListCfg holds the options of background_draw_list().
@[params]
pub struct BackgroundDrawListCfg {
pub:
	viewport &C.ImGuiViewport = unsafe { nil } // nil: the viewport of the current window
}

// background_draw_list returns the draw list rendered first (behind all windows) for
// a viewport.
pub fn background_draw_list(cfg BackgroundDrawListCfg) &C.ImDrawList {
	return C.igGetBackgroundDrawList(cfg.viewport)
}

// ForegroundDrawListCfg holds the options of foreground_draw_list().
@[params]
pub struct ForegroundDrawListCfg {
pub:
	viewport &C.ImGuiViewport = unsafe { nil } // nil: the viewport of the current window
}

// foreground_draw_list returns the draw list rendered last (over all windows) for a
// viewport (igGetForegroundDrawList_ViewportPtr).
pub fn foreground_draw_list(cfg ForegroundDrawListCfg) &C.ImDrawList {
	return C.igGetForegroundDrawList_ViewportPtr(cfg.viewport)
}

// draw_list_shared_data returns the current context's shared draw list data, for
// creating draw lists with DrawList.new().
pub fn draw_list_shared_data() &C.ImDrawListSharedData {
	return C.igGetDrawListSharedData()
}

// font_tex_uv_white_pixel returns the UV coordinates of a white pixel in the font
// atlas, for drawing solid shapes with the prim_* methods.
pub fn font_tex_uv_white_pixel() Vec2 {
	return Vec2.from_c(C.igGetFontTexUvWhitePixel())
}

// push_clip_rect clips the current window's drawing and hit-testing to the rectangle
// `clip_rect_min`..`clip_rect_max` (screen coordinates), optionally intersected with the
// current clip rectangle. Undo it with pop_clip_rect(). Unlike the draw list's own
// push_clip_rect(), this also affects mouse hovering.
pub fn push_clip_rect(clip_rect_min Vec2, clip_rect_max Vec2, intersect_with_current_clip_rect bool) {
	C.igPushClipRect(clip_rect_min.c(), clip_rect_max.c(), intersect_with_current_clip_rect)
}

// pop_clip_rect undoes the last push_clip_rect().
pub fn pop_clip_rect() {
	C.igPopClipRect()
}

// ---- clip rectangles and textures

// DrawListPushClipRectCfg holds the options of push_clip_rect().
@[params]
pub struct DrawListPushClipRectCfg {
pub:
	intersect_with_current_clip_rect bool
}

// push_clip_rect clips the following primitives of this list to the rectangle
// `clip_rect_min`..`clip_rect_max`. It is render-level scissoring only; prefer the
// global push_clip_rect() for widgets (it affects hit-testing too). Undo it with
// pop_clip_rect().
pub fn (dl &C.ImDrawList) push_clip_rect(clip_rect_min Vec2, clip_rect_max Vec2, cfg DrawListPushClipRectCfg) {
	C.ImDrawList_PushClipRect(dl, clip_rect_min.c(), clip_rect_max.c(), cfg.intersect_with_current_clip_rect)
}

// push_clip_rect_full_screen clips the following primitives to the whole display.
pub fn (dl &C.ImDrawList) push_clip_rect_full_screen() {
	C.ImDrawList_PushClipRectFullScreen(dl)
}

// pop_clip_rect undoes the last push_clip_rect() or push_clip_rect_full_screen().
pub fn (dl &C.ImDrawList) pop_clip_rect() {
	C.ImDrawList_PopClipRect(dl)
}

// push_texture makes the following primitives use texture `tex` (e.g. for prim_rect_uv).
// Undo it with pop_texture().
pub fn (dl &C.ImDrawList) push_texture(tex TextureRef) {
	C.ImDrawList_PushTexture(dl, tex.c())
}

// pop_texture undoes the last push_texture().
pub fn (dl &C.ImDrawList) pop_texture() {
	C.ImDrawList_PopTexture(dl)
}

// clip_rect_min returns the top-left corner of the current clip rectangle.
pub fn (dl &C.ImDrawList) clip_rect_min() Vec2 {
	return Vec2.from_c(C.ImDrawList_GetClipRectMin(dl))
}

// clip_rect_max returns the bottom-right corner of the current clip rectangle.
pub fn (dl &C.ImDrawList) clip_rect_max() Vec2 {
	return Vec2.from_c(C.ImDrawList_GetClipRectMax(dl))
}

// ---- primitives

// DrawListAddLineCfg holds the options of add_line(), add_line_h() and add_line_v().
@[params]
pub struct DrawListAddLineCfg {
pub:
	thickness f32 = 1 // in pixels
}

// add_line draws a line from `p1` to `p2`.
pub fn (dl &C.ImDrawList) add_line(p1 Vec2, p2 Vec2, col u32, cfg DrawListAddLineCfg) {
	C.ImDrawList_AddLine(dl, p1.c(), p2.c(), col, cfg.thickness)
}

// add_line_h draws a horizontal line at `y` from `min_x` to `max_x`, aligned to pixels.
pub fn (dl &C.ImDrawList) add_line_h(min_x f32, max_x f32, y f32, col u32, cfg DrawListAddLineCfg) {
	C.ImDrawList_AddLineH(dl, min_x, max_x, y, col, cfg.thickness)
}

// add_line_v draws a vertical line at `x` from `min_y` to `max_y`, aligned to pixels.
pub fn (dl &C.ImDrawList) add_line_v(x f32, min_y f32, max_y f32, col u32, cfg DrawListAddLineCfg) {
	C.ImDrawList_AddLineV(dl, x, min_y, max_y, col, cfg.thickness)
}

// DrawListAddRectCfg holds the options of add_rect().
@[params]
pub struct DrawListAddRectCfg {
pub:
	rounding  f32 // corner radius in pixels
	thickness f32 = 1
	flags     DrawFlags // which corners are rounded (default: all)
}

// add_rect draws the outline of the rectangle `p_min` (top-left) .. `p_max`
// (bottom-right).
pub fn (dl &C.ImDrawList) add_rect(p_min Vec2, p_max Vec2, col u32, cfg DrawListAddRectCfg) {
	C.ImDrawList_AddRect(dl, p_min.c(), p_max.c(), col, cfg.rounding, cfg.thickness, cfg.flags)
}

// DrawListAddRectFilledCfg holds the options of add_rect_filled().
@[params]
pub struct DrawListAddRectFilledCfg {
pub:
	rounding f32       // corner radius in pixels
	flags    DrawFlags // which corners are rounded (default: all)
}

// add_rect_filled fills the rectangle `p_min` (top-left) .. `p_max` (bottom-right).
pub fn (dl &C.ImDrawList) add_rect_filled(p_min Vec2, p_max Vec2, col u32, cfg DrawListAddRectFilledCfg) {
	C.ImDrawList_AddRectFilled(dl, p_min.c(), p_max.c(), col, cfg.rounding, cfg.flags)
}

// add_rect_filled_multi_color fills a rectangle with a gradient between the colours of
// its four corners.
pub fn (dl &C.ImDrawList) add_rect_filled_multi_color(p_min Vec2, p_max Vec2, col_upr_left u32, col_upr_right u32, col_bot_right u32, col_bot_left u32) {
	C.ImDrawList_AddRectFilledMultiColor(dl, p_min.c(), p_max.c(), col_upr_left, col_upr_right,
		col_bot_right, col_bot_left)
}

// DrawListAddQuadCfg holds the options of add_quad().
@[params]
pub struct DrawListAddQuadCfg {
pub:
	thickness f32 = 1
}

// add_quad draws the outline of the quadrilateral p1, p2, p3, p4.
pub fn (dl &C.ImDrawList) add_quad(p1 Vec2, p2 Vec2, p3 Vec2, p4 Vec2, col u32, cfg DrawListAddQuadCfg) {
	C.ImDrawList_AddQuad(dl, p1.c(), p2.c(), p3.c(), p4.c(), col, cfg.thickness)
}

// add_quad_filled fills the convex quadrilateral p1, p2, p3, p4 (clockwise).
pub fn (dl &C.ImDrawList) add_quad_filled(p1 Vec2, p2 Vec2, p3 Vec2, p4 Vec2, col u32) {
	C.ImDrawList_AddQuadFilled(dl, p1.c(), p2.c(), p3.c(), p4.c(), col)
}

// DrawListAddTriangleCfg holds the options of add_triangle().
@[params]
pub struct DrawListAddTriangleCfg {
pub:
	thickness f32 = 1
}

// add_triangle draws the outline of the triangle p1, p2, p3.
pub fn (dl &C.ImDrawList) add_triangle(p1 Vec2, p2 Vec2, p3 Vec2, col u32, cfg DrawListAddTriangleCfg) {
	C.ImDrawList_AddTriangle(dl, p1.c(), p2.c(), p3.c(), col, cfg.thickness)
}

// add_triangle_filled fills the triangle p1, p2, p3 (clockwise).
pub fn (dl &C.ImDrawList) add_triangle_filled(p1 Vec2, p2 Vec2, p3 Vec2, col u32) {
	C.ImDrawList_AddTriangleFilled(dl, p1.c(), p2.c(), p3.c(), col)
}

// DrawListAddCircleCfg holds the options of add_circle().
@[params]
pub struct DrawListAddCircleCfg {
pub:
	num_segments int // 0: automatic
	thickness    f32 = 1
}

// add_circle draws the outline of a circle.
pub fn (dl &C.ImDrawList) add_circle(center Vec2, radius f32, col u32, cfg DrawListAddCircleCfg) {
	C.ImDrawList_AddCircle(dl, center.c(), radius, col, i32(cfg.num_segments), cfg.thickness)
}

// DrawListAddCircleFilledCfg holds the options of add_circle_filled().
@[params]
pub struct DrawListAddCircleFilledCfg {
pub:
	num_segments int // 0: automatic
}

// add_circle_filled fills a circle.
pub fn (dl &C.ImDrawList) add_circle_filled(center Vec2, radius f32, col u32, cfg DrawListAddCircleFilledCfg) {
	C.ImDrawList_AddCircleFilled(dl, center.c(), radius, col, i32(cfg.num_segments))
}

// DrawListAddNgonCfg holds the options of add_ngon().
@[params]
pub struct DrawListAddNgonCfg {
pub:
	thickness f32 = 1
}

// add_ngon draws the outline of a regular polygon with `num_segments` sides (at least 3).
pub fn (dl &C.ImDrawList) add_ngon(center Vec2, radius f32, col u32, num_segments int, cfg DrawListAddNgonCfg) {
	C.ImDrawList_AddNgon(dl, center.c(), radius, col, i32(num_segments), cfg.thickness)
}

// add_ngon_filled fills a regular polygon with `num_segments` sides (at least 3).
pub fn (dl &C.ImDrawList) add_ngon_filled(center Vec2, radius f32, col u32, num_segments int) {
	C.ImDrawList_AddNgonFilled(dl, center.c(), radius, col, i32(num_segments))
}

// DrawListAddEllipseCfg holds the options of add_ellipse().
@[params]
pub struct DrawListAddEllipseCfg {
pub:
	rot          f32 // rotation in radians
	num_segments int // 0: automatic
	thickness    f32 = 1
}

// add_ellipse draws the outline of an ellipse with radii `radius.x` and `radius.y`.
pub fn (dl &C.ImDrawList) add_ellipse(center Vec2, radius Vec2, col u32, cfg DrawListAddEllipseCfg) {
	C.ImDrawList_AddEllipse(dl, center.c(), radius.c(), col, cfg.rot, i32(cfg.num_segments),
		cfg.thickness)
}

// DrawListAddEllipseFilledCfg holds the options of add_ellipse_filled().
@[params]
pub struct DrawListAddEllipseFilledCfg {
pub:
	rot          f32 // rotation in radians
	num_segments int // 0: automatic
}

// add_ellipse_filled fills an ellipse with radii `radius.x` and `radius.y`.
pub fn (dl &C.ImDrawList) add_ellipse_filled(center Vec2, radius Vec2, col u32, cfg DrawListAddEllipseFilledCfg) {
	C.ImDrawList_AddEllipseFilled(dl, center.c(), radius.c(), col, cfg.rot, i32(cfg.num_segments))
}

// add_text draws `text` at `pos` (its top-left corner) with the current font and size
// (ImDrawList::AddText, the ImVec2 overload). The text is drawn as is, never parsed as
// a format.
pub fn (dl &C.ImDrawList) add_text(pos Vec2, col u32, text string) {
	C.ImDrawList_AddText_Vec2(dl, pos.c(), col, cstr(text), cend(text))
}

// DrawListAddTextFontCfg holds the options of add_text_font().
@[params]
pub struct DrawListAddTextFontCfg {
pub:
	wrap_width         f32   // > 0: wrap the text at this width
	cpu_fine_clip_rect ?Vec4 // clip glyphs to (x1, y1, x2, y2) on the CPU
}

// add_text_font draws `text` at `pos` with `font` (nil: the current font) at
// `font_size` pixels (0: the current size) (ImDrawList::AddText, the ImFont overload).
// The text is drawn as is, never parsed as a format.
pub fn (dl &C.ImDrawList) add_text_font(font &C.ImFont, font_size f32, pos Vec2, col u32, text string, cfg DrawListAddTextFontCfg) {
	mut clip := Vec4{} // laid out like ImVec4
	C.ImDrawList_AddText_FontPtr(dl, font, font_size, pos.c(), col, cstr(text), cend(text),
		cfg.wrap_width, opt_ptr(cfg.cpu_fine_clip_rect, mut clip))
}

// DrawListAddBezierCubicCfg holds the options of add_bezier_cubic().
@[params]
pub struct DrawListAddBezierCubicCfg {
pub:
	num_segments int // 0: automatic
}

// add_bezier_cubic draws a cubic Bezier curve from `p1` to `p4` with control points
// `p2` and `p3`.
pub fn (dl &C.ImDrawList) add_bezier_cubic(p1 Vec2, p2 Vec2, p3 Vec2, p4 Vec2, col u32, thickness f32, cfg DrawListAddBezierCubicCfg) {
	C.ImDrawList_AddBezierCubic(dl, p1.c(), p2.c(), p3.c(), p4.c(), col, thickness, i32(cfg.num_segments))
}

// DrawListAddBezierQuadraticCfg holds the options of add_bezier_quadratic().
@[params]
pub struct DrawListAddBezierQuadraticCfg {
pub:
	num_segments int // 0: automatic
}

// add_bezier_quadratic draws a quadratic Bezier curve from `p1` to `p3` with control
// point `p2`.
pub fn (dl &C.ImDrawList) add_bezier_quadratic(p1 Vec2, p2 Vec2, p3 Vec2, col u32, thickness f32, cfg DrawListAddBezierQuadraticCfg) {
	C.ImDrawList_AddBezierQuadratic(dl, p1.c(), p2.c(), p3.c(), col, thickness, i32(cfg.num_segments))
}

// ---- polygons

// vec2_ptr is the C view of `points` (Vec2 has ImVec2's layout).
@[inline]
fn vec2_ptr(points []Vec2) &C.ImVec2_c {
	return unsafe { &C.ImVec2_c(points.data) }
}

// DrawListAddPolylineCfg holds the options of add_polyline().
@[params]
pub struct DrawListAddPolylineCfg {
pub:
	flags DrawFlags // .closed joins the last point to the first
}

// add_polyline draws lines through `points` (at least 2).
pub fn (dl &C.ImDrawList) add_polyline(points []Vec2, col u32, thickness f32, cfg DrawListAddPolylineCfg) {
	C.ImDrawList_AddPolyline(dl, vec2_ptr(points), i32(points.len), col, thickness, cfg.flags)
}

// add_convex_poly_filled fills the convex polygon `points` (at least 3, clockwise).
pub fn (dl &C.ImDrawList) add_convex_poly_filled(points []Vec2, col u32) {
	C.ImDrawList_AddConvexPolyFilled(dl, vec2_ptr(points), i32(points.len), col)
}

// add_concave_poly_filled fills the simple polygon `points` (at least 3, no
// self-intersections or holes). It is O(n^2); prefer add_convex_poly_filled for convex
// polygons.
pub fn (dl &C.ImDrawList) add_concave_poly_filled(points []Vec2, col u32) {
	C.ImDrawList_AddConcavePolyFilled(dl, vec2_ptr(points), i32(points.len), col)
}

// ---- images

// DrawListAddImageCfg holds the options of add_image().
@[params]
pub struct DrawListAddImageCfg {
pub:
	uv_min Vec2 // texture coordinates of p_min
	uv_max Vec2 = Vec2{1, 1} // texture coordinates of p_max
	col    u32  = 0xFFFFFFFF // tint (IM_COL32_WHITE: none)
}

// add_image draws texture `tex` into the rectangle `p_min`..`p_max`.
pub fn (dl &C.ImDrawList) add_image(tex TextureRef, p_min Vec2, p_max Vec2, cfg DrawListAddImageCfg) {
	C.ImDrawList_AddImage(dl, tex.c(), p_min.c(), p_max.c(), cfg.uv_min.c(), cfg.uv_max.c(),
		cfg.col)
}

// DrawListAddImageQuadCfg holds the options of add_image_quad().
@[params]
pub struct DrawListAddImageQuadCfg {
pub:
	uv1 Vec2 // texture coordinates of p1
	uv2 Vec2 = Vec2{1, 0}
	uv3 Vec2 = Vec2{1, 1}
	uv4 Vec2 = Vec2{0, 1}
	col u32  = 0xFFFFFFFF // tint (IM_COL32_WHITE: none)
}

// add_image_quad draws texture `tex` into the quadrilateral p1, p2, p3, p4.
pub fn (dl &C.ImDrawList) add_image_quad(tex TextureRef, p1 Vec2, p2 Vec2, p3 Vec2, p4 Vec2, cfg DrawListAddImageQuadCfg) {
	C.ImDrawList_AddImageQuad(dl, tex.c(), p1.c(), p2.c(), p3.c(), p4.c(), cfg.uv1.c(),
		cfg.uv2.c(), cfg.uv3.c(), cfg.uv4.c(), cfg.col)
}

// DrawListAddImageRoundedCfg holds the options of add_image_rounded().
@[params]
pub struct DrawListAddImageRoundedCfg {
pub:
	flags DrawFlags // which corners are rounded (default: all)
}

// add_image_rounded draws texture `tex` into the rectangle `p_min`..`p_max` with
// rounded corners of radius `rounding`.
pub fn (dl &C.ImDrawList) add_image_rounded(tex TextureRef, p_min Vec2, p_max Vec2, uv_min Vec2, uv_max Vec2, col u32, rounding f32, cfg DrawListAddImageRoundedCfg) {
	C.ImDrawList_AddImageRounded(dl, tex.c(), p_min.c(), p_max.c(), uv_min.c(), uv_max.c(),
		col, rounding, cfg.flags)
}

// ---- paths: add points, then fill or stroke them (which clears the path)

// path_clear drops the points of the current path.
pub fn (dl &C.ImDrawList) path_clear() {
	C.ImDrawList_PathClear(dl)
}

// path_line_to adds `pos` to the path.
pub fn (dl &C.ImDrawList) path_line_to(pos Vec2) {
	C.ImDrawList_PathLineTo(dl, pos.c())
}

// path_line_to_merge_duplicate adds `pos` to the path unless it equals the last point.
pub fn (dl &C.ImDrawList) path_line_to_merge_duplicate(pos Vec2) {
	C.ImDrawList_PathLineToMergeDuplicate(dl, pos.c())
}

// path_fill_convex fills the path as a convex polygon (clockwise) and clears it.
pub fn (dl &C.ImDrawList) path_fill_convex(col u32) {
	C.ImDrawList_PathFillConvex(dl, col)
}

// path_fill_concave fills the path as a simple concave polygon and clears it.
pub fn (dl &C.ImDrawList) path_fill_concave(col u32) {
	C.ImDrawList_PathFillConcave(dl, col)
}

// DrawListPathStrokeCfg holds the options of path_stroke().
@[params]
pub struct DrawListPathStrokeCfg {
pub:
	thickness f32 = 1
	flags     DrawFlags // .closed joins the last point to the first
}

// path_stroke draws lines through the path's points and clears it.
pub fn (dl &C.ImDrawList) path_stroke(col u32, cfg DrawListPathStrokeCfg) {
	C.ImDrawList_PathStroke(dl, col, cfg.thickness, cfg.flags)
}

// DrawListPathArcToCfg holds the options of path_arc_to().
@[params]
pub struct DrawListPathArcToCfg {
pub:
	num_segments int // 0: automatic
}

// path_arc_to adds a circular arc from angle `a_min` to `a_max` (radians, clockwise
// from the +x axis) to the path.
pub fn (dl &C.ImDrawList) path_arc_to(center Vec2, radius f32, a_min f32, a_max f32, cfg DrawListPathArcToCfg) {
	C.ImDrawList_PathArcTo(dl, center.c(), radius, a_min, a_max, i32(cfg.num_segments))
}

// path_arc_to_fast adds a circular arc using precomputed angles of a 12-step circle:
// `a_min_of_12` and `a_max_of_12` count twelfths of a turn (0..12, may go beyond).
pub fn (dl &C.ImDrawList) path_arc_to_fast(center Vec2, radius f32, a_min_of_12 int, a_max_of_12 int) {
	C.ImDrawList_PathArcToFast(dl, center.c(), radius, i32(a_min_of_12), i32(a_max_of_12))
}

// DrawListPathEllipticalArcToCfg holds the options of path_elliptical_arc_to().
@[params]
pub struct DrawListPathEllipticalArcToCfg {
pub:
	num_segments int // 0: automatic
}

// path_elliptical_arc_to adds an elliptical arc with radii `radius`, rotated by `rot`
// radians, from angle `a_min` to `a_max` to the path.
pub fn (dl &C.ImDrawList) path_elliptical_arc_to(center Vec2, radius Vec2, rot f32, a_min f32, a_max f32, cfg DrawListPathEllipticalArcToCfg) {
	C.ImDrawList_PathEllipticalArcTo(dl, center.c(), radius.c(), rot, a_min, a_max, i32(cfg.num_segments))
}

// DrawListPathBezierCubicCurveToCfg holds the options of path_bezier_cubic_curve_to().
@[params]
pub struct DrawListPathBezierCubicCurveToCfg {
pub:
	num_segments int // 0: automatic
}

// path_bezier_cubic_curve_to adds a cubic Bezier curve from the last point to `p4`
// with control points `p2` and `p3` to the path.
pub fn (dl &C.ImDrawList) path_bezier_cubic_curve_to(p2 Vec2, p3 Vec2, p4 Vec2, cfg DrawListPathBezierCubicCurveToCfg) {
	C.ImDrawList_PathBezierCubicCurveTo(dl, p2.c(), p3.c(), p4.c(), i32(cfg.num_segments))
}

// DrawListPathBezierQuadraticCurveToCfg holds the options of
// path_bezier_quadratic_curve_to().
@[params]
pub struct DrawListPathBezierQuadraticCurveToCfg {
pub:
	num_segments int // 0: automatic
}

// path_bezier_quadratic_curve_to adds a quadratic Bezier curve from the last point to
// `p3` with control point `p2` to the path.
pub fn (dl &C.ImDrawList) path_bezier_quadratic_curve_to(p2 Vec2, p3 Vec2, cfg DrawListPathBezierQuadraticCurveToCfg) {
	C.ImDrawList_PathBezierQuadraticCurveTo(dl, p2.c(), p3.c(), i32(cfg.num_segments))
}

// DrawListPathRectCfg holds the options of path_rect().
@[params]
pub struct DrawListPathRectCfg {
pub:
	rounding f32       // corner radius in pixels
	flags    DrawFlags // which corners are rounded (default: all)
}

// path_rect adds the outline of the rectangle `rect_min`..`rect_max` to the path.
pub fn (dl &C.ImDrawList) path_rect(rect_min Vec2, rect_max Vec2, cfg DrawListPathRectCfg) {
	C.ImDrawList_PathRect(dl, rect_min.c(), rect_max.c(), cfg.rounding, cfg.flags)
}

// ---- callbacks and commands

// DrawListAddCallbackCfg holds the options of add_callback().
@[params]
pub struct DrawListAddCallbackCfg {
pub:
	// userdata_size 0: `userdata` is stored as is (ImDrawCmd.UserCallbackData is this
	// pointer), so it must stay valid until the frame has been rendered (see
	// add_callback). > 0: that many bytes at `userdata` are copied into the draw list
	// during the call, and UserCallbackData points to the copy.
	userdata      voidptr
	userdata_size uint
}

// add_callback adds a command that makes the renderer call `callback` instead of
// drawing (to change render state or draw something custom). The GLFW + OpenGL 3 host
// calls it with the OpenGL context current. To reset the renderer's state, pass
// `unsafe { imgui.DrawCallback(imgui.platform_io().DrawCallback_ResetRenderState) }`.
//
// Lifetime: with `userdata_size` 0 Dear ImGui keeps only the `userdata` pointer, in
// its own heap, which V's garbage collector does not scan. The caller must keep the
// object alive and referenced from V memory (a global, a field of the app state, a
// variable that lives past rendering) until the frame has been rendered; an object
// referenced only from the draw list, as in `add_callback(cb, userdata: &State{})`,
// may be collected before the callback runs. Alternatively pass `userdata_size` > 0
// to copy the bytes into the draw list; then they must not contain pointers to
// V memory either.
pub fn (dl &C.ImDrawList) add_callback(callback DrawCallback, cfg DrawListAddCallbackCfg) {
	// through a voidptr variable: ImDrawCallback takes const pointers, DrawCallback does not
	cb := voidptr(callback)
	C.ImDrawList_AddCallback(dl, cb, cfg.userdata, cfg.userdata_size)
}

// add_draw_cmd starts a new draw command, so the following primitives are not merged
// into the previous one (for dependent rendering or blending).
pub fn (dl &C.ImDrawList) add_draw_cmd() {
	C.ImDrawList_AddDrawCmd(dl)
}

// clone_output returns a copy of the list's commands, indices and vertices, for reading
// or rendering them later (e.g. on another thread, or added to an ImDrawData with
// add_draw_list()). The copy is owned by the caller: free() it before the context is
// destroyed. It uses the same shared data (fonts, tessellation settings) as this list
// (ImDrawList::CloneOutput, then _SetDrawListSharedData; CloneOutput alone leaves it
// without any). It has no clip rectangle or texture stack and its write position is
// not set, so do not add to the copied output: to draw into the copy, call
// reset_for_new_frame() first (which drops the copied output), then push a clip
// rectangle and a texture as for DrawList.new().
pub fn (dl &C.ImDrawList) clone_output() DrawList {
	ptr := C.ImDrawList_CloneOutput(dl)
	C.ImDrawList__SetDrawListSharedData(ptr, dl._Data)
	return DrawList{ptr}
}

// calc_circle_auto_segment_count returns the number of segments Dear ImGui uses for a
// circle of `radius` pixels when num_segments is 0 (ImDrawList::_CalcCircleAutoSegmentCount).
pub fn (dl &C.ImDrawList) calc_circle_auto_segment_count(radius f32) int {
	return int(C.ImDrawList__CalcCircleAutoSegmentCount(dl, radius))
}

// ---- channels: draw out of order, then merge (see also DrawListSplitter)

// channels_split splits the list into `count` channels (layers), drawing into channel 0.
// Channels cannot be nested; use a DrawListSplitter for that.
pub fn (dl &C.ImDrawList) channels_split(count int) {
	C.ImDrawList_ChannelsSplit(dl, i32(count))
}

// channels_merge merges the channels back, in order: channel 0 is drawn first.
pub fn (dl &C.ImDrawList) channels_merge() {
	C.ImDrawList_ChannelsMerge(dl)
}

// channels_set_current makes the following primitives go to channel `n`.
pub fn (dl &C.ImDrawList) channels_set_current(n int) {
	C.ImDrawList_ChannelsSetCurrent(dl, i32(n))
}

// ---- primitive allocation: raw triangles
//
// prim_reserve() reserves space for indices and vertices; the other prim_* methods
// write into that space, one index or vertex at a time. Dear ImGui does not check the
// space, so these methods do: each panics when the reserved space left is too small
// for what it writes, or for an index that refers to no vertex of the current command.
// Each vertex has a position, a UV in the current texture (font_tex_uv_white_pixel()
// for solid colour) and a colour.

// prim_vtx_left is the number of reserved vertices not written yet.
fn (dl &C.ImDrawList) prim_vtx_left() i64 {
	if dl.VtxBuffer.Data == unsafe { nil } || dl._VtxWritePtr == unsafe { nil } {
		return 0
	}
	buf_end := u64(voidptr(dl.VtxBuffer.Data)) + u64(dl.VtxBuffer.Size) * sizeof(C.ImDrawVert)
	return (i64(buf_end) - i64(u64(voidptr(dl._VtxWritePtr)))) / i64(sizeof(C.ImDrawVert))
}

// prim_idx_left is the number of reserved indices not written yet.
fn (dl &C.ImDrawList) prim_idx_left() i64 {
	if dl.IdxBuffer.Data == unsafe { nil } || dl._IdxWritePtr == unsafe { nil } {
		return 0
	}
	buf_end := u64(voidptr(dl.IdxBuffer.Data)) + u64(dl.IdxBuffer.Size) * sizeof(u16)
	return (i64(buf_end) - i64(u64(voidptr(dl._IdxWritePtr)))) / i64(sizeof(u16))
}

// prim_check panics unless `idx_count` indices and `vtx_count` vertices are reserved and
// not written yet.
fn (dl &C.ImDrawList) prim_check(name string, idx_count int, vtx_count int) {
	vtx_left := dl.prim_vtx_left()
	idx_left := dl.prim_idx_left()
	if vtx_left < vtx_count || idx_left < idx_count {
		panic('imgui.DrawList.${name}: needs ${idx_count} indices and ${vtx_count} vertices of the reservation, but only ${idx_left} and ${vtx_left} are reserved and not written yet (call prim_reserve first)')
	}
}

// prim_reserve reserves `idx_count` indices and `vtx_count` vertices (both >= 0; it
// panics otherwise) for the prim_* methods to write.
pub fn (dl &C.ImDrawList) prim_reserve(idx_count int, vtx_count int) {
	if idx_count < 0 || vtx_count < 0 || i64(dl.IdxBuffer.Size) + idx_count > max_i32
		|| i64(dl.VtxBuffer.Size) + vtx_count > max_i32 {
		panic('imgui.DrawList.prim_reserve: bad counts ${idx_count} indices, ${vtx_count} vertices')
	}
	if dl.CmdBuffer.Size == 0 {
		panic('imgui.DrawList.prim_reserve: the draw list has no command (reset_for_new_frame it first)')
	}
	C.ImDrawList_PrimReserve(dl, i32(idx_count), i32(vtx_count))
}

// prim_unreserve releases reserved indices and vertices that were not written. It
// panics for a negative count or more than were reserved and not written.
pub fn (dl &C.ImDrawList) prim_unreserve(idx_count int, vtx_count int) {
	if idx_count < 0 || vtx_count < 0 {
		panic('imgui.DrawList.prim_unreserve: bad counts ${idx_count} indices, ${vtx_count} vertices')
	}
	dl.prim_check('prim_unreserve', idx_count, vtx_count)
	// PrimUnreserve takes the indices off the last command.
	if dl.CmdBuffer.Size == 0
		|| u64(idx_count) > u64(unsafe { dl.CmdBuffer.Data[dl.CmdBuffer.Size - 1].ElemCount }) {
		panic('imgui.DrawList.prim_unreserve: the last command has fewer than ${idx_count} indices')
	}
	C.ImDrawList_PrimUnreserve(dl, i32(idx_count), i32(vtx_count))
}

// prim_rect writes the axis-aligned rectangle `a` (top-left) .. `b` (bottom-right)
// (6 indices, 4 vertices).
pub fn (dl &C.ImDrawList) prim_rect(a Vec2, b Vec2, col u32) {
	dl.prim_check('prim_rect', 6, 4)
	C.ImDrawList_PrimRect(dl, a.c(), b.c(), col)
}

// prim_rect_uv writes a textured axis-aligned rectangle (6 indices, 4 vertices).
pub fn (dl &C.ImDrawList) prim_rect_uv(a Vec2, b Vec2, uv_a Vec2, uv_b Vec2, col u32) {
	dl.prim_check('prim_rect_uv', 6, 4)
	C.ImDrawList_PrimRectUV(dl, a.c(), b.c(), uv_a.c(), uv_b.c(), col)
}

// prim_quad_uv writes a textured quadrilateral (6 indices, 4 vertices).
pub fn (dl &C.ImDrawList) prim_quad_uv(a Vec2, b Vec2, c Vec2, d Vec2, uv_a Vec2, uv_b Vec2, uv_c Vec2, uv_d Vec2, col u32) {
	dl.prim_check('prim_quad_uv', 6, 4)
	C.ImDrawList_PrimQuadUV(dl, a.c(), b.c(), c.c(), d.c(), uv_a.c(), uv_b.c(), uv_c.c(),
		uv_d.c(), col)
}

// prim_write_vtx writes one vertex (no index).
pub fn (dl &C.ImDrawList) prim_write_vtx(pos Vec2, uv Vec2, col u32) {
	dl.prim_check('prim_write_vtx', 0, 1)
	C.ImDrawList_PrimWriteVtx(dl, pos.c(), uv.c(), col)
}

// prim_write_idx writes one index; `idx` is relative to the command's vertex offset
// (use the list's _VtxCurrentIdx for the next vertex) and must refer to a vertex that
// is written or reserved (it panics otherwise).
pub fn (dl &C.ImDrawList) prim_write_idx(idx u16) {
	dl.prim_check('prim_write_idx', 1, 0)
	if u64(idx) + u64(dl._CmdHeader.VtxOffset) >= u64(dl.VtxBuffer.Size) {
		panic("imgui.DrawList.prim_write_idx: index ${idx} refers to no vertex (${u64(dl.VtxBuffer.Size) - u64(dl._CmdHeader.VtxOffset)} from the command's vertex offset)")
	}
	C.ImDrawList_PrimWriteIdx(dl, idx)
}

// prim_vtx writes one vertex and an index to it (1 index, 1 vertex).
pub fn (dl &C.ImDrawList) prim_vtx(pos Vec2, uv Vec2, col u32) {
	dl.prim_check('prim_vtx', 1, 1)
	C.ImDrawList_PrimVtx(dl, pos.c(), uv.c(), col)
}

// ---- draw lists created by V code

// DrawList owns a draw list created by V code (DrawList.new(), clone_output()), e.g.
// to build geometry outside a window and add it to an ImDrawData. Draw into it with
// the &C.ImDrawList methods through raw() (a clone only after reset_for_new_frame(),
// see clone_output). free() it before the context it was created with is destroyed.
//
//	mut d := imgui.DrawList.new(imgui.draw_list_shared_data())
//	d.raw().push_clip_rect_full_screen()
//	d.raw().add_circle_filled(c, 10, col)
//	d.free()
pub struct DrawList {
mut:
	ptr &C.ImDrawList
}

// DrawList.new creates an empty draw list that uses `shared_data`
// (draw_list_shared_data(): the current context's fonts and tessellation settings) and
// prepares it for drawing (_ResetForNewFrame). Push a clip rectangle and a texture
// before adding primitives, as Dear ImGui does for its own lists. `shared_data` must
// not be nil (it panics): every drawing method of a list reads it.
pub fn DrawList.new(shared_data &C.ImDrawListSharedData) DrawList {
	if shared_data == unsafe { nil } {
		panic('imgui.DrawList.new: shared_data is nil; pass imgui.draw_list_shared_data()')
	}
	ptr := C.ImDrawList_ImDrawList(shared_data)
	C.ImDrawList__ResetForNewFrame(ptr)
	return DrawList{ptr}
}

// raw returns the ImDrawList, for its drawing methods and for cimgui.
pub fn (d &DrawList) raw() &C.ImDrawList {
	return d.ptr
}

// reset_for_new_frame drops every command, vertex and index and the clip and
// texture stacks, so the list can be drawn again (ImDrawList::_ResetForNewFrame).
// It panics for a list without shared data (only a clone of a list made in C can be
// one).
pub fn (mut d DrawList) reset_for_new_frame() {
	if d.ptr._Data == unsafe { nil } {
		panic('imgui.DrawList.reset_for_new_frame: the draw list has no shared data')
	}
	C.ImDrawList__ResetForNewFrame(d.ptr)
}

// clear_free_memory drops everything like reset_for_new_frame and also frees the
// buffers (ImDrawList::_ClearFreeMemory). Call reset_for_new_frame before drawing again.
pub fn (mut d DrawList) clear_free_memory() {
	C.ImDrawList__ClearFreeMemory(d.ptr)
}

// pop_unused_draw_cmd removes trailing commands that draw nothing, as Dear ImGui does
// before rendering its own lists (ImDrawList::_PopUnusedDrawCmd).
pub fn (mut d DrawList) pop_unused_draw_cmd() {
	C.ImDrawList__PopUnusedDrawCmd(d.ptr)
}

// free destroys the draw list (safe to call twice).
pub fn (mut d DrawList) free() {
	if d.ptr != unsafe { nil } {
		C.ImDrawList_destroy(d.ptr)
		d.ptr = unsafe { nil }
	}
}

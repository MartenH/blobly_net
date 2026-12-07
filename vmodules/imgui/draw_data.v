module imgui

// Draw data (what render() produces for the renderer), draw commands, and draw list
// splitters.

// ---- ImDrawData: the frame's draw lists (draw_data() returns it after render())

// draw_lists returns the draw lists to render, in order.
pub fn (dd &C.ImDrawData) draw_lists() []&C.ImDrawList {
	mut out := []&C.ImDrawList{cap: int(dd.CmdLists.Size)}
	for i in 0 .. int(dd.CmdLists.Size) {
		out << unsafe { dd.CmdLists.Data[i] }
	}
	return out
}

// clear empties the draw data (no draw lists, Valid false). The lists themselves are
// not freed.
pub fn (dd &C.ImDrawData) clear() {
	C.ImDrawData_Clear(dd)
}

// add_draw_list appends a draw list (e.g. a DrawList's raw()) to the draw data and adds
// its counts to TotalVtxCount and TotalIdxCount. The draw data does not own it.
pub fn (dd &C.ImDrawData) add_draw_list(draw_list &C.ImDrawList) {
	C.ImDrawData_AddDrawList(dd, draw_list)
}

// de_index_all_buffers converts every draw list from indexed to non-indexed vertices,
// for renderers that cannot draw indexed triangles. It is slow; prefer indexed
// rendering.
pub fn (dd &C.ImDrawData) de_index_all_buffers() {
	C.ImDrawData_DeIndexAllBuffers(dd)
}

// scale_clip_rects multiplies the clip rectangle of every command by `fb_scale`, for an
// output whose resolution differs from the one Dear ImGui expects.
pub fn (dd &C.ImDrawData) scale_clip_rects(fb_scale Vec2) {
	C.ImDrawData_ScaleClipRects(dd, fb_scale.c())
}

// ---- ImDrawCmd: one draw call of a draw list

// commands returns the draw commands of the list (pointers into it, valid until the
// list changes).
pub fn (dl &C.ImDrawList) commands() []&C.ImDrawCmd {
	mut out := []&C.ImDrawCmd{cap: int(dl.CmdBuffer.Size)}
	for i in 0 .. int(dl.CmdBuffer.Size) {
		out << unsafe { &dl.CmdBuffer.Data[i] }
	}
	return out
}

// tex_id returns the texture the command draws with (ImDrawCmd::GetTexID): the
// renderer's id of a texture created by Dear ImGui (fonts), or the id of the
// TextureRef given to image() or add_image(). It must only be called for textures the
// renderer has created.
pub fn (cmd &C.ImDrawCmd) tex_id() u64 {
	return C.ImDrawCmd_GetTexID(cmd)
}

// ---- ImDrawListSplitter: channels that can be nested

// DrawListSplitter splits a draw list into channels (layers) that are drawn into out
// of order and merged back; unlike the draw list's channels_split(), splitters can be
// nested. Create it once and reuse it:
//
//	mut sp := imgui.DrawListSplitter.new()
//	sp.split(dl, 2)
//	sp.set_current_channel(dl, 1) // foreground
//	dl.add_text(p, col, 'over')
//	sp.set_current_channel(dl, 0) // background
//	dl.add_rect_filled(p, q, bg)
//	sp.merge(dl)
//	sp.free()
pub struct DrawListSplitter {
mut:
	ptr &C.ImDrawListSplitter
}

// DrawListSplitter.new creates a splitter.
pub fn DrawListSplitter.new() DrawListSplitter {
	return DrawListSplitter{C.ImDrawListSplitter_ImDrawListSplitter()}
}

// raw returns the ImDrawListSplitter, for calling cimgui directly.
pub fn (s &DrawListSplitter) raw() &C.ImDrawListSplitter {
	return s.ptr
}

// clear resets the splitter to one channel and keeps its memory for the next split.
pub fn (mut s DrawListSplitter) clear() {
	C.ImDrawListSplitter_Clear(s.ptr)
}

// clear_free_memory frees the channels' memory.
pub fn (mut s DrawListSplitter) clear_free_memory() {
	C.ImDrawListSplitter_ClearFreeMemory(s.ptr)
}

// split splits `draw_list` into `count` channels and draws into channel 0.
pub fn (mut s DrawListSplitter) split(draw_list &C.ImDrawList, count int) {
	C.ImDrawListSplitter_Split(s.ptr, draw_list, i32(count))
}

// merge merges the channels back into `draw_list`, channel 0 first.
pub fn (mut s DrawListSplitter) merge(draw_list &C.ImDrawList) {
	C.ImDrawListSplitter_Merge(s.ptr, draw_list)
}

// set_current_channel makes the following primitives of `draw_list` go to channel
// `channel_idx`.
pub fn (mut s DrawListSplitter) set_current_channel(draw_list &C.ImDrawList, channel_idx int) {
	C.ImDrawListSplitter_SetCurrentChannel(s.ptr, draw_list, i32(channel_idx))
}

// free frees the splitter (safe to call twice).
pub fn (mut s DrawListSplitter) free() {
	if s.ptr != unsafe { nil } {
		C.ImDrawListSplitter_destroy(s.ptr)
		s.ptr = unsafe { nil }
	}
}

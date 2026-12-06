module imgui

// Tree nodes with a separate id, tree pushes, closable headers and tree open state.
// tree_node(), tree_node_ex(), tree_pop() and collapsing_header() are in widgets.v.
// Labels are drawn as text (the argument of a constant "%.*s" format), never parsed as
// a format string.

// tree_node_id draws a tree node showing `label` whose id is `id` (so the label can
// change without the node losing its open state); returns true when it is open, then
// call tree_pop() (ImGui::TreeNode(str_id, fmt, ...)).
pub fn tree_node_id(id string, label string) bool {
	return C.igTreeNode_StrStr(cstr(id), c'%.*s', i32(label.len), label.str)
}

// tree_node_ptr is tree_node_id() with a pointer as the id (e.g. the address of the
// object the node shows) (ImGui::TreeNode(ptr_id, fmt, ...)).
pub fn tree_node_ptr(id voidptr, label string) bool {
	return C.igTreeNode_Ptr(id, c'%.*s', i32(label.len), label.str)
}

// tree_node_ex_id is tree_node_id() with flags (ImGui::TreeNodeEx(str_id, flags, fmt,
// ...)); returns true when the node is open (then call tree_pop(), unless
// flags has .no_tree_push_on_open).
pub fn tree_node_ex_id(id string, label string, cfg TreeCfg) bool {
	return C.igTreeNodeEx_StrStr(cstr(id), cfg.flags, c'%.*s', i32(label.len), label.str)
}

// tree_node_ex_ptr is tree_node_ex_id() with a pointer as the id (ImGui::TreeNodeEx(
// ptr_id, flags, fmt, ...)).
pub fn tree_node_ex_ptr(id voidptr, label string, cfg TreeCfg) bool {
	return C.igTreeNodeEx_Ptr(id, cfg.flags, c'%.*s', i32(label.len), label.str)
}

// tree_push indents following items and pushes `id` on the id stack, like an open
// tree node without the node itself; pair it with tree_pop().
pub fn tree_push(id string) {
	C.igTreePush_Str(cstr(id))
}

// tree_push_ptr is tree_push() with a pointer as the id.
pub fn tree_push_ptr(id voidptr) {
	C.igTreePush_Ptr(id)
}

// tree_node_to_label_spacing is the horizontal distance in pixels from the start of a
// tree node to its label (the arrow and its padding), e.g. to line text up with labels
// (ImGui::GetTreeNodeToLabelSpacing).
pub fn tree_node_to_label_spacing() f32 {
	return C.igGetTreeNodeToLabelSpacing()
}

// collapsing_header_closable is collapsing_header() with a close button on the right
// that sets `visible` to false. Nothing is drawn while `visible` is false; returns true
// when the header is open (ImGui::CollapsingHeader(label, p_visible, flags)).
pub fn collapsing_header_closable(label string, visible &bool, cfg TreeCfg) bool {
	return C.igCollapsingHeader_BoolPtr(cstr(label), visible, cfg.flags)
}

// set_next_item_storage_id makes the next tree node or collapsing header keep its open
// state under `storage_id` instead of its own id (read it with tree_node_get_open()).
pub fn set_next_item_storage_id(storage_id u32) {
	C.igSetNextItemStorageID(storage_id)
}

// tree_node_get_open reports whether the tree node whose open state is stored under
// `storage_id` (its id, or the id given to set_next_item_storage_id()) in the current
// window is open.
pub fn tree_node_get_open(storage_id u32) bool {
	return C.igTreeNodeGetOpen(storage_id)
}

// is_item_toggled_open reports whether the last item (a tree node or collapsing
// header) was opened or closed in this frame.
pub fn is_item_toggled_open() bool {
	return C.igIsItemToggledOpen()
}

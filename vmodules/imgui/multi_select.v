module imgui

// Multi-select: selection with Ctrl/Shift-click, box selection and keyboard, for lists
// and trees whose items are selectable() or tree nodes. A frame does:
//
//	mut sel := imgui.SelectionBasicStorage.new()   // once; sel.free() at the end
//	ms := imgui.begin_multi_select(.clear_on_escape, selection_size: sel.size(), items_count: n)
//	sel.apply_requests(ms)
//	for i in 0 .. n {
//		imgui.set_next_item_selection_user_data(i)
//		imgui.selectable(names[i], sel.contains(u32(i)))
//	}
//	sel.apply_requests(imgui.end_multi_select())
//
// The selection user data of an item is any i64 the application chooses (an index, or
// an id); Dear ImGui reports ranges of it in the requests. SelectionBasicStorage maps
// indices to ids through an adapter (the default: the id is the index).

// BeginMultiSelectCfg holds the options of begin_multi_select().
@[params]
pub struct BeginMultiSelectCfg {
pub:
	selection_size int = -1 // number of selected items, if known (enables some shortcuts)
	items_count    int = -1 // number of items, needed for box-select and Ctrl+A
}

// begin_multi_select starts a multi-select scope; returns its requests (to apply before
// drawing the items: Ctrl+A, clearing). Close it with end_multi_select(). The returned
// object belongs to Dear ImGui and is valid until end_multi_select().
pub fn begin_multi_select(flags MultiSelectFlags, cfg BeginMultiSelectCfg) &C.ImGuiMultiSelectIO {
	return C.igBeginMultiSelect(flags, i32(cfg.selection_size), i32(cfg.items_count))
}

// end_multi_select ends the scope opened by begin_multi_select(); returns the requests
// of the clicks and keys of this frame, to apply to the selection. The returned object
// belongs to Dear ImGui and is valid until the next begin_multi_select().
pub fn end_multi_select() &C.ImGuiMultiSelectIO {
	return C.igEndMultiSelect()
}

// set_next_item_selection_user_data sets the selection user data (an index or an id)
// of the next item in a multi-select scope.
pub fn set_next_item_selection_user_data(selection_user_data i64) {
	C.igSetNextItemSelectionUserData(selection_user_data)
}

// is_item_toggled_selection reports whether the last item's selection state was
// toggled in this frame (only valid in a multi-select scope).
pub fn is_item_toggled_selection() bool {
	return C.igIsItemToggledSelection()
}

// SelectionRequest is one request of a C.ImGuiMultiSelectIO (ImGuiSelectionRequest):
// set every item's selection (.set_all) or the items from range_first_item to
// range_last_item (.set_range) to `selected`.
pub struct SelectionRequest {
pub:
	typ      SelectionRequestType
	selected bool
	// range_direction is +1 when the range was selected downwards (from range_first_item,
	// the anchor), -1 when upwards (from range_last_item), e.g. to keep the selection
	// order. Either way range_first_item is the item submitted first.
	range_direction  int
	range_first_item i64 // selection user data, inclusive (.set_range only)
	range_last_item  i64 // selection user data, inclusive (.set_range only)
}

// requests returns a copy of the selection requests in `io`.
pub fn (io &C.ImGuiMultiSelectIO) requests() []SelectionRequest {
	mut out := []SelectionRequest{cap: int(io.Requests.Size)}
	for i in 0 .. int(io.Requests.Size) {
		r := unsafe { &io.Requests.Data[i] }
		out << SelectionRequest{
			typ:              r.Type
			selected:         r.Selected
			range_direction:  int(r.RangeDirection)
			range_first_item: r.RangeFirstItem
			range_last_item:  r.RangeLastItem
		}
	}
	return out
}

// ---- ImGuiSelectionBasicStorage

// SelectionAdapterIndexToStorageId returns the id under which SelectionBasicStorage
// keeps item `idx` (ImGuiSelectionBasicStorage::AdapterIndexToStorageId). Read your
// data through `self.UserData`. It must be a top-level V function and must not panic.
pub type SelectionAdapterIndexToStorageId = fn (self &C.ImGuiSelectionBasicStorage, idx i32) u32

// SelectionBasicStorageNewCfg holds the options of SelectionBasicStorage.new().
@[params]
pub struct SelectionBasicStorageNewCfg {
pub:
	preserve_order bool // next_selected_item() returns items in selection order (slower)
	// user_data is for the adapter, as `self.UserData`. Dear ImGui's heap is not scanned
	// by V's garbage collector: the storage keeps a reference to it, so keep the storage
	// value (or another reference) alive for as long as the storage is used.
	user_data voidptr
	// adapter maps item indices to ids; nil: the id is the index
	adapter SelectionAdapterIndexToStorageId = unsafe { nil }
}

// SelectionBasicStorage is a V-owned ImGuiSelectionBasicStorage: the set of selected
// item ids, updated from multi-select requests. Free it with free().
pub struct SelectionBasicStorage {
mut:
	ptr &C.ImGuiSelectionBasicStorage
	// user_data is also in ptr.UserData, which the garbage collector does not see;
	// this reference keeps it alive while the storage value is.
	user_data voidptr
}

// SelectionBasicStorage.new creates an empty selection. `cfg.user_data` is kept
// referenced by the returned value; it must stay valid for as long as the storage is
// used (V's garbage collector does not scan Dear ImGui's heap, where `self.UserData`
// lives, so do not let the returned value go out of scope while the storage is used).
pub fn SelectionBasicStorage.new(cfg SelectionBasicStorageNewCfg) SelectionBasicStorage {
	ptr := C.ImGuiSelectionBasicStorage_ImGuiSelectionBasicStorage()
	unsafe {
		ptr.PreserveOrder = cfg.preserve_order
		ptr.UserData = cfg.user_data
		if cfg.adapter != nil {
			ptr.AdapterIndexToStorageId = voidptr(cfg.adapter)
		}
	}
	return SelectionBasicStorage{
		ptr:       ptr
		user_data: cfg.user_data
	}
}

// raw returns the ImGuiSelectionBasicStorage, for calling cimgui directly.
pub fn (s &SelectionBasicStorage) raw() &C.ImGuiSelectionBasicStorage {
	return s.ptr
}

// free frees the selection; calling it again does nothing.
pub fn (mut s SelectionBasicStorage) free() {
	if s.ptr != unsafe { nil } {
		C.ImGuiSelectionBasicStorage_destroy(s.ptr)
		s.ptr = unsafe { nil }
	}
}

// size is the number of selected items.
pub fn (s &SelectionBasicStorage) size() int {
	return int(s.ptr.Size)
}

// apply_requests updates the selection from the requests of begin_multi_select() or
// end_multi_select().
pub fn (mut s SelectionBasicStorage) apply_requests(ms_io &C.ImGuiMultiSelectIO) {
	C.ImGuiSelectionBasicStorage_ApplyRequests(s.ptr, ms_io)
}

// contains reports whether the item with id `id` is selected.
pub fn (s &SelectionBasicStorage) contains(id u32) bool {
	return C.ImGuiSelectionBasicStorage_Contains(s.ptr, id)
}

// clear deselects everything.
pub fn (mut s SelectionBasicStorage) clear() {
	C.ImGuiSelectionBasicStorage_Clear(s.ptr)
}

// swap exchanges the contents of the two selections.
pub fn (mut s SelectionBasicStorage) swap(mut r SelectionBasicStorage) {
	C.ImGuiSelectionBasicStorage_Swap(s.ptr, r.ptr)
}

// set_item_selected selects or deselects the item with id `id`.
pub fn (mut s SelectionBasicStorage) set_item_selected(id u32, selected bool) {
	C.ImGuiSelectionBasicStorage_SetItemSelected(s.ptr, id, selected)
}

// next_selected_item iterates over the selected ids: start with `it` set to nil and
// call it until it returns none. Do not change the selection while iterating
// (ImGuiSelectionBasicStorage::GetNextSelectedItem).
pub fn (s &SelectionBasicStorage) next_selected_item(it &voidptr) ?u32 {
	mut id := u32(0)
	if C.ImGuiSelectionBasicStorage_GetNextSelectedItem(s.ptr, it, &id) {
		return id
	}
	return none
}

// selected_ids returns every selected id (in selection order with preserve_order,
// else in an unspecified order) (ImGuiSelectionBasicStorage::GetNextSelectedItem).
pub fn (s &SelectionBasicStorage) selected_ids() []u32 {
	mut out := []u32{cap: s.size()}
	mut it := unsafe { nil }
	mut id := u32(0)
	for C.ImGuiSelectionBasicStorage_GetNextSelectedItem(s.ptr, &it, &id) {
		out << id
	}
	return out
}

// storage_id_from_index returns the id of the item at index `idx`, through the adapter
// (ImGuiSelectionBasicStorage::GetStorageIdFromIndex).
pub fn (s &SelectionBasicStorage) storage_id_from_index(idx int) u32 {
	return C.ImGuiSelectionBasicStorage_GetStorageIdFromIndex(s.ptr, i32(idx))
}

// ---- ImGuiSelectionExternalStorage

// SelectionExternalSetItemSelected selects or deselects item `idx` in the
// application's own data (ImGuiSelectionExternalStorage::AdapterSetItemSelected).
// Reach the data through `self.UserData`. It must be a top-level V function and must
// not panic.
pub type SelectionExternalSetItemSelected = fn (self &C.ImGuiSelectionExternalStorage, idx i32, selected bool)

// SelectionExternalStorageNewCfg holds the options of SelectionExternalStorage.new().
@[params]
pub struct SelectionExternalStorageNewCfg {
pub:
	// user_data is passed to the adapter as `self.UserData`. Dear ImGui's heap is not
	// scanned by V's garbage collector: the storage keeps a reference to it, so keep the
	// storage value (or another reference) alive for as long as the storage is used.
	user_data voidptr
}

// SelectionExternalStorage is a V-owned ImGuiSelectionExternalStorage: it applies
// multi-select requests to a selection the application stores itself (e.g. a `selected`
// field per item), through `set_item_selected`. Free it with free().
pub struct SelectionExternalStorage {
mut:
	ptr &C.ImGuiSelectionExternalStorage
	// user_data is also in ptr.UserData, which the garbage collector does not see;
	// this reference keeps it alive while the storage value is.
	user_data voidptr
}

// SelectionExternalStorage.new creates the adapter; `set_item_selected` is called for
// every item a request changes. `cfg.user_data` is kept referenced by the returned
// value; it must stay valid for as long as the storage is used (V's garbage collector
// does not scan Dear ImGui's heap, where `self.UserData` lives, so do not let the
// returned value go out of scope while the storage is used).
pub fn SelectionExternalStorage.new(set_item_selected SelectionExternalSetItemSelected, cfg SelectionExternalStorageNewCfg) SelectionExternalStorage {
	ptr := C.ImGuiSelectionExternalStorage_ImGuiSelectionExternalStorage()
	unsafe {
		ptr.UserData = cfg.user_data
		ptr.AdapterSetItemSelected = voidptr(set_item_selected)
	}
	return SelectionExternalStorage{
		ptr:       ptr
		user_data: cfg.user_data
	}
}

// raw returns the ImGuiSelectionExternalStorage, for calling cimgui directly.
pub fn (s &SelectionExternalStorage) raw() &C.ImGuiSelectionExternalStorage {
	return s.ptr
}

// free frees the adapter; calling it again does nothing.
pub fn (mut s SelectionExternalStorage) free() {
	if s.ptr != unsafe { nil } {
		C.ImGuiSelectionExternalStorage_destroy(s.ptr)
		s.ptr = unsafe { nil }
	}
}

// apply_requests calls the adapter for the items the requests of begin_multi_select()
// or end_multi_select() change. The items' selection user data must be their index.
pub fn (mut s SelectionExternalStorage) apply_requests(ms_io &C.ImGuiMultiSelectIO) {
	C.ImGuiSelectionExternalStorage_ApplyRequests(s.ptr, ms_io)
}

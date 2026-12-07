module imgui

// ImGuiStorage: a sorted key (ImGuiID) to value (int, bool, float or pointer) map. Each
// window has one, its state storage (state_storage()), where tree nodes and other
// widgets keep their state; it can also hold application state per id. Storage is one
// created by V code. The methods are on C.ImGuiStorage, so both work the same:
//
//	st := imgui.state_storage()
//	st.set_int(imgui.get_id('clicks'), st.get_int(imgui.get_id('clicks')) + 1)
//
// ImGuiStoragePair (the entries of `Data`) is a plain C struct; its constructors are
// not wrapped.

// state_storage returns the state storage of the current window (ImGui::
// GetStateStorage). It belongs to Dear ImGui (or to whoever set it with
// set_state_storage()).
pub fn state_storage() &C.ImGuiStorage {
	return C.igGetStateStorage()
}

// set_state_storage replaces the state storage of the current window, e.g. with a
// Storage's raw(), until the window ends: the tree nodes and widgets that follow keep
// their state there. The storage must stay valid while Dear ImGui uses it.
pub fn set_state_storage(storage &C.ImGuiStorage) {
	C.igSetStateStorage(storage)
}

// StorageIntCfg holds the options of get_int() and get_int_ref().
@[params]
pub struct StorageIntCfg {
pub:
	default_val int // returned (and, for get_int_ref, stored) when the key is not there
}

// StorageBoolCfg holds the options of get_bool() and get_bool_ref().
@[params]
pub struct StorageBoolCfg {
pub:
	default_val bool // returned (and, for get_bool_ref, stored) when the key is not there
}

// StorageFloatCfg holds the options of get_float() and get_float_ref().
@[params]
pub struct StorageFloatCfg {
pub:
	default_val f32 // returned (and, for get_float_ref, stored) when the key is not there
}

// StorageVoidPtrRefCfg holds the options of get_void_ptr_ref().
@[params]
pub struct StorageVoidPtrRefCfg {
pub:
	default_val voidptr // stored when the key is not there
}

// clear removes every entry.
pub fn (s &C.ImGuiStorage) clear() {
	C.ImGuiStorage_Clear(s)
}

// get_int returns the int stored under `key`, or cfg.default_val.
pub fn (s &C.ImGuiStorage) get_int(key u32, cfg StorageIntCfg) int {
	return int(C.ImGuiStorage_GetInt(s, key, i32(cfg.default_val)))
}

// set_int stores `val` (a C int: 32 bits) under `key`.
pub fn (s &C.ImGuiStorage) set_int(key u32, val int) {
	C.ImGuiStorage_SetInt(s, key, i32(val))
}

// get_bool returns the bool stored under `key`, or cfg.default_val.
pub fn (s &C.ImGuiStorage) get_bool(key u32, cfg StorageBoolCfg) bool {
	return C.ImGuiStorage_GetBool(s, key, cfg.default_val)
}

// set_bool stores `val` under `key`.
pub fn (s &C.ImGuiStorage) set_bool(key u32, val bool) {
	C.ImGuiStorage_SetBool(s, key, val)
}

// get_float returns the float stored under `key`, or cfg.default_val.
pub fn (s &C.ImGuiStorage) get_float(key u32, cfg StorageFloatCfg) f32 {
	return C.ImGuiStorage_GetFloat(s, key, cfg.default_val)
}

// set_float stores `val` under `key`.
pub fn (s &C.ImGuiStorage) set_float(key u32, val f32) {
	C.ImGuiStorage_SetFloat(s, key, val)
}

// get_void_ptr returns the pointer stored under `key`, or nil. Dear ImGui's memory is
// not scanned by V's garbage collector: keep what it points to referenced from V.
pub fn (s &C.ImGuiStorage) get_void_ptr(key u32) voidptr {
	return C.ImGuiStorage_GetVoidPtr(s, key)
}

// set_void_ptr stores the pointer `val` under `key` (see get_void_ptr for lifetimes).
pub fn (s &C.ImGuiStorage) set_void_ptr(key u32, val voidptr) {
	C.ImGuiStorage_SetVoidPtr(s, key, val)
}

// get_int_ref returns a pointer to the int (a C int) under `key`, adding it with
// cfg.default_val when it is not there. The pointer is valid until the next entry is
// added to the storage.
pub fn (s &C.ImGuiStorage) get_int_ref(key u32, cfg StorageIntCfg) &i32 {
	return C.ImGuiStorage_GetIntRef(s, key, i32(cfg.default_val))
}

// get_bool_ref is get_int_ref() for a bool.
pub fn (s &C.ImGuiStorage) get_bool_ref(key u32, cfg StorageBoolCfg) &bool {
	return C.ImGuiStorage_GetBoolRef(s, key, cfg.default_val)
}

// get_float_ref is get_int_ref() for a float.
pub fn (s &C.ImGuiStorage) get_float_ref(key u32, cfg StorageFloatCfg) &f32 {
	return C.ImGuiStorage_GetFloatRef(s, key, cfg.default_val)
}

// get_void_ptr_ref is get_int_ref() for a pointer.
pub fn (s &C.ImGuiStorage) get_void_ptr_ref(key u32, cfg StorageVoidPtrRefCfg) &voidptr {
	return C.ImGuiStorage_GetVoidPtrRef(s, key, cfg.default_val)
}

// build_sort_by_key sorts the entries by key, after adding entries directly to `Data`
// (the get/set methods keep it sorted).
pub fn (s &C.ImGuiStorage) build_sort_by_key() {
	C.ImGuiStorage_BuildSortByKey(s)
}

// set_all_int sets every entry's value to the int `val` (e.g. 0 to close every tree
// node of a window).
pub fn (s &C.ImGuiStorage) set_all_int(val int) {
	C.ImGuiStorage_SetAllInt(s, i32(val))
}

// Storage is a V-created ImGuiStorage (allocated with C calloc, outside V's garbage
// collector). Use its methods through raw(): `st.raw().set_int(key, 1)`. Free it with
// free().
pub struct Storage {
mut:
	ptr &C.ImGuiStorage
}

// Storage.new creates an empty storage (ImGuiStorage has no constructor: an all-zero
// one is empty).
pub fn Storage.new() Storage {
	return Storage{unsafe { &C.ImGuiStorage(C.calloc(1, sizeof(C.ImGuiStorage))) }}
}

// raw returns the ImGuiStorage, for its methods, set_state_storage() and cimgui.
pub fn (s &Storage) raw() &C.ImGuiStorage {
	return s.ptr
}

// free removes the entries (ImGuiStorage::Clear) and frees the storage; calling it
// again does nothing. It must no longer be a window's state storage.
pub fn (mut s Storage) free() {
	if s.ptr != unsafe { nil } {
		C.ImGuiStorage_Clear(s.ptr)
		unsafe { C.free(s.ptr) }
		s.ptr = unsafe { nil }
	}
}

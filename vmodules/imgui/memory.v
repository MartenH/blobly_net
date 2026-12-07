module imgui

// The current context, Dear ImGui's allocator, and a once-per-frame helper.

// current_context returns the current Dear ImGui context (nil when there is none).
pub fn current_context() &C.ImGuiContext {
	return C.igGetCurrentContext()
}

// set_current_context makes `ctx` the current context, for programs with several
// contexts (each window or test its own); every other function uses the current one.
pub fn set_current_context(ctx &C.ImGuiContext) {
	C.igSetCurrentContext(ctx)
}

// MemAllocFunc allocates `sz` bytes for Dear ImGui (ImGuiMemAllocFunc). It must be a
// top-level function, not a closure: Dear ImGui calls it from C.
pub type MemAllocFunc = fn (sz uint, user_data voidptr) voidptr

// MemFreeFunc frees memory from the matching MemAllocFunc; `ptr` may be nil
// (ImGuiMemFreeFunc). It must be a top-level function, not a closure.
pub type MemFreeFunc = fn (ptr voidptr, user_data voidptr)

// SetAllocatorFunctionsCfg holds the options of set_allocator_functions().
@[params]
pub struct SetAllocatorFunctionsCfg {
pub:
	user_data voidptr // passed to both functions
}

// set_allocator_functions replaces the functions Dear ImGui allocates and frees its
// memory with (default: malloc and free). Call it before create_context(): memory
// allocated before is freed with the new free function. The setting is global, for
// all contexts.
pub fn set_allocator_functions(alloc_func MemAllocFunc, free_func MemFreeFunc, cfg SetAllocatorFunctionsCfg) {
	C.igSetAllocatorFunctions(voidptr(alloc_func), voidptr(free_func), cfg.user_data)
}

// allocator_functions returns the current allocator functions and their user data
// (ImGui::GetAllocatorFunctions), e.g. to restore them later.
pub fn allocator_functions() (MemAllocFunc, MemFreeFunc, voidptr) {
	mut alloc_func := unsafe { nil }
	mut free_func := unsafe { nil }
	mut user_data := unsafe { nil }
	C.igGetAllocatorFunctions(voidptr(&alloc_func), voidptr(&free_func), &user_data)
	return unsafe { MemAllocFunc(alloc_func) }, unsafe { MemFreeFunc(free_func) }, user_data
}

// mem_alloc allocates `size` bytes with Dear ImGui's allocator, for memory that Dear
// ImGui frees or that must outlive V's garbage collector (V does not scan it). Free it
// with mem_free().
pub fn mem_alloc(size uint) voidptr {
	return C.igMemAlloc(size)
}

// mem_free frees memory from mem_alloc() (nil is ignored).
pub fn mem_free(ptr voidptr) {
	C.igMemFree(ptr)
}

// OnceUponAFrame is true at most once per frame, for code that may run several times
// in a frame (ImGuiOnceUponAFrame):
//
//	mut once := imgui.OnceUponAFrame{}
//	...
//	if once.first() { ... } // runs on the first call of every frame
pub struct OnceUponAFrame {
mut:
	ref_frame int = -1
}

// first returns true on its first call in a frame (by frame_count()) and false after.
pub fn (mut o OnceUponAFrame) first() bool {
	f := frame_count()
	if o.ref_frame == f {
		return false
	}
	o.ref_frame = f
	return true
}

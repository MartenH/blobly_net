module imgui

// Drag and drop. On a source item, call begin_drag_drop_source() after the item; when it
// returns true, call set_drag_drop_payload() (and draw a preview) and then
// end_drag_drop_source(). On a target item, call begin_drag_drop_target() after the
// item; when it returns true, call accept_drag_drop_payload() and then
// end_drag_drop_target(). An item can be both.
//
// Dear ImGui copies the payload data, so the V value may go away after the call. The
// payload type is a string of at most 32 bytes; types starting with '_' are reserved
// for Dear ImGui.

// max_payload_type_len is the longest payload type Dear ImGui accepts, in bytes.
pub const max_payload_type_len = 32

// BeginDragDropSourceCfg holds the options of begin_drag_drop_source().
@[params]
pub struct BeginDragDropSourceCfg {
pub:
	flags DragDropFlags // the source_* flags
}

// begin_drag_drop_source makes the last item a drag source; true while it is being
// dragged. Then call set_drag_drop_payload() and end_drag_drop_source().
pub fn begin_drag_drop_source(cfg BeginDragDropSourceCfg) bool {
	return C.igBeginDragDropSource(cfg.flags)
}

// SetDragDropPayloadCfg holds the options of set_drag_drop_payload() and
// set_drag_drop_payload_value().
@[params]
pub struct SetDragDropPayloadCfg {
pub:
	// .always (none: always) copies the data every call, .once only the first time.
	// Only .none, .always and .once: set_drag_drop_payload() panics on .first_use_ever
	// and .appearing (Dear ImGui would abort).
	cond Cond
}

// set_drag_drop_payload sets the payload of the current drag: `type_` (at most 32
// bytes, see max_payload_type_len) and a copy of `data` (may be empty). Call it between
// begin_drag_drop_source() and end_drag_drop_source(). Returns true when a target
// accepted the payload this frame or the last one. It panics on a longer type and on a
// `cond` other than .none, .always and .once, which Dear ImGui would abort on.
pub fn set_drag_drop_payload(type_ string, data []u8, cfg SetDragDropPayloadCfg) bool {
	if type_.len > max_payload_type_len {
		panic('imgui.set_drag_drop_payload: type `${type_}` is longer than ${max_payload_type_len} bytes')
	}
	if cfg.cond !in [.none, .always, .once] {
		panic('imgui.set_drag_drop_payload: cond must be .none, .always or .once, not .${cfg.cond}')
	}
	if data.len == 0 {
		return C.igSetDragDropPayload(cstr(type_), unsafe { nil }, 0, cfg.cond)
	}
	return C.igSetDragDropPayload(cstr(type_), data.data, uint(data.len), cfg.cond)
}

// set_drag_drop_payload_value sets a copy of the bytes of `value` as the payload (see
// set_drag_drop_payload); read it back with payload.value[T](). `T` must be plain data
// (numbers, bools, enums, fixed arrays and structs of those): no strings, dynamic arrays,
// maps or references, whose memory Dear ImGui's copy would not keep alive.
pub fn set_drag_drop_payload_value[T](type_ string, value T, cfg SetDragDropPayloadCfg) bool {
	v := [value]!
	return set_drag_drop_payload(type_, unsafe { (&u8(&v[0])).vbytes(int(sizeof(T))) },
		cfg)
}

// end_drag_drop_source ends a drag source; call it only when begin_drag_drop_source()
// returned true.
pub fn end_drag_drop_source() {
	C.igEndDragDropSource()
}

// begin_drag_drop_target makes the last item a drop target; true while a payload is
// dragged over it. Then call accept_drag_drop_payload() and end_drag_drop_target().
pub fn begin_drag_drop_target() bool {
	return C.igBeginDragDropTarget()
}

// AcceptDragDropPayloadCfg holds the options of accept_drag_drop_payload().
@[params]
pub struct AcceptDragDropPayloadCfg {
pub:
	flags DragDropFlags // the accept_* flags; .accept_before_delivery to peek while hovering
}

// accept_drag_drop_payload returns the payload of type `type_` when it is dropped on the
// current target (payload.is_delivery() is then true), or, with
// `flags: .accept_before_delivery`, already while it hovers the target; none otherwise.
// The payload belongs to Dear ImGui and is valid until the end of the frame.
pub fn accept_drag_drop_payload(type_ string, cfg AcceptDragDropPayloadCfg) ?&C.ImGuiPayload {
	p := C.igAcceptDragDropPayload(cstr(type_), cfg.flags)
	if p == unsafe { nil } {
		return none
	}
	return p
}

// end_drag_drop_target ends a drop target; call it only when begin_drag_drop_target()
// returned true.
pub fn end_drag_drop_target() {
	C.igEndDragDropTarget()
}

// drag_drop_payload returns the payload of the drag in progress, from anywhere (e.g. to
// highlight the targets that accept it); none when nothing is being dragged
// (GetDragDropPayload).
pub fn drag_drop_payload() ?&C.ImGuiPayload {
	p := C.igGetDragDropPayload()
	if p == unsafe { nil } {
		return none
	}
	return p
}

// ---- ImGuiPayload: owned by Dear ImGui, valid until the end of the frame

// is_data_type reports whether the payload has type `type_`.
pub fn (p &C.ImGuiPayload) is_data_type(type_ string) bool {
	return C.ImGuiPayload_IsDataType(p, cstr(type_))
}

// is_preview reports whether the payload hovers the target that accepted it (set by
// accept_drag_drop_payload()).
pub fn (p &C.ImGuiPayload) is_preview() bool {
	return C.ImGuiPayload_IsPreview(p)
}

// is_delivery reports whether the payload was dropped on the target that accepted it
// (the mouse button was released over it).
pub fn (p &C.ImGuiPayload) is_delivery() bool {
	return C.ImGuiPayload_IsDelivery(p)
}

// data returns a copy of the payload's bytes.
pub fn (p &C.ImGuiPayload) data() []u8 {
	if p.Data == unsafe { nil } || p.DataSize <= 0 {
		return []u8{}
	}
	return unsafe { (&u8(p.Data)).vbytes(int(p.DataSize)) }.clone()
}

// data_type returns the payload's type ('' when it has none).
pub fn (p &C.ImGuiPayload) data_type() string {
	return vstring(&p.DataType[0])
}

// value returns the payload as a `T`, as set by set_drag_drop_payload_value[T](); none
// when the payload's size is not the size of `T`. Check the type first with
// is_data_type() or accept_drag_drop_payload(type_).
pub fn (p &C.ImGuiPayload) value[T]() ?T {
	if p.Data == unsafe { nil } || int(p.DataSize) != int(sizeof(T)) {
		return none
	}
	mut v := [1]T{}
	unsafe { vmemcpy(&v[0], p.Data, int(sizeof(T))) }
	return v[0]
}

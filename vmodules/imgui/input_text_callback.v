module imgui

// Input text callbacks: InputTextCfg.callback / InputMultilineCfg.callback is called
// for the events selected with the callback flags (.callback_completion,
// .callback_history, .callback_always, .callback_char_filter, .callback_edit), with
// the ImGuiInputTextCallbackData methods below to edit the text in place:
//
//	fn complete(mut data C.ImGuiInputTextCallbackData) i32 {
//		if data.EventFlag.has(.callback_completion) {
//			data.insert_chars(data.CursorPos, '()')
//		}
//		return 0
//	}
//	imgui.input_text('cmd', mut buf, flags: .callback_completion, callback: complete)
//
// The resize event is handled by input_text itself (the TextBuffer grows), so it is
// never passed on.

// InputTextCallback is called by input_text() and input_text_multiline() during the
// call, from Dear ImGui. `data.UserData` is the cfg's user_data. For .callback_char_filter
// set data.EventChar to 0 (or return 1) to drop the character; for the other events
// the return value is ignored. It may be a closure (input_text calls it from V), but
// must not panic.
pub type InputTextCallback = fn (mut data C.ImGuiInputTextCallbackData) i32

// InputTextChain carries the TextBuffer (for resizing) and the user's callback through
// Dear ImGui's single user-data pointer.
struct InputTextChain {
	buf       &TextBuffer
	callback  InputTextCallback = unsafe { nil }
	user_data voidptr
}

// input_text_chain is the C callback when a user callback is set: it handles resize
// events like input_text_resize and passes the other events on.
fn input_text_chain(mut data C.ImGuiInputTextCallbackData) i32 {
	chain := unsafe { &InputTextChain(data.UserData) }
	if data.EventFlag.has(.callback_resize) {
		mut b := unsafe { chain.buf }
		b.ensure(int(data.BufSize))
		data.Buf = &char(b.buf.data)
		return 0
	}
	data.UserData = chain.user_data
	r := chain.callback(mut data)
	data.UserData = voidptr(chain)
	return r
}

// input_text_callback_args returns the C callback and user data for an input text
// call: the resize callback with the buffer, or the chain with the user's callback.
fn input_text_callback_args(buf &TextBuffer, callback InputTextCallback, user_data voidptr) (voidptr, voidptr) {
	if callback == unsafe { nil } {
		return voidptr(input_text_resize), voidptr(buf)
	}
	// the chain lives on V's heap, referenced from the stack during the call
	chain := unsafe {
		&InputTextChain{
			buf:       buf
			callback:  callback
			user_data: user_data
		}
	}
	return voidptr(input_text_chain), voidptr(chain)
}

// text returns a copy of the text being edited (Buf, BufTextLen bytes).
pub fn (data &C.ImGuiInputTextCallbackData) text() string {
	if data.Buf == unsafe { nil } || data.BufTextLen <= 0 {
		return ''
	}
	return unsafe { tos(&u8(data.Buf), int(data.BufTextLen)).clone() }
}

// delete_chars removes `bytes_count` bytes of text at byte offset `pos`
// (ImGuiInputTextCallbackData::DeleteChars). The bytes must be in the text: 0 <= pos,
// 0 <= bytes_count and pos + bytes_count <= BufTextLen; it panics otherwise (Dear ImGui
// would write outside the buffer).
pub fn (data &C.ImGuiInputTextCallbackData) delete_chars(pos int, bytes_count int) {
	if pos < 0 || bytes_count < 0 || i64(pos) + i64(bytes_count) > i64(data.BufTextLen) {
		panic('imgui.InputTextCallbackData.delete_chars: ${bytes_count} bytes at ${pos} are not in the text (0..${data.BufTextLen})')
	}
	C.ImGuiInputTextCallbackData_DeleteChars(data, i32(pos), i32(bytes_count))
}

// insert_chars inserts `text` at byte offset `pos` (0..BufTextLen; it panics otherwise,
// as Dear ImGui would write outside the buffer), growing the buffer when it can
// (InputTextFlags.callback_resize, which input_text() uses); a buffer that cannot grow
// is left unchanged when `text` does not fit (ImGuiInputTextCallbackData::InsertChars).
pub fn (data &C.ImGuiInputTextCallbackData) insert_chars(pos int, text string) {
	if pos < 0 || pos > int(data.BufTextLen) {
		panic('imgui.InputTextCallbackData.insert_chars: position ${pos} is not in the text (0..${data.BufTextLen})')
	}
	C.ImGuiInputTextCallbackData_InsertChars(data, i32(pos), cstr(text), cend(text))
}

// select_all selects the whole text (ImGuiInputTextCallbackData::SelectAll).
pub fn (data &C.ImGuiInputTextCallbackData) select_all() {
	C.ImGuiInputTextCallbackData_SelectAll(data)
}

// set_selection selects the bytes from `s` to `e` (both in 0..BufTextLen) and puts
// the cursor at `e` (ImGuiInputTextCallbackData::SetSelection).
pub fn (data &C.ImGuiInputTextCallbackData) set_selection(s int, e int) {
	C.ImGuiInputTextCallbackData_SetSelection(data, i32(s), i32(e))
}

// clear_selection removes the selection, keeping the cursor
// (ImGuiInputTextCallbackData::ClearSelection).
pub fn (data &C.ImGuiInputTextCallbackData) clear_selection() {
	C.ImGuiInputTextCallbackData_ClearSelection(data)
}

// has_selection reports whether some text is selected
// (ImGuiInputTextCallbackData::HasSelection).
pub fn (data &C.ImGuiInputTextCallbackData) has_selection() bool {
	return C.ImGuiInputTextCallbackData_HasSelection(data)
}

module imgui

// Debugging tools: the debug log (shown by the debug log window), the item picker,
// style colour flashing and a UTF-8 encoding viewer.

// debug_log adds `s` to Dear ImGui's debug log, after a frame number prefix. End it
// with '\n' as Dear ImGui's own entries do (ImGui::DebugLog; `s` is not a format
// string).
pub fn debug_log(s string) {
	C.igDebugLog(c'%.*s', i32(s.len), s.str)
}

// debug_start_item_picker starts the item picker: hovering an item shows its id, and
// clicking it breaks into the debugger (SIGTRAP) when that item is submitted again;
// Escape cancels. Only useful with a debugger attached.
pub fn debug_start_item_picker() {
	C.igDebugStartItemPicker()
}

// debug_flash_style_color makes the style colour `idx` flash for half a second, to
// find where it is used.
pub fn debug_flash_style_color(idx Col) {
	C.igDebugFlashStyleColor(idx)
}

// debug_text_encoding draws a table of the characters of the UTF-8 text `text` (up to
// its first NUL byte) with their code points and bytes, to check text encodings.
pub fn debug_text_encoding(text string) {
	C.igDebugTextEncoding(cstr(text))
}

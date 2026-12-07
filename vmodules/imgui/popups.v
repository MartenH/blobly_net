module imgui

// Popups opened by id or by a click. The core ones (open_popup, begin_popup,
// begin_popup_context_item, ...) are in containers.v.

// open_popup_id is open_popup() with a numeric id (e.g. from get_id()), for opening a
// popup from another place of the id stack.
pub fn open_popup_id(id u32, cfg PopupCfg) {
	C.igOpenPopup_ID(id, cfg.flags)
}

// PopupContextCfg holds the options of begin_popup_context_item(),
// begin_popup_context_window(), begin_popup_context_void() and open_popup_on_item_click().
@[params]
pub struct PopupContextCfg {
pub:
	id string // the popup's id; '' is the last item's id
	// The mouse button is a value, not a set of bits: pass one of
	// popup_flags_mouse_button_left / _right / _middle (none: right).
	flags PopupFlags
}

// open_popup_on_item_click opens popup `cfg.id` when the last item is clicked (right
// button by default; on release). Draw it with begin_popup().
pub fn open_popup_on_item_click(cfg PopupContextCfg) {
	C.igOpenPopupOnItemClick(opt_cstr(cfg.id), cfg.flags)
}

// begin_popup_context_void opens and begins popup `cfg.id` (default 'void_context') on a
// click where there is no window; call end_popup() when it returns true.
pub fn begin_popup_context_void(cfg PopupContextCfg) bool {
	return C.igBeginPopupContextVoid(opt_cstr(cfg.id), cfg.flags)
}

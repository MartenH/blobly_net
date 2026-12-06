module imgui

// Tooltips. The core ones (set_item_tooltip, begin_tooltip, ...) are in widgets.v.

// set_tooltip shows `s` in a tooltip at the mouse this frame, replacing an earlier
// tooltip of the frame (call it every frame it should stay, e.g. while an item is
// hovered). `s` is drawn as is, never parsed as a format: this does what Dear ImGui's
// printf-style SetTooltip does (BeginTooltipEx with OverridePrevious), with
// TextUnformatted, then EndTooltip.
pub fn set_tooltip(s string) {
	if C.igBeginTooltipEx(.override_previous, unsafe { WindowFlags(0) }) {
		C.igTextUnformatted(cstr(s), cend(s))
		C.igEndTooltip()
	}
}

module imgui

// Tables, tab bars, popups and menus. A begin_*() that returns bool needs its end_*()
// only when it returned true (unlike begin()/begin_child(), whose end is always needed).

// ---- tables

// TableCfg holds the options of begin_table().
@[params]
pub struct TableCfg {
pub:
	flags       TableFlags
	outer_size  Vec2
	inner_width f32
}

// begin_table starts a table with `columns` columns.
pub fn begin_table(id string, columns int, cfg TableCfg) bool {
	return C.igBeginTable(cstr(id), i32(columns), cfg.flags, cfg.outer_size.c(), cfg.inner_width)
}

// end_table ends the table; call it only when begin_table() returned true.
pub fn end_table() {
	C.igEndTable()
}

// ColumnCfg holds the options of table_setup_column().
@[params]
pub struct ColumnCfg {
pub:
	flags   TableColumnFlags
	width   f32 // fixed width, or stretch weight with .width_stretch
	user_id u32 // reported back in sort specs
}

// table_setup_column declares the next column, with its header label (call it for every
// column before the first row).
pub fn table_setup_column(label string, cfg ColumnCfg) {
	C.igTableSetupColumn(cstr(label), cfg.flags, cfg.width, cfg.user_id)
}

// table_setup_scroll_freeze keeps the first `cols` columns and `rows` rows visible.
pub fn table_setup_scroll_freeze(cols int, rows int) {
	C.igTableSetupScrollFreeze(i32(cols), i32(rows))
}

// table_headers_row draws a row of the column headers set up with table_setup_column().
pub fn table_headers_row() {
	C.igTableHeadersRow()
}

// RowCfg holds the options of table_next_row().
@[params]
pub struct RowCfg {
pub:
	flags      TableRowFlags
	min_height f32
}

// table_next_row starts a new row.
pub fn table_next_row(cfg RowCfg) {
	C.igTableNextRow(cfg.flags, cfg.min_height)
}

// table_next_column moves to the next cell; false when it is not visible.
pub fn table_next_column() bool {
	return C.igTableNextColumn()
}

// table_set_column_index moves to column `i` of the current row; false when it is not
// visible.
pub fn table_set_column_index(i int) bool {
	return C.igTableSetColumnIndex(i32(i))
}

// SortSpec is how one column sorts the table (ImGuiTableColumnSortSpecs), as
// table_sort_specs() returns it.
pub struct SortSpec {
pub:
	column_index int
	user_id      u32
	ascending    bool
}

// table_sort_specs returns the sort order when it changed since the last call (call
// it after the columns are set up); none when the table is not sortable or unchanged.
pub fn table_sort_specs() ?[]SortSpec {
	specs := C.igTableGetSortSpecs()
	if specs == unsafe { nil } || !specs.SpecsDirty {
		return none
	}
	mut out := []SortSpec{cap: int(specs.SpecsCount)}
	// Specs is a `const ImGuiTableColumnSortSpecs*`; V cannot declare const.
	all := C.vimgui_unconst_ImGuiTableColumnSortSpecs(specs.Specs)
	for i in 0 .. int(specs.SpecsCount) {
		s := unsafe { &all[i] }
		out << SortSpec{
			column_index: int(s.ColumnIndex)
			user_id:      s.ColumnUserID
			// SortDirection is 1 byte in C++ but int-sized in cimgui's C mode, so it is
			// read through its accessor (the C field would include padding bytes).
			ascending:    s.get_sort_direction() == .ascending
		}
	}
	unsafe {
		specs.SpecsDirty = false
	}
	return out
}

// ---- tab bars

// TabBarCfg holds the options of begin_tab_bar().
@[params]
pub struct TabBarCfg {
pub:
	flags TabBarFlags
}

// begin_tab_bar starts a tab bar; add tabs with begin_tab_item() and call end_tab_bar()
// when it returns true.
pub fn begin_tab_bar(id string, cfg TabBarCfg) bool {
	return C.igBeginTabBar(cstr(id), cfg.flags)
}

// end_tab_bar ends the tab bar; call it only when begin_tab_bar() returned true.
pub fn end_tab_bar() {
	C.igEndTabBar()
}

// TabItemCfg holds the options of begin_tab_item(), begin_tab_item_closable() and
// tab_item_button().
@[params]
pub struct TabItemCfg {
pub:
	flags TabItemFlags
}

// begin_tab_item returns true while the tab is selected; then call end_tab_item().
pub fn begin_tab_item(label string, cfg TabItemCfg) bool {
	return C.igBeginTabItem(cstr(label), unsafe { nil }, cfg.flags)
}

// begin_tab_item_closable shows a close button that sets `open` to false.
pub fn begin_tab_item_closable(label string, open &bool, cfg TabItemCfg) bool {
	return C.igBeginTabItem(cstr(label), open, cfg.flags)
}

// end_tab_item ends the tab's contents; call it only when begin_tab_item() returned
// true.
pub fn end_tab_item() {
	C.igEndTabItem()
}

// tab_item_button draws a tab that acts as a button (no contents); returns true when
// clicked.
pub fn tab_item_button(label string, cfg TabItemCfg) bool {
	return C.igTabItemButton(cstr(label), cfg.flags)
}

// ---- popups

// PopupCfg holds the options of open_popup(), open_popup_id() and is_popup_open() (the
// begin_popup_context_* functions take a PopupContextCfg).
@[params]
pub struct PopupCfg {
pub:
	flags PopupFlags
}

// open_popup marks popup `id` as open; draw it with begin_popup(id) every frame.
pub fn open_popup(id string, cfg PopupCfg) {
	C.igOpenPopup_Str(cstr(id), cfg.flags)
}

// begin_popup draws popup `id` while it is open; call end_popup() when it returns true.
pub fn begin_popup(id string, cfg WindowCfg) bool {
	return C.igBeginPopup(cstr(id), cfg.flags)
}

// begin_popup_modal starts a modal dialog (blocks the rest of the UI).
pub fn begin_popup_modal(name string, cfg WindowCfg) bool {
	return C.igBeginPopupModal(cstr(name), unsafe { nil }, cfg.flags)
}

// begin_popup_modal_closable is begin_popup_modal() with a close button. Dear ImGui
// sets `open` to false while the popup is not open: set it to true when you open it.
pub fn begin_popup_modal_closable(name string, open &bool, cfg WindowCfg) bool {
	return C.igBeginPopupModal(cstr(name), open, cfg.flags)
}

// begin_popup_context_item opens and begins popup cfg.id ('': the last item's id) on a
// right-click of the last item (another button with e.g.
// `flags: imgui.popup_flags_mouse_button_left`); call end_popup() when it returns true.
pub fn begin_popup_context_item(cfg PopupContextCfg) bool {
	// Dear ImGui treats no mouse button as the right button.
	return C.igBeginPopupContextItem(opt_cstr(cfg.id), cfg.flags)
}

// begin_popup_context_window opens and begins popup cfg.id (default 'window_context') on
// a right-click in the current window (see begin_popup_context_item for other buttons);
// call end_popup() when it returns true.
pub fn begin_popup_context_window(cfg PopupContextCfg) bool {
	return C.igBeginPopupContextWindow(opt_cstr(cfg.id), cfg.flags)
}

// end_popup ends a popup; call it only when its begin_popup*() returned true.
pub fn end_popup() {
	C.igEndPopup()
}

// close_current_popup closes the popup being drawn (inside begin_popup*() ..
// end_popup()).
pub fn close_current_popup() {
	C.igCloseCurrentPopup()
}

// is_popup_open reports whether popup `id` is open at the current level of the popup
// stack (with cfg.flags .any_popup_id: any popup at that level, with .any_popup_level
// too: at any level).
pub fn is_popup_open(id string, cfg PopupCfg) bool {
	return C.igIsPopupOpen_Str(cstr(id), cfg.flags)
}

// ---- menus

// begin_main_menu_bar starts the menu bar at the top of the main viewport; call
// end_main_menu_bar() when it returns true.
pub fn begin_main_menu_bar() bool {
	return C.igBeginMainMenuBar()
}

// end_main_menu_bar ends the main menu bar; call it only when begin_main_menu_bar()
// returned true.
pub fn end_main_menu_bar() {
	C.igEndMainMenuBar()
}

// begin_menu_bar needs WindowFlags.menu_bar on the window.
pub fn begin_menu_bar() bool {
	return C.igBeginMenuBar()
}

// end_menu_bar ends the window's menu bar; call it only when begin_menu_bar() returned
// true.
pub fn end_menu_bar() {
	C.igEndMenuBar()
}

// BeginMenuCfg holds the options of begin_menu().
@[params]
pub struct BeginMenuCfg {
pub:
	enabled bool = true // false: greyed out, it cannot be opened
}

// begin_menu adds menu `label` to a menu bar or menu; returns true while it is open,
// then add items and call end_menu().
pub fn begin_menu(label string, cfg BeginMenuCfg) bool {
	return C.igBeginMenu(cstr(label), cfg.enabled)
}

// end_menu ends a menu; call it only when begin_menu() returned true.
pub fn end_menu() {
	C.igEndMenu()
}

// MenuItemCfg holds the options of menu_item() and menu_item_toggle().
@[params]
pub struct MenuItemCfg {
pub:
	shortcut string // only displayed; handle the key with shortcut()
	selected bool
	enabled  bool = true
}

// menu_item returns true when the item is activated.
pub fn menu_item(label string, cfg MenuItemCfg) bool {
	return C.igMenuItem_Bool(cstr(label), opt_cstr(cfg.shortcut), cfg.selected, cfg.enabled)
}

// menu_item_toggle flips `selected` when activated.
pub fn menu_item_toggle(label string, selected &bool, cfg MenuItemCfg) bool {
	return C.igMenuItem_BoolPtr(cstr(label), opt_cstr(cfg.shortcut), selected, cfg.enabled)
}

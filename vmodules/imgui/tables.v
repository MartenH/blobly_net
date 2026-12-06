module imgui

// Table queries and extras, used between begin_table() and end_table(). The core ones
// are in containers.v.

// table_header submits one header cell by hand (table_headers_row() submits them all).
pub fn table_header(label string) {
	C.igTableHeader(cstr(label))
}

// table_angled_headers_row submits a row of angled headers, for the columns with
// TableColumnFlags.angled_header (call before table_headers_row()).
pub fn table_angled_headers_row() {
	C.igTableAngledHeadersRow()
}

// table_column_count is the number of columns of the current table (0 outside a table).
pub fn table_column_count() int {
	return int(C.igTableGetColumnCount())
}

// table_column_index is the index of the current column (0 outside a table).
pub fn table_column_index() int {
	return int(C.igTableGetColumnIndex())
}

// table_row_index is the index of the current row, counting header rows (0 outside a
// table).
pub fn table_row_index() int {
	return int(C.igTableGetRowIndex())
}

// TableColumnCfg selects a column for table_column_name(), table_column_flags() and
// table_set_bg_color().
@[params]
pub struct TableColumnCfg {
pub:
	column_n int = -1 // the column index; -1: the current column
}

// table_column_name is the name given to table_setup_column() ('' when it has none).
pub fn table_column_name(cfg TableColumnCfg) string {
	return vstring(C.igTableGetColumnName_Int(i32(cfg.column_n)))
}

// table_column_flags are a column's flags, including its status: .is_enabled,
// .is_visible, .is_sorted and .is_hovered.
pub fn table_column_flags(cfg TableColumnCfg) TableColumnFlags {
	return C.igTableGetColumnFlags(i32(cfg.column_n))
}

// table_set_column_enabled shows (`v` true) or hides column `column_n`, as the user can
// do in the header's context menu (with TableFlags.hideable).
pub fn table_set_column_enabled(column_n int, v bool) {
	C.igTableSetColumnEnabled(i32(column_n), v)
}

// table_hovered_column is the index of the column under the mouse; -1 when the table is
// not hovered (or outside a table), table_column_count() over the unused space right of
// the columns.
pub fn table_hovered_column() int {
	return int(C.igTableGetHoveredColumn())
}

// table_set_bg_color sets the background colour (packed, see Vec4.u32()) of the current
// row (.row_bg0, .row_bg1) or of a cell of it (.cell_bg, `cfg.column_n`).
pub fn table_set_bg_color(target TableBgTarget, color u32, cfg TableColumnCfg) {
	C.igTableSetBgColor(target, color, i32(cfg.column_n))
}

// set_tab_item_closed tells the current tab bar (after begin_tab_bar(), before its
// tabs) that the tab `label` was closed, to avoid a frame of flicker in reorderable tab
// bars; also closes a docked window of that name.
pub fn set_tab_item_closed(label string) {
	C.igSetTabItemClosed(cstr(label))
}

module imgui

// The legacy columns API (prefer begin_table()). Columns are laid out side by side in
// the current window; next_column() moves to the next one.

// ColumnsCfg holds the options of columns().
@[params]
pub struct ColumnsCfg {
pub:
	count   int = 1 // number of columns; 1 ends the columns
	id      string // tells column sets apart in one window ('' is fine for one)
	borders bool = true // draw the separators (which the user can drag)
}

// columns starts `cfg.count` columns, or ends them with the default count 1.
pub fn columns(cfg ColumnsCfg) {
	C.igColumns(i32(cfg.count), opt_cstr(cfg.id), cfg.borders)
}

// next_column moves to the next column (or the first of the next row).
pub fn next_column() {
	C.igNextColumn()
}

// column_index is the index of the current column.
pub fn column_index() int {
	return int(C.igGetColumnIndex())
}

// columns_count is the number of columns (1 outside columns).
pub fn columns_count() int {
	return int(C.igGetColumnsCount())
}

// ColumnIndexCfg selects a column for column_width() and column_offset().
@[params]
pub struct ColumnIndexCfg {
pub:
	column_index int = -1 // -1: the current column
}

// column_width is a column's width in pixels.
pub fn column_width(cfg ColumnIndexCfg) f32 {
	return C.igGetColumnWidth(i32(cfg.column_index))
}

// set_column_width sets a column's width in pixels (-1: the current column).
pub fn set_column_width(column_index int, width f32) {
	C.igSetColumnWidth(i32(column_index), width)
}

// column_offset is the x position of a column's left edge, in pixels from the left of
// the content region (column_index may be 0 .. columns_count(), the last being the
// right edge).
pub fn column_offset(cfg ColumnIndexCfg) f32 {
	return C.igGetColumnOffset(i32(cfg.column_index))
}

// set_column_offset moves a column's left edge to `offset_x` (pixels from the left of
// the content region; -1: the current column).
pub fn set_column_offset(column_index int, offset_x f32) {
	C.igSetColumnOffset(i32(column_index), offset_x)
}

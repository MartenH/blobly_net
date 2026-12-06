module imgui

// Logging: while a log is open, the text of the widgets drawn (labels, text, tree
// nodes) is written to stdout, a file or the clipboard, as plain text. Open it with a
// log_to_* function, add text of your own with log_text(), close it with
// log_finish().

// LogToCfg holds the options of log_to_tty() and log_to_clipboard().
@[params]
pub struct LogToCfg {
pub:
	auto_open_depth int = -1 // open tree nodes up to this depth while logging; -1: the default (2)
}

// log_to_tty starts logging to stdout.
pub fn log_to_tty(cfg LogToCfg) {
	C.igLogToTTY(i32(cfg.auto_open_depth))
}

// LogToFileCfg holds the options of log_to_file().
@[params]
pub struct LogToFileCfg {
pub:
	auto_open_depth int = -1 // open tree nodes up to this depth while logging; -1: the default (2)
	filename        string // '': io.LogFilename ('imgui_log.txt')
}

// log_to_file starts logging to a file, appending to it. The file is opened during
// the call, so `filename` need not stay alive.
pub fn log_to_file(cfg LogToFileCfg) {
	C.igLogToFile(i32(cfg.auto_open_depth), opt_cstr(cfg.filename))
}

// log_to_clipboard starts logging to the clipboard; the text is copied there by
// log_finish().
pub fn log_to_clipboard(cfg LogToCfg) {
	C.igLogToClipboard(i32(cfg.auto_open_depth))
}

// log_finish stops logging, closing the file or copying the text to the clipboard.
pub fn log_finish() {
	C.igLogFinish()
}

// log_buttons draws the buttons 'Log To TTY', 'Log To File', 'Log To Clipboard' and a
// depth slider, which start logging when clicked.
pub fn log_buttons() {
	C.igLogButtons()
}

// log_text adds `s` to the open log, without drawing it (ImGui::LogText; `s` is not a
// format string).
pub fn log_text(s string) {
	C.igLogText(c'%.*s', i32(s.len), s.str)
}

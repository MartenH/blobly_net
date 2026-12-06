module imgui

// Saving and restoring window positions, sizes, table columns, ... (the .ini
// settings) yourself, e.g. with set_ini_filename('') and your own storage. Dear ImGui
// only reads the strings during the calls.

// load_ini_settings_from_disk loads the settings from the .ini file at `ini_filename`
// (a missing file is ignored). Call it after create_context() and before the first
// new_frame().
pub fn load_ini_settings_from_disk(ini_filename string) {
	C.igLoadIniSettingsFromDisk(cstr(ini_filename))
}

// load_ini_settings_from_memory loads the settings from `ini_data`, the text of an
// .ini file (as save_ini_settings_to_memory() returns it). Call it after
// create_context() and before the first new_frame().
pub fn load_ini_settings_from_memory(ini_data string) {
	C.igLoadIniSettingsFromMemory(cstr(ini_data), uint(ini_data.len))
}

// save_ini_settings_to_disk writes the current settings to the .ini file at
// `ini_filename`.
pub fn save_ini_settings_to_disk(ini_filename string) {
	C.igSaveIniSettingsToDisk(cstr(ini_filename))
}

// save_ini_settings_to_memory returns the current settings as the text of an .ini
// file (a copy). Dear ImGui sets io.WantSaveIniSettings when the settings changed
// while no ini file is used: save them then and clear that flag yourself.
pub fn save_ini_settings_to_memory() string {
	mut size := uint(0)
	p := C.igSaveIniSettingsToMemory(&size)
	if p == unsafe { nil } {
		return ''
	}
	return unsafe { tos(&u8(p), int(size)).clone() }
}

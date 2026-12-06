module imgui

import os

// Fonts. Dear ImGui 1.92 bakes glyphs on demand at any size, so a font is loaded once
// and used at any size (push_font(font, size)). Loading works before the first frame
// and at any time later.

// The files of the generic families where fontconfig cannot tell: the first one that
// exists is used. Linux distributions (DejaVu, Noto), Windows (Segoe UI, Times New
// Roman, Consolas; in %WINDIR%\Fonts) and macOS (Helvetica, Times, Menlo, then the San
// Francisco fonts; a .ttc file is loaded as its first face). Every name of
// generic_families has a list, through generic_aliases.
const fallback_font_paths = {
	'sans-serif': ['/usr/share/fonts/truetype/dejavu/DejaVuSans.ttf',
		'/usr/share/fonts/truetype/noto/NotoSans-Regular.ttf', '/usr/share/fonts/TTF/DejaVuSans.ttf',
		'/usr/share/fonts/dejavu/DejaVuSans.ttf', '%WINDIR%/Fonts/segoeui.ttf',
		'%WINDIR%/Fonts/arial.ttf', '/System/Library/Fonts/Helvetica.ttc',
		'/System/Library/Fonts/SFNS.ttf', '/System/Library/Fonts/Supplemental/Arial.ttf',
		'/Library/Fonts/Arial.ttf']
	'monospace':  ['/usr/share/fonts/truetype/dejavu/DejaVuSansMono.ttf',
		'/usr/share/fonts/truetype/noto/NotoSansMono-Regular.ttf',
		'/usr/share/fonts/TTF/DejaVuSansMono.ttf', '/usr/share/fonts/dejavu/DejaVuSansMono.ttf',
		'%WINDIR%/Fonts/consola.ttf', '%WINDIR%/Fonts/cour.ttf', '/System/Library/Fonts/Menlo.ttc',
		'/System/Library/Fonts/SFNSMono.ttf', '/System/Library/Fonts/Monaco.ttf',
		'/System/Library/Fonts/Supplemental/Courier New.ttf']
	'serif':      ['/usr/share/fonts/truetype/dejavu/DejaVuSerif.ttf',
		'/usr/share/fonts/truetype/noto/NotoSerif-Regular.ttf', '/usr/share/fonts/TTF/DejaVuSerif.ttf',
		'/usr/share/fonts/dejavu/DejaVuSerif.ttf', '%WINDIR%/Fonts/times.ttf',
		'%WINDIR%/Fonts/georgia.ttf', '/System/Library/Fonts/Times.ttc',
		'/System/Library/Fonts/Supplemental/Times New Roman.ttf', '/Library/Fonts/Times New Roman.ttf']
}

const generic_families = ['sans-serif', 'sans', 'serif', 'monospace', 'mono']

// The other names of the generic families (fontconfig's aliases).
const generic_aliases = {
	'sans': 'sans-serif'
	'mono': 'monospace'
}

// generic_fallbacks returns the well-known files of generic family `family` ('sans',
// 'monospace', ...), in order; none for a family that is not generic.
fn generic_fallbacks(family string) []string {
	f := family.to_lower()
	return fallback_font_paths[generic_aliases[f] or { f }] or { []string{} }
}

// font_dirs returns the directories where installed font files are, for families that
// fontconfig cannot resolve (it is usually not there on Windows and macOS).
fn font_dirs() []string {
	$if windows {
		return [os.join_path(windows_dir(), 'Fonts'),
			os.join_path(os.getenv('LOCALAPPDATA'), 'Microsoft', 'Windows', 'Fonts')]
	} $else $if macos {
		return ['/System/Library/Fonts', '/System/Library/Fonts/Supplemental', '/Library/Fonts',
			os.join_path(os.home_dir(), 'Library', 'Fonts')]
	} $else {
		return ['/usr/share/fonts', '/usr/local/share/fonts',
			os.join_path(os.home_dir(), '.local', 'share', 'fonts')]
	}
}

// windows_dir is %WINDIR% (C:\Windows when it is not set).
fn windows_dir() string {
	for k in ['WINDIR', 'SystemRoot'] {
		v := os.getenv(k)
		if v != '' {
			return v
		}
	}
	return 'C:\\Windows'
}

// font_file_key reduces a family or file name to lower-case letters and digits, so
// 'Segoe UI' matches segoeui.ttf and 'DejaVu Sans Mono' DejaVuSansMono.ttf.
fn font_file_key(name string) string {
	mut out := []u8{}
	for c in name.to_lower() {
		if c.is_letter() || c.is_digit() {
			out << c
		}
	}
	return out.bytestr()
}

// find_font_file looks for a file named after `family` (any case, without spaces) in
// the font directories, else for one with a `-Regular` or `Regular` suffix.
fn find_font_file(family string) string {
	key := font_file_key(family)
	if key == '' {
		return ''
	}
	for want in [key, key + 'regular'] {
		for dir in font_dirs() {
			names := if os.is_dir(dir) { os.ls(dir) or { []string{} } } else { []string{} }
			for name in names {
				ext := os.file_ext(name).to_lower()
				if ext in ['.ttf', '.otf', '.ttc'] && font_file_key(name[..name.len - ext.len]) == want {
					path := os.join_path(dir, name)
					if is_font_file(path) {
						return path
					}
				}
			}
		}
	}
	return ''
}

// fc_match asks fontconfig (`fc-match`) for the file of `family`; '' when fontconfig is
// not installed or has no such family (its substitute, another family, does not count
// for a named family).
fn fc_match(family string) string {
	if os.find_abs_path_of_executable('fc-match') or { '' } == '' {
		return ''
	}
	res := os.exec(['fc-match', '-f', '%{family}\n%{file}', family])
	if res.exit_code == 0 {
		lines := res.output.split_into_lines()
		if lines.len >= 2 && os.is_file(lines[1]) {
			families := lines[0].to_lower().split(',').map(it.trim_space())
			if family.to_lower() in generic_families || family.to_lower() in families {
				return lines[1]
			}
		}
	}
	return ''
}

// find_font returns the file of font family `family` ('DejaVu Sans', 'monospace', ...),
// or a path that already is a file. It asks fontconfig (`fc-match`) where it is
// installed (Linux), then looks for a file named after the family in the system's font
// directories (C:\Windows\Fonts, /System/Library/Fonts, ...); the generic families
// (sans-serif or sans, serif, monospace or mono) fall back to well-known files of each OS. It returns '' when
// the family is not installed.
pub fn find_font(family string) string {
	if family == '' {
		return ''
	}
	if family.contains('/') || family.contains('\\') || family.ends_with('.ttf')
		|| family.ends_with('.otf') || family.ends_with('.ttc') {
		return if os.is_file(family) { family } else { '' }
	}
	fc := fc_match(family)
	if fc != '' {
		return fc
	}
	if family.to_lower() !in generic_families {
		return find_font_file(family)
	}
	for p in generic_fallbacks(family) {
		path := p.replace('%WINDIR%', windows_dir())
		if os.is_file(path) {
			return path
		}
	}
	return ''
}

// add_font_file loads a TTF/OTF file into the context's font atlas (io().Fonts) with
// the options of `cfg` (e.g. `size_pixels: 15`, `merge_mode: true`); see
// add_font_from_file_ttf for when it returns none.
pub fn add_font_file(path string, cfg FontConfig) ?&C.ImFont {
	return io().Fonts.add_font_from_file_ttf(path, cfg)
}

// is_font_file checks that `path` is a file that can be handed to Dear ImGui, which
// asserts (aborts the process) on font data of 100 bytes or less. Other files that are
// not fonts make it return nil.
fn is_font_file(path string) bool {
	return os.is_file(path) && os.file_size(path) > 100
}

// add_font_family loads font family `family` (see find_font) into the context's font
// atlas, like add_font_file; none when it is not installed or cannot be loaded.
pub fn add_font_family(family string, cfg FontConfig) ?&C.ImFont {
	path := find_font(family)
	if path == '' {
		return none
	}
	return add_font_file(path, cfg)
}

// add_default_font adds Dear ImGui's built-in font (no files needed) to the context's
// font atlas: io().Fonts.add_font_default(cfg).
pub fn add_default_font(cfg FontConfig) ?&C.ImFont {
	return io().Fonts.add_font_default(cfg)
}

// SetFreetypeAllocatorFunctionsCfg holds the options of set_freetype_allocator_functions().
@[params]
pub struct SetFreetypeAllocatorFunctionsCfg {
pub:
	user_data voidptr // passed to both functions
}

// set_freetype_allocator_functions replaces the functions FreeType allocates and frees
// its memory with (ImGuiFreeType::SetAllocatorFunctions; default: Dear ImGui's
// allocator, mem_alloc() and mem_free()). Like set_allocator_functions(), call it before
// fonts are loaded with FreeType: memory allocated before is freed with the new free
// function. The functions are top-level functions (not closures) and the setting is
// global, for all contexts.
pub fn set_freetype_allocator_functions(alloc_func MemAllocFunc, free_func MemFreeFunc, cfg SetFreetypeAllocatorFunctionsCfg) {
	C.ImGuiFreeType_SetAllocatorFunctions(voidptr(alloc_func), voidptr(free_func), cfg.user_data)
}

// use_freetype makes the atlas rasterise with FreeType (hinted, crisper text) instead
// of stb_truetype. The host does this; call it before adding fonts in custom hosts.
pub fn use_freetype() {
	C.ImFontAtlas_SetFontLoader(io().Fonts, C.ImGuiFreeType_GetFontLoader())
}

// set_default_font makes `font` the font of every window.
pub fn set_default_font(font &C.ImFont) {
	mut i := io()
	i.FontDefault = font
}

// debug_edit_font_loader_flags draws a checkbox for every FreeType loader flag and
// edits `flags` (ImGuiFreeType::DebugEditFontLoaderFlags); returns true when one
// changed. Use it on FontConfig.font_loader_flags or io().Fonts.FontLoaderFlags, then
// clear_output_data() the fonts so that their glyphs are loaded again.
pub fn debug_edit_font_loader_flags(flags &FreeTypeLoaderFlags) bool {
	return C.ImGuiFreeType_DebugEditFontLoaderFlags(unsafe { &u32(flags) })
}

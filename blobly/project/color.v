// color.v — a row's own colour in the trace and the panels (`color:`), where the row states one;
// a row that does not takes the next of the GUI's palette.
module project

import yaml

// parse_color reads a `color:` value, `#RRGGBB` in either case, as 0xRRGGBB; refused otherwise.
pub fn parse_color(v yaml.Any, who string) !u32 {
	if v is yaml.Null {
		// `color: #E69F00` unquoted is a key and a comment
		return error('${who}: color: has no value (quote it: color: "#E69F00")')
	}
	text := v.string()
	t := text.trim_space()
	if t.len != 7 || t[0] != `#` {
		return error('${who}: color: "${text}" is not #RRGGBB')
	}
	mut rgb := u32(0)
	for c in t[1..] {
		d := if c >= `0` && c <= `9` {
			u32(c - `0`)
		} else if c >= `a` && c <= `f` {
			u32(c - `a`) + 10
		} else if c >= `A` && c <= `F` {
			u32(c - `A`) + 10
		} else {
			return error('${who}: color: "${text}" is not #RRGGBB')
		}
		rgb = rgb * 16 + d
	}
	return rgb
}

// color_text is a colour as a project file writes it, quoted (`#` begins a YAML comment).
pub fn color_text(rgb u32) string {
	return '"#${rgb & 0xFFFFFF:06X}"'
}

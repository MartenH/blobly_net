// A rest bus created from its databases (bb.h's "A rest bus created" block): blobly/restbus's
// `create`, which `restbus --create` calls too.
module main

import blobly.restbus

__global (
	bb_restbus_notes []string // what the last bb_restbus_create said
)

// bb_restbus_create writes the project of a rest bus to `path` from a plan written a line at a
// time (restbus.parse_plan). It touches no loaded project and no run.
@[export: 'bb_restbus_create']
pub fn bb_restbus_create(path &char, plan &char, overwrite i32) i32 {
	bb_restbus_notes = []string{}
	if isnil(path) || isnil(plan) {
		return fail(bb_err, 'restbus create: no path or no plan')
	}
	p := restbus.parse_plan(unsafe { cstring_to_vstring(plan) }) or {
		return fail(bb_err, 'restbus create: ${err.msg()}')
	}
	c := restbus.create_file(unsafe { cstring_to_vstring(path) }, p, overwrite != 0) or {
		return fail(bb_err, 'restbus create: ${err.msg()}')
	}
	bb_restbus_notes = c.notes.clone()
	return ok()
}

@[export: 'bb_restbus_note_count']
pub fn bb_restbus_note_count() i32 {
	ok()
	return i32(bb_restbus_notes.len)
}

@[export: 'bb_restbus_note']
pub fn bb_restbus_note(i i32) &char {
	if i < 0 || int(i) >= bb_restbus_notes.len {
		fail(bb_err, 'no note ${i}')
		return c''
	}
	ok()
	return cstr(bb_restbus_notes[i])
}

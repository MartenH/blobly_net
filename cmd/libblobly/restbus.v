// A rest bus created from its databases (bb.h's "A rest bus created" block): blobly/restbus's
// `create`, which `restbus --create` calls too.
module main

import sync.stdatomic
import blobly.restbus

__global (
	bb_restbus_notes []string // what the last bb_restbus_create said
	bb_restbus_stop  i64      // bb_restbus_cancel: the create in progress gives up
)

fn restbus_cancelled() bool {
	return stdatomic.load_i64(&bb_restbus_stop) != 0
}

// bb_restbus_create writes the project of a rest bus to `path` from a plan written a line at a
// time (restbus.parse_plan). It touches no loaded project and no run.
@[export: 'bb_restbus_create']
pub fn bb_restbus_create(path &char, plan &char, overwrite i32) i32 {
	bb_restbus_notes = []string{}
	stdatomic.store_i64(&bb_restbus_stop, 0)
	if isnil(path) || isnil(plan) {
		return fail(bb_err, 'restbus create: no path or no plan')
	}
	mut p := restbus.parse_plan(unsafe { cstring_to_vstring(plan) }) or {
		return fail(bb_err, 'restbus create: ${err.msg()}')
	}
	p.stop = restbus_cancelled
	c := restbus.create_file(unsafe { cstring_to_vstring(path) }, p, overwrite != 0) or {
		if err is restbus.Stopped {
			return fail(bb_err_cancelled, 'restbus create: cancelled (bb_restbus_cancel); nothing was written')
		}
		return fail(bb_err, 'restbus create: ${err.msg()}')
	}
	bb_restbus_notes = c.notes.clone()
	return ok()
}

// bb_restbus_cancel has the bb_restbus_create in progress give up where it next asks (as its
// recording's rows are read, and before it writes), which then answers BB_ERR_CANCELLED with
// nothing written; one that asks no more finishes as it would have. From any thread.
@[export: 'bb_restbus_cancel']
pub fn bb_restbus_cancel() i32 {
	stdatomic.store_i64(&bb_restbus_stop, 1)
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

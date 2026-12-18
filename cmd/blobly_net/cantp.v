module main

import blobly.candb
import blobly.isotp
import blobly.project
import blobly.transport

// CAN TP in the trace: a message a wire's databases carry by CAN TP (candb.CanTp, a DBC's
// `CanTpFcFrameId`) is longer than a frame, so its identity carries the transport's frames — a
// First Frame and Consecutive Frames, or a Single Frame — and another identity the receiver's
// Flow Control. Read as the message, a First Frame's eight bytes decode into signal values no
// node sent. So each such frame's row says what it is to the transport and decodes nothing
// (`part`), and the frame that completes a transfer is followed by a row of the message itself
// (`whole`), its payload whole.
//
// The engine is `blobly/isotp`'s Rejoiner, which a recording's coverage and a rest bus's track
// read by too. Nothing is guessed: a wire whose databases carry no message by CAN TP has no
// part and no whole.

// CtpRow is what a CAN row is to CAN TP on its wire.
enum CtpRow {
	no    // a frame that is what it is
	part  // a frame of the transport: of a carried message, or a Flow Control
	whole // a carried message rejoined from its frames, not a frame
}

// CtpObs is one wire's CAN TP reading (or one recorded bus's): the identities its databases
// carry a message on and the transfers in progress there.
struct CtpObs {
mut:
	rx isotp.Rejoiner
}

// ctp_new is the CAN TP reading of the wire a gate names, from the databases a frame on it is
// looked up in (frame_db_indices), so a frame's name and its part come from one definition.
fn (app &App) ctp_new(gate string) &CtpObs {
	mut dbs := []candb.Database{}
	for i in app.frame_db_indices(gate) {
		if i < app.dbs.len {
			dbs << app.dbs[i]
		}
	}
	return &CtpObs{
		rx: project.tp_rejoiner(...dbs)
	}
}

// ctp_sig is what the wires' CAN TP readings are made from, as one text: the identities each
// database carries a message on and which databases each wire reads through; '' where no
// database carries any. A recording on screen is read again when it moves (rebuild_from_proj),
// since a row's part is stamped when the row is made.
fn (app &App) ctp_sig() string {
	mut carried := []string{}
	for di, db in app.dbs {
		for m in db.messages {
			if m.tp.carried {
				carried << '${di}:${m.id}:${m.ext}:${m.tp.fc_id}:${m.tp.fc_ext}'
			}
		}
	}
	if carried.len == 0 {
		return ''
	}
	mut wires := app.wire_dbs.keys()
	wires.sort()
	mut sig := carried.join(',')
	for w in wires {
		sig += '|${w}=${app.wire_dbs[w]}'
	}
	return sig
}

// ctp_obs_locked is a live wire's CAN TP reading, made on first use. On the app and by wire,
// like the J1939 listener: a reader handed to a sibling row keeps the transfer in progress.
// Caller holds app.mu.
fn (mut app App) ctp_obs_locked(wire string) &CtpObs {
	if o := app.ctp[wire] {
		return o
	}
	o := app.ctp_new(wire)
	app.ctp[wire] = o
	return o
}

// ctp_whole_key is the group of a rejoined message, beside the group of the frames it was
// rejoined from (`k`, their key): one group holding both would compare a whole payload with a
// First Frame's bytes.
fn ctp_whole_key(k string) string {
	return '${k}|ctp'
}

// ctp_frame is a frame's row as CAN TP reads it: given its database name and the reading it
// has (the J1939 one, or none), the name cell, the reading and its kind. A frame that is the
// transport's says which frame it is; any other is returned as it came.
fn ctp_frame(obs &CtpObs, f transport.CanFrame, name string, disp string, reading string) (string, string, CtpRow) {
	if !obs.rx.part(f) {
		return disp, reading, CtpRow.no
	}
	words := 'CAN TP ${isotp.frame_words(f.data)}'
	r := if reading == '' { words } else { '${reading} · ${words}' }
	return j1939_join(name, r), r, CtpRow.part
}

// ctp_take feeds one frame off the wire to its CAN TP reading and returns the payload of the
// message it completed, none for every other frame.
fn ctp_take(mut obs CtpObs, f transport.CanFrame, t_ms f64) ?[]u8 {
	got, payload, _ := obs.rx.take(f, t_ms)
	if got == .whole {
		return payload
	}
	return none
}

// ctp_push_locked gives a completed message a row of its own after the frame that completed it:
// that frame's identity, channel and origin, the whole payload as data, flags TP, decoded and
// plotted as the message. `push`, `count`, `imported` and `at` as j1939_push_tp_locked takes
// them. Returns whether a row was pushed. Caller holds app.mu.
fn (mut app App) ctp_push_locked(f transport.CanFrame, payload []u8, ch string, wire string, t_ms f64, origin string, e2e string, imported bool, push bool, count bool, at u64) bool {
	n := payload.len
	reading := 'CAN TP · ${n} byte${if n == 1 { '' } else { 's' }}'
	row := TraceRow{
		t_ms:     t_ms
		ch:       ch
		origin:   origin
		id:       f.id
		ext:      f.extended
		// a row that is not pushed is named when its group shows it (own_held_locked)
		name:     if push { j1939_join(app.lookup_name_on(wire, f.id, f.extended), reading) } else { '' }
		reading:  reading
		data:     payload
		e2e:      e2e
		imported: imported
		ctp:      .whole
		wire:     wire
	}
	k := row.gkey()
	if count {
		app.gcount[k]++
	}
	if push {
		app.push_row_locked(TraceRow{
			...row
			key: k
		})
		return true
	}
	if imported {
		app.retire_locked(TraceRow{
			...row
			key: k
			seq: app.trace_run_base + at
			idx: at
			run: app.trace_run_base
		})
	}
	return false
}

module player

import blobly.canlog
import time

// Chunker plays a recording — an MF4 file or a candump `.log` — a chunk at a time instead of
// loading it whole, so memory no longer grows with the file (a loaded recording costs about
// ten to fifteen times its size).
//
// A reader thread reads the stream (open_rows), decides each row with the same Planner
// build_multi_log uses, and queues chunks of rows for the Player. Reading happens off the
// playback tick because one read can take tens of milliseconds (a compressed block is inflated
// whole).
//
// The planner's state depends on every row before it (J1939 sessions span chunks), so a seek
// starts a new reader that plans from the top of the file and skips rows before the target.
pub const chunk_rows = 256
pub const chunk_ahead = 64

// The most a playing chunked player waits for its next chunk in one release, so a worker that
// releases on its tick still asks for its stop; and the most entries one release hands out, since
// each pins its chunk and a run of equal timestamps would otherwise drain the reader into one batch.
pub const chunk_wait_ms = 20
pub const chunk_batch_max = chunk_rows * chunk_ahead

// Chunk is a block of rows and the ones among them to play. Its rows are never written again,
// because entries the player hands out are views into them. An `end` chunk marks the end of a
// pass and carries no rows.
struct Chunk {
	log    canlog.Log
	sel    []u32
	before int // rows of this pass kept before this chunk's first
	end    bool
	err    string
}

@[heap]
pub struct Chunker {
	path  string
	specs []BusSpec
	rows  int // rows read per chunk
pub:
	buses []BusPlan // the whole-file census, from the pass open_chunker makes
	t0_s  f64
	end_s f64
	kept  int // rows a pass plays
	size  u64 // the bytes read and the file's identity at the census (RowReader.ident): a pass
	ident u64 // over a file that no longer matches both is refused
pub mut:
	err string // the first read error; a pass ends there
mut:
	ch   chan Chunk
	more chan bool // one token per pass the player finishes; lets the reader start another
}

// open_chunker reads the file once for the census and time span, then starts the reader.
// A file whose rows the stream cannot put in time order is refused; replay it from memory.
pub fn open_chunker(path string, specs []BusSpec, rows int) !&Chunker {
	return open_chunker_until(path, specs, rows, unsafe { nil })
}

// open_chunker_until is open_chunker, its pass given up (an error, `stopped`) once `stop`,
// asked every few thousand rows, answers true; nil asks nothing.
pub fn open_chunker_until(path string, specs []BusSpec, rows int, stop fn () bool) !&Chunker {
	return open_chunker_upto(path, specs, rows, stop, canlog.whole_file)
}

// open_chunker_upto is open_chunker_until reading a candump file's first `upto` bytes, as many
// as its survey read (an MF4 file is read whole).
pub fn open_chunker_upto(path string, specs []BusSpec, rows int, stop fn () bool, upto u64) !&Chunker {
	if rows <= 0 {
		return error('chunk size must be positive, not ${rows}')
	}
	mut s := open_rows(path, upto)!
	defer {
		s.close()
	}
	s.set_halt(Asked{
		stop: stop
	})
	size := s.size()
	ident := s.ident()
	mut p := new_planner(specs)
	mut raw := canlog.Log{}
	mut kept := 0
	// Plan every row, keeping only the counts.
	for n := 0; true; n++ {
		if n % 4096 == 0 && !isnil(stop) && stop() {
			return error('stopped')
		}
		r := s.next(mut raw) or { break }
		raw.rows.clear()
		raw.rows << r
		if p.keep(&raw, 0) {
			kept++
		}
	}
	if s.failure() != '' {
		return error(s.failure())
	}
	if s.unplaced() > 0 {
		return error('${s.unplaced()} rows not read where the loader reads them; not streamable')
	}
	mut c := &Chunker{
		path:  path
		specs: specs
		rows:  rows
		buses: p.plans()
		t0_s:  p.t0
		end_s: p.end
		kept:  kept
		size:  size
		ident: ident
		ch:    chan Chunk{cap: chunk_ahead}
		more:  chan bool{cap: 4}
	}
	c.start(0)
	return c
}

// rewind stops the reader and starts a new one at `pos_s` seconds into the recording.
fn (mut c Chunker) rewind(pos_s f64) {
	c.close()
	c.ch = chan Chunk{cap: chunk_ahead}
	c.more = chan bool{cap: 4}
	c.start(pos_s)
}

// start spawns the reader, or with nothing to play leaves the channels closed (read as the end).
fn (mut c Chunker) start(pos_s f64) {
	if c.kept == 0 {
		c.close()
		return
	}
	spawn read_passes(c.job(pos_s), c.ch, c.more)
}

// ReadJob is the reader's input, in one struct: the pre-V3 compiler's `spawn` passed a bare f64
// argument as zero (docs/known_issues.md).
struct ReadJob {
	path  string
	specs []BusSpec
	rows  int
	t0    f64
	skip  f64
	size  u64
	ident u64
}

fn (c &Chunker) job(skip f64) ReadJob {
	return ReadJob{
		path:  c.path
		specs: c.specs
		rows:  c.rows
		t0:    c.t0_s
		skip:  skip
		size:  c.size
		ident: c.ident
	}
}

// take_within is take, waiting at most `ms` for the chunk.
fn (mut c Chunker) take_within(ms int) ?Chunk {
	for i := 0; true; i++ {
		if ck := c.take(false) {
			return ck
		}
		if i >= ms {
			return none
		}
		time.sleep(time.millisecond)
	}
	return none
}

// take returns the next chunk, waiting for it when `wait`; none if it is not ready. A closed
// channel reads as the end of the pass. Taking an end chunk lets the reader start another pass.
fn (mut c Chunker) take(wait bool) ?Chunk {
	if wait {
		ck := <-c.ch or { return Chunk{
			end: true
		} }
		if ck.end {
			c.more.try_push(true)
		}
		return ck
	}
	mut ck := Chunk{}
	match c.ch.try_pop(mut ck) {
		.success {
			if ck.end {
				c.more.try_push(true)
			}
			return ck
		}
		.closed {
			return Chunk{
				end: true
			}
		}
		.not_ready {
			return none
		}
	}
}

// close ends the reader.
pub fn (mut c Chunker) close() {
	c.ch.close()
	c.more.close()
}

// read_passes is the reader thread. It ends when the channels are closed.
fn read_passes(job ReadJob, ch chan Chunk, more chan bool) {
	mut skip := job.skip
	// Read pass after pass, each ending in an `end` chunk, at most one pass ahead of the player.
	for n := 0; true; n++ {
		if n >= 2 {
			_ := <-more or { return }
		}
		// a pass ends where a seek or close abandons this reader, between rows or inside a read
		mut r := open_pass(job, skip, Abandoned{
			ch: ch
		}) or {
			offer(ch, Chunk{
				end: true
				err: err.msg()
			})
			ch.close()
			return
		}
		// Queue the pass's chunks.
		for {
			ck := r.next(ch) or { break }
			if !offer(ch, ck) {
				r.reader.close()
				return
			}
		}
		r.reader.close()
		// A read error ends this pass; the next pass replays the readable part again.
		if !offer(ch, Chunk{ end: true, before: r.counted, err: r.reader.failure() }) {
			return
		}
		skip = 0
	}
}

// Abandoned is a reader's halt: true once its queue is closed, by a seek or a close.
struct Abandoned {
	ch chan Chunk
}

fn (a Abandoned) halted() bool {
	return a.ch.closed
}

// Asked is a halt asking a caller's stop; nil asks nothing.
struct Asked {
	stop fn () bool = unsafe { nil }
}

fn (a Asked) halted() bool {
	return !isnil(a.stop) && a.stop()
}

// offer queues `ck`, waiting while the queue is full; false once the channel is closed.
fn offer(ch chan Chunk, ck Chunk) bool {
	ch <- ck or { return false }
	return true
}

// Pass is one read of the recording from the top.
struct Pass {
	rows int
	t0   f64
	skip f64 // rows earlier than this many seconds into the recording are planned, not played
mut:
	reader  RowReader
	raw     canlog.Log // the stream's labels, kept across chunks; the rows of the chunk being read
	planner Planner
	counted int // rows kept so far, played or skipped
	eof     bool
}

// open_pass opens the file for one pass, read until `halt` answers true; a file changed since
// the census is refused.
fn open_pass(job ReadJob, skip f64, halt canlog.Halt) !Pass {
	mut rows := open_rows(job.path, job.size)!
	if rows.size() != job.size || rows.ident() != job.ident {
		rows.close()
		return error('${job.path} changed since it was opened')
	}
	rows.set_halt(halt)
	return Pass{
		rows:    job.rows
		t0:      job.t0
		skip:    skip
		reader:  rows
		planner: new_planner(job.specs)
	}
}

// next returns the next chunk with a row to play; none at the end of the pass, or once `ch` is
// closed (a seek abandoned this reader).
fn (mut r Pass) next(ch chan Chunk) ?Chunk {
	mut fresh := true
	// Fill chunks until one has a row to play. A chunk with none is reused.
	for !r.eof {
		if ch.closed {
			return none
		}
		if fresh {
			r.raw.rows = []canlog.Row{cap: r.rows}
			fresh = false
		} else {
			r.raw.rows.clear()
		}
		mut sel := []u32{}
		mut before := 0
		// Read up to `rows` rows, planning each and selecting those at or after the skip point.
		for r.raw.rows.len < r.rows {
			row := r.reader.next(mut r.raw) or {
				r.eof = true
				break
			}
			r.raw.rows << row
			i := r.raw.rows.len - 1
			if !r.planner.keep(&r.raw, i) {
				continue
			}
			if row.t_s - r.t0 >= r.skip {
				if sel.len == 0 {
					before = r.counted
				}
				sel << u32(i)
			}
			r.counted++
		}
		if sel.len > 0 {
			// sharing dst is safe: the planner replaces it, never writes into it
			return Chunk{
				log:    r.raw.relabelled(r.planner.dst)
				sel:    sel
				before: before
			}
		}
	}
	return none
}

// new_player_chunked plays what `c` reads, over the source recording's span.
pub fn new_player_chunked(c &Chunker, speed f64, repeat bool) Player {
	mut p := new_player_log(canlog.Log{}, []u32{}, speed, repeat, c.t0_s, c.end_s)
	p.chunks = c
	p.open = true
	p.anchor = true
	return p
}

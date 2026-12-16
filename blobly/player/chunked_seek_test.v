module player

import blobly.candb
import os
import time

// A seek abandons the reader of the pass it leaves, with whatever that reader had queued, and
// starts another. Once an abandoned reader has ended nothing of it may stay reachable: a replay
// seeked fifty times keeps what one seek keeps (each abandoned queue below is about 100 KB).
fn test_seeks_of_a_streamed_recording_keep_nothing() {
	$if !gcboehm ? {
		println('chunked seeks: skipped, no Boehm heap in this build')
		return
	}
	path := os.join_path(os.temp_dir(), 'blobly_chunk_seek_${os.getpid()}.log')
	mut lines := []string{cap: 2000}
	// 2000 frames on one bus, a millisecond apart
	for i in 0 .. 2000 {
		lines << '(${f64(i) / 1000.0:.6f}) can0 123#0102030405060708'
	}
	os.write_file(path, lines.join('\n')) or { panic(err) }
	defer {
		os.rm(path) or {}
	}
	specs := [BusSpec{
		src: 'can0'
		dst: 'live0'
		db:  candb.Database{}
	}]
	mut c := open_chunker(path, specs, 16) or { panic(err) }
	mut p := new_player_chunked(c, 1.0, true)
	p.play(0)
	seek_filled(mut p, mut c, 5)
	c.close()
	before := settled_heap()
	seek_filled(mut p, mut c, 50)
	c.close()
	after := settled_heap()
	assert c.err == ''
	assert after < before + (512 << 10), '${i64(after) - i64(before)} bytes kept by 50 seeks'
}

// seek_filled seeks `n` times, each once the reader the last seek started has filled its queue.
fn seek_filled(mut p Player, mut c Chunker, n int) {
	// Seek and take the first chunk the new reader queues.
	for k in 0 .. n {
		p.seek(f64(k % 2) * 0.25, 0)
		p.wait_ready()
		// Wait, at most a second, for the reader to fill its queue again.
		for i := 0; c.ch.len < chunk_ahead && i < 1000; i++ {
			time.sleep(time.millisecond)
		}
	}
}

// settled_heap is the heap in use once the readers a close abandoned have ended: the least of
// readings taken until one does not fall.
fn settled_heap() u64 {
	gc_collect()
	mut least := u64(gc_memory_use())
	// Read again until the heap stops falling, at most 50 times 10 ms.
	for _ in 0 .. 50 {
		time.sleep(10 * time.millisecond)
		gc_collect()
		now := u64(gc_memory_use())
		if now >= least {
			break
		}
		least = now
	}
	return least
}

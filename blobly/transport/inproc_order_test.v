module transport

import time

// An answer never reaches a third subscriber ahead of the frame it answers, as on a wire: the
// answerer polls, so it takes a frame the moment it is queued for it.
fn test_an_answer_never_overtakes_the_frame_it_answers() {
	n := 4000 // the watcher's queue holds every frame and answer
	for round in 0 .. 10 {
		name := 'ORDER${round}'
		mut sender := open_inproc(name)!
		mut answerer := open_inproc(name)!
		mut between := []&InprocBus{}
		for _ in 0 .. 8 {
			between << open_inproc(name)!
		}
		mut watcher := open_inproc(name)!
		t := spawn fn [mut answerer, n] () {
			mut got := 0
			end := time.sys_mono_now() + 10 * time.second
			for got < n && time.sys_mono_now() < end {
				f := answerer.recv(0) or { continue }
				answerer.send(CanFrame{ id: 0x200, data: f.data }) or {}
				got++
			}
		}()
		for i in 0 .. n {
			sender.send(CanFrame{ id: 0x100, data: [u8(i & 0xFF), u8(i >> 8)] })!
		}
		t.wait()
		mut asked := []bool{len: n}
		mut overtaken := 0
		for _ in 0 .. 2 * n {
			f := watcher.recv(1000) or { break }
			k := int(f.data[0]) | int(f.data[1]) << 8
			if f.id == 0x100 {
				asked[k] = true
			} else if !asked[k] {
				overtaken++
			}
		}
		for mut b in between {
			b.close()
		}
		sender.close()
		answerer.close()
		watcher.close()
		assert overtaken == 0, 'round ${round}: ${overtaken} of ${n} answers reached the watcher ahead of their frame'
	}
}

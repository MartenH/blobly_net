module headless

import os
import sync
import time
import blobly.project
import blobly.transport

// Lines is what a run said on its error sink, which its worker threads call.
@[heap]
struct Lines {
mut:
	mu  sync.Mutex
	err []string
}

fn (mut l Lines) options() Options {
	return Options{
		out: fn (_ string) {}
		err: fn [mut l] (s string) {
			l.mu.lock()
			l.err << s
			l.mu.unlock()
		}
	}
}

// The faults here are put on in-process wires through the seam a backend records them by, so the
// runner's saying of them is tested with no controller (canlink_test.v holds the SocketCAN half).

fn refuse(_ bool) int {
	return 7
}

fn agree(_ bool) int {
	return 0
}

fn still_acks(_ bool, _ int) transport.SilenceReason {
	return transport.SilenceReason{
		why:      'its controller still acknowledges'
		declared: true
	}
}

fn fault_on(iface string) {
	transport.apply_silence_probe(iface, true, refuse, still_acks) or {}
}

fn agree_on(iface string) {
	transport.apply_silence_probe(iface, true, agree, still_acks) or { assert false, err.msg() }
}

fn can_row(name string, iface string, enabled bool) project.Channel {
	return project.Channel{
		name:    name
		iface:   iface
		enabled: enabled
	}
}

const quiet_project = 'version: 2
project:
  name: silence
channels:
  - name: Quiet
    type: can
    interface: inproc:hsil
    listen_only: true
  - name: QuietAgain
    type: can
    interface: inproc:hsil
    listen_only: true
'

fn count_of(mut l Lines, what string) int {
	l.mu.lock()
	defer {
		l.mu.unlock()
	}
	return l.err.filter(it.contains(what)).len
}

fn wait_for(mut l Lines, what string) bool {
	until := time.ticks() + 3000
	for time.ticks() < until {
		if count_of(mut l, what) > 0 {
			return true
		}
		time.sleep(5 * time.millisecond)
	}
	return false
}

fn test_a_fault_is_said_once_and_its_end_once() {
	mut w := silence_watch_of([can_row('A', 'inproc:hsil-a', true)])
	assert w.look() == []
	fault_on('inproc:hsil-a')
	assert w.look() == [
		'inproc:hsil-a: marked listen-only, but its controller still acknowledges',
	]
	assert w.look() == []
	agree_on('inproc:hsil-a')
	assert w.look() == ['inproc:hsil-a: the controller now agrees with the row (listen-only)']
	assert w.look() == []
}

// A wire's last handle closing forgets its fault: nothing was put right, so nothing is said, and
// the same fault at the next open is the one already said.
fn test_a_fault_that_went_with_its_wire_is_not_said_to_be_put_right() {
	mut w := silence_watch_of([can_row('B', 'inproc:hsil-b', true)])
	fault_on('inproc:hsil-b')
	assert w.look().len == 1
	transport.forget_wire_silence('inproc:hsil-b')
	assert w.look() == []
	fault_on('inproc:hsil-b')
	assert w.look() == []
	agree_on('inproc:hsil-b')
	assert w.look().len == 1
}

// A script's or host's handle opened and closed between two looks: its fault is said all the same,
// once, and one an earlier run left is not a new run's.
fn test_a_fault_that_came_and_went_between_two_looks_is_said() {
	mut w := silence_watch_of([can_row('E', 'inproc:hsil-e', true)])
	fault_on('inproc:hsil-e')
	transport.forget_wire_silence('inproc:hsil-e')
	assert w.look() == [
		'inproc:hsil-e: marked listen-only, but its controller still acknowledges',
	]
	assert w.look() == []
	fault_on('inproc:hsil-e')
	transport.forget_wire_silence('inproc:hsil-e')
	mut next := silence_watch_of([can_row('E', 'inproc:hsil-e', true)])
	assert next.look() == []
}

fn test_a_wire_is_watched_once_and_a_disabled_row_not_at_all() {
	w := silence_watch_of([
		can_row('A', 'inproc:hsil-c', true),
		can_row('B', 'inproc:hsil-c', true),
		can_row('Off', 'inproc:hsil-d', false),
	])
	assert w.wires.map(it.iface) == ['inproc:hsil-c']
}

// A run says it on its error sink, for a row that simulates nothing too: whoever opened the wire
// recorded the fault.
fn test_a_run_says_a_controller_that_is_not_silent() {
	path := os.join_path(os.temp_dir(), 'headless_silence_${os.getpid()}.blobnet')
	os.write_file(path, quiet_project)!
	defer {
		os.rm(path) or {}
	}
	mut lines := &Lines{}
	o := lines.options()
	mut r := start(load(path, o)!, path, o)!
	defer {
		r.stop()
	}
	assert count_of(mut lines, 'marked listen-only') == 0
	fault_on('inproc:hsil')
	assert wait_for(mut lines, 'inproc:hsil: marked listen-only, but its controller still acknowledges')
	agree_on('inproc:hsil')
	assert wait_for(mut lines, 'inproc:hsil: the controller now agrees with the row (listen-only)')
	assert count_of(mut lines, 'inproc:hsil: ') == 2, 'two rows on one wire say it once'
}

// A fault recorded just before the stop is said by it: the loop may not have looked again.
fn test_a_stop_says_a_fault_no_look_had_seen() {
	path := os.join_path(os.temp_dir(), 'headless_silence_stop_${os.getpid()}.blobnet')
	os.write_file(path, quiet_project)!
	defer {
		os.rm(path) or {}
	}
	transport.forget_wire_silence('inproc:hsil')
	mut lines := &Lines{}
	o := lines.options()
	mut r := start(load(path, o)!, path, o)!
	fault_on('inproc:hsil')
	transport.forget_wire_silence('inproc:hsil') // the host closed its handle before the stop
	r.stop()
	assert count_of(mut lines, 'marked listen-only') == 1
	assert released()
}

// A loop still opening its bus when the stop begins records its fault while the stop waits for it,
// after silence_loop has gone: the stop's own look comes once the loops are out.
fn test_a_stop_says_a_fault_a_loop_recorded_on_its_way_out() {
	path := os.join_path(os.temp_dir(), 'headless_silence_late_${os.getpid()}.blobnet')
	os.write_file(path, quiet_project)!
	defer {
		os.rm(path) or {}
	}
	transport.forget_wire_silence('inproc:hsil')
	mut lines := &Lines{}
	o := lines.options()
	mut r := start(load(path, o)!, path, o)!
	r.counted()
	spawn r.late_opener('inproc:hsil')
	r.stop()
	assert count_of(mut lines, 'marked listen-only') == 1
	assert released()
}

fn (mut r Run) late_opener(iface string) {
	defer {
		r.done()
	}
	for r.ctl.running {
		time.sleep(time.millisecond)
	}
	time.sleep(3 * silence_look_ms * time.millisecond) // silence_loop is out by now
	fault_on(iface)
	transport.forget_wire_silence(iface)
}

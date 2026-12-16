module script

import rand
import time
import blobly.nm
import blobly.project
import blobly.sim
import blobly.transport

// NmEv is one read of a model wait: a frame at `t`, or a read that found nothing at `t`.
struct NmEv {
	t     f64
	frame bool
	id    u32
	data  []u8
}

@[heap]
struct NmModel {
mut:
	evs      []NmEv
	i        int
	t        f64
	lis      &nm.Listener = unsafe { nil }
	ref      &nm.Listener = unsafe { nil } // fed the same events, outside the wait
	produced []string
	offered  []string
}

// nm_key is everything a predicate can see of a reading.
fn nm_key(v nm.View) string {
	mut s := '${v.state}|${v.keepers}|${v.woke}|${v.woke_active}|${v.repeaters}|${v.heard}|${v.frames}|${v.malformed}|${v.dropped}'
	for r in v.rows {
		s += '|${r.name}/${r.missing}/${r.unknown}/${r.stale}/${r.cbv}/${r.has_cbv}/${r.count}/${r.has_pn}/${r.pn}'
	}
	return s
}

// recv is the model's next event: a frame, or a read that found nothing; the reference listener
// is fed it first and its reading recorded as made.
fn (mut x NmModel) recv(ms int) !transport.CanFrame {
	ev := x.evs[x.i]
	x.i++
	x.t = ev.t
	if ev.frame {
		x.ref.feed(ev.id, false, false, ev.data, ev.t)
	} else {
		x.ref.idle(ev.t)
	}
	x.produced << nm_key(x.ref.reading())
	if !ev.frame {
		return error('timeout')
	}
	return transport.CanFrame{
		id:   ev.id
		data: ev.data
	}
}

fn (mut x NmModel) frame(f transport.CanFrame) {
	x.lis.feed(f.id, f.extended, f.rtr, f.data, x.t)
}

fn (mut x NmModel) idle() {
	x.lis.idle(x.t)
}

fn (mut x NmModel) expired() bool {
	return false
}

// holds records the reading offered; the wait is met once every event is read.
fn (mut x NmModel) holds(v nm.View) bool {
	x.offered << nm_key(v)
	return x.i >= x.evs.len
}

fn nm_events(n int) []NmEv {
	ids := [u32(0x511), 0x513, 0x515, 0x522, 0x100]
	cbvs := [u8(0), nm.cbv_ready_to_sleep, nm.cbv_active_wakeup, nm.cbv_repeat_request, nm.cbv_pn_info]
	mut out := []NmEv{}
	mut t := 1000.0
	for _ in 0 .. n {
		t += rand.f64() * 6 // gaps around the timeouts drawn
		if rand.intn(4) or { 0 } == 0 {
			out << NmEv{
				t: t
			}
			continue
		}
		id := ids[rand.intn(ids.len) or { 0 }]
		mut data := [u8(id & 0xFF), cbvs[rand.intn(cbvs.len) or { 0 }], u8(rand.intn(8) or { 0 })]
		match rand.intn(20) or { 0 } {
			0 { data = [u8(id & 0xFF)] } // the node id alone, no CBV
			1 { data = []u8{} } // malformed
			else {}
		}
		out << NmEv{
			t:     t
			frame: true
			id:    id
			data:  data
		}
	}
	return out
}

// Every reading a wait's listener makes — after each frame, and after each read that found
// nothing — is offered to the wait's predicate, whatever the timeout and however close the
// events: read_loop and NmAsks (what nm_read asks with) over synthetic events, the listener's
// readings against a reference listener fed the same events.
fn test_an_nm_wait_offers_every_reading_its_listener_makes() {
	for seed in 0 .. 400 {
		rand.seed([u32(seed), 0x4E4D])
		timeout := rand.int_in_range(1, 8) or { 1 }
		cfg := nm.explicit(0x500, 0x53F, false, timeout) or { panic(err) }
		mut m := &NmModel{
			evs: nm_events(rand.int_in_range(1, 80) or { 1 })
			lis: nm.new_listener(cfg)
			ref: nm.new_listener(cfg)
		}
		mut done := NmAsks{
			lis: m.lis
			ask: m
		}
		held := read_loop(mut m, time.sys_mono_now() + u64(10 * time.second), true, 100, mut
			done) or { panic(err) }
		assert held
		assert m.offered == m.produced, 'seed ${seed}, timeout ${timeout} ms: ${m.produced.len} readings made, ${m.offered.len} offered'
	}
}

// nm.release / nm.request act on a started run only: stopped, nothing simulated sends and the next
// Start requests the network for every node again, so a release then would be lost.
fn test_nm_release_is_refused_while_the_run_is_stopped() {
	sim.clear_nm_requests()
	defer {
		sim.clear_nm_requests()
	}
	mut env := new_env([
		ChanInfo{
			name:  'body'
			iface: 'inproc:NMRELEASE'
			row_nodes: [project.NodeCfg{
				name: 'Body'
				nm:   project.NodeNm{
					id:  0x511
					nid: 0x11
				}
			}]
			nm:        nm.Config{
				lo:       0x500
				hi:       0x53F
				cycle_ms: 100
			}
		},
	]) or { panic(err) }
	env.on_output = fn (s string) {}
	defer { env.close() }
	mut started := &RunFlag{}
	env.run_started = fn [started] () bool {
		return started.on
	}
	env.run_source('
		test("stopped, a release is refused", function()
			local ok, err = pcall(nm.release, "body")
			check.truthy(not ok, "a release was accepted while stopped")
			check.truthy(string.find(tostring(err), "the run is stopped", 1, true), tostring(err))
		end)
	')!
	assert sim.nm_requested('inproc:NMRELEASE', 0, 'Body')
	started.on = true
	env.run_source('
		test("started, a release silences the node", function()
			check.equal(nm.release("body"), 1)
		end)
	')!
	assert !sim.nm_requested('inproc:NMRELEASE', 0, 'Body')
	assert env.passed() == 2, env.results.filter(!it.ok).map(it.msg).str()
}

// two rows on one wire, each simulating its own announcing node: a release on one row silences
// that row's node alone, though the wire's node list (the faults') holds both
fn test_nm_release_acts_on_the_row_own_nodes_only() {
	sim.clear_nm_requests()
	defer {
		sim.clear_nm_requests()
	}
	body := project.NodeCfg{
		name: 'Body'
		nm:   project.NodeNm{
			id:  0x511
			nid: 0x11
		}
	}
	gw := project.NodeCfg{
		name: 'Gw'
		nm:   project.NodeNm{
			id:  0x512
			nid: 0x12
		}
	}
	cfg := nm.Config{
		lo:       0x500
		hi:       0x53F
		cycle_ms: 100
	}
	mut env := new_env([
		ChanInfo{
			name:      'rowA'
			iface:     'inproc:NMROWS'
			nodes:     [body, gw]
			row_nodes: [body]
			nm:        cfg
		},
		ChanInfo{
			name:      'rowB'
			iface:     'inproc:NMROWS'
			nodes:     [body, gw]
			row_nodes: [gw]
			nm:        cfg
			row:       1
		},
	]) or { panic(err) }
	env.on_output = fn (s string) {}
	defer { env.close() }
	env.run_started = fn () bool {
		return true
	}
	env.run_source('
		test("a release on rowA", function()
			check.equal(nm.release("rowA"), 1)
		end)
	')!
	assert !sim.nm_requested('inproc:NMROWS', 0, 'Body')
	assert sim.nm_requested('inproc:NMROWS', 1, 'Gw')
	assert env.passed() == 1, env.results.filter(!it.ok).map(it.msg).str()
}

@[heap]
struct RunFlag {
mut:
	on bool
}

// an NM or J1939 wait keeps nothing once it returns: V keeps what a closure passed to another
// function captures for as long as the process runs
fn test_a_wait_keeps_nothing_once_it_returns() {
	$if !gcboehm ? {
		println('wait retention: skipped, no Boehm heap in this build')
		return
	}
	mut env := new_env([
		ChanInfo{
			name:  'body'
			iface: 'inproc:NMWAITGONE'
			nm:    nm.Config{
				lo:         0x500
				hi:         0x53F
				timeout_ms: 100
			}
		},
	]) or { panic(err) }
	env.on_output = fn (s string) {}
	defer { env.close() }
	waits := '
		test("waits", function()
			for i = 1, 2000 do
				nm.expect_asleep("body", 0)
				j1939.messages("body", 0)
			end
		end)
	'
	env.run_source(waits)!
	gc_collect()
	before := u64(gc_memory_use())
	env.run_source(waits)!
	gc_collect()
	grown := i64(u64(gc_memory_use()) - before)
	println('2000 NM and J1939 waits: the heap in use grew ${grown / 1024} KiB')
	assert env.passed() == 2, env.results.filter(!it.ok).map(it.msg).str()
	assert grown < 256 * 1024, '2000 NM and J1939 waits kept ${grown / 1024} KiB'
}

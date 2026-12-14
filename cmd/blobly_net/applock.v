module main

import sync
import time

// app_lock_spin_ns is how long AppLock tries before it sleeps: past the few microseconds the lock
// is held on the emit and receive paths.
const app_lock_spin_ns = i64(20_000)

// AppLock is App.mu, the GUI's one lock: a mutex that keeps trying for a while before it sleeps.
// Every frame a run sends or receives takes it twice, for microseconds; a plain mutex put each
// waiter to sleep at once, and the wake after every unlock made a wait ~150 µs — on 18 simulated
// buses (56k frames/s) the nodes sent 15% fewer frames than their cycles state, with more CPU
// spent than spinning costs.
struct AppLock {
mut:
	mu sync.Mutex
}

fn (mut l AppLock) lock() {
	if l.mu.try_lock() {
		return
	}
	t0 := time.sys_mono_now()
	for {
		// a few clock reads between tries, so the spinners do not fight over the lock's line
		for _ in 0 .. 4 {
			if time.sys_mono_now() - t0 > app_lock_spin_ns {
				l.mu.lock()
				return
			}
		}
		if l.mu.try_lock() {
			return
		}
	}
}

fn (mut l AppLock) unlock() {
	l.mu.unlock()
}

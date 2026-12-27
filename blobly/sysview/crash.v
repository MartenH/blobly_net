module sysview

// What a node says of the crash or the hang it restarted from: blobly_emb's `[[did]] crash = true` (its
// ecu/crash.v lays the 28 bytes out, docs/lifecycle.md "A crash" says when it is filled) and its
// `[[fault]] on = "crash"`, the DTC of the same crash.

// crash_fields is the value's layout, big-endian, back to back.
const crash_fields = [
	Field{'core', 'u8'}, // the core that crashed
	Field{'cores', 'u8'}, // every core that did, a bit each; 0 = the node did not start from a crash
	Field{'thread', 'u8'}, // its id in the node's trace manifest
	Field{'count', 'u8'}, // crashes in a row, this one included
	Field{'handler', 'u16'}, // its id in the manifest
	Field{'exception', 'u8'}, // the exception that ended it, or crash_refused, or one of crash_hung, crash_watchdog, crash_silent
	Field{'interrupt', 'u8'}, // the vector number of the interrupt it happened in, 0 = none
	Field{'pc', 'u32'},
	Field{'lr', 'u32'},
	Field{'address', 'u32'}, // what the instruction tried to reach, 0 = not known
	Field{'cfsr', 'u32'},
	Field{'hfsr', 'u32'}, // with crash_refused, the access that was refused; with crash_hung, the late threads
]

const crash_no_thread = 0 // in an interrupt, or before the kernel ran
const crash_unnamed = 0xFF // a thread the manifest gives no id
const crash_no_handler = 0xFFFF
// no exception of a core's: the chip itself refused one of its bus masters an access (blobly_emb's
// boards/common/crash.h, CRASH_REFUSED)
const crash_refused = 13
// nor these: the node's watchdog ended the run (blobly_emb's docs/watchdog.md)
const crash_hung = 8 // a thread made no pass for longer than it may
const crash_watchdog = 9 // the hardware watchdog was not fed: not even the kernel's tick ran
const crash_silent = 10 // the second core stopped: the main core wrote its record, and knows nothing more

// refused_access is the access the chip refused: a write or a read, and where to.
fn refused_access(v map[string]u32) string {
	kind := if v['hfsr'] & (1 << 11) != 0 { 'write to' } else { 'read of' }
	return '${kind} 0x${v['address']:08X}'
}

// refused_master is whose access it was, where no core took a fault for it.
fn refused_master(v map[string]u32) string {
	return match v['hfsr'] & 0xF {
		0, 1 { 'core ${v['hfsr'] & 0xF}' }
		2 { 'DMA or another bus master' }
		3 { 'the security core' }
		else { 'bus master ${v['hfsr'] & 0xF}' }
	}
}

// late_threads names the threads that made no pass: bit 0 is thread 1.
fn late_threads(mask u32) string {
	mut ids := []string{}
	for i in 0 .. 32 {
		if mask & (u32(1) << i) != 0 {
			ids << '${i + 1}'
		}
	}
	return match ids.len {
		0 { 'a thread' }
		1 { 'thread ${ids[0]}' }
		else { 'threads ${ids[..ids.len - 1].join(', ')} and ${ids.last()}' }
	}
}

// watchdog_text is a run the watchdog ended: what it found, then what ran at that moment, which is the
// culprit where a thread loops, and nothing where one waits for what never comes.
fn watchdog_text(v map[string]u32, where string) string {
	if v['exception'] == crash_silent {
		return 'core ${v['core']} stopped altogether, and nothing more is known of it'
	}
	hung := v['exception'] == crash_hung
	what := if hung {
		'${late_threads(v['hfsr'])} made no pass in time'
	} else {
		'the hardware watchdog was not fed'
	}
	running := if v['thread'] != crash_no_thread || v['interrupt'] != 0 {
		'${where} was running, at 0x${v['pc']:08X}, called from 0x${v['lr']:08X}'
	} else if hung {
		'nothing was running'
	} else {
		'what was running is not known'
	}
	return 'core ${v['core']}: ${what}; ${running}'
}

// crash_text is the value in words.
fn crash_text(data []u8) string {
	mut v := map[string]u32{}
	mut at := 0
	for f in crash_fields {
		mut n := u32(0)
		for _ in 0 .. f.width() {
			n = n << 8 | data[at]
			at++
		}
		v[f.name] = n
	}
	if v['cores'] == 0 {
		return 'no crash'
	}
	mut where := match v['thread'] {
		crash_no_thread { 'no thread' }
		crash_unnamed { 'an unnamed thread' }
		else { 'thread ${v['thread']}' }
	}
	if v['interrupt'] != 0 {
		where = 'interrupt ${v['interrupt']}'
	}
	if v['handler'] != crash_no_handler {
		where += ', handler ${v['handler']}'
	}
	what := match v['exception'] {
		2 { 'NMI' }
		3 { 'HardFault' }
		crash_refused { 'the chip refused its ${refused_access(v)},' }
		else { 'exception ${v['exception']}' }
	}
	mut s := 'core ${v['core']}, ${where}: ${what} at 0x${v['pc']:08X}, called from 0x${v['lr']:08X}'
	if v['exception'] in [crash_hung, crash_watchdog, crash_silent] {
		s = watchdog_text(v, where)
	} else if v['exception'] == crash_refused {
		if v['cfsr'] == 0 { // no core took a fault, so there is no program to name
			s = 'the chip refused a ${refused_access(v)} by ${refused_master(v)}'
		} else {
			s += ', CFSR 0x${v['cfsr']:08X}'
		}
		s += ', access 0x${v['hfsr']:08X}'
	} else {
		if v['address'] != 0 {
			s += ', reaching for 0x${v['address']:08X}'
		}
		s += ', CFSR 0x${v['cfsr']:08X}, HFSR 0x${v['hfsr']:08X}'
	}
	for c in 0 .. 8 {
		if c != v['core'] && v['cores'] & (1 << c) != 0 {
			s += ', core ${c} crashed too'
		}
	}
	if v['count'] > 1 {
		s += ', ${v['count']} crashes in a row'
	}
	return s
}

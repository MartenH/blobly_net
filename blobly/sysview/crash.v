module sysview

// What a node says of the crash it restarted from: blobly_emb's `[[did]] crash = true` (its
// ecu/crash.v lays the 28 bytes out, docs/lifecycle.md "A crash" says when it is filled) and its
// `[[fault]] on = "crash"`, the DTC of the same crash.

// crash_fields is the value's layout, big-endian, back to back.
const crash_fields = [
	Field{'core', 'u8'}, // the core that crashed
	Field{'cores', 'u8'}, // every core that did, a bit each; 0 = the node did not start from a crash
	Field{'thread', 'u8'}, // its id in the node's trace manifest
	Field{'count', 'u8'}, // crashes in a row, this one included
	Field{'handler', 'u16'}, // its id in the manifest
	Field{'exception', 'u8'}, // the exception that ended it
	Field{'interrupt', 'u8'}, // the vector number of the interrupt it happened in, 0 = none
	Field{'pc', 'u32'},
	Field{'lr', 'u32'},
	Field{'address', 'u32'}, // what the instruction tried to reach, 0 = not known
	Field{'cfsr', 'u32'},
	Field{'hfsr', 'u32'},
]

const crash_no_thread = 0 // in an interrupt, or before the kernel ran
const crash_unnamed = 0xFF // a thread the manifest gives no id
const crash_no_handler = 0xFFFF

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
		else { 'exception ${v['exception']}' }
	}
	mut s := 'core ${v['core']}, ${where}: ${what} at 0x${v['pc']:08X}, called from 0x${v['lr']:08X}'
	if v['address'] != 0 {
		s += ', reaching for 0x${v['address']:08X}'
	}
	s += ', CFSR 0x${v['cfsr']:08X}, HFSR 0x${v['hfsr']:08X}'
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

module sim

import blobly.sysview

// blobly_emb's BenchTelem (examples/host_someip): 7 bytes of signals, the counter at 7, the CRC at 8.
fn bench_telem() &sysview.SysEvent {
	return &sysview.SysEvent{
		name:    'BenchTelem'
		service: 0x0100
		id:      0x8001
		len:     9
		e2e:     sysview.EventE2e{
			data_id:     0x21
			counter_pos: 7
			crc_pos:     8
			timeout_ms:  1000
		}
	}
}

fn telem_payload(load u8, counter i64) []u8 {
	return p01_protect([load, 1, 0, 0, 0, 0, 0, 0, 0], 0x21, 8, 7, counter, 'both') or { panic(err) }
}

fn verdict(mut c EventChecks, e &sysview.SysEvent, from string, payload []u8) string {
	v := c.check(e, from, payload) or { return 'none' }
	return v.name()
}

fn test_an_events_trailer_is_checked_from_message_to_message() {
	e := bench_telem()
	mut c := EventChecks{}
	a := '192.168.77.51:30490'
	assert verdict(mut c, e, a, telem_payload(1, 13)) == 'ok'
	assert verdict(mut c, e, a, telem_payload(2, 14)) == 'ok'
	assert verdict(mut c, e, a, telem_payload(2, 0)) == 'ok' // a counter of 0..14
	assert verdict(mut c, e, a, telem_payload(2, 0)) == 'repeated'
	assert verdict(mut c, e, a, telem_payload(2, 4)) == 'skipped'
	mut bad := telem_payload(3, 5)
	bad[0] ^= 1
	assert verdict(mut c, e, a, bad) == 'bad_crc'
}

fn test_each_source_has_its_own_counter() {
	e := bench_telem()
	mut c := EventChecks{}
	assert verdict(mut c, e, 'a:1', telem_payload(1, 3)) == 'ok'
	assert verdict(mut c, e, 'b:1', telem_payload(1, 9)) == 'ok'
	assert verdict(mut c, e, 'a:1', telem_payload(1, 4)) == 'ok'
	assert verdict(mut c, e, 'b:1', telem_payload(1, 10)) == 'ok'
	// more sources than are kept: the state is let go, never grown
	for i in 0 .. 2 * event_sources {
		assert verdict(mut c, e, 'x:${i}', telem_payload(1, 0)) == 'ok'
	}
	assert c.by.len <= event_sources
}

fn test_another_model_is_another_check() {
	mut c := EventChecks{}
	assert verdict(mut c, bench_telem(), 'a:1', telem_payload(1, 3)) == 'ok'
	moved := &sysview.SysEvent{
		...*bench_telem()
		e2e: sysview.EventE2e{
			data_id:     0x99
			counter_pos: 7
			crc_pos:     8
		}
	}
	assert verdict(mut c, moved, 'a:1', telem_payload(1, 4)) == 'bad_crc'
}

fn test_an_event_with_no_trailer_has_no_verdict() {
	mut c := EventChecks{}
	assert verdict(mut c, &sysview.SysEvent{ name: 'E', len: 1 }, 'a:1', [u8(1)]) == 'none'
}

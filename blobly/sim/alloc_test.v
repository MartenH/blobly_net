module sim

import blobly.candb
import blobly.transport

// alloc_test.v — what a simulation pass ALLOCATES per frame it sends, in bytes (the method of
// blobly/wiretap/bench_test.v): the injected tables stamped (apply_injected) and the due frames
// built and sent (transmit): the payload of each frame, and nothing per pass or per message.

const alloc_db = 'VERSION ""
BU_: A
BO_ 256 M0: 8 A
 SG_ S0 : 0|8@1+ (1,0) [0|255] "" A
BO_ 257 M1: 8 A
 SG_ S1 : 0|8@1+ (1,0) [0|255] "" A
BO_ 258 M2: 8 A
 SG_ S2 : 0|8@1+ (1,0) [0|255] "" A
BO_ 259 M3: 8 A
 SG_ S3 : 0|8@1+ (1,0) [0|255] "" A
BA_DEF_ BO_ "GenMsgCycleTime" INT 0 65535;
BA_ "GenMsgCycleTime" BO_ 256 1;
BA_ "GenMsgCycleTime" BO_ 257 1;
BA_ "GenMsgCycleTime" BO_ 258 1;
BA_ "GenMsgCycleTime" BO_ 259 1;
'

fn sent_by(e Engine) int {
	mut n := 0
	for ecu in e.ecus {
		for m in ecu.messages {
			n += m.send_n
		}
	}
	return n
}

fn test_a_simulation_pass_allocates_its_payload_per_frame() {
	$if !gcboehm ? {
		println('simulation pass cost: skipped, no Boehm allocation counter in this build')
		return
	}
	db := candb.parse_dbc(alloc_db) or { panic(err) }
	iface := 'inproc:SIMALLOC'
	mut bus := transport.open(iface) or { panic(err) }
	defer {
		bus.close()
	}
	mut e := Engine{
		ecus: [ecu_from_dbc(db, 'A')]
	}
	send, _ := sends_on(mut bus)
	for t in 0 .. 200 {
		apply_injected(iface, mut e)
		transmit(mut e, send, f64(t), iface, 0, 'ROW')
	}
	sent0 := sent_by(e)
	before := u64(gc_heap_usage().total_bytes)
	for t in 200 .. 2200 {
		apply_injected(iface, mut e)
		transmit(mut e, send, f64(t), iface, 0, 'ROW')
	}
	after := u64(gc_heap_usage().total_bytes)
	sent := sent_by(e) - sent0
	assert sent > 4000, 'four 1 ms messages sent ${sent} frames in 2000 ms'
	per := f64(after - before) / f64(sent)
	println('simulation pass cost: ${per:.0f} bytes allocated per frame')
	// the payload a frame carries (8 bytes, allocated with its array header), and nothing per pass
	assert per < 64, 'a simulation pass allocates ${per:.0f} bytes per frame it sends'
}

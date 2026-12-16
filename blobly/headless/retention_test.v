module headless

import os

fn quiet(_ string) {}

// start_and_stop starts `path`, waits for its loops, and stops it until the process is free.
fn start_and_stop(path string, o Options) ! {
	proj := load(path, o)!
	mut r := start(proj, path, o)!
	r.wait_ready(5000)
	r.stop()
	assert wait_released(3000)
}

// kept_a_run is how much the heap grows a start and stop of the project at `path`, over `runs`
// runs after `warm` that are not counted.
fn kept_a_run(path string, warm int, runs int) !i64 {
	o := Options{
		out: quiet
		err: quiet
	}
	// what the first runs grow to stay (tables, pools) is not what a run keeps
	for _ in 0 .. warm {
		start_and_stop(path, o)!
	}
	gc_collect()
	before := gc_memory_use()
	for _ in 0 .. runs {
		start_and_stop(path, o)!
	}
	gc_collect()
	return (i64(gc_memory_use()) - i64(before)) / runs
}

// A stopped run keeps nothing it loaded: sim-demo's databases, read for its rows, their simulated
// nodes and the ARXML rate check, are let go with the run.
fn test_a_stopped_run_keeps_the_databases_it_loaded_no_longer() {
	kept := kept_a_run(os.join_path(@VMODROOT, 'projects', 'sim-demo.blobnet'), 2, 4)!
	assert kept < 40_000, '${kept} bytes kept a run'
}

// Nor the DoIP entity it hosted: an entity whose server holds 16 DIDs of 8 KiB is let go with the
// run, the server with it.
fn test_a_stopped_run_keeps_the_entity_it_hosted_no_longer() {
	dir := os.join_path(os.vtmp_dir(), 'headless_retention_${os.getpid()}')
	os.mkdir_all(dir)!
	defer {
		os.rmdir_all(dir) or {}
	}
	path := os.join_path(dir, 'entity.blobnet')
	mut dids := []string{}
	// one text DID of 8 KiB per identifier from 0xF1A0
	for i in 0 .. 16 {
		dids << '            - { id: "0x${0xF1A0 + i:04X}", text: "${'A'.repeat(8192)}" }'
	}
	os.write_file(path, 'project:
  name: entity
  version: 8
channels:
  - name: DoIP1
    type: doip
    interface: doip:127.0.0.1:13400
    tester_address: "0x0E80"
    ecu_address: "0x1000"
    simulation:
      - name: SUT
        uds:
          dids:
${dids.join('\n')}
')!
	kept := kept_a_run(path, 1, 3)!
	assert kept < 64_000, '${kept} bytes kept a run'
}

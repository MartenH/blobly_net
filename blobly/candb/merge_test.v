module candb

import os

// The GUI and the headless runner used to merge differently: one kept exact duplicates, the
// other dropped a standard/extended pair sharing a raw id. Both are pinned here so the single
// implementation cannot drift back.
fn test_merge_files_keeps_both_frame_formats_and_drops_exact_duplicates() {
	dir := os.join_path(os.temp_dir(), 'candb_merge_test')
	os.mkdir_all(dir) or {}
	defer {
		os.rmdir_all(dir) or {}
	}
	a := os.join_path(dir, 'a.dbc')
	b := os.join_path(dir, 'b.dbc')
	// 0x100 standard in a.dbc; 0x100 EXTENDED (id | 0x80000000) plus a repeat of the standard
	// one in b.dbc
	os.write_file(a, 'BU_: N1\n\nBO_ 256 Std: 8 N1\n SG_ S1 : 0|8@1+ (1,0) [0|0] "" N1\n') or {
		panic(err)
	}
	os.write_file(b, 'BU_: N1\n\nBO_ 2147483904 Ext: 8 N1\n SG_ S2 : 0|8@1+ (1,0) [0|0] "" N1\n\nBO_ 256 Std: 8 N1\n SG_ S1 : 0|8@1+ (1,0) [0|0] "" N1\n') or {
		panic(err)
	}
	db := merge_files([a, b])
	mut at_100 := 0
	for m in db.messages {
		if m.id == 0x100 {
			at_100++
		}
	}
	assert at_100 == 2, 'standard and extended 0x100 must both survive, got ${at_100}'
	assert db.messages.len == 2, 'the exact duplicate must be dropped, got ${db.messages.len}'
	assert db.nodes == ['N1'], 'node lists must dedupe too, got ${db.nodes}'
}

// merge_dbs is the rule merge_files opens through, for a caller that holds loaded databases:
// the first definition of an id and format wins, and nodes are listed once.
fn test_merge_dbs_is_the_merge_of_loaded_databases() {
	a := Database{
		messages: [Message{
			id:   0x100
			name: 'First'
		}]
		nodes:    ['N1', 'N2']
	}
	b := Database{
		messages: [Message{
			id:   0x100
			name: 'Second'
		}, Message{
			id:   0x100
			ext:  true
			name: 'Ext'
		}]
		nodes:    ['N2', 'N3']
	}
	db := merge_dbs([a, b])
	assert db.messages.map(it.name) == ['First', 'Ext']
	assert db.nodes == ['N1', 'N2', 'N3']
	assert merge_dbs([]).messages.len == 0
}

// Shelf is a DatabaseSource over databases kept by reference name, noting what it is asked.
struct Shelf {
	dbs map[string]Loaded
mut:
	asked []string
}

fn (mut s Shelf) open(ref string) !Loaded {
	s.asked << ref
	return s.dbs[ref] or { return error('no such file') }
}

fn shelved(name string, id u32, node string, note string) Loaded {
	return Loaded{
		db:    Database{
			messages: [Message{
				id:   id
				name: name
			}]
			nodes:    [node]
		}
		notes: [note]
	}
}

fn shelf() Shelf {
	return Shelf{
		dbs: {
			'a': shelved('A', 0x100, 'N1', 'read a')
			'b': shelved('B', 0x100, 'N1', 'read b')
			'c': shelved('C', 0x200, 'N2', 'read c')
		}
	}
}

// A merge asks its source for every reference in order: each one's notes, why one did not open, the
// first definition of an id kept and each node once, and the databases as they were opened.
fn test_a_merge_opens_every_reference_through_its_source() {
	mut s := shelf()
	db, sources, notes := merge_through(['a', 'gone', 'b', 'c'], mut s)
	assert s.asked == ['a', 'gone', 'b', 'c']
	assert notes == ['read a', 'cannot load gone: no such file', 'read b', 'read c']
	assert db.messages.map(it.name) == ['A', 'C']
	assert db.nodes == ['N1', 'N2']
	assert sources.map(it.messages[0].name) == ['A', 'B', 'C']
}

// The same merge through an opener function answers the same.
fn test_a_merge_through_an_opener_answers_as_through_a_source() {
	mut s := shelf()
	held := s.dbs.clone()
	open := fn [held] (ref string) !Loaded {
		return held[ref] or { return error('no such file') }
	}
	refs := ['a', 'gone', 'b', 'c']
	db, sources, notes := merge_with_sources(refs, open)
	want_db, want_sources, want_notes := merge_through(refs, mut s)
	assert notes == want_notes
	assert db.messages.map(it.name) == want_db.messages.map(it.name)
	assert db.nodes == want_db.nodes
	assert sources.map(it.messages[0].name) == want_sources.map(it.messages[0].name)
}

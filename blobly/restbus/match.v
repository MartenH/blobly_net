// Which database a recorded bus is read through, where nobody says: the one defining the most
// of the identities the bus carries.
module restbus

import blobly.candb
import blobly.j1939

// BusIds is the identities one recorded bus carries, remote frames apart.
pub struct BusIds {
pub mut:
	bus string
	ids map[u64]bool // by wire_key
}

// Match is the database a recorded bus is read through.
pub struct Match {
pub:
	bus      string
	ids      int // the distinct identities recorded on it
	database int = -1 // its place among the sources given; -1 for none
	defined  int    // how many of the bus's identities that database defines
	why      string // why none was taken; '' where one was
	pinned   bool   // the caller named the database (Pin), whatever the identities say
}

// Definer says which wire identities one database defines, as a meter reads them: by exact id
// and kind, else for a database that declares J1939 by a declared message's parameter group.
struct Definer {
	exact map[u64]bool
	j1939 bool
	pgns  map[u32]bool
}

fn definer_of(db candb.Database) Definer {
	mut exact := map[u64]bool{}
	mut pgns := map[u32]bool{}
	for m in db.messages {
		exact[wire_key(m.id, m.ext)] = true
		if m.ext && m.j1939 {
			pgns[j1939.pgn(m.id)] = true
		}
	}
	return Definer{
		exact: exact
		j1939: db.j1939_declared()
		pgns:  pgns
	}
}

// count is how many of `ids` the database defines, and of how many: on a J1939 database the
// transport protocol's own identities are no message's and are left out of both.
fn (d Definer) count(ids map[u64]bool) (int, int) {
	mut defined := 0
	mut of := 0
	for k, _ in ids {
		if k in d.exact {
			defined++
			of++
			continue
		}
		if d.j1939 && k & 1 != 0 {
			if is_transport(u32(k >> 1)) {
				continue
			}
			if j1939.pgn(u32(k >> 1)) in d.pgns {
				defined++
			}
		}
		of++
	}
	return defined, of
}

// match_buses gives each recorded bus the database defining the most of its identities
// (Definer.count). None is taken where the best defines fewer than half of them, or where two
// databases define equally many: a guess between two would read a bus through the wrong one and
// report on messages it never carried.
pub fn match_buses(buses []BusIds, sources []Source) []Match {
	definers := sources.map(definer_of(it.db))
	mut out := []Match{cap: buses.len}
	for b in buses {
		mut best := -1
		mut best_n := 0
		mut best_of := 0
		mut tied := -1
		for i, d in definers {
			n, of := d.count(b.ids)
			if n > best_n {
				best = i
				best_n = n
				best_of = of
				tied = -1
			} else if n == best_n && n > 0 {
				tied = i
			}
		}
		why := if best < 0 {
			'no database defines an id it carries'
		} else if tied >= 0 {
			'${sources[best].name} and ${sources[tied].name} define equally many of its ids (${best_n})'
		} else if best_n * 2 < best_of {
			'the nearest database, ${sources[best].name}, defines ${best_n} of its ${best_of} ids'
		} else {
			''
		}
		out << Match{
			bus:      b.bus
			ids:      b.ids.len
			database: if why == '' { best } else { -1 }
			defined:  best_n
			why:      why
		}
	}
	return out
}

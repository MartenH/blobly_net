// Which database a recorded bus is read through, where nobody says: the one defining the most
// of the identities the bus carries.
module restbus

// BusIds is the identities one recorded bus carries.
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
}

// match_buses gives each recorded bus the database defining the most of its identities, by
// exact id and kind. None is taken where the best defines fewer than half of them, or where
// two databases define equally many: a guess between two would read a bus through the wrong
// one and report on messages it never carried.
pub fn match_buses(buses []BusIds, sources []Source) []Match {
	mut keys := []map[u64]bool{cap: sources.len}
	for src in sources {
		mut k := map[u64]bool{}
		for m in src.db.messages {
			k[wire_key(m.id, m.ext)] = true
		}
		keys << k
	}
	mut out := []Match{cap: buses.len}
	for b in buses {
		mut best := -1
		mut best_n := 0
		mut tied := -1
		for i, k in keys {
			mut n := 0
			for id, _ in b.ids {
				if id in k {
					n++
				}
			}
			if n > best_n {
				best = i
				best_n = n
				tied = -1
			} else if n == best_n && n > 0 {
				tied = i
			}
		}
		why := if best < 0 {
			'no database defines an id it carries'
		} else if tied >= 0 {
			'${sources[best].name} and ${sources[tied].name} define equally many of its ids (${best_n} of ${b.ids.len})'
		} else if best_n * 2 < b.ids.len {
			'the nearest database, ${sources[best].name}, defines ${best_n} of its ${b.ids.len} ids'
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

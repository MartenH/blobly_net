// The search for answers (docs/rest_bus_design.md, phase 4): which signals of the other nodes
// follow the ECU under test's in a recording, so an answer rule can be written for them. It
// proposes and changes nothing: a recording shows that one thing came after another, never that
// it came because of it. Best effort, and made for a short recording, where a request comes a few
// times only.
//
// A request is a change of a signal the ECU under test sends, or a frame of a message it sends on
// no cycle; an answer is the same of another node. A pair is found where
//   - the request came at least min_requests times and the answer follows it, inside a window, at
//     least times_share of them;
//   - the request's value decides the answer's, as often;
//   - the answer rarely moves with no request before it;
//   - moments drawn at random would not do as well (chance_limit).
// Many pairs are tried, so some pass by coincidence all the same: the search is run again with the
// requests moved in time, where nothing answers them, and what it finds there is the number the
// report puts beside its own.
module restbus

import blobly.candb
import math

// min_requests is the fewest times a request is seen to be judged.
const min_requests = 3

// times_share is the share of its times a rule of the search has to hold.
const times_share = 0.8

// chance_limit is the most likely a pair may be at random moments.
const chance_limit = 0.01

// follows_within_s is the longest a node takes to react; an answer in a message sent on a cycle
// shows up to that cycle later, of which cycle_within_s is the most allowed for.
const follows_within_s = 0.5
const cycle_within_s = 1.0

// cycle_gaps is the fewest gaps a message slower than cycle_within_s is called cyclic on here.
const cycle_gaps = 10

// moves_cap is the most changes of one signal kept, and values_cap the most values it may take: a
// signal past either is one that moves all the time, a measured value or a counter.
const moves_cap = 1000
const values_cap = 16

// busy_share is the share of the messages with a slow signal that has to change around a moment
// beyond what changes around any other, and busy_least the fewest, for it to be one where much of
// the bus changes at once (an ignition).
const busy_share = 0.15
const busy_least = 4

// slow_cover is the most of a recording a slow signal's changes may lie around.
const slow_cover = 0.2

// shifts is how many times the search is run again with the requests moved in time.
const shifts = 4

// Moves is when a signal changed and to what, or when a message came.
struct Moves {
mut:
	seen  bool
	last  u64
	kinds []u64 // the distinct values
	at    []f64
	to    []u64
	over  bool // moves all the time: not followed
}

fn (mut m Moves) take(t_s f64, raw u64) {
	if m.at.len >= moves_cap {
		m.give_up()
		return
	}
	m.at << t_s
	m.to << raw
}

fn (mut m Moves) give_up() {
	m.over = true
	m.at = []
	m.to = []
	m.kinds = []
}

// value takes the signal's raw value in one more frame.
fn (mut m Moves) value(t_s f64, raw u64) {
	if m.over || (m.seen && raw == m.last) {
		return
	}
	if raw !in m.kinds {
		if m.kinds.len >= values_cap {
			m.give_up()
			return
		}
		m.kinds << raw
	}
	first := !m.seen
	m.seen = true
	m.last = raw
	// what a signal first shows is no change
	if !first {
		m.take(t_s, raw)
	}
}

// came takes one more frame of the message.
fn (mut m Moves) came(t_s f64) {
	if !m.over {
		m.take(t_s, 0)
	}
}

// answerable is which of a message's signals the search follows: each that carries a number
// inside the payload, but the multiplexor and the counters and checksums of its protection, which
// move by themselves.
fn answerable(msg candb.Message) []bool {
	mut out := follows(msg)
	for i, s in msg.signals {
		if s.is_multiplexor || msg.e2e.any(it.counter == s.name || it.crc == s.name) {
			out[i] = false
		}
	}
	return out
}

// moved_in takes one more frame of the track's message, for the search.
fn (mut t Track) moved_in(data []u8, t_s f64) {
	if t.s.cycle_ms == 0 {
		t.came.came(t_s)
	}
	c := t.msg.carriage(data)
	for i in 0 .. t.moves.len {
		if t.asked[i] && c.carries(t.msg.signals[i]) {
			t.moves[i].value(t_s, t.msg.signals[i].raw_value(data))
		}
	}
}

// ValueAnswer is a value of the request and the value the answer mostly took after it.
pub struct ValueAnswer {
pub:
	request string
	answer  string
}

// Answer is a pair the search found.
pub struct Answer {
pub:
	request_id     u32
	request_ext    bool
	request        string // the ECU under test's message
	request_signal string // '' where the request is the message, sent on no cycle
	answer_id      u32
	answer_ext     bool
	answer         string // the other node's message
	answer_signal  string // '' where the answer is the message, sent on no cycle
	times          int    // the requests answered
	of             int    // the requests seen
	low_ms         f64    // the shortest and the longest an answer took
	high_ms        f64
	values         []ValueAnswer // where both are signals
	doubt          string        // why it may be no answer all the same, '' for none
}

// Answers is what the search found on one bus.
pub struct Answers {
pub:
	searched bool // the meter looked for them
	requests int  // the signals and messages of the ECU under test seen often enough to judge
	found    []Answer
	// how many the same search finds with the requests moved in time: how many of `found` to
	// expect by coincidence
	by_chance f64
}

// Series is one signal's changes, or one message's frames, as the search compares them.
struct Series {
	track  int
	sig    int // -1 for the message itself
	at     []f64
	to     []u64
	window f64 // as an answer: how long after a request it still counts
	cover  f64 // the share of the recording from which it comes within that window
	near   f64 // the same, within follows_within_s
}

// Pair is a request and an answer that passed, by their places in the search's lists.
struct Pair {
	req  int
	ans  int
	hits int
	n    int
	low  f64
	high f64
}

// Search is one bus's requests and answers and the time they lie in.
struct Search {
	start   f64
	end     f64
	answers []Series
}

// covered is the share of start..end from which one of the moments `at` comes within `w`.
fn covered(at []f64, w f64, start f64, end f64) f64 {
	mut sum := 0.0
	mut from := start
	for t in at {
		lo := math.max(t - w, from)
		if t > lo {
			sum += t - lo
			from = t
		}
	}
	return if end > start { sum / (end - start) } else { 1.0 }
}

// needed is how many of `n` times are times_share of them.
fn needed(n int) int {
	return int(math.ceil(times_share * f64(n) - 1e-9))
}

// at_random is how likely at least `hits` of `n` moments drawn at random are followed, each being
// so with probability `p`.
fn at_random(n int, hits int, p f64) f64 {
	if p <= 0 {
		return 0
	}
	if p >= 1 {
		return 1
	}
	mut sum := 0.0
	for k in hits .. n + 1 {
		ways := math.log_gamma(f64(n + 1)) - math.log_gamma(f64(k + 1)) - math.log_gamma(f64(n - k +
			1))
		sum += math.exp(ways + f64(k) * math.log(p) + f64(n - k) * math.log(1 - p))
	}
	return math.min(sum, 1)
}

// first_after is the place in `at` of the first moment after `t`, looked for from `from`.
fn first_after(at []f64, t f64, from int) int {
	mut i := from
	for i < at.len && at[i] <= t {
		i++
	}
	return i
}

// answered is, per request of `req`, the place in `ans` of its answer: the first after it, inside
// the window and before the next request; -1 for none, -2 where the recording ends before
// both.
fn (s Search) answered(req Series, ans Series) []int {
	mut out := []int{len: req.at.len, init: -1}
	mut i := 0
	for r, t in req.at {
		i = first_after(ans.at, t, i)
		next := if r + 1 < req.at.len { req.at[r + 1] } else { math.inf(1) }
		if i < ans.at.len && ans.at[i] <= t + ans.window && ans.at[i] <= next {
			out[r] = i
		} else if math.min(t + ans.window, next) > s.end {
			out[r] = -2
		}
	}
	return out
}

// pair is whether `ans` answers `req`.
fn (s Search) pair(req Series, ans Series) ?Pair {
	// the answer rarely moves with no request before it: the cheapest test, and the one most
	// pairs fail
	if with_one_before(ans.at, req.at, ans.window) < needed(ans.at.len) {
		return none
	}
	got := s.answered(req, ans)
	mut n := 0
	mut hits := 0
	for g in got {
		if g != -2 {
			n++
		}
		if g >= 0 {
			hits++
		}
	}
	if n < min_requests || hits < needed(n) {
		return none
	}
	if req.sig >= 0 && ans.sig >= 0 {
		mostly := mostly_after(req, ans, got)
		mut agree := 0
		for i, g in got {
			if g >= 0 && mostly[req.to[i]] == ans.to[g] {
				agree++
			}
		}
		if agree < needed(hits) {
			return none
		}
	}
	if at_random(n, hits, ans.cover) > chance_limit {
		return none
	}
	mut low := math.inf(1)
	mut high := 0.0
	for i, g in got {
		if g >= 0 {
			d := ans.at[g] - req.at[i]
			low = math.min(low, d)
			high = math.max(high, d)
		}
	}
	return Pair{
		hits: hits
		n:    n
		low:  low
		high: high
	}
}

// mostly_after is, per value of the request, the value the answer took most often after it, the
// first seen of several.
fn mostly_after(req Series, ans Series, got []int) map[u64]u64 {
	mut seen := map[u64]map[u64]int{}
	for i, g in got {
		if g >= 0 {
			seen[req.to[i]][ans.to[g]]++
		}
	}
	mut out := map[u64]u64{}
	for v, by in seen {
		mut best := 0
		for a, n in by {
			if n > best {
				best = n
				out[v] = a
			}
		}
	}
	return out
}

// pairs is every request and answer that pass. A message sent on no cycle is left out as the
// request where a signal of it is one of the same answer: the signal says more.
fn (s Search) pairs(requests []Series) []Pair {
	mut out := []Pair{}
	for a, ans in s.answers {
		mut by_signal := map[int]bool{}
		mut found := []Pair{}
		for r, req in requests {
			p := s.pair(req, ans) or { continue }
			if req.sig >= 0 {
				by_signal[req.track] = true
			}
			found << Pair{
				...p
				req: r
				ans: a
			}
		}
		for p in found {
			if requests[p.req].sig >= 0 || requests[p.req].track !in by_signal {
				out << p
			}
		}
	}
	return out
}

// moved is the request with its moments moved `by` seconds on, those past the end from the start.
fn (s Search) moved(req Series, by f64) Series {
	span := s.end - s.start
	mut split := req.at.len
	for i, t in req.at {
		if t + by > s.end {
			split = i
			break
		}
	}
	mut moments := []f64{cap: req.at.len}
	mut to := []u64{cap: req.at.len}
	for i in split .. req.at.len {
		moments << req.at[i] + by - span
		to << req.to[i]
	}
	for i in 0 .. split {
		moments << req.at[i] + by
		to << req.to[i]
	}
	return Series{
		...req
		at: moments
		to: to
	}
}

// on_a_cycle is whether a message the database gives no cycle came on one: a short one, or one
// kept up long enough that a few requests made at even intervals are not taken for it.
fn on_a_cycle(t Timing, span_s f64) bool {
	return t.periodic(span_s) && (t.period_ms <= cycle_within_s * 1000 || t.gaps >= cycle_gaps)
}

// series_of is the signals' changes and the messages' frames of the meter's tracks of `owner`.
fn (m &Meter) series_of(owner Owner) []Series {
	span := m.last_s - m.first_s
	mut out := []Series{}
	for i, t in m.tracks {
		if t.s.owner != owner || !t.watched {
			continue
		}
		timing := t.gaps.timing()
		if t.s.cycle_ms == 0 && t.came.at.len > 0 && !on_a_cycle(timing, span) {
			out << m.series(i, -1, t.came, follows_within_s)
		}
		cycle := if timing.steady() { timing.period_ms / 1000 } else { 0.0 }
		for j, moves in t.moves {
			if moves.at.len > 0 {
				out << m.series(i, j, moves, follows_within_s + math.min(cycle, cycle_within_s))
			}
		}
	}
	return out
}

fn (m &Meter) series(track int, sig int, moves Moves, window f64) Series {
	return Series{
		track:  track
		sig:    sig
		at:     moves.at
		to:     moves.to
		window: window
		cover:  covered(moves.at, window, m.first_s, m.last_s)
		near:   covered(moves.at, follows_within_s, m.first_s, m.last_s)
	}
}

// answers is the search over what the meter has seen.
fn (m &Meter) answers() Answers {
	if !m.watch {
		return Answers{}
	}
	requests := m.series_of(.ours).filter(it.at.len >= min_requests)
	others := m.series_of(.others)
	s := Search{
		start:   m.first_s
		end:     m.last_s
		answers: others
	}
	pairs := s.pairs(requests)
	mut chance := 0
	for k in 1 .. shifts + 1 {
		by := (s.end - s.start) * f64(k) / f64(shifts + 1)
		mut moved := []Series{cap: requests.len}
		for r in requests {
			moved << s.moved(r, by)
		}
		chance += s.pairs(moved).len
	}
	mut doubts := map[int]string{}
	mut found := []Answer{cap: pairs.len}
	busy := m.busy_moments(others)
	mut answers_of := map[int][]int{} // by request
	for p in pairs {
		answers_of[p.req] << p.ans
	}
	for p in pairs {
		if p.req !in doubts {
			doubts[p.req] = if busy.around(requests[p.req].at) { much_changes } else { '' }
		}
		mut doubt := doubts[p.req]
		if doubt == '' {
			if e := s.earlier(requests[p.req], answers_of[p.req]) {
				doubt = '${m.word(others[e])} changes before both'
			}
		}
		found << m.answer_of(p, requests[p.req], others[p.ans], s, doubt)
	}
	// the surest first; those of one pair of messages together
	found.sort_with_compare(fn (a &Answer, b &Answer) int {
		if (a.doubt == '') != (b.doubt == '') {
			return if a.doubt == '' { -1 } else { 1 }
		}
		x, y := a.key(), b.key()
		return if x != y { x.compare(y) } else { a.pair_text().compare(b.pair_text()) }
	})
	return Answers{
		searched:  true
		requests:  requests.len
		found:     found
		by_chance: f64(chance) / shifts
	}
}

const much_changes = 'much of the bus changes at the same moments'

// earlier is another node's series that comes before the request as an answer comes after one,
// and rarely without it: what may have caused both the request and its answers. None of `answers`,
// what follows the request itself: it comes before the next one where the requests come quickly.
fn (s Search) earlier(req Series, answers []int) ?int {
	for i, x in s.answers {
		if i in answers || !led(x.at, req.at, follows_within_s) {
			continue
		}
		hits := with_one_before(req.at, x.at, follows_within_s)
		if hits >= needed(req.at.len) && at_random(req.at.len, hits, x.near) <= chance_limit {
			return i
		}
	}
	return none
}

// with_one_before is how many of the moments `at` have one of `by` within `w` before them.
fn with_one_before(at []f64, by []f64, w f64) int {
	mut n := 0
	mut j := 0
	for t in at {
		for j < by.len && by[j] < t - w {
			j++
		}
		if j < by.len && by[j] < t {
			n++
		}
	}
	return n
}

// led is whether times_share of the moments `at` have one of `by` within `w` after them.
fn led(at []f64, by []f64, w f64) bool {
	mut n := 0
	mut j := 0
	for t in at {
		j = first_after(by, t, j)
		if j < by.len && by[j] <= t + w {
			n++
		}
	}
	return n >= needed(at.len)
}

// Busy is, per message with a slow signal, the moments one of them changed.
struct Busy {
	by    [][]f64
	usual f64 // how many of them change around a moment drawn at random
}

fn (m &Meter) busy_moments(others []Series) Busy {
	mut by := map[int][]f64{}
	for x in others {
		if x.sig >= 0 && x.near <= slow_cover {
			by[x.track] << x.at
		}
	}
	mut out := [][]f64{cap: by.len}
	mut usual := 0.0
	for _, at in by {
		moments := at.sorted()
		usual += covered(moments, 2 * follows_within_s, m.first_s, m.last_s)
		out << moments
	}
	return Busy{out, usual}
}

// around is whether much of the bus changes around most of the moments `at`.
fn (b Busy) around(at []f64) bool {
	limit := b.usual + math.max(math.max(f64(busy_least), busy_share * f64(b.by.len)),
		3 * math.sqrt(b.usual))
	mut count := []int{len: at.len}
	for moments in b.by {
		mut j := 0
		for i, t in at {
			for j < moments.len && moments[j] < t - follows_within_s {
				j++
			}
			if j < moments.len && moments[j] <= t + follows_within_s {
				count[i]++
			}
		}
	}
	return count.filter(f64(it) > limit).len * 2 > at.len
}

fn (m &Meter) signal_of(x Series) string {
	return if x.sig < 0 { '' } else { m.tracks[x.track].msg.signals[x.sig].name }
}

fn (m &Meter) word(x Series) string {
	name := m.tracks[x.track].s.name
	return if x.sig < 0 { name } else { '${name}.${m.signal_of(x)}' }
}

// value_word is a raw value as the report shows it: its name, else the number.
fn value_word(s candb.Signal, raw u64) string {
	return s.values[raw] or { candb.fmt_num(math.round_sig(s.phys_from_raw(raw), 6)) }
}

fn (m &Meter) answer_of(p Pair, req Series, ans Series, s Search, doubt string) Answer {
	mut values := []ValueAnswer{}
	if req.sig >= 0 && ans.sig >= 0 {
		rs := m.tracks[req.track].msg.signals[req.sig]
		as_ := m.tracks[ans.track].msg.signals[ans.sig]
		mostly := mostly_after(req, ans, s.answered(req, ans))
		mut raws := mostly.keys()
		raws.sort()
		for raw in raws {
			values << ValueAnswer{value_word(rs, raw), value_word(as_, mostly[raw])}
		}
	}
	a, b := m.tracks[req.track].s, m.tracks[ans.track].s
	return Answer{
		request_id:     a.id
		request_ext:    a.ext
		request:        a.name
		request_signal: m.signal_of(req)
		answer_id:      b.id
		answer_ext:     b.ext
		answer:         b.name
		answer_signal:  m.signal_of(ans)
		times:          p.hits
		of:             p.n
		low_ms:         p.low * 1000
		high_ms:        p.high * 1000
		values:         values
		doubt:          doubt
	}
}

fn (a Answer) key() string {
	return '${id_text(a.request_id, a.request_ext)} ${a.request} -> ${id_text(a.answer_id, a.answer_ext)} ${a.answer}'
}

fn (a Answer) pair_text() string {
	req := if a.request_signal == '' { 'sent' } else { a.request_signal }
	ans := if a.answer_signal == '' { 'sent' } else { a.answer_signal }
	return '${req} -> ${ans}'
}

// values_shown is the most values of a request one line gives.
const values_shown = 4

fn (a Answer) text() string {
	mut out := '${a.pair_text()}: ${a.times} of ${a.of} times, ${a.low_ms:.0f} to ${a.high_ms:.0f} ms'
	if a.values.len > 0 {
		mut said := []string{}
		for i, v in a.values {
			if i == values_shown {
				said << '${a.values.len - values_shown} more'
				break
			}
			said << '${v.request} gives ${v.answer}'
		}
		out += '; ${said.join(', ')}'
	}
	return if a.doubt == '' { out } else { '${out} (${a.doubt})' }
}

// signals_shown is the most signals a pair of messages lists without `detail`.
const signals_shown = 3

// lines is the search's block of the report. What is in doubt is counted, and listed with
// `detail`.
fn (a Answers) lines(pad string, detail bool) []string {
	if !a.searched {
		return []
	}
	if a.requests == 0 {
		return ['${pad}answers to the ECU under test: not looked for, no signal of it changes ${min_requests} times or more and rests in between']
	}
	if a.found.len == 0 {
		return ['${pad}answers to the ECU under test: none found']
	}
	sure := a.found.filter(it.doubt == '')
	doubtful := a.found.filter(it.doubt != '')
	mut out := ['${pad}answers to the ECU under test: ${plural(a.found.len, 'pair')} found, of which about ${a.by_chance:.0f} by coincidence']
	out << grouped(sure, '${pad}  ', detail)
	if doubtful.len > 0 {
		why := if detail { ':' } else { ' (--detail lists them)' }
		out << '${pad}  in doubt, something else may cause both: ${doubtful.len}${why}'
		if detail {
			out << grouped(doubtful, '${pad}    ', true)
		}
	}
	return out
}

// grouped is the pairs under a line per pair of messages, in the order they are given.
fn grouped(all []Answer, pad string, detail bool) []string {
	mut out := []string{}
	mut key := ''
	mut left := 0
	for i, a in all {
		k := a.key()
		if k != key {
			key = k
			left = all.filter(it.key() == k).len
			out << '${pad}${k}'
			if !detail && left > signals_shown {
				for j in i .. i + signals_shown {
					out << '${pad}  ${all[j].text()}'
				}
				out << '${pad}  and ${left - signals_shown} more (--detail lists them)'
				continue
			}
		}
		if detail || left <= signals_shown {
			out << '${pad}  ${a.text()}'
		}
	}
	return out
}

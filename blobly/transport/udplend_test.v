module transport

import time

// No socket here: a claim and the taps only. A send through a lend is someip's tester_test.

// nothing_within says a take waited `wait` and got nothing.
fn nothing_within(mut t UdpTap, wait time.Duration) bool {
	_ := t.take(wait) or { return true }
	return false
}

fn dgram(from string, b u8) Datagram {
	return Datagram{
		from: from
		data: [b]
	}
}

fn test_a_refused_claim_carries_the_holders_lend() {
	canon := claim_endpoint('', 39101, 'channel tel', .row, '')!
	if _ := claim_endpoint('127.0.0.1', 39101, 'the eth shell', .tool, '') {
		assert false, 'an overlapping claim was accepted'
	} else {
		assert err is ClaimHeld
		if err is ClaimHeld {
			assert err.lend == unsafe { nil }, 'a lend nobody made'
		}
	}
	l := new_udp_lend('channel tel', canon, unsafe { nil })
	lend_endpoint(canon, 39101, 'channel tel', l)
	if _ := claim_endpoint('127.0.0.1', 39101, 'the eth shell', .tool, '') {
		assert false, 'an overlapping claim was accepted'
	} else {
		if err is ClaimHeld {
			assert voidptr(err.lend) == voidptr(l)
			assert err.owner == 'channel tel'
		} else {
			assert false, err.msg()
		}
	}
	release_endpoint(canon, 39101, 'channel tel')
	c := claim_endpoint('', 39101, 'the eth shell', .tool, '')!
	release_endpoint(c, 39101, 'the eth shell')
}

fn test_a_tap_hears_its_sender_from_its_start_until_it_ends() {
	mut l := new_udp_lend('channel tel', '0.0.0.0', unsafe { nil })
	l.deliver(dgram('10.0.0.1:1', 0))
	mut a := l.tap('10.0.0.1:1')!
	mut all := l.tap('')!
	l.deliver(dgram('10.0.0.2:1', 1))
	l.deliver(dgram('10.0.0.1:1', 2))
	assert (a.take(0) or { panic('nothing for a') }).data == [u8(2)], 'only its sender, from its start'
	assert nothing_within(mut a, 0)
	assert (all.take(0) or { panic('') }).data == [u8(1)]
	assert (all.take(0) or { panic('') }).data == [u8(2)]
	l.untap(a)
	l.deliver(dgram('10.0.0.1:1', 3))
	assert nothing_within(mut a, 0), 'an ended tap hears nothing'
	assert (all.take(0) or { panic('') }).data == [u8(3)]
}

fn test_a_tap_holds_at_most_tap_max_and_drops_the_oldest() {
	mut l := new_udp_lend('channel tel', '0.0.0.0', unsafe { nil })
	mut t := l.tap('')!
	for i in 0 .. tap_max + 10 {
		l.deliver(dgram('h:1', u8(i)))
	}
	mut n := 0
	mut first := u8(0)
	for {
		d := t.take(0) or { break }
		if n == 0 {
			first = d.data[0]
		}
		n++
	}
	assert n == tap_max
	assert first == u8(10)
}

fn test_a_take_waits_for_a_delivery_and_ends_with_the_loan() {
	mut l := new_udp_lend('channel tel', '0.0.0.0', unsafe { nil })
	mut t := l.tap('')!
	sw := time.new_stopwatch()
	assert nothing_within(mut t, 30 * time.millisecond)
	assert sw.elapsed() >= 25 * time.millisecond, 'returned before its wait'
	h := spawn fn (mut l UdpLend) {
		time.sleep(20 * time.millisecond)
		l.deliver(dgram('h:1', 7))
	}(mut l)
	assert (t.take(2 * time.second) or { panic('the delivery was not heard') }).data == [u8(7)]
	h.wait()
	assert !t.closed()
	l.close()
	assert nothing_within(mut t, 2 * time.second) && t.closed()
	if _ := l.tap('') {
		assert false, 'a tap of an ended loan'
	}
	if _ := l.send(l.resolve('127.0.0.1:1')!, [u8(1)]) {
		assert false, 'a send through an ended loan'
	} else {
		assert err.msg().contains('channel tel stopped listening')
	}
}

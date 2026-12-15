"""J1939 from Python: Channel.j1939 against projects/j1939-script.blobnet, three rows on one
in-process wire. The tests play every node themselves: Peer (SA 0x21) and Other (SA 0x00) send,
J1939 (its database declares J1939) listens — but on the Conn wire the simulated Engine (SA 0x00)
answers an RTS/CTS connection aimed at it, and a Request for a group it sends."""
import os
import threading

import pytest

import blobly
from conftest import REPO

PROJECT = os.path.join(REPO, "projects", "j1939-script.blobnet")
TP_CM, TP_DT, CLAIM = 0xEC00, 0xEB00, 0xEE00

pytestmark = pytest.mark.usefixtures("engine")


def jid(priority, pgn, da, sa):
    """The 29-bit id of `pgn` from `sa` to `da` (a PDU2 group's low byte is its own)."""
    pdu1 = (pgn >> 8) & 0xFF < 0xF0
    return (priority << 26) | ((pgn & 0x3FF00 | (da if pdu1 else pgn & 0xFF)) << 8) | sa


def cm(ch, sa, da, data):
    ch.send(jid(7, TP_CM, da, sa), bytes(data), ext=True)


def packets(ch, sa, da, payload, skip=()):
    for seq, i in enumerate(range(0, len(payload), 7), start=1):
        if seq not in skip:
            part = payload[i:i + 7]
            ch.send(jid(7, TP_DT, da, sa), bytes([seq]) + part + b"\xff" * (7 - len(part)), ext=True)


def announce(ctrl, payload, pgn, da_byte=0xFF):
    n = len(payload)
    return [ctrl, n & 0xFF, n >> 8, (n + 6) // 7, da_byte, pgn & 0xFF, (pgn >> 8) & 0xFF, pgn >> 16]


def name(identity, function, manufacturer=100):
    raw = identity | manufacturer << 21 | function << 40 | 1 << 63
    return raw, raw.to_bytes(8, "little")


@pytest.fixture(scope="module")
def net():
    with blobly.Project(PROJECT) as p:
        p.wait_ready()  # start() returns before the simulated nodes listen
        yield p


@pytest.fixture
def rows(net):
    """The three channels, each with a fresh handle (so nothing an earlier test left is read)."""
    chs = net.channels
    for c in chs:
        c.close()
        c.look()  # opened now: a shared wire hands a handle only what is sent after it opens
    return chs.J1939, chs.Peer, chs.Other


BODY = bytes([7]) + (123456).to_bytes(4, "little") + bytes([65, 1]) + bytes(range(12)) + b"\x2a"


def test_a_bam_is_one_message_decoded_by_pgn(rows):
    j, peer, _ = rows
    cm(peer, 0x21, 0xFF, announce(32, BODY, 0xFF10))
    packets(peer, 0x21, 0xFF, BODY)
    m = j.j1939().expect_pgn(0xFF10, 1000)
    assert (m.pgn, m.sa, m.da, m.bam, m.priority, m.packets) == (0xFF10, 0x21, 0xFF, True, 7, 3)
    assert m.data == BODY
    assert m.message is not None and m.message.name == "BodyStatus"
    assert m.signals["Counter"] == 7
    assert m.signals["Odometer"] == pytest.approx(12345.6)
    assert m.signals["CabTemp"] == 25
    assert m.signals["Tail"] == 0x2A, "a signal past the eighth byte"
    assert m.t_start_ms <= m.t_ms <= blobly.now_ms()
    assert j.j1939().faults() == []


def test_message_send_sends_a_j1939_message_past_eight_bytes_as_a_bam(rows):
    j, peer, _ = rows
    body = j.messages.BodyStatus
    assert body.j1939 and body.dlc == 20
    sent = body.send(Counter=7, Odometer=12345.6, CabTemp=25, DoorState=1, Tail=0x2A)
    assert len(sent.data) == 20 and sent.data[19] == 0x2A
    m = peer.j1939().expect_pgn(0xFF10, 1000)
    assert (m.pgn, m.sa, m.da, m.bam, m.priority, m.packets) == (0xFF10, 0x21, 0xFF, True, 7, 3)
    assert m.data == sent.data
    assert peer.j1939().faults() == []
    # stated classic it is the same BAM; encode() gives the whole message
    assert len(body.encode(Tail=1).data) == 20
    body.send(format="classic", Tail=1)
    assert peer.j1939().expect_pgn(0xFF10, 1000).data[19] == 1


def test_an_rts_cts_connection_played_from_both_sides(rows):
    j, peer, other = rows
    payload = bytes([3]) + (1000).to_bytes(2, "little") + bytes(12) + b"\x99"
    cm(peer, 0x21, 0x00, announce(16, payload, 0xEF00, 0xFF))
    cm(other, 0x00, 0x21, [17, 3, 1, 0xFF, 0xFF, 0x00, 0xEF, 0x00])  # CTS: 3 packets from 1
    packets(peer, 0x21, 0x00, payload)
    cm(other, 0x00, 0x21, [19, len(payload), 0, 3, 0xFF, 0x00, 0xEF, 0x00])  # end of message ack
    m = j.j1939().expect_pgn(0xEF00, 1000, sa=0x21)
    assert (m.bam, m.da, m.data) == (False, 0x00, payload)
    assert m.message.name == "PropA_Cfg"
    assert m.signals == {"Mode": 3, "Setpoint": 500, "Last": 0x99}


def test_message_send_to_one_node_is_a_connection_the_simulated_node_answers(net, rows):
    conn, peer = net.channels.Conn, net.channels.ConnPeer
    cfg = conn.messages.PropA_Cfg
    sent = cfg.send(Mode=2, Setpoint=100.0, Last=0x77, timeout_ms=3000)
    assert len(sent.data) == 16
    m = peer.j1939().expect_pgn(0xEF00, 1000, sa=0x21)
    assert (m.bam, m.da, m.data) == (False, 0x00, sent.data)
    assert peer.j1939().faults() == []


def test_the_simulated_node_answers_a_request_for_a_group_it_sends(net, rows):
    peer = net.channels.ConnPeer
    eec1 = net.channels.Conn.messages.EEC1  # no cycle: the simulated Engine sends it when asked
    assert peer.recv(100) is None
    peer.send(jid(6, 0xEA00, 0x00, 0xF9), bytes([0x04, 0xF0, 0x00]), ext=True)
    assert len(peer.expect(eec1.id, 500, ext=True).data) == 8
    assert peer.recv(100) is None  # once


def test_a_connection_nobody_answers_raises_timeout(rows):
    j, _, _ = rows
    with pytest.raises(blobly.Timeout, match="no CTS from 0x00"):
        j.messages.PropA_Cfg.send(Mode=1, timeout_ms=100)
    with pytest.raises(ValueError):
        j.messages.PropA_Cfg.send(timeout_ms=0)


def test_a_listener_answers_a_connection_aimed_at_its_address(rows):
    j, _, other = rows
    lis = other.j1939(address=0x00)
    assert lis.answering == 0x00
    got = []
    reader = threading.Thread(target=lambda: got.append(lis.expect_pgn(0xEF00, 3000, sa=0x21)))
    reader.start()
    try:
        sent = j.messages.PropA_Cfg.send(Mode=4, Setpoint=12.5, timeout_ms=3000)
    finally:
        reader.join()
        lis.answer(None)
    assert got and (got[0].bam, got[0].da, got[0].data) == (False, 0x00, sent.data)
    assert lis.answering is None
    with pytest.raises(ValueError):
        lis.answer(0xFE)


def test_a_sequence_gap_is_a_fault_and_no_message(rows):
    j, peer, _ = rows
    listener = j.j1939()
    cm(peer, 0x21, 0xFF, announce(32, BODY, 0xFF10))
    packets(peer, 0x21, 0xFF, BODY, skip=(2,))
    with pytest.raises(blobly.Timeout, match="sequence"):
        listener.expect_pgn(0xFF10, 300)
    faults = listener.faults()
    assert [f.kind for f in faults][:1] == ["sequence"]
    assert (faults[0].sa, faults[0].pgn) == (0x21, 0xFF10)
    assert "PGN 0xFF10" in str(faults[0])
    assert listener.faults() == [], "taken once"


def test_a_stalled_bam_times_out_once_nothing_is_queued(rows):
    j, peer, _ = rows
    cm(peer, 0x21, 0xFF, announce(32, BODY, 0xFF10))
    packets(peer, 0x21, 0xFF, BODY[:7])
    listener = j.j1939()
    assert listener.messages(900) == []
    assert [f.kind for f in listener.faults()] == ["timeout"]


def test_claims_and_a_contested_claim(rows):
    j, peer, other = rows
    high, high_bytes = name(500, 26)  # a body controller
    low, low_bytes = name(1, 0)  # an engine: the lower NAME
    peer.send(jid(6, CLAIM, 0xFF, 0x80), high_bytes, ext=True)
    other.send(jid(6, CLAIM, 0xFF, 0x00), low_bytes, ext=True)
    got = j.j1939().addresses(200)
    assert [(a.sa, a.name.raw) for a in got] == [(0x00, low), (0x80, high)]
    body = got[1].name
    assert (body.function, body.function_name, body.identity, body.manufacturer) == (26, "Body Controller", 500, 100)
    assert body.arbitrary_address_capable
    # the engine claims 0x80 too and wins it; the body controller, holding nothing, gives up
    other.send(jid(6, CLAIM, 0xFF, 0x80), low_bytes, ext=True)
    got = j.j1939().addresses(200)
    assert [(a.sa, a.name.raw) for a in got] == [(0x80, low)], "the lower NAME keeps it, and has left 0x00"
    peer.send(jid(6, CLAIM, 0xFF, 0xFE), high_bytes, ext=True)  # Cannot Claim
    assert [a.sa for a in j.j1939().addresses(200)] == [0x80]


def test_a_row_reads_j1939_where_its_wire_says_so(rows):
    _, peer, other = rows  # Other has no database and no tick; J1939, on its wire, declares it
    cm(peer, 0x21, 0xFF, announce(32, BODY, 0xFF10))
    packets(peer, 0x21, 0xFF, BODY)
    assert all(other.recv(200) is not None for _ in range(4))
    m, = other.j1939().messages(0)
    assert m.data == BODY and m.message is None, "Other has no database to decode it by"


def test_a_wire_that_does_not_say_j1939_reads_it_only_once_asked(net):
    plain, peer = net.channels.Plain, net.channels.PlainPeer
    for c in (plain, peer):
        c.close()
        c.look()
    cm(peer, 0x21, 0xFF, announce(32, BODY, 0xFF10))
    packets(peer, 0x21, 0xFF, BODY)
    assert all(plain.recv(200) is not None for _ in range(4))  # read before anything asked
    listener = plain.j1939()
    assert listener.messages(0) == []
    cm(peer, 0x21, 0xFF, announce(32, BODY, 0xFF10))
    packets(peer, 0x21, 0xFF, BODY)
    assert listener.expect_pgn(0xFF10, 1000).data == BODY
    other = net.channels.PlainPeer  # a handle already open listens from the ask on
    late = other.j1939()
    cm(plain, 0x22, 0xFF, announce(32, BODY, 0xFF10))
    packets(plain, 0x22, 0xFF, BODY)
    assert all(other.recv(200) is not None for _ in range(4))
    assert [m.sa for m in late.messages(0)] == [0x22]
    plain.close()  # a new handle listens too, now that it was asked
    plain.look()
    cm(peer, 0x21, 0xFF, announce(32, BODY, 0xFF10))
    packets(peer, 0x21, 0xFF, BODY)
    assert all(plain.recv(200) is not None for _ in range(4))
    assert len(listener.messages(0)) == 1


def test_a_disabled_alias_tick_makes_its_wire_j1939(net):
    alias, peer = net.channels.Alias, net.channels.AliasPeer  # AliasOff: disabled, ticked j1939
    assert "AliasOff" not in net.channels.keys(), "a disabled row is not the script's"
    for c in (alias, peer):
        c.close()
        c.look()
    cm(peer, 0x21, 0xFF, announce(32, BODY, 0xFF10))
    packets(peer, 0x21, 0xFF, BODY)
    assert all(alias.recv(200) is not None for _ in range(4))  # read before anything asked
    assert [m.data for m in alias.j1939().messages(0)] == [BODY]


def test_expect_pgn_leaves_what_follows_its_match_queued(rows):
    j, peer, _ = rows
    for counter in (1, 2, 3):
        cm(peer, 0x21, 0xFF, announce(32, BODY, 0xFF10))
        packets(peer, 0x21, 0xFF, bytes([counter]) + BODY[1:])
    for _ in range(12):
        assert j.recv(200) is not None
    listener = j.j1939()
    assert listener.expect_pgn(0xFF10, 0).signals["Counter"] == 1
    assert [m.signals["Counter"] for m in listener.messages(0)] == [2, 3]


def test_frames_read_by_recv_feed_the_listener(rows):
    j, peer, _ = rows
    cm(peer, 0x21, 0xFF, announce(32, BODY, 0xFF10))
    packets(peer, 0x21, 0xFF, BODY)
    seen = [j.recv(200) for _ in range(4)]
    assert all(f is not None for f in seen), "the frames are still the channel's"
    assert [m.pgn for m in j.j1939().messages(0)] == [0xFF10]


def test_expect_pgn_refuses_what_is_no_pgn(rows):
    j = rows[0]
    with pytest.raises(ValueError):
        j.j1939().expect_pgn(0x40000, 10)
    with pytest.raises(TypeError):
        j.j1939().expect_pgn("0xFF10", 10)
    with pytest.raises(ValueError, match="PDU1"):
        j.j1939().expect_pgn(0xEF21, 10)  # the destination is not part of a PDU1 PGN
    with pytest.raises(ValueError):
        j.j1939().expect_pgn(0xFF10, 10, sa=0xFE)
    with pytest.raises(blobly.Timeout, match="no multi-packet message came"):
        j.j1939().expect_pgn(0xFF10, 50)

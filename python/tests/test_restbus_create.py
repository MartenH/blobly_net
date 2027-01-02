"""A rest bus created from its databases, from Python: blobly.restbus.create writes the project,
and the project it wrote simulates every node but the ECU under test."""
import os
import shutil
import textwrap

import pytest

import blobly
from blobly import _lib
from conftest import REPO, run_python

pytestmark = pytest.mark.usefixtures("engine")


@pytest.fixture
def dbs(tmp_path):
    """The two fixture databases copied beside where the project will be."""
    d = tmp_path / "dbs"
    d.mkdir()
    for f in ("e2e_places.dbc", "nm_attrs.dbc"):
        shutil.copy(os.path.join(REPO, "dbc", f), d / f)
    return d


def test_the_created_project_simulates_every_node_but_the_ecu_under_test(tmp_path, dbs):
    path = tmp_path / "bench.blobnet"
    notes = blobly.restbus.create(
        path, under_test="Body",
        buses={"chassis": dbs / "e2e_places.dbc", "cabin": [dbs / "nm_attrs.dbc"]},
        interfaces={"cabin": "inproc:CREATED_CABIN"}, name="Bench")
    assert "chassis on inproc:chassis (500000): simulates Brake; Body sends nothing here" in notes
    assert "cabin on inproc:CREATED_CABIN (500000): simulates Door, Seat; Body left out" in notes
    text = path.read_text()
    assert "under_test: [Body]" in text and "dbs/nm_attrs.dbc" in text
    with blobly.Project(path) as net:
        assert net.notes == []
        net.wait_ready(5000)
        chassis, cabin = net.channels.chassis, net.channels.cabin
        chassis.expect(chassis.messages.Chassis, 1000, e2e=True)
        cabin.expect(cabin.messages.DoorState, 1000)
        cabin.expect(cabin.messages.SeatState, 1000)
        with pytest.raises(blobly.Timeout):
            cabin.expect(cabin.messages.NM_Body, 500)


def test_a_list_of_databases_is_a_bus_each_named_after_its_file(tmp_path, dbs):
    path = tmp_path / "bench.blobnet"
    blobly.restbus.create(path, ["Body"], [dbs / "e2e_places.dbc", dbs / "nm_attrs.dbc"])
    with blobly.Project(path) as net:
        assert [c.name for c in net.channels] == ["e2e_places", "nm_attrs"]


def test_what_cannot_be_a_rest_bus_is_refused_and_nothing_written(tmp_path, dbs):
    path = tmp_path / "bench.blobnet"
    with pytest.raises(blobly.Refused, match="Bdoy: no database names such a node.*Brake, Body, Door, Seat"):
        blobly.restbus.create(path, "Bdoy", [dbs / "e2e_places.dbc", dbs / "nm_attrs.dbc"])
    with pytest.raises(blobly.Refused, match="nowhere.dbc"):
        blobly.restbus.create(path, "Body", [tmp_path / "nowhere.dbc"])
    assert not path.exists()
    with pytest.raises(ValueError, match="no bus 'cabin'"):
        blobly.restbus.create(path, "Body", {"chassis": dbs / "e2e_places.dbc"},
                              interfaces={"cabin": "can0"})
    with pytest.raises(ValueError, match="give `buses` as"):
        blobly.restbus.create(path, "Body", [dbs / "e2e_places.dbc"], interfaces={"x": "can0"})
    with pytest.raises(ValueError, match="no NUL"):
        blobly.restbus.create(str(path) + "\0.txt", "Body", [dbs / "nm_attrs.dbc"])
    assert not path.exists()
    blobly.restbus.create(path, "Body", dbs / "nm_attrs.dbc")
    with pytest.raises(blobly.Refused, match="exists"):
        blobly.restbus.create(path, "Body", [dbs / "nm_attrs.dbc"])
    blobly.restbus.create(path, "Body", [dbs / "nm_attrs.dbc"], overwrite=True)


def test_a_recording_teaches_each_bus_what_its_database_does_not_state(tmp_path):
    db = tmp_path / "cabin.dbc"
    shutil.copy(os.path.join(REPO, "dbc", "restbus_learned.dbc"), db)
    drive = os.path.join(REPO, "projects", "restbus-learned", "drive.log")
    path = tmp_path / "bench.blobnet"
    notes = blobly.restbus.create(path, "Body", {"cabin": db}, recording=drive,
                                  recorded={"cabin": "can1"})
    assert ("cabin: learned from recorded bus can1 (3.9 s, 205 frames): 1 cycle its databases "
            "do not state, 6 signal values, 1 protected window its sender does not populate, "
            "1 message that came on no cycle (5 frames in bench/cabin.log), "
            "in bench/cabin.yaml") in notes
    learned = (tmp_path / "bench" / "cabin.yaml").read_text()
    assert "cycle_ms: 50" in learned and "Quality: 87.5" in learned
    # DoorEvent came on no cycle: the file marks it, and its recorded frames are the track
    assert 'file: "cabin.log"' in learned and "track: true" in learned
    track = (tmp_path / "bench" / "cabin.log").read_text().splitlines()
    assert len(track) == 5 and track[0] == "(0.401800) can1 204#0100"
    assert "learned: bench/cabin.yaml" in path.read_text()
    with blobly.Project(path) as net:
        assert net.notes == []
        net.wait_ready(5000)
        cabin = net.channels.cabin
        # the database gives LaneHeader no cycle: it is sent because the recording showed one
        frame = cabin.expect(cabin.messages.LaneHeader, 1000)
        assert cabin.decode(frame) == {"LaneCount": 2, "Quality": 87.5}
        assert cabin.decode(cabin.expect(cabin.messages.DoorState, 1000))["Angle"] == 35
        # and DoorEvent goes out when the recording sent it, as one of the frames it held
        event = cabin.expect(cabin.messages.DoorEvent, 2500)
        assert event.data.hex() in ("0100", "0000", "0101", "0001")


def test_a_recording_that_cannot_teach_is_refused_and_nothing_written(tmp_path):
    db = tmp_path / "cabin.dbc"
    shutil.copy(os.path.join(REPO, "dbc", "restbus_learned.dbc"), db)
    drive = os.path.join(REPO, "projects", "restbus-learned", "drive.log")
    path = tmp_path / "bench.blobnet"
    with pytest.raises(blobly.Refused, match="nowhere.mf4"):
        blobly.restbus.create(path, "Body", {"cabin": db}, recording=tmp_path / "nowhere.mf4")
    with pytest.raises(blobly.Refused, match="no bus rear .buses: cabin."):
        blobly.restbus.create(path, "Body", {"cabin": db}, recording=drive,
                              recorded={"rear": "can1"})
    with pytest.raises(blobly.Refused, match="can9"):
        blobly.restbus.create(path, "Body", {"cabin": db}, recording=drive,
                              recorded={"cabin": "can9"})
    with pytest.raises(blobly.Refused, match="cabin: recorded bus can1 is named and no recording"):
        blobly.restbus.create(path, "Body", {"cabin": db}, recorded={"cabin": "can1"})
    assert not path.exists() and not (tmp_path / "bench").exists()
    # a learned file in the way is not overwritten unasked
    (tmp_path / "bench").mkdir()
    (tmp_path / "bench" / "cabin.yaml").write_text("mine\n")
    with pytest.raises(blobly.Refused, match="cabin.yaml exists"):
        blobly.restbus.create(path, "Body", {"cabin": db}, recording=drive)
    assert not path.exists() and (tmp_path / "bench" / "cabin.yaml").read_text() == "mine\n"
    blobly.restbus.create(path, "Body", {"cabin": db}, recording=drive, overwrite=True)
    assert "cycle_ms: 50" in (tmp_path / "bench" / "cabin.yaml").read_text()


# a create over a recording long enough to be interrupted, Ctrl-C raised 20 ms into its native
# call — whose answer is noted, since the interrupt is raised only once it has returned — then
# one over the example's recording, which the cancel must not reach
INTERRUPTED = textwrap.dedent("""
    import os, shutil, signal, sys, threading
    sys.path.insert(0, sys.argv[1])
    import blobly
    from blobly import _lib
    repo, out = sys.argv[2], sys.argv[3]
    lib, answers = _lib.lib(), []
    native = lib.bb_restbus_create

    def ctrl_c():
        if sys.platform == "win32":
            signal.raise_signal(signal.SIGINT)  # the console's Ctrl-C handler runs on a thread too
        else:
            os.kill(os.getpid(), signal.SIGINT)

    def noted(*args):
        if not answers:
            threading.Timer(0.02, ctrl_c).start()
        answers.append(native(*args))
        return answers[-1]

    lib.bb_restbus_create = noted
    db = os.path.join(out, "cabin.dbc")
    shutil.copy(os.path.join(repo, "dbc", "restbus_learned.dbc"), db)
    with open(os.path.join(out, "long.log"), "w") as f:
        f.write("".join("(%d.%06d) can1 200#02AF\\n" % divmod(i * 10000, 1000000)
                        for i in range(600000)))
    path = os.path.join(out, "bench.blobnet")
    try:
        blobly.restbus.create(path, "Body", {"cabin": db}, recording=os.path.join(out, "long.log"))
        print("created")
    except KeyboardInterrupt:
        print("interrupted", answers, os.path.exists(path), os.path.exists(os.path.join(out, "bench")))
    drive = os.path.join(repo, "projects", "restbus-learned", "drive.log")
    blobly.restbus.create(path, "Body", {"cabin": db}, recording=drive, recorded={"cabin": "can1"})
    print("again", answers[1:], os.path.exists(path), os.path.exists(os.path.join(out, "bench", "cabin.yaml")))
""")


def test_ctrl_c_ends_a_create_reading_a_recording_with_nothing_written(tmp_path):
    pkg = os.path.dirname(os.path.dirname(os.path.abspath(blobly.__file__)))
    out = run_python("-c", INTERRUPTED, pkg, REPO, str(tmp_path), timeout=60)
    cancelled = _lib.BB_ERR_CANCELLED
    assert out.stdout.splitlines() == [f"interrupted [{cancelled}] False False", "again [0] True True"], \
        out.stdout + out.stderr


def _diagnostics(rows):
    """A candump log of the diagnostic frames `rows`, each (id, hex), a tenth of a second apart."""
    return "".join(f"({1 + i * 0.1:.6f}) can1 {id:03X}#{data}\n" for i, (id, data) in enumerate(rows))


def test_the_nodes_answer_the_diagnostic_requests_of_the_ecu_under_test(tmp_path):
    """The script plays Gateway, which reads its neighbours by UDS: each answers as recorded."""
    db = tmp_path / "cabin.dbc"
    shutil.copy(os.path.join(REPO, "dbc", "diag_demo.dbc"), db)
    log = tmp_path / "drive.log"
    log.write_text(_diagnostics([
        (0x730, "0322F190CCCCCCCC"),  # Door's VIN: a First Frame and two Consecutive Frames
        (0x738, "101462F190595631"), (0x730, "300000CCCCCCCCCC"),
        (0x738, "2141423132433344"), (0x738, "2234353637383930"),
        (0x731, "03220110CCCCCCCC"), (0x739, "0562011007D0CCCC"),
        (0x731, "03220999CCCCCCCC"), (0x739, "037F2231CCCCCCCC")]))
    path = tmp_path / "bench.blobnet"
    notes = blobly.restbus.create(path, "Gateway", {"cabin": db}, recording=log)
    assert any(n.startswith("cabin: Door answers the diagnostic requests Gateway sends it "
                            "(Gateway_Door_Req 0x730, answered on Door_Gateway_Resp 0x738): 1 DID")
               for n in notes), notes
    assert not any("otherwise" in n for n in notes), notes
    with blobly.Project(path) as net:
        assert net.notes == []
        net.wait_ready(5000)
        cabin = net.channels.cabin
        cabin.expect(cabin.messages.Door_State, 1000)  # it still sends its own messages
        with cabin.uds(0x730, 0x738) as door, cabin.uds(0x731, 0x739) as seat:
            assert door.read_did(0xF190) == b"YV1AB12C3D4567890"
            assert seat.read_did(0x0110) == bytes([0x07, 0xD0])
            with pytest.raises(blobly.NegativeResponse) as refused:
                seat.read_did(0x0999)
            assert refused.value.nrc == 0x31


def test_diagnostics_are_left_out_when_asked(tmp_path):
    db = tmp_path / "cabin.dbc"
    shutil.copy(os.path.join(REPO, "dbc", "diag_demo.dbc"), db)
    path = tmp_path / "bench.blobnet"
    notes = blobly.restbus.create(path, "Gateway", {"cabin": db}, diagnostics=False)
    assert [n for n in notes if "diagnos" in n] == [
        "cabin: diagnostics left out: the requests the ECU under test sends Door, Seat get no answer"]
    assert " uds:" not in path.read_text()
    with blobly.Project(path) as net:
        net.wait_ready(5000)
        cabin = net.channels.cabin
        cabin.expect(cabin.messages.Door_State, 1000)
        with cabin.uds(0x730, 0x738, timeout_ms=200) as door, pytest.raises(blobly.Timeout):
            door.read_did(0xF190)

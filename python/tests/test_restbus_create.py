"""A rest bus created from its databases, from Python: blobly.restbus.create writes the project,
and the project it wrote simulates every node but the ECU under test."""
import os
import shutil

import pytest

import blobly
from conftest import REPO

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

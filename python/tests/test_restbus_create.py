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

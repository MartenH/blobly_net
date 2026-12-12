"""Simulated nodes announcing NM as their DBC's NM attributes state it, from Python:
projects/nm-demo/nm-dbc simulates Door and Seat of dbc/nm_attrs.dbc, which announce their node
identifier in their one-byte NM message on the file's 200 ms cycle, with nothing about NM in
the project."""
import os

import pytest

import blobly
from conftest import REPO

PROJECT = os.path.join(REPO, "projects", "nm-demo", "nm-dbc.blobnet")

pytestmark = pytest.mark.usefixtures("engine")


def test_the_simulated_nodes_announce_as_the_dbc_states():
    with blobly.Project(PROJECT) as net:
        nm = net.channels.cabin.nm()
        r = nm.expect_state("awake", 2000, kept_awake_by=["Door", "Seat"])
        assert (r.source, r.timeout_ms, r.timeout_default) == ("DBC", 5000, False)
        assert r.missing == ["Body"]
        seat = r.node("Seat")
        assert (seat.nid, seat.can_id, seat.ext, seat.bits) == (17, 0x18FF0011, True, None)
        assert nm.reading(1100).node("Door").cadence_ms == pytest.approx(200, abs=40)

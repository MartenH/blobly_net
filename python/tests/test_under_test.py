"""A rest bus from one line, from Python: projects/restbus-under-test names the ECU under test
(`under_test: [Body]`) and every other node each bus's database gives a message to send is
simulated there, with no `simulate:` on any bus."""
import os

import pytest

import blobly
from conftest import REPO

PROJECT = os.path.join(REPO, "projects", "restbus-under-test.blobnet")

pytestmark = pytest.mark.usefixtures("engine")


def test_each_bus_simulates_every_sender_but_the_ecu_under_test():
    with blobly.Project(PROJECT) as net:
        net.wait_ready(5000)
        chassis, cabin = net.channels.chassis, net.channels.cabin
        # Brake's messages, protected as the database declares
        chassis.expect(chassis.messages.Chassis, 1000, e2e=True)
        chassis.expect(chassis.messages.Turning, 1000)
        # Door's and Seat's, with their NM announcements; nothing of Body's
        cabin.expect(cabin.messages.DoorState, 1000)
        cabin.expect(cabin.messages.SeatState, 1000)
        r = cabin.nm().expect_state("awake", 2000, kept_awake_by=["Door", "Seat"])
        assert r.missing == ["Body"]
        with pytest.raises(blobly.Timeout):
            cabin.expect(cabin.messages.NM_Body, 500)


def test_a_derived_node_is_a_simulated_node():
    with blobly.Project(PROJECT) as net:
        net.wait_ready(5000)
        cabin = net.channels.cabin
        cabin.expect(cabin.messages.DoorState, 1000)
        net.fault(cabin, "Door", "DoorState", "drop")
        net.wait(200)  # what was sent before the fault is read away
        with pytest.raises(blobly.Timeout):
            cabin.expect(cabin.messages.DoorState, 400)
        net.clear_faults()
        cabin.expect(cabin.messages.DoorState, 1000)

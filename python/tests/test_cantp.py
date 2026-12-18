"""Messages a database carries by CAN TP, from Python: projects/cantp-demo names the ECU under
test (`under_test: [Ecu]`), and the simulated nodes send their long messages as a First Frame and
the Consecutive Frames a Flow Control clears, and answer the ECU's own with Flow Control. The
test plays the ECU through raw ISO-TP channels."""
import os

import pytest

import blobly
from conftest import REPO

PROJECT = os.path.join(REPO, "projects", "cantp-demo.blobnet")

pytestmark = pytest.mark.usefixtures("engine")


def test_a_simulated_node_sends_a_long_message_and_answers_the_ecus():
    with blobly.Project(PROJECT) as net:
        net.wait_ready(5000)
        can = net.channels.CAN1
        # Body_Status: the ECU hears 0x210 and answers with Flow Control on 0x211
        with can.isotp(0x211, 0x210) as tp:
            payload = tp.recv(2000)
        assert payload is not None and len(payload) == 16
        assert int.from_bytes(payload[0:2], "little") == 4660        # Level
        assert int.from_bytes(payload[12:16], "little") == 3735928559  # Serial
        # Ecu_Request: the ECU sends on 0x220, which needs Body's Flow Control on 0x221
        with can.isotp(0x220, 0x221) as tp:
            tp.send(bytes(12))
            net.fault(can, "Body", "Ecu_Request_FC", "drop")
            net.wait(50)
            with pytest.raises(blobly.Timeout):
                tp.send(bytes(12))
            net.clear_faults()
            net.wait(50)
            tp.send(bytes(40))
        with pytest.raises(blobly.FaultRefused, match="only drop applies"):
            net.fault(can, "Body", "Ecu_Request_FC", "out_of_range")
        with pytest.raises(blobly.SignalRefused):
            net.set_signal(can, "Body", "Ecu_Request_FC", "Ecu_Request_FCS", 1)

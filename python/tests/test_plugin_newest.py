"""blobly.pytest_plugin's setup while the library's newest-frame reader stays behind: the clear of
the newest frames failing is a handle that will not read — replaced, and the row said as one that
did not open when the new handle fails too. In-process, on a fake channel: no library needed."""
import pytest

import blobly


class FakeChannel:
    """A CAN channel as _reopen sees it, whose newest frames do not clear for `behind` asks."""
    kind, name, iface = "can", "CAN1", "inproc:CAN1"

    def __init__(self, behind):
        self.behind, self.asked, self.closed = behind, 0, 0

    def _let_go_clients(self):
        pass

    def look(self):
        return None, False

    def _handle(self):
        return 1

    def _judge_afresh(self):
        pass

    def close(self):
        self.closed += 1

    def _forget_latest(self):
        self.asked += 1
        if self.asked <= self.behind:
            raise blobly.Timeout("latest_clear: inproc:CAN1: the newest-frame reader did not take ...")


class FakeNet:
    started, lin = False, []

    def __init__(self, ch):
        self.channels = [ch]


class TestNewestBehind:
    @pytest.fixture
    def plugin(self, monkeypatch):
        from blobly import pytest_plugin
        monkeypatch.setattr(pytest_plugin, "_discard_j1939", lambda ch, h: None)
        return pytest_plugin

    def test_newest_frames_that_stay_are_a_handle_replaced(self, plugin):
        ch = FakeChannel(behind=1)
        assert plugin._reopen(FakeNet(ch)) == []
        assert (ch.asked, ch.closed) == (2, 1)

    def test_a_new_handle_behind_too_is_a_row_that_did_not_open(self, plugin):
        ch = FakeChannel(behind=2)
        said = plugin._reopen(FakeNet(ch))
        assert [(n, i) for n, i, _ in said] == [("CAN1", "inproc:CAN1")]
        assert "newest-frame reader" in said[0][2]

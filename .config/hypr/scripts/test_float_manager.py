import importlib.util
import os
from pathlib import Path
import socket
import subprocess
import tempfile
import threading
import time
import unittest
from unittest import mock

SCRIPT_PATH = Path(__file__).with_name("float-manager.py")
spec = importlib.util.spec_from_file_location("float_manager", SCRIPT_PATH)
fm = importlib.util.module_from_spec(spec)
spec.loader.exec_module(fm)


def make_client(
    addr,
    *,
    ws_id=1,
    ws_name="1",
    floating=False,
    pinned=False,
    mapped=True,
    at=(100, 100),
    size=(800, 500),
):
    return {
        "address": addr,
        "workspace": {"id": ws_id, "name": ws_name},
        "floating": floating,
        "pinned": pinned,
        "mapped": mapped,
        "at": list(at),
        "size": list(size),
    }


def make_monitor(*, active_ws=1, special_name=""):
    return {
        "activeWorkspace": {"id": active_ws, "name": str(active_ws)},
        "specialWorkspace": {"id": -98 if special_name else 0, "name": special_name},
    }


class TestFloatManager(unittest.TestCase):
    def test_normalize_addr(self):
        self.assertEqual(fm.normalize_addr("55A1b2"), "0x55a1b2")
        self.assertEqual(fm.normalize_addr("0x55A1b2\n"), "0x55a1b2")
        self.assertEqual(fm.normalize_addr(""), "")

    def test_parse_special_float_ws(self):
        self.assertEqual(fm.parse_special_float_ws("special:float-2"), 2)
        self.assertIsNone(fm.parse_special_float_ws("special:magic"))
        self.assertIsNone(fm.parse_special_float_ws("2"))

    def test_tiled_focus_hides_non_pinned_floats_on_same_workspace(self):
        clients = [
            make_client("0x1", ws_id=2, ws_name="2", floating=False),
            make_client("0x2", ws_id=2, ws_name="2", floating=True, pinned=False),
            make_client("0x3", ws_id=2, ws_name="2", floating=True, pinned=True),
            make_client("0x4", ws_id=2, ws_name="2", floating=True, mapped=False),
            make_client("0x5", ws_id=3, ws_name="3", floating=True, pinned=False),
        ]
        # activewindowv2 omits 0x prefix
        actions = fm.plan_actions("1", clients, [make_monitor(active_ws=2)])
        self.assertEqual(actions, ["dispatch movetoworkspacesilent special:float-2,address:0x2"])

    def test_empty_or_floating_focus_does_not_hide_siblings(self):
        clients = [
            make_client("0x1", ws_id=1, ws_name="1", floating=True),
            make_client("0x2", ws_id=1, ws_name="1", floating=True),
        ]
        self.assertEqual(fm.plan_actions("", clients, [make_monitor()]), [])
        self.assertEqual(fm.plan_actions("1", clients, [make_monitor()]), [])

    def test_restore_from_special_float_ws_closes_special_before_moving_and_warps_cursor(self):
        clients = [
            make_client(
                "0x2",
                ws_id=-98,
                ws_name="special:float-2",
                floating=True,
                at=(200, 100),
                size=(800, 600),
            )
        ]
        monitors = [make_monitor(active_ws=1, special_name="special:float-2")]
        actions = fm.plan_actions("2", clients, monitors)
        self.assertEqual(
            actions,
            [
                "dispatch togglespecialworkspace float-2",
                "dispatch movetoworkspacesilent 2,address:0x2",
                "dispatch workspace 2",
                "dispatch focuswindow address:0x2",
                "dispatch alterzorder top,address:0x2",
                "dispatch movecursor 600 400",
            ],
        )

    def test_restore_skips_toggle_when_special_closed_and_skips_invalid_cursor(self):
        clients = [
            make_client(
                "0x2",
                ws_id=-98,
                ws_name="special:float-2",
                floating=True,
                at=(0, 0),
                size=(0, 0),
            )
        ]
        monitors = [make_monitor(active_ws=2, special_name="")]
        actions = fm.plan_actions("0x2", clients, monitors)
        self.assertEqual(
            actions,
            [
                "dispatch movetoworkspacesilent 2,address:0x2",
                "dispatch focuswindow address:0x2",
                "dispatch alterzorder top,address:0x2",
            ],
        )

    def test_unrelated_special_workspace_is_ignored(self):
        clients = [make_client("0x9", ws_id=-99, ws_name="special:magic", floating=True)]
        self.assertEqual(fm.plan_actions("9", clients, [make_monitor()]), [])

    def test_suppression_guard_blocks_reentrant_burst(self):
        guard = fm.SuppressionGuard(cooldown_sec=0.25)
        self.assertFalse(guard.should_ignore(10.0))
        guard.arm(10.0)
        self.assertTrue(guard.should_ignore(10.1))
        self.assertFalse(guard.should_ignore(10.3))

    def test_socket_reader_survives_idle_timeout_and_chunked_lines(self):
        reader, writer = socket.socketpair()
        try:
            def producer():
                # Sleep longer than select timeout to guarantee an idle timeout occurs
                time.sleep(0.08)
                writer.sendall(b"activewin")
                time.sleep(0.02)
                writer.sendall(b"dowv2>>55a1\nother>>ignored\nactivewindowv2>>\n")
                writer.close()

            thread = threading.Thread(target=producer)
            thread.start()
            events = list(fm.iter_activewindow_events(reader, lambda: True, timeout=0.03))
            thread.join(timeout=2.0)
            self.assertEqual(events, ["55a1"])
        finally:
            reader.close()

    def test_hyprctl_json_handles_timeout_expired_and_returns_none(self):
        with mock.patch.object(
            subprocess, "run", side_effect=subprocess.TimeoutExpired("hyprctl", 2.0)
        ):
            self.assertIsNone(fm.hyprctl_json("clients"))

    def test_handle_event_arms_guard_after_batch_and_skips_on_none_query(self):
        now = [10.0]
        guard = fm.SuppressionGuard(cooldown_sec=0.25)
        dispatched = []

        def fake_clock():
            return now[0]

        def fake_batch(actions):
            dispatched.append(actions)
            # Simulate hyprctl --batch taking 0.20s
            now[0] += 0.20

        # Partial failure (monitors=None) must not dispatch
        fm.handle_activewindow_event(
            "1",
            guard=guard,
            clock=fake_clock,
            fetch_clients=lambda: [make_client("0x1", ws_id=2, ws_name="2", floating=False)],
            fetch_monitors=lambda: None,
            dispatch_batch=fake_batch,
        )
        self.assertEqual(dispatched, [])

        # Normal dispatch must arm guard AFTER fake_batch returns (t=10.20 -> until 10.45)
        clients = [
            make_client("0x1", ws_id=2, ws_name="2", floating=False),
            make_client("0x2", ws_id=2, ws_name="2", floating=True),
        ]
        fm.handle_activewindow_event(
            "1",
            guard=guard,
            clock=fake_clock,
            fetch_clients=lambda: clients,
            fetch_monitors=lambda: [make_monitor(active_ws=2)],
            dispatch_batch=fake_batch,
        )
        self.assertEqual(len(dispatched), 1)
        # At t=10.30 (0.10s after batch finished, 0.30s after start), guard must still ignore
        self.assertTrue(guard.should_ignore(10.30))
        self.assertFalse(guard.should_ignore(10.46))

    def test_acquire_lock_does_not_clobber_active_pid(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            lock_path = os.path.join(tmpdir, "float-manager.lock")
            first = fm.acquire_lock(lock_path)
            self.assertIsNotNone(first)
            try:
                expected_pid = f"{os.getpid()}\n"
                with open(lock_path) as f:
                    self.assertEqual(f.read(), expected_pid)

                # Second acquire must fail without truncating the running PID
                second = fm.acquire_lock(lock_path)
                self.assertIsNone(second)
                with open(lock_path) as f:
                    self.assertEqual(f.read(), expected_pid)
            finally:
                fm.release_lock(first)


if __name__ == "__main__":
    unittest.main()

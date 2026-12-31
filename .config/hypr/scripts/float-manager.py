#!/usr/bin/env python3
"""Hyprland IPC daemon: auto-hide floating windows on tiled focus & restore on demand."""

from __future__ import annotations

import fcntl
import json
import os
import re
import selectors
import signal
import socket
import subprocess
import sys
import time
from typing import Any, Callable, Iterator, TextIO

SPECIAL_FLOAT_RE = re.compile(r"^special:float-(\d+)$")


def normalize_addr(addr: str) -> str:
    cleaned = addr.strip().lower()
    if not cleaned:
        return ""
    return cleaned if cleaned.startswith("0x") else f"0x{cleaned}"


def parse_special_float_ws(workspace_name: str) -> int | None:
    match = SPECIAL_FLOAT_RE.match(workspace_name or "")
    if not match:
        return None
    ws_id = int(match.group(1))
    return ws_id if ws_id > 0 else None


class SuppressionGuard:
    def __init__(self, cooldown_sec: float = 0.25) -> None:
        self.cooldown_sec = cooldown_sec
        self._until: float = 0.0

    def should_ignore(self, now: float) -> bool:
        return now < self._until

    def arm(self, now: float) -> None:
        self._until = now + self.cooldown_sec


def plan_actions(
    focused_addr: str,
    clients: list[dict[str, Any]],
    monitors: list[dict[str, Any]],
) -> list[str]:
    norm_focused = normalize_addr(focused_addr)
    if not norm_focused:
        return []

    focused: dict[str, Any] | None = None
    for client in clients:
        if normalize_addr(str(client.get("address", ""))) == norm_focused:
            focused = client
            break
    if focused is None:
        return []

    ws = focused.get("workspace") or {}
    ws_id = ws.get("id")
    ws_name = str(ws.get("name", ""))

    # Rule 2: restore hidden floating window from special:float-<W>
    origin_ws = parse_special_float_ws(ws_name)
    if origin_ws is not None:
        special_short = f"float-{origin_ws}"
        special_full = f"special:{special_short}"
        actions: list[str] = []

        # Close the special workspace BEFORE moving the window out so Hyprland's
        # default close_special_on_empty=true does not cause togglespecialworkspace
        # to re-open an empty special overlay.
        special_open = any(
            (mon.get("specialWorkspace") or {}).get("name") == special_full
            for mon in monitors
        )
        if special_open:
            actions.append(f"dispatch togglespecialworkspace {special_short}")

        actions.append(
            f"dispatch movetoworkspacesilent {origin_ws},address:{norm_focused}"
        )

        ws_active = any(
            (mon.get("activeWorkspace") or {}).get("id") == origin_ws
            for mon in monitors
        )
        if not ws_active:
            actions.append(f"dispatch workspace {origin_ws}")

        actions.append(f"dispatch focuswindow address:{norm_focused}")
        actions.append(f"dispatch alterzorder top,address:{norm_focused}")

        at = focused.get("at")
        size = focused.get("size")
        if (
            isinstance(at, list)
            and isinstance(size, list)
            and len(at) == 2
            and len(size) == 2
            and size[0] > 0
            and size[1] > 0
        ):
            cx = int(at[0]) + int(size[0]) // 2
            cy = int(at[1]) + int(size[1]) // 2
            actions.append(f"dispatch movecursor {cx} {cy}")

        return actions

    # Rule 1: tiled window focused on a regular workspace -> hide non-pinned floats
    if focused.get("floating") or not isinstance(ws_id, int) or ws_id <= 0:
        return []

    actions = []
    for client in clients:
        c_addr = normalize_addr(str(client.get("address", "")))
        if not c_addr or c_addr == norm_focused:
            continue
        if not client.get("floating"):
            continue
        if client.get("pinned"):
            continue
        if not client.get("mapped", True):
            continue
        c_ws = client.get("workspace") or {}
        if c_ws.get("id") != ws_id:
            continue
        actions.append(
            f"dispatch movetoworkspacesilent special:float-{ws_id},address:{c_addr}"
        )

    return actions


def hyprctl_json(cmd: str) -> list[dict[str, Any]] | None:
    try:
        proc = subprocess.run(
            ["hyprctl", cmd, "-j"],
            capture_output=True,
            text=True,
            check=False,
            timeout=2.0,
        )
    except (subprocess.SubprocessError, OSError) as exc:
        print(f"float-manager: hyprctl {cmd} failed: {exc}", file=sys.stderr)
        return None
    if proc.returncode != 0 or not proc.stdout.strip():
        return None
    try:
        data = json.loads(proc.stdout)
    except json.JSONDecodeError:
        return None
    return data if isinstance(data, list) else None


def run_batch(actions: list[str]) -> None:
    if not actions:
        return
    try:
        subprocess.run(
            ["hyprctl", "--batch", "; ".join(actions)],
            capture_output=True,
            text=True,
            check=False,
            timeout=2.0,
        )
    except (subprocess.SubprocessError, OSError) as exc:
        print(f"float-manager: hyprctl --batch failed: {exc}", file=sys.stderr)


def handle_activewindow_event(
    raw_addr: str,
    *,
    guard: SuppressionGuard,
    clock: Callable[[], float] = time.monotonic,
    fetch_clients: Callable[[], list[dict[str, Any]] | None] = lambda: hyprctl_json("clients"),
    fetch_monitors: Callable[[], list[dict[str, Any]] | None] = lambda: hyprctl_json("monitors"),
    dispatch_batch: Callable[[list[str]], None] = run_batch,
) -> None:
    if not raw_addr or guard.should_ignore(clock()):
        return
    clients = fetch_clients()
    monitors = fetch_monitors()
    if clients is None or monitors is None:
        return
    actions = plan_actions(raw_addr, clients, monitors)
    if actions:
        dispatch_batch(actions)
        guard.arm(clock())


def iter_activewindow_events(
    sock: socket.socket,
    is_running: Callable[[], bool],
    *,
    timeout: float = 1.0,
) -> Iterator[str]:
    buf = bytearray()
    with selectors.DefaultSelector() as sel:
        sel.register(sock, selectors.EVENT_READ)
        while is_running():
            events = sel.select(timeout=timeout)
            if not events:
                continue
            chunk = sock.recv(4096)
            if not chunk:
                break
            buf.extend(chunk)
            while True:
                nl = buf.find(b"\n")
                if nl == -1:
                    break
                raw_line = bytes(buf[:nl])
                del buf[: nl + 1]
                line = raw_line.decode("utf-8", errors="replace").strip()
                if not line.startswith("activewindowv2>>"):
                    continue
                addr = line.split(">>", 1)[1].strip()
                if addr:
                    yield addr


def acquire_lock(lock_path: str) -> TextIO | None:
    fd = os.open(lock_path, os.O_CREAT | os.O_RDWR, 0o600)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        os.close(fd)
        return None
    lock_file = os.fdopen(fd, "r+")
    lock_file.seek(0)
    lock_file.truncate()
    lock_file.write(f"{os.getpid()}\n")
    lock_file.flush()
    return lock_file


def release_lock(lock_file: TextIO) -> None:
    try:
        fcntl.flock(lock_file.fileno(), fcntl.LOCK_UN)
        lock_file.close()
    except OSError:
        pass


def main() -> int:
    sig = os.environ.get("HYPRLAND_INSTANCE_SIGNATURE")
    runtime_dir = os.environ.get("XDG_RUNTIME_DIR")
    if not sig or not runtime_dir:
        print("Hyprland environment variables not set.", file=sys.stderr)
        return 1

    hypr_dir = os.path.join(runtime_dir, "hypr", sig)
    lock_path = (
        os.path.join(hypr_dir, "float-manager.lock")
        if os.path.isdir(hypr_dir)
        else os.path.join(runtime_dir, f"hypr-float-manager-{sig}.lock")
    )
    lock_file = acquire_lock(lock_path)
    if lock_file is None:
        return 0

    sock_path = os.path.join(hypr_dir, ".socket2.sock")
    running = True

    def _stop(_signum: int, _frame: Any) -> None:
        nonlocal running
        running = False

    signal.signal(signal.SIGTERM, _stop)
    signal.signal(signal.SIGINT, _stop)

    guard = SuppressionGuard(cooldown_sec=0.25)

    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as sock:
            sock.connect(sock_path)
            for raw_addr in iter_activewindow_events(sock, lambda: running):
                handle_activewindow_event(raw_addr, guard=guard)
    except OSError:
        return 0
    finally:
        release_lock(lock_file)

    return 0


if __name__ == "__main__":
    raise SystemExit(main())

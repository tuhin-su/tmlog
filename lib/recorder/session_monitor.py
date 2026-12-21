#!/usr/bin/env python3
"""Dynamic tmux session/window event monitor & auto-attacher for tmlog."""

import json
import os
import select
import shlex
import signal
import subprocess
import sys
import time
from datetime import datetime, timezone


def now_iso() -> str:
    return datetime.now().astimezone().isoformat(timespec="seconds")


def tmux_cmd(socket: str, *args: str) -> subprocess.CompletedProcess:
    cmd = ["tmux"]
    if socket:
        cmd.extend(["-S", socket])
    cmd.extend(args)
    return subprocess.run(cmd, capture_output=True, text=True, check=False)


def get_session_snapshot(socket: str, session_id: str) -> dict | None:
    # Query windows in session
    w_res = tmux_cmd(
        socket,
        "list-windows",
        "-t",
        session_id,
        "-F",
        "#{window_id}\t#{window_index}\t#{window_name}\t#{window_active}\t#{window_zoomed_flag}\t#{window_width}\t#{window_height}\t#{window_layout}",
    )
    if w_res.returncode != 0:
        return None

    windows = {}
    active_window = None
    for line in w_res.stdout.splitlines():
        if not line.strip():
            continue
        parts = line.split("\t", 7)
        if len(parts) < 8:
            continue
        wid, widx, wname, wact, wzoom, ww, wh, wlayout = parts
        windows[wid] = {
            "window_id": wid,
            "window_index": int(widx) if widx.isdigit() else widx,
            "window_name": wname,
            "active": wact == "1",
            "zoomed": wzoom == "1",
            "width": int(ww) if ww.isdigit() else 80,
            "height": int(wh) if wh.isdigit() else 24,
            "layout": wlayout,
        }
        if wact == "1":
            active_window = wid

    p_res = tmux_cmd(
        socket,
        "list-panes",
        "-s",
        "-t",
        session_id,
        "-F",
        "#{window_id}\t#{window_index}\t#{pane_id}\t#{pane_index}\t#{pane_active}\t#{pane_width}\t#{pane_height}\t#{pane_left}\t#{pane_top}\t#{pane_pipe}",
    )
    if p_res.returncode != 0:
        return None

    panes = {}
    active_pane = None
    for line in p_res.stdout.splitlines():
        if not line.strip():
            continue
        parts = line.split("\t")
        if len(parts) < 10:
            continue
        wid, widx, pid, pidx, pact, pw, ph, pleft, ptop, ppipe = parts[:10]
        panes[pid] = {
            "window_id": wid,
            "window_index": int(widx) if widx.isdigit() else widx,
            "pane_id": pid,
            "pane_index": int(pidx) if pidx.isdigit() else pidx,
            "active": pact == "1",
            "width": int(pw) if pw.isdigit() else 80,
            "height": int(ph) if ph.isdigit() else 24,
            "left": int(pleft) if pleft.isdigit() else 0,
            "top": int(ptop) if ptop.isdigit() else 0,
            "pane_pipe": ppipe == "1",
        }
        if pact == "1" and wid == active_window:
            active_pane = pid

    return {
        "active_window": active_window,
        "active_pane": active_pane,
        "windows": windows,
        "panes": panes,
    }


def append_jsonl(path: str, obj: dict) -> None:
    line = json.dumps(obj, separators=(",", ":")) + "\n"
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_APPEND, 0o600)
    try:
        os.write(fd, line.encode("utf-8"))
    finally:
        os.close(fd)


def update_manifest_dynamic(bundle_path: str, snapshot: dict) -> None:
    manifest_path = os.path.join(bundle_path, "manifest.json")
    try:
        with open(manifest_path, "r", encoding="utf-8") as f:
            data = json.load(f)
    except Exception:
        return

    existing_w = {w["window_id"] for w in data.get("windows", [])}
    for wid, w in snapshot["windows"].items():
        if wid not in existing_w:
            data.setdefault("windows", []).append({
                "window_id": wid,
                "window_index": w["window_index"],
                "window_name": w["window_name"],
            })

    existing_p = {p["pane_id"] for p in data.get("panes", [])}
    existing_s = {s["pane_id"] for s in data.get("streams", [])}
    for pid, p in snapshot["panes"].items():
        if pid not in existing_p:
            data.setdefault("panes", []).append({
                "pane_id": pid,
                "pane_index": p["pane_index"],
                "window_id": p["window_id"],
                "window_index": p["window_index"],
                "initial_width": p["width"],
                "initial_height": p["height"],
            })
        if pid not in existing_s:
            data.setdefault("streams", []).append({
                "pane_id": pid,
                "window_id": p["window_id"],
                "file": f"streams/pane-{pid.lstrip('%')}.bin",
                "encoding": "tmlog-stream-v1",
            })

    tmp = f"{manifest_path}.tmp.{os.getpid()}"
    fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        os.write(fd, (json.dumps(data, indent=2) + "\n").encode("utf-8"))
    finally:
        os.close(fd)
    os.chmod(tmp, 0o600)
    os.replace(tmp, manifest_path)


def attach_pipe_to_pane(socket: str, pane_id: str, bundle_path: str, start_mono_ns: int, writer_py: str) -> bool:
    stream_bin = os.path.join(bundle_path, "streams", f"pane-{pane_id.lstrip('%')}.bin")
    if not os.path.exists(stream_bin):
        fd = os.open(stream_bin, os.O_WRONLY | os.O_CREAT, 0o600)
        os.close(fd)
        os.chmod(stream_bin, 0o600)
    cmd = f"exec python3 {shlex.quote(writer_py)} {shlex.quote(stream_bin)} {shlex.quote(str(start_mono_ns))}"
    res = tmux_cmd(socket, "pipe-pane", "-O", "-t", pane_id, cmd)
    if res.returncode != 0:
        append_jsonl(
            os.path.join(bundle_path, "events.jsonl"),
            {"ts_ms": 0, "timestamp": now_iso(), "event": "pipe_attach_error", "pane_id": pane_id, "stderr": res.stderr.strip()},
        )
    return res.returncode == 0


def main() -> int:
    if len(sys.argv) < 7:
        sys.stderr.write("Usage: session_monitor.py <socket> <session_id> <bundle_path> <start_mono_ns> <writer_py> <mode> [window_id]\n")
        return 2

    socket = sys.argv[1]
    session_id = sys.argv[2]
    bundle_path = sys.argv[3]
    start_mono_ns = int(sys.argv[4])
    writer_py = sys.argv[5]
    mode = sys.argv[6]
    target_window_id = sys.argv[7] if len(sys.argv) > 7 else ""

    events_path = os.path.join(bundle_path, "events.jsonl")
    layouts_path = os.path.join(bundle_path, "layouts.jsonl")

    running = True
    wake_r, wake_w = os.pipe()
    os.set_blocking(wake_r, False)
    os.set_blocking(wake_w, False)

    def _stop(_signum, _frame):
        nonlocal running
        running = False
        try:
            os.write(wake_w, b"x")
        except OSError:
            pass

    def _wake(_signum, _frame):
        try:
            os.write(wake_w, b"w")
        except OSError:
            pass

    signal.signal(signal.SIGTERM, _stop)
    signal.signal(signal.SIGINT, _stop)
    signal.signal(signal.SIGUSR1, _wake)

    prev = get_session_snapshot(socket, session_id)
    if prev is None:
        return 0

    def filter_snap(snap: dict) -> dict:
        if mode == "window" and target_window_id:
            wins = {k: v for k, v in snap["windows"].items() if k == target_window_id}
            panes = {k: v for k, v in snap["panes"].items() if v["window_id"] == target_window_id}
            return {
                "active_window": target_window_id if target_window_id in wins else None,
                "active_pane": snap["active_pane"] if snap["active_pane"] in panes else None,
                "windows": wins,
                "panes": panes,
            }
        return snap

    prev = filter_snap(prev)

    # Initial layout snapshot at ts_ms=0 (or current offset)
    ts0 = max(0, (time.monotonic_ns() - start_mono_ns) // 1_000_000)
    append_jsonl(layouts_path, {"ts_ms": ts0, "timestamp": now_iso(), "type": "initial_layout", **prev})

    while running:
        r, _, _ = select.select([wake_r], [], [], 0.15)
        if r:
            try:
                os.read(wake_r, 1024)
            except OSError:
                pass
        if not running:
            break

        raw_curr = get_session_snapshot(socket, session_id)
        if raw_curr is None:
            ts_now = max(0, (time.monotonic_ns() - start_mono_ns) // 1_000_000)
            append_jsonl(events_path, {"ts_ms": ts_now, "timestamp": now_iso(), "event": "session_terminated"})
            break

        curr = filter_snap(raw_curr)
        ts_now = max(0, (time.monotonic_ns() - start_mono_ns) // 1_000_000)
        layout_changed = False

        # Detect new windows
        for wid, w in curr["windows"].items():
            if wid not in prev["windows"]:
                append_jsonl(events_path, {
                    "ts_ms": ts_now, "timestamp": now_iso(), "event": "window_created",
                    "window_id": wid, "window_index": w["window_index"], "window_name": w["window_name"],
                })
                layout_changed = True

        # Detect closed windows
        for wid, w in prev["windows"].items():
            if wid not in curr["windows"]:
                append_jsonl(events_path, {
                    "ts_ms": ts_now, "timestamp": now_iso(), "event": "window_closed",
                    "window_id": wid, "window_index": w["window_index"],
                })
                layout_changed = True

        # Detect new panes & attach pipe-pane
        manifest_dirty = False
        for pid, p in curr["panes"].items():
            if pid not in prev["panes"]:
                if not p["pane_pipe"]:
                    attach_pipe_to_pane(socket, pid, bundle_path, start_mono_ns, writer_py)
                append_jsonl(events_path, {
                    "ts_ms": ts_now, "timestamp": now_iso(), "event": "pane_created",
                    "pane_id": pid, "window_id": p["window_id"], "window_index": p["window_index"],
                    "width": p["width"], "height": p["height"],
                })
                layout_changed = True
                manifest_dirty = True

        # Detect closed panes
        for pid, p in prev["panes"].items():
            if pid not in curr["panes"]:
                append_jsonl(events_path, {
                    "ts_ms": ts_now, "timestamp": now_iso(), "event": "pane_closed",
                    "pane_id": pid, "window_id": p["window_id"],
                })
                layout_changed = True

        # Detect window switch
        if curr["active_window"] != prev["active_window"] and curr["active_window"] is not None:
            append_jsonl(events_path, {
                "ts_ms": ts_now, "timestamp": now_iso(), "event": "window_switched",
                "window_id": curr["active_window"],
            })

        # Detect active pane switch
        if curr["active_pane"] != prev["active_pane"] and curr["active_pane"] is not None:
            append_jsonl(events_path, {
                "ts_ms": ts_now, "timestamp": now_iso(), "event": "pane_focused",
                "pane_id": curr["active_pane"],
            })

        # Detect layout, resize, rename, move, and zoom changes per window
        for wid, w in curr["windows"].items():
            pw = prev["windows"].get(wid)
            if not pw:
                continue
            if pw["window_name"] != w["window_name"]:
                append_jsonl(events_path, {
                    "ts_ms": ts_now, "timestamp": now_iso(), "event": "window_renamed",
                    "window_id": wid, "window_name": w["window_name"],
                })
            if pw["window_index"] != w["window_index"]:
                append_jsonl(events_path, {
                    "ts_ms": ts_now, "timestamp": now_iso(), "event": "window_moved",
                    "window_id": wid, "window_index": w["window_index"],
                })
            if pw.get("zoomed") != w.get("zoomed"):
                append_jsonl(events_path, {
                    "ts_ms": ts_now, "timestamp": now_iso(), "event": "window_zoomed",
                    "window_id": wid, "zoomed": w.get("zoomed", False),
                    "pane_id": curr["active_pane"],
                })
            if pw["layout"] != w["layout"] or pw["width"] != w["width"] or pw["height"] != w["height"]:
                append_jsonl(events_path, {
                    "ts_ms": ts_now, "timestamp": now_iso(), "event": "layout_changed",
                    "window_id": wid, "layout": w["layout"], "width": w["width"], "height": w["height"],
                })
                layout_changed = True

        # Detect individual pane geometry/position/index changes
        for pid, p in curr["panes"].items():
            pp = prev["panes"].get(pid)
            if pp and (
                pp["width"] != p["width"] or pp["height"] != p["height"]
                or pp["left"] != p["left"] or pp["top"] != p["top"]
                or pp["pane_index"] != p["pane_index"]
            ):
                append_jsonl(events_path, {
                    "ts_ms": ts_now, "timestamp": now_iso(), "event": "pane_resized",
                    "pane_id": pid, "window_id": p["window_id"],
                    "width": p["width"], "height": p["height"],
                    "left": p["left"], "top": p["top"],
                    "pane_index": p["pane_index"],
                })
                layout_changed = True

        if manifest_dirty:
            update_manifest_dynamic(bundle_path, curr)

        if layout_changed:
            append_jsonl(layouts_path, {"ts_ms": ts_now, "timestamp": now_iso(), "type": "layout_update", **curr})

        prev = curr

    return 0


if __name__ == "__main__":
    raise SystemExit(main())

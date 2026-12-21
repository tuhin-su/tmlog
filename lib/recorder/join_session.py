#!/usr/bin/env python3
"""Restore last recorded tmux layout & output into a live session and resume recording."""

import json
import os
import shlex
import subprocess
import sys
import time


def tmux_cmd(socket: str, *args: str) -> subprocess.CompletedProcess:
    cmd = ["tmux"]
    if socket:
        cmd.extend(["-S", socket])
    cmd.extend(args)
    return subprocess.run(cmd, capture_output=True, text=True, check=False)


def load_last_layout(bundle_path: str) -> dict:
    layouts_path = os.path.join(bundle_path, "layouts.jsonl")
    last_snap = None
    if os.path.isfile(layouts_path):
        with open(layouts_path, "r", encoding="utf-8", errors="replace") as f:
            for line in f:
                line = line.strip()
                if not line:
                    continue
                try:
                    last_snap = json.loads(line)
                except Exception:
                    continue
    if last_snap is not None:
        return last_snap

    # Fallback from manifest.json if layouts.jsonl is empty
    with open(os.path.join(bundle_path, "manifest.json"), "r", encoding="utf-8") as f:
        m = json.load(f)
    windows = {}
    for w in m.get("windows", []):
        windows[w["window_id"]] = {
            "window_id": w["window_id"],
            "window_index": w.get("window_index", 0),
            "window_name": w.get("window_name", "main"),
            "width": 120,
            "height": 36,
            "layout": "",
        }
    panes = {}
    for p in m.get("panes", []):
        panes[p["pane_id"]] = {
            "window_id": p["window_id"],
            "window_index": p.get("window_index", 0),
            "pane_id": p["pane_id"],
            "pane_index": p.get("pane_index", 0),
            "width": p.get("initial_width", 120),
            "height": p.get("initial_height", 36),
        }
    first_w = next(iter(windows), None)
    first_p = next(iter(panes), None)
    return {"active_window": first_w, "active_pane": first_p, "windows": windows, "panes": panes}


def make_pane_shell_cmd(dump_py: str, stream_bin: str, user_shell: str) -> str:
    return (
        f"python3 {shlex.quote(dump_py)} {shlex.quote(stream_bin)}; "
        f"exec {shlex.quote(user_shell)}"
    )


def main() -> int:
    if len(sys.argv) < 6:
        sys.stderr.write("Usage: join_session.py <socket> <bundle_path> <dump_py> <writer_py> <start_mono_ns>\n")
        return 2

    socket, bundle_path, dump_py, writer_py, start_mono_ns = sys.argv[1:6]
    user_shell = os.environ.get("SHELL") or "/bin/bash"

    with open(os.path.join(bundle_path, "manifest.json"), "r", encoding="utf-8") as f:
        manifest = json.load(f)

    last_snap = load_last_layout(bundle_path)
    windows = list(last_snap.get("windows", {}).values())
    windows.sort(key=lambda w: int(w.get("window_index", 0)) if str(w.get("window_index", 0)).isdigit() else 0)

    panes_by_win: dict[str, list[dict]] = {}
    for p in last_snap.get("panes", {}).values():
        panes_by_win.setdefault(p["window_id"], []).append(p)
    for plist in panes_by_win.values():
        plist.sort(key=lambda p: int(p.get("pane_index", 0)) if str(p.get("pane_index", 0)).isdigit() else 0)

    stream_by_pane = {s["pane_id"]: os.path.join(bundle_path, s["file"]) for s in manifest.get("streams", [])}

    join_session = f"tmlog-join-{os.getpid()}"
    win_map: dict[str, str] = {}
    # list of (live_pane_id, stream_bin)
    live_to_stream: list[tuple[str, str]] = []
    live_session_id = ""
    first_win_idx = "0"
    created = False

    for w_idx, w in enumerate(windows):
        rec_wid = w["window_id"]
        wname = w.get("window_name", f"win-{w_idx}")
        w_panes = panes_by_win.get(rec_wid, [])
        if not w_panes:
            continue

        p0 = w_panes[0]
        sbin0 = stream_by_pane.get(p0["pane_id"], os.path.join(bundle_path, "streams", f"pane-{p0['pane_id'].lstrip('%')}.bin"))
        cmd0 = make_pane_shell_cmd(dump_py, sbin0, user_shell)

        if not created:
            res = tmux_cmd(
                socket, "new-session", "-d", "-s", join_session, "-n", wname,
                "-x", str(w.get("width", 120)), "-y", str(w.get("height", 36)),
                "-P", "-F", "#{session_id}\t#{window_id}\t#{window_index}\t#{pane_id}", cmd0,
            )
            if res.returncode != 0:
                sys.stderr.write(f"[error] Failed to create tmux session: {res.stderr}\n")
                return 1
            live_session_id, live_wid, first_win_idx, live_pid0 = res.stdout.strip().split("\t", 3)
            created = True
        else:
            res = tmux_cmd(
                socket, "new-window", "-t", join_session, "-n", wname,
                "-P", "-F", "#{window_id}\t#{pane_id}", cmd0,
            )
            if res.returncode != 0:
                continue
            live_wid, live_pid0 = res.stdout.strip().split("\t", 1)

        win_map[rec_wid] = live_wid
        live_to_stream.append((live_pid0, sbin0))

        for extra_p in w_panes[1:]:
            sbin_n = stream_by_pane.get(
                extra_p["pane_id"],
                os.path.join(bundle_path, "streams", f"pane-{extra_p['pane_id'].lstrip('%')}.bin"),
            )
            cmd_n = make_pane_shell_cmd(dump_py, sbin_n, user_shell)
            sres = tmux_cmd(socket, "split-window", "-t", live_wid, "-P", "-F", "#{pane_id}", cmd_n)
            if sres.returncode == 0:
                live_to_stream.append((sres.stdout.strip(), sbin_n))

        if w.get("layout"):
            tmux_cmd(socket, "select-layout", "-t", live_wid, w["layout"])

    active_rec_w = last_snap.get("active_window")
    if active_rec_w and active_rec_w in win_map:
        tmux_cmd(socket, "select-window", "-t", win_map[active_rec_w])

    # Allow dump_stream.py to finish writing historical output before attaching pipe-pane
    time.sleep(0.35)

    for live_pid, sbin in live_to_stream:
        pipe_cmd = f"exec python3 {shlex.quote(writer_py)} {shlex.quote(sbin)} {shlex.quote(start_mono_ns)}"
        tmux_cmd(socket, "pipe-pane", "-O", "-t", live_pid, pipe_cmd)

    # Emit JSON summary on stdout for bash caller
    print(json.dumps({
        "session_id": live_session_id,
        "session_name": join_session,
        "first_window_id": next(iter(win_map.values()), ""),
        "first_window_index": first_win_idx,
        "panes": [p for p, _ in live_to_stream],
    }))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

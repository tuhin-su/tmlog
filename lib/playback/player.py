#!/usr/bin/env python3
"""Synchronized timeline playback engine for tmlog (.tmlog bundles)."""

import argparse
import json
import os
import select
import shutil
import signal
import struct
import subprocess
import sys
import tempfile
import termios
import threading
import time
import tty

MAGIC = b"TMLOGSTR\x01\x00\x00\x00\x00\x00\x00\x00"
FRAME_HDR = struct.Struct("<QI")
SPEED_STEPS = [0.25, 0.5, 1.0, 2.0, 3.0, 5.0, 10.0]


def fmt_ms(ms: int) -> str:
    sec = max(0, ms // 1000)
    h = sec // 3600
    m = (sec % 3600) // 60
    s = sec % 60
    return f"{h:02d}:{m:02d}:{s:02d}"


def load_stream_frames(path: str, pane_id: str) -> list[tuple[int, str, str, bytes]]:
    frames = []
    if not os.path.isfile(path):
        return frames
    size = os.path.getsize(path)
    with open(path, "rb") as f:
        hdr = f.read(len(MAGIC))
        if hdr != MAGIC:
            return frames
        offset = len(MAGIC)
        while offset + FRAME_HDR.size <= size:
            raw = f.read(FRAME_HDR.size)
            if len(raw) < FRAME_HDR.size:
                break
            ts_ms, length = FRAME_HDR.unpack(raw)
            if offset + FRAME_HDR.size + length > size:
                break
            payload = f.read(length)
            if len(payload) < length:
                break
            frames.append((ts_ms, "data", pane_id, payload))
            offset += FRAME_HDR.size + length
    return frames


def load_jsonl(path: str) -> list[dict]:
    items = []
    if not os.path.isfile(path):
        return items
    with open(path, "r", encoding="utf-8", errors="replace") as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            try:
                items.append(json.loads(line))
            except Exception:
                continue
    return items


class KeyReader:
    """Non-blocking single-key & arrow-key reader for raw terminal input."""

    def __init__(self, enabled: bool):
        self.enabled = enabled and sys.stdin.isatty()
        self.fd = sys.stdin.fileno() if self.enabled else -1
        self.old_attrs = None

    def __enter__(self):
        if self.enabled:
            self.old_attrs = termios.tcgetattr(self.fd)
            tty.setraw(self.fd)
        return self

    def __exit__(self, *_args):
        if self.enabled and self.old_attrs is not None:
            termios.tcsetattr(self.fd, termios.TCSADRAIN, self.old_attrs)

    def poll_key(self, timeout: float) -> str | None:
        if not self.enabled:
            if timeout > 0:
                time.sleep(timeout)
            return None
        r, _, _ = select.select([self.fd], [], [], max(0.0, timeout))
        if not r:
            return None
        ch = os.read(self.fd, 1)
        if ch == b"\x1b":
            # Read escape sequence if available
            r2, _, _ = select.select([self.fd], [], [], 0.02)
            if r2:
                seq = os.read(self.fd, 8)
                if seq.startswith((b"[A", b"OA")):
                    return "UP"
                if seq.startswith((b"[B", b"OB")):
                    return "DOWN"
                if seq.startswith((b"[C", b"OC")):
                    return "RIGHT"
                if seq.startswith((b"[D", b"OD")):
                    return "LEFT"
                if seq.startswith((b"[H", b"[1~", b"OH")):
                    return "HOME"
                if seq.startswith((b"[F", b"[4~", b"OF")):
                    return "END"
            return "ESC"
        if ch == b" ":
            return "SPACE"
        if ch in (b"q", b"Q", b"\x03"):
            return "QUIT"
        if ch == b"0":
            return "ZERO"
        return ch.decode("utf-8", errors="ignore")


def adjust_speed(current: float, direction: int) -> float:
    idx = min(range(len(SPEED_STEPS)), key=lambda i: abs(SPEED_STEPS[i] - current))
    new_idx = max(0, min(len(SPEED_STEPS) - 1, idx + direction))
    return SPEED_STEPS[new_idx]


def build_timeline(bundle_path: str, filter_pane: str | None, filter_window: str | None) -> tuple[dict, list, list, int]:
    with open(os.path.join(bundle_path, "manifest.json"), "r", encoding="utf-8") as f:
        manifest = json.load(f)

    layouts = load_jsonl(os.path.join(bundle_path, "layouts.jsonl"))
    events = load_jsonl(os.path.join(bundle_path, "events.jsonl"))

    allowed_panes = None
    if filter_pane:
        allowed_panes = {filter_pane}
    elif filter_window is not None:
        allowed_panes = {
            p["pane_id"]
            for p in manifest.get("panes", [])
            if str(p.get("window_index")) == str(filter_window) or p.get("window_id") == str(filter_window)
        }

    timeline = []
    for s in manifest.get("streams", []):
        pid = s["pane_id"]
        if allowed_panes is not None and pid not in allowed_panes:
            continue
        stream_path = os.path.join(bundle_path, s["file"])
        timeline.extend(load_stream_frames(stream_path, pid))

    for ev in events:
        ts_ms = int(ev.get("ts_ms", 0))
        timeline.append((ts_ms, "event", ev.get("event", ""), ev))

    timeline.sort(key=lambda item: (item[0], 0 if item[1] == "event" else 1))

    duration_ms = int(manifest.get("duration_ms", 0))
    index_path = os.path.join(bundle_path, "index.json")
    if os.path.isfile(index_path):
        try:
            with open(index_path, "r", encoding="utf-8") as f:
                idx_data = json.load(f)
            duration_ms = max(duration_ms, int(idx_data.get("duration_ms", 0)))
        except Exception:
            pass
    if timeline:
        duration_ms = max(duration_ms, timeline[-1][0])

    return manifest, layouts, timeline, duration_ms


def render_status_banner(bundle_name: str, session_name: str, speed: float, pos_ms: int, dur_ms: int, status: str, to_stderr: bool = False):
    text = (
        f"\r\033[K[tmlog Playback] {bundle_name} | Session: {session_name} | "
        f"Speed: {speed:.2g}x | Position: {fmt_ms(pos_ms)} / {fmt_ms(dur_ms)} | Status: {status}"
    )
    out = sys.stderr if to_stderr else sys.stdout
    out.write(text)
    out.flush()


def play_single_terminal(
    manifest: dict,
    timeline: list,
    duration_ms: int,
    bundle_name: str,
    speed: float,
    start_ms: int,
    end_ms: int | None,
    interactive: bool,
) -> int:
    data_events = [item for item in timeline if item[1] == "data"]
    effective_end = end_ms if end_ms is not None else duration_ms
    session_name = manifest.get("session", "unknown")

    if interactive and sys.stdout.isatty():
        os.write(sys.stdout.fileno(), b"\033[2J\033[H")

    def seek_to(target_ms: int) -> int:
        if sys.stdout.isatty():
            os.write(sys.stdout.fileno(), b"\033[2J\033[H")
        idx = 0
        while idx < len(data_events) and data_events[idx][0] <= target_ms:
            os.write(sys.stdout.fileno(), data_events[idx][3])
            idx += 1
        return idx

    pos_ms = start_ms
    idx = seek_to(start_ms) if start_ms > 0 else 0
    paused = False
    last_tick = time.monotonic()

    with KeyReader(interactive) as keys:
        while True:
            if idx >= len(data_events) or pos_ms > effective_end:
                if not interactive:
                    break
                paused = True
                render_status_banner(bundle_name, session_name, speed, min(pos_ms, effective_end), duration_ms, "FINISHED", to_stderr=True)
            elif paused:
                render_status_banner(bundle_name, session_name, speed, pos_ms, duration_ms, "PAUSED", to_stderr=True)

            if not paused and idx < len(data_events):
                next_ts = data_events[idx][0]
                if next_ts > effective_end:
                    pos_ms = effective_end
                    if not interactive:
                        break
                    paused = True
                    continue

                wait_s = max(0.0, (next_ts - pos_ms) / 1000.0 / speed)
                # Poll in small slices so interactive keys stay responsive
                slice_s = min(wait_s, 0.05) if interactive else wait_s
                key = keys.poll_key(slice_s)
                now = time.monotonic()
                if not paused:
                    pos_ms = min(next_ts, pos_ms + int((now - last_tick) * 1000.0 * speed))
                last_tick = now

                if key is None and pos_ms >= next_ts:
                    while idx < len(data_events) and data_events[idx][0] <= pos_ms and data_events[idx][0] <= effective_end:
                        os.write(sys.stdout.fileno(), data_events[idx][3])
                        idx += 1
                    continue
            else:
                key = keys.poll_key(0.1)
                last_tick = time.monotonic()

            if key == "QUIT":
                break
            elif key == "SPACE":
                paused = not paused
                last_tick = time.monotonic()
            elif key == "UP":
                speed = adjust_speed(speed, +1)
            elif key == "DOWN":
                speed = adjust_speed(speed, -1)
            elif key == "ZERO":
                speed = 1.0
            elif key == "LEFT":
                pos_ms = max(0, pos_ms - 5000)
                idx = seek_to(pos_ms)
            elif key == "RIGHT":
                pos_ms = min(effective_end, pos_ms + 5000)
                idx = seek_to(pos_ms)
            elif key == "HOME":
                pos_ms = 0
                idx = seek_to(0)
                paused = False
            elif key == "END":
                pos_ms = effective_end
                idx = seek_to(effective_end)
                paused = True

    if interactive and sys.stderr.isatty():
        sys.stderr.write("\n")
    return 0


class TmuxSessionReconstructor:
    """Manages an isolated, read-only tmux playback session with inert FIFO panes."""

    def __init__(self, socket: str, bundle_name: str, session_name: str, isolated: bool = False):
        self.tmp_dir = tempfile.mkdtemp(prefix="tmlog-play-")
        os.chmod(self.tmp_dir, 0o700)
        self.isolated = isolated
        self.socket = os.path.join(self.tmp_dir, "play.sock") if isolated else socket
        self.bundle_name = bundle_name
        self.orig_session = session_name
        self.play_session = f"tmlog-play-{os.getpid()}"
        # Map recorded pane_id -> (live_pane_id, fifo_path, open_fd)
        self.pane_map: dict[str, tuple[str, str, int]] = {}
        # Map recorded window_id -> live_window_id
        self.win_map: dict[str, str] = {}
        self.pending_windows: dict[str, str] = {}
        self.created = False
        self.ctrl_fifo = os.path.join(self.tmp_dir, "ctrl.fifo")
        self.ctrl_fd = -1

    def _tmux(self, *args: str) -> subprocess.CompletedProcess:
        cmd = ["tmux"]
        if self.isolated:
            cmd.extend(["-f", "/dev/null"])
        if self.socket:
            cmd.extend(["-S", self.socket])
        cmd.extend(args)
        env = os.environ.copy()
        if self.isolated:
            env.pop("TMUX", None)
            env.pop("TMUX_PANE", None)
            env["TMUX_TMPDIR"] = self.tmp_dir
        return subprocess.run(cmd, capture_output=True, text=True, env=env, check=False)

    def setup_interactive_controls(self):
        if not self.isolated:
            return
        if not os.path.exists(self.ctrl_fifo):
            os.mkfifo(self.ctrl_fifo, 0o600)
        self.ctrl_fd = os.open(self.ctrl_fifo, os.O_RDWR | os.O_NONBLOCK)
        self._tmux("set-option", "-g", "status", "on")
        self._tmux("set-option", "-g", "status-interval", "1")
        self._tmux("set-option", "-g", "status-style", "bg=colour235,fg=colour255")
        self._tmux("set-option", "-g", "status-left-length", "90")
        self._tmux("set-option", "-g", "status-right-length", "80")
        self._tmux("set-option", "-g", "status-right", " [Space:Pause  Left/Right:Seek  Up/Down:Speed  0:1x  Home/End  q:Quit] ")

        bindings = [
            ("Space", " "),
            ("Up", "U"),
            ("Down", "D"),
            ("Left", "L"),
            ("Right", "R"),
            ("0", "0"),
            ("Home", "H"),
            ("End", "E"),
            ("q", "q"),
        ]
        for key, code in bindings:
            self._tmux("bind-key", "-T", "root", key, "run-shell", "-b", f"printf '%s' '{code}' > '{self.ctrl_fifo}'")

    def update_status_bar(self, speed: float, pos_ms: int, dur_ms: int, status: str):
        if not self.isolated or not self.created:
            return
        msg = f" tmlog Playback | {self.orig_session} | {speed:.2g}x | {fmt_ms(pos_ms)}/{fmt_ms(dur_ms)} | {status} "
        self._tmux("set-option", "-t", self.play_session, "status-left", msg)

    def poll_ctrl_key(self, timeout: float) -> str | None:
        if self.ctrl_fd < 0:
            if timeout > 0:
                time.sleep(timeout)
            return None
        r, _, _ = select.select([self.ctrl_fd], [], [], max(0.0, timeout))
        if not r:
            return None
        try:
            data = os.read(self.ctrl_fd, 1)
        except OSError:
            return None
        mapping = {
            b" ": "SPACE",
            b"U": "UP",
            b"D": "DOWN",
            b"L": "LEFT",
            b"R": "RIGHT",
            b"0": "ZERO",
            b"H": "HOME",
            b"E": "END",
            b"q": "QUIT",
        }
        return mapping.get(data)

    def _make_inert_pane_cmd(self, rec_pane_id: str) -> tuple[str, str]:
        safe_id = rec_pane_id.replace("%", "p")
        fifo_path = os.path.join(self.tmp_dir, f"fifo-{safe_id}")
        if not os.path.exists(fifo_path):
            os.mkfifo(fifo_path, 0o600)
        # Inert reader: never executes any recorded command
        cmd = f"sh -c 'while :; do cat \"$1\" 2>/dev/null; sleep 0.05; done' _ '{fifo_path}'"
        return fifo_path, cmd

    def _open_fifo(self, fifo_path: str) -> int:
        # Open O_RDWR | O_NONBLOCK so writes never block even before cat attaches
        return os.open(fifo_path, os.O_RDWR | os.O_NONBLOCK)

    def setup_initial_layout(self, initial_snap: dict):
        self.teardown_session()
        windows = list(initial_snap.get("windows", {}).values())
        windows.sort(key=lambda w: int(w.get("window_index", 0)) if str(w.get("window_index", 0)).isdigit() else 0)
        panes_by_win: dict[str, list[dict]] = {}
        for p in initial_snap.get("panes", {}).values():
            panes_by_win.setdefault(p["window_id"], []).append(p)
        for plist in panes_by_win.values():
            plist.sort(key=lambda p: int(p.get("pane_index", 0)) if str(p.get("pane_index", 0)).isdigit() else 0)

        for w_idx, w in enumerate(windows):
            rec_wid = w["window_id"]
            wname = w.get("window_name", f"win-{w_idx}")
            w_panes = panes_by_win.get(rec_wid, [])
            if not w_panes:
                continue

            first_p = w_panes[0]
            fifo0, cmd0 = self._make_inert_pane_cmd(first_p["pane_id"])
            if not self.created:
                res = self._tmux(
                    "new-session", "-d", "-s", self.play_session, "-n", wname,
                    "-x", str(w.get("width", 120)), "-y", str(w.get("height", 36)),
                    "-P", "-F", "#{window_id}\t#{pane_id}", cmd0,
                )
                if res.returncode != 0:
                    raise RuntimeError(f"Failed to create playback tmux session: {res.stderr}")
                self.created = True
            else:
                res = self._tmux(
                    "new-window", "-t", self.play_session, "-n", wname,
                    "-P", "-F", "#{window_id}\t#{pane_id}", cmd0,
                )
                if res.returncode != 0:
                    continue

            live_wid, live_pid0 = res.stdout.strip().split("\t", 1)
            self.win_map[rec_wid] = live_wid
            self.pane_map[first_p["pane_id"]] = (live_pid0, fifo0, self._open_fifo(fifo0))

            for extra_p in w_panes[1:]:
                fifo_n, cmd_n = self._make_inert_pane_cmd(extra_p["pane_id"])
                sres = self._tmux("split-window", "-t", live_wid, "-P", "-F", "#{pane_id}", cmd_n)
                if sres.returncode == 0:
                    live_pid_n = sres.stdout.strip()
                    self.pane_map[extra_p["pane_id"]] = (live_pid_n, fifo_n, self._open_fifo(fifo_n))

            if w.get("layout"):
                self._tmux("select-layout", "-t", live_wid, w["layout"])

        active_rec_w = initial_snap.get("active_window")
        if active_rec_w and active_rec_w in self.win_map:
            self._tmux("select-window", "-t", self.win_map[active_rec_w])
        # Allow inert FIFO cat readers to attach before streaming bytes
        time.sleep(0.2)

    def write_pane_bytes(self, rec_pane_id: str, data: bytes):
        entry = self.pane_map.get(rec_pane_id)
        if not entry:
            return
        _, _, fd = entry
        try:
            os.write(fd, data)
        except OSError:
            pass

    def handle_event(self, ev: dict):
        etype = ev.get("event")
        if etype == "window_created":
            rec_wid = ev["window_id"]
            if rec_wid not in self.win_map:
                self.pending_windows[rec_wid] = ev.get("window_name", "win")
        elif etype == "pane_created":
            rec_pid = ev["pane_id"]
            rec_wid = ev["window_id"]
            if rec_pid not in self.pane_map:
                if rec_wid in self.pending_windows:
                    wname = self.pending_windows.pop(rec_wid)
                    fifo, cmd = self._make_inert_pane_cmd(rec_pid)
                    res = self._tmux("new-window", "-t", self.play_session, "-n", wname, "-P", "-F", "#{window_id}\t#{pane_id}", cmd)
                    if res.returncode == 0 and "\t" in res.stdout:
                        live_wid, live_pid = res.stdout.strip().split("\t", 1)
                        self.win_map[rec_wid] = live_wid
                        self.pane_map[rec_pid] = (live_pid, fifo, self._open_fifo(fifo))
                elif rec_wid in self.win_map:
                    fifo, cmd = self._make_inert_pane_cmd(rec_pid)
                    res = self._tmux("split-window", "-t", self.win_map[rec_wid], "-P", "-F", "#{pane_id}", cmd)
                    if res.returncode == 0:
                        self.pane_map[rec_pid] = (res.stdout.strip(), fifo, self._open_fifo(fifo))
        elif etype == "pane_closed":
            rec_pid = ev["pane_id"]
            entry = self.pane_map.pop(rec_pid, None)
            if entry:
                live_pid, _, fd = entry
                try:
                    os.close(fd)
                except OSError:
                    pass
                self._tmux("kill-pane", "-t", live_pid)
        elif etype == "window_closed":
            rec_wid = ev["window_id"]
            live_wid = self.win_map.pop(rec_wid, None)
            if live_wid:
                self._tmux("kill-window", "-t", live_wid)
        elif etype == "window_switched":
            rec_wid = ev.get("window_id")
            if rec_wid in self.win_map:
                self._tmux("select-window", "-t", self.win_map[rec_wid])
        elif etype == "pane_focused":
            rec_pid = ev.get("pane_id")
            if rec_pid in self.pane_map:
                self._tmux("select-pane", "-t", self.pane_map[rec_pid][0])
        elif etype == "window_renamed":
            rec_wid = ev.get("window_id")
            if rec_wid in self.win_map:
                self._tmux("rename-window", "-t", self.win_map[rec_wid], ev.get("window_name", "win"))
        elif etype == "window_moved":
            rec_wid = ev.get("window_id")
            new_idx = ev.get("window_index")
            if rec_wid in self.win_map and new_idx is not None:
                self._tmux("move-window", "-s", self.win_map[rec_wid], "-t", f"{self.play_session}:{new_idx}")
        elif etype == "window_zoomed":
            rec_pid = ev.get("pane_id")
            if rec_pid in self.pane_map:
                self._tmux("resize-pane", "-Z", "-t", self.pane_map[rec_pid][0])
        elif etype == "layout_changed":
            rec_wid = ev.get("window_id")
            layout = ev.get("layout")
            if rec_wid in self.win_map:
                w = ev.get("width")
                h = ev.get("height")
                if w and h:
                    self._tmux("resize-window", "-t", self.win_map[rec_wid], "-x", str(w), "-y", str(h))
                if layout:
                    self._tmux("select-layout", "-t", self.win_map[rec_wid], layout)

    def teardown_session(self):
        for _, _, fd in self.pane_map.values():
            try:
                os.close(fd)
            except OSError:
                pass
        self.pane_map.clear()
        self.win_map.clear()
        self.pending_windows.clear()
        if self.created:
            self._tmux("kill-session", "-t", self.play_session)
            self.created = False

    def cleanup(self):
        self.teardown_session()
        if self.ctrl_fd >= 0:
            try:
                os.close(self.ctrl_fd)
            except OSError:
                pass
            self.ctrl_fd = -1
        if self.isolated:
            self._tmux("kill-server")
        shutil.rmtree(self.tmp_dir, ignore_errors=True)


def play_full_session(
    manifest: dict,
    layouts: list[dict],
    timeline: list,
    duration_ms: int,
    bundle_name: str,
    speed: float,
    start_ms: int,
    end_ms: int | None,
    interactive: bool,
    tmux_socket: str,
    keep_session: bool,
) -> int:
    if not layouts:
        sys.stderr.write("[error] Recording has no layout snapshots; falling back to single-terminal playback.\n")
        return play_single_terminal(manifest, timeline, duration_ms, bundle_name, speed, start_ms, end_ms, interactive)

    initial_snap = layouts[0]
    effective_end = end_ms if end_ms is not None else duration_ms
    session_name = manifest.get("session", "unknown")

    isolated = interactive and (not keep_session)
    recon = TmuxSessionReconstructor(tmux_socket, bundle_name, session_name, isolated=isolated)
    try:
        recon.setup_initial_layout(initial_snap)
        if interactive and isolated:
            recon.setup_interactive_controls()
            recon.update_status_bar(speed, start_ms, duration_ms, "PLAYING")
        elif not interactive:
            sys.stdout.write(f"Playback tmux session: {recon.play_session}\n")
            sys.stdout.flush()

        def seek_to(target_ms: int) -> int:
            recon.setup_initial_layout(initial_snap)
            idx = 0
            while idx < len(timeline) and timeline[idx][0] <= target_ms:
                _, kind, target, payload = timeline[idx]
                if kind == "event":
                    recon.handle_event(payload)
                else:
                    recon.write_pane_bytes(target, payload)
                idx += 1
            return idx

        stop_flag = threading.Event()

        def playback_loop():
            nonlocal speed
            pos_ms = start_ms
            idx = seek_to(start_ms) if start_ms > 0 else 0
            paused = False
            last_tick = time.monotonic()
            last_status_ts = 0.0

            while not stop_flag.is_set():
                now_wall = time.monotonic()
                if idx >= len(timeline) or pos_ms > effective_end:
                    if not interactive:
                        break
                    if not paused:
                        paused = True
                        recon.update_status_bar(speed, min(pos_ms, effective_end), duration_ms, "FINISHED")
                elif interactive and (now_wall - last_status_ts >= 0.4):
                    recon.update_status_bar(speed, pos_ms, duration_ms, "PAUSED" if paused else "PLAYING")
                    last_status_ts = now_wall

                if not paused and idx < len(timeline):
                    next_ts = timeline[idx][0]
                    if next_ts > effective_end:
                        pos_ms = effective_end
                        if not interactive:
                            break
                        paused = True
                        recon.update_status_bar(speed, pos_ms, duration_ms, "FINISHED")
                        continue

                    wait_s = max(0.0, (next_ts - pos_ms) / 1000.0 / speed)
                    slice_s = min(wait_s, 0.05) if interactive else wait_s
                    key = recon.poll_ctrl_key(slice_s) if interactive else (time.sleep(slice_s) or None)
                    now = time.monotonic()
                    if not paused:
                        pos_ms = min(next_ts, pos_ms + int((now - last_tick) * 1000.0 * speed))
                    last_tick = now

                    if key is None and pos_ms >= next_ts:
                        while idx < len(timeline) and timeline[idx][0] <= pos_ms and timeline[idx][0] <= effective_end:
                            _, kind, target, payload = timeline[idx]
                            if kind == "event":
                                recon.handle_event(payload)
                            else:
                                recon.write_pane_bytes(target, payload)
                            idx += 1
                        continue
                else:
                    key = recon.poll_ctrl_key(0.1) if interactive else None
                    last_tick = time.monotonic()

                if key == "QUIT":
                    if isolated:
                        recon._tmux("detach-client", "-s", recon.play_session)
                    break
                elif key == "SPACE":
                    paused = not paused
                    last_tick = time.monotonic()
                    recon.update_status_bar(speed, pos_ms, duration_ms, "PAUSED" if paused else "PLAYING")
                elif key == "UP":
                    speed = adjust_speed(speed, +1)
                    recon.update_status_bar(speed, pos_ms, duration_ms, "PAUSED" if paused else "PLAYING")
                elif key == "DOWN":
                    speed = adjust_speed(speed, -1)
                    recon.update_status_bar(speed, pos_ms, duration_ms, "PAUSED" if paused else "PLAYING")
                elif key == "ZERO":
                    speed = 1.0
                    recon.update_status_bar(speed, pos_ms, duration_ms, "PAUSED" if paused else "PLAYING")
                elif key == "LEFT":
                    pos_ms = max(0, pos_ms - 5000)
                    idx = seek_to(pos_ms)
                    recon.update_status_bar(speed, pos_ms, duration_ms, "PAUSED" if paused else "PLAYING")
                elif key == "RIGHT":
                    pos_ms = min(effective_end, pos_ms + 5000)
                    idx = seek_to(pos_ms)
                    recon.update_status_bar(speed, pos_ms, duration_ms, "PAUSED" if paused else "PLAYING")
                elif key == "HOME":
                    pos_ms = 0
                    idx = seek_to(0)
                    paused = False
                    recon.update_status_bar(speed, pos_ms, duration_ms, "PLAYING")
                elif key == "END":
                    pos_ms = effective_end
                    idx = seek_to(effective_end)
                    paused = True
                    recon.update_status_bar(speed, pos_ms, duration_ms, "FINISHED")

        if interactive and isolated:
            t = threading.Thread(target=playback_loop, daemon=True)
            t.start()
            attach_env = os.environ.copy()
            attach_env.pop("TMUX", None)
            attach_env.pop("TMUX_PANE", None)
            attach_env["TMUX_TMPDIR"] = recon.tmp_dir
            subprocess.run(
                ["tmux", "-f", "/dev/null", "-S", recon.socket, "attach-session", "-t", recon.play_session],
                env=attach_env,
                check=False,
            )
            stop_flag.set()
            t.join(timeout=1.0)
        else:
            playback_loop()
            if keep_session:
                time.sleep(0.25)
    finally:
        if not keep_session:
            recon.cleanup()
        else:
            # Close FDs but leave tmux session alive for inspection
            for _, _, fd in recon.pane_map.values():
                try:
                    os.close(fd)
                except OSError:
                    pass

    return 0


def main() -> int:
    ap = argparse.ArgumentParser(description="tmlog playback engine")
    ap.add_argument("bundle", help="Path to .tmlog bundle")
    ap.add_argument("--speed", type=float, default=1.0)
    ap.add_argument("--start-ms", type=int, default=0)
    ap.add_argument("--end-ms", type=int, default=None)
    ap.add_argument("--pane", default=None)
    ap.add_argument("--window", default=None)
    ap.add_argument("--mode", choices=["auto", "single", "session"], default="auto")
    ap.add_argument("--tmux-socket", default="")
    ap.add_argument("--no-interactive", action="store_true")
    ap.add_argument("--keep-session", action="store_true")
    args = ap.parse_args()

    manifest, layouts, timeline, duration_ms = build_timeline(args.bundle, args.pane, args.window)
    bundle_name = os.path.basename(os.path.normpath(args.bundle))
    interactive = (not args.no_interactive) and sys.stdin.isatty()

    mode = args.mode
    if mode == "auto":
        if args.pane is not None or manifest.get("recording_mode") == "single-pane":
            mode = "single"
        else:
            mode = "session"

    if mode == "single":
        return play_single_terminal(
            manifest, timeline, duration_ms, bundle_name,
            args.speed, args.start_ms, args.end_ms, interactive,
        )
    else:
        return play_full_session(
            manifest, layouts, timeline, duration_ms, bundle_name,
            args.speed, args.start_ms, args.end_ms, interactive,
            args.tmux_socket, args.keep_session,
        )


if __name__ == "__main__":
    raise SystemExit(main())

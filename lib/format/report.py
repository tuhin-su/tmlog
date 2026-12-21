#!/usr/bin/env python3
"""Export a .tmlog recording bundle into a single chronological Markdown report."""

import json
import os
import re
import struct
import sys
from datetime import datetime, timedelta

MAGIC = b"TMLOGSTR\x01\x00\x00\x00\x00\x00\x00\x00"
FRAME_HDR = struct.Struct("<QI")

# Match ANSI CSI, OSC, and 2-byte ESC sequences
ANSI_RE = re.compile(
    r"\x1b\[[0-9;?]*[ -/]*[@-~]"
    r"|\x1b\][^\x07\x1b]*(?:\x07|\x1b\\)"
    r"|\x1b[@-Z\\-_]"
)


def fmt_ms(ms: int) -> str:
    ms = max(0, int(ms))
    sec, rem = divmod(ms, 1000)
    h, sec = divmod(sec, 3600)
    m, s = divmod(sec, 60)
    return f"{h:02d}:{m:02d}:{s:02d}.{rem:03d}"


def clean_terminal_text(raw: bytes) -> str:
    text = raw.decode("utf-8", errors="replace")
    text = ANSI_RE.sub("", text)
    text = text.replace("\r\n", "\n")
    # Handle bare carriage returns (progress bars / prompt redraws)
    lines = []
    for line in text.split("\n"):
        if "\r" in line:
            line = line.rsplit("\r", 1)[-1]
        # Strip remaining ASCII control chars except tab
        line = "".join(ch for ch in line if ch == "\t" or ord(ch) >= 32)
        lines.append(line)
    cleaned = "\n".join(lines).strip("\n")
    return cleaned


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


def load_events(path: str) -> list[tuple[int, str, str, dict]]:
    out = []
    if not os.path.isfile(path):
        return out
    with open(path, "r", encoding="utf-8", errors="replace") as f:
        for line in f:
            line = line.strip()
            if not line:
                continue
            try:
                ev = json.loads(line)
                ts_ms = int(ev.get("ts_ms", 0))
                out.append((ts_ms, "event", ev.get("event", "event"), ev))
            except Exception:
                continue
    return out


def format_event_summary(ev: dict) -> str:
    etype = ev.get("event", "unknown")
    if etype == "pane_created":
        return f"Pane `{ev.get('pane_id')}` created in Window `{ev.get('window_index')}` ({ev.get('width')}x{ev.get('height')})"
    if etype == "pane_closed":
        return f"Pane `{ev.get('pane_id')}` closed"
    if etype == "pane_focused":
        return f"Active pane switched to `{ev.get('pane_id')}`"
    if etype == "pane_resized":
        return f"Pane `{ev.get('pane_id')}` resized/moved to `{ev.get('width')}x{ev.get('height')}` at `({ev.get('left')},{ev.get('top')})`"
    if etype == "window_created":
        return f"Window `{ev.get('window_index')}` (`{ev.get('window_name')}`) created"
    if etype == "window_closed":
        return f"Window `{ev.get('window_index')}` closed"
    if etype == "window_switched":
        return f"Switched to Window `{ev.get('window_id')}`"
    if etype == "window_renamed":
        return f"Window `{ev.get('window_id')}` renamed to `{ev.get('window_name')}`"
    if etype == "window_moved":
        return f"Window `{ev.get('window_id')}` moved to index `{ev.get('window_index')}`"
    if etype == "window_zoomed":
        state = "zoomed" if ev.get("zoomed") else "unzoomed"
        return f"Pane `{ev.get('pane_id')}` {state}"
    if etype == "layout_changed":
        return f"Window `{ev.get('window_id')}` layout changed (`{ev.get('width')}x{ev.get('height')}`)"
    if etype == "session_terminated":
        return "tmux session terminated"
    return f"Event `{etype}`"


def main() -> int:
    if len(sys.argv) < 3:
        sys.stderr.write("Usage: report.py <bundle_path> <output_md_path>\n")
        return 2

    bundle_path = sys.argv[1]
    out_path = sys.argv[2]

    with open(os.path.join(bundle_path, "manifest.json"), "r", encoding="utf-8") as f:
        manifest = json.load(f)

    pane_meta = {p["pane_id"]: p for p in manifest.get("panes", [])}
    timeline = []
    for s in manifest.get("streams", []):
        stream_file = os.path.join(bundle_path, s["file"])
        timeline.extend(load_stream_frames(stream_file, s["pane_id"]))
    timeline.extend(load_events(os.path.join(bundle_path, "events.jsonl")))

    timeline.sort(key=lambda item: (item[0], 0 if item[1] == "event" else 1))

    # Coalesce contiguous data chunks from the same pane within 2000ms
    blocks = []
    cur_pane = None
    cur_start_ms = 0
    cur_last_ms = 0
    cur_buf = bytearray()

    def flush_buf():
        nonlocal cur_pane, cur_buf
        if cur_pane is not None and cur_buf:
            text = clean_terminal_text(bytes(cur_buf))
            if text:
                blocks.append(("data", cur_start_ms, cur_last_ms, cur_pane, text))
        cur_pane = None
        cur_buf = bytearray()

    for ts_ms, kind, target, payload in timeline:
        if kind == "event":
            flush_buf()
            blocks.append(("event", ts_ms, ts_ms, target, payload))
        else:
            if cur_pane == target and (ts_ms - cur_last_ms) <= 2000:
                cur_last_ms = ts_ms
                cur_buf.extend(payload)
            else:
                flush_buf()
                cur_pane = target
                cur_start_ms = ts_ms
                cur_last_ms = ts_ms
                cur_buf.extend(payload)
    flush_buf()

    duration_ms = int(manifest.get("duration_ms", 0))
    if timeline:
        duration_ms = max(duration_ms, timeline[-1][0])

    started_dt = None
    try:
        started_dt = datetime.fromisoformat(manifest.get("started_at", ""))
    except Exception:
        pass

    lines = []
    lines.append(f"# tmlog Session Report: {manifest.get('bundle_name', os.path.basename(bundle_path))}")
    lines.append("")
    lines.append("> [!NOTE]")
    lines.append("> Generated by `tmlog`. Terminal output may contain sensitive data. Feel free to edit or annotate this Markdown file.")
    lines.append("")
    lines.append("## Session Metadata")
    lines.append("")
    lines.append("| Field | Value |")
    lines.append("|---|---|")
    lines.append(f"| Recording ID | `{manifest.get('recording_id', '')}` |")
    lines.append(f"| Session | `{manifest.get('session', '')}` (`{manifest.get('session_id', '')}`) |")
    lines.append(f"| Mode | `{manifest.get('recording_mode', '')}` |")
    lines.append(f"| Status | `{manifest.get('status', '')}` |")
    lines.append(f"| Started At | `{manifest.get('started_at', '')}` |")
    lines.append(f"| Ended At | `{manifest.get('ended_at') or 'N/A'}` |")
    lines.append(f"| Duration | `{fmt_ms(duration_ms)}` |")
    lines.append(f"| Windows | {len(manifest.get('windows', []))} |")
    lines.append(f"| Panes | {len(manifest.get('panes', []))} |")
    lines.append("")
    lines.append("## Chronological Timeline")
    lines.append("")

    if not blocks:
        lines.append("_No terminal output or events recorded._")
        lines.append("")
    else:
        for b_kind, ts_start, ts_end, target, content in blocks:
            wall_str = ""
            if started_dt is not None:
                wall_str = f" ({(started_dt + timedelta(milliseconds=ts_start)).strftime('%H:%M:%S')})"
            if b_kind == "event":
                lines.append(f"- **`[{fmt_ms(ts_start)}]`{wall_str}** — {format_event_summary(content)}")
            else:
                pm = pane_meta.get(target, {})
                win_label = pm.get("window_index", "?")
                lines.append("")
                lines.append(f"### `[{fmt_ms(ts_start)}]`{wall_str} Window `{win_label}` — Pane `{target}`")
                lines.append("")
                # Choose fence that doesn't collide with backticks inside content
                fence = "````" if "```" in content else "```"
                lines.append(f"{fence}text")
                lines.append(content)
                lines.append(fence)
                lines.append("")

    out_dir = os.path.dirname(os.path.abspath(out_path))
    if out_dir and not os.path.isdir(out_dir):
        os.makedirs(out_dir, mode=0o700, exist_ok=True)

    tmp_path = f"{out_path}.tmp.{os.getpid()}"
    fd = os.open(tmp_path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    try:
        os.write(fd, ("\n".join(lines).rstrip() + "\n").encode("utf-8"))
    finally:
        os.close(fd)
    os.chmod(tmp_path, 0o600)
    os.replace(tmp_path, out_path)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

#!/usr/bin/env python3
"""Binary-safe, monotonic-timestamped pane stream writer for tmlog."""

import os
import signal
import struct
import sys
import time

MAGIC_HEADER = b"TMLOGSTR\x01\x00\x00\x00\x00\x00\x00\x00"
FRAME_HDR = struct.Struct("<QI")


def main() -> int:
    if len(sys.argv) < 3:
        sys.stderr.write("Usage: stream_writer.py <stream_bin_path> <start_mono_ns>\n")
        return 2

    stream_path = sys.argv[1]
    start_mono_ns = int(sys.argv[2])

    running = True

    def _stop(_signum, _frame):
        nonlocal running
        running = False

    signal.signal(signal.SIGTERM, _stop)
    signal.signal(signal.SIGINT, _stop)

    flags = os.O_WRONLY | os.O_CREAT | os.O_APPEND
    fd = os.open(stream_path, flags, 0o600)
    try:
        os.chmod(stream_path, 0o600)
        if os.fstat(fd).st_size == 0:
            os.write(fd, MAGIC_HEADER)

        stdin_fd = sys.stdin.fileno()
        while running:
            try:
                chunk = os.read(stdin_fd, 65536)
            except InterruptedError:
                continue
            if not chunk:
                break

            offset_ms = max(0, (time.monotonic_ns() - start_mono_ns) // 1_000_000)
            frame = FRAME_HDR.pack(offset_ms, len(chunk)) + chunk
            view = memoryview(frame)
            written = 0
            while written < len(view):
                try:
                    n = os.write(fd, view[written:])
                    written += n
                except InterruptedError:
                    continue
    finally:
        os.close(fd)

    return 0


if __name__ == "__main__":
    raise SystemExit(main())

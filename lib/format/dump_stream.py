#!/usr/bin/env python3
"""Dump raw terminal payload bytes from a tmlog stream .bin file to stdout."""

import os
import struct
import sys

MAGIC = b"TMLOGSTR\x01\x00\x00\x00\x00\x00\x00\x00"
FRAME_HDR = struct.Struct("<QI")


def main() -> int:
    if len(sys.argv) < 2:
        return 0
    path = sys.argv[1]
    if not os.path.isfile(path):
        return 0

    size = os.path.getsize(path)
    out_fd = sys.stdout.fileno()
    with open(path, "rb") as f:
        hdr = f.read(len(MAGIC))
        if hdr != MAGIC:
            return 0
        offset = len(MAGIC)
        while offset + FRAME_HDR.size <= size:
            raw = f.read(FRAME_HDR.size)
            if len(raw) < FRAME_HDR.size:
                break
            _ts_ms, length = FRAME_HDR.unpack(raw)
            if offset + FRAME_HDR.size + length > size:
                break
            payload = f.read(length)
            if len(payload) < length:
                break
            view = memoryview(payload)
            written = 0
            while written < len(view):
                try:
                    written += os.write(out_fd, view[written:])
                except InterruptedError:
                    continue
            offset += FRAME_HDR.size + length
    return 0


if __name__ == "__main__":
    raise SystemExit(main())

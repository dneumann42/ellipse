#!/usr/bin/env python3
"""Fake ellipse-overlay helper for tests: speaks ellipse-overlay/4,
logs every mkConfigure spec (JSON lines) to $FAKE_OVERLAY_LOG, answers
status=positioned, discards frames, exits on mkQuit/EOF."""
import json
import os
import struct
import sys

MAGIC = 0x50534C45
VERSION = (1 << 16) | 3
HEADER = struct.Struct("<IIIHHI")
K_HELLO, K_CONFIGURE, K_FRAME, K_CURSOR, K_QUIT, K_WINDOW_ACTION = 0, 1, 2, 3, 8, 10


def encode_text(text):
    data = text.encode()
    return struct.pack("<I", len(data)) + data


def decode_text(payload):
    (n,) = struct.unpack_from("<I", payload, 0)
    return payload[4:4 + n].decode()


def send(kind, payload=b""):
    sys.stdout.buffer.write(HEADER.pack(MAGIC, VERSION, 0, kind, 0, len(payload)) + payload)
    sys.stdout.buffer.flush()


def read_exact(n):
    data = b""
    while len(data) < n:
        chunk = sys.stdin.buffer.read(n - len(data))
        if not chunk:
            return None
        data += chunk
    return data


def main():
    log_path = os.environ.get("FAKE_OVERLAY_LOG") or "/tmp/fake-overlay-spec.log"
    report_resize = True
    spec = {}
    send(K_HELLO, encode_text("ellipse-overlay/4"))
    while True:
        header = read_exact(HEADER.size)
        if header is None:
            return
        magic, _ver, _seq, kind, _zero, length = HEADER.unpack(header)
        assert magic == MAGIC, hex(magic)
        payload = read_exact(length) if length else b""
        if payload is None:
            return
        if kind == K_QUIT:
            return
        if kind == K_CONFIGURE:
            spec = json.loads(decode_text(payload))
            if log_path:
                with open(log_path, "a") as fh:
                    fh.write(json.dumps(spec) + "\n")
            send(K_CONFIGURE, encode_text(json.dumps(
                {"placement": 2, "detail": "fake positioned"})))
        elif kind in (K_FRAME, K_CURSOR, K_WINDOW_ACTION):
            if kind == K_FRAME and report_resize and spec.get("windowed"):
                report_resize = False
                send(K_CONFIGURE, encode_text(json.dumps(
                    {"placement": 2, "detail": "fake positioned",
                     "width": 430, "height": 310})))
            if kind == K_WINDOW_ACTION and log_path:
                with open(log_path, "a") as fh:
                    fh.write(json.dumps({"windowAction": decode_text(payload)}) + "\n")
        else:
            raise AssertionError(f"unexpected kind {kind}")


if __name__ == "__main__":
    main()

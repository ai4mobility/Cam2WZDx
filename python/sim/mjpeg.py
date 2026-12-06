"""MJPEG multipart parser.

Python port of the state machine used by the earlier ESP32 adapter: find a JPEG
SOI (FFD8), honor Content-Length when a part header provided one, otherwise scan
for EOI (FFD9). Boundary text is ignored. This is what the grab helper and the
tests use; the phone app has its own Dart port of the same idea.
"""
from __future__ import annotations


class PyParser:
    def __init__(self, cap: int, on_frame):
        self.cap = cap
        self.on_frame = on_frame
        self.frames = 0
        self.oversize = 0
        self.bad_tail = 0
        self.reset()

    def reset(self):
        self.buf = bytearray()
        self.state = 0
        self.cl = -1
        self.rem = 0
        self.prev = 0
        self.line = bytearray()

    def _emit(self):
        if len(self.buf) >= 4 and self.buf[-2:] == b"\xff\xd9":
            self.frames += 1
            self.on_frame(bytes(self.buf))
        else:
            self.bad_tail += 1
        self.buf = bytearray()
        self.state = 0
        self.cl = -1
        self.prev = 0
        self.line = bytearray()

    def feed(self, data: bytes):
        i = 0
        d = data
        while i < len(d):
            if self.state == 0:
                b = d[i]
                i += 1
                if self.prev == 0xFF and b == 0xD8:
                    self.buf = bytearray(b"\xff\xd8")
                    if 2 < self.cl <= self.cap:
                        self.state, self.rem = 1, self.cl - 2
                    elif self.cl > self.cap:
                        self.oversize += 1
                        self.buf = bytearray()
                        self.cl = -1
                        self.prev = 0
                        continue
                    else:
                        self.state = 2
                    self.prev = 0
                    self.line = bytearray()
                    continue
                if b == 10:
                    s = self.line.decode(errors="replace")
                    if s.startswith("--"):
                        self.cl = -1
                    elif s.lower().startswith("content-length:"):
                        try:
                            self.cl = int(s[15:].strip())
                        except ValueError:
                            pass
                    self.line = bytearray()
                elif b != 13 and len(self.line) < 159:
                    self.line.append(b)
                self.prev = b
            elif self.state == 1:
                take = min(len(d) - i, self.rem)
                self.buf += d[i : i + take]
                i += take
                self.rem -= take
                if self.rem == 0:
                    self._emit()
            else:
                b = d[i]
                i += 1
                if len(self.buf) >= self.cap:
                    self.oversize += 1
                    self.reset()
                    continue
                self.buf.append(b)
                if self.prev == 0xFF and b == 0xD9:
                    self._emit()
                    continue
                self.prev = b

    def stats(self):
        return {"frames": self.frames, "oversize": self.oversize, "bad_tail": self.bad_tail}


def grab_jpegs(host: str, port: int, n: int, timeout: float = 8.0, path: str = "/") -> list[bytes]:
    """Open the live-view socket and return `n` JPEG bodies. Closes the socket."""
    import socket
    import time

    frames: list[bytes] = []
    parser = PyParser(2_000_000, frames.append)
    sock = socket.create_connection((host, port), timeout=5)
    try:
        sock.sendall(
            f"GET {path} HTTP/1.1\r\nHost: {host}\r\nConnection: close\r\n\r\n".encode()
        )
        sock.settimeout(1.0)
        deadline = time.time() + timeout
        while len(frames) < n and time.time() < deadline:
            try:
                chunk = sock.recv(65536)
            except socket.timeout:
                continue
            if not chunk:
                break
            parser.feed(chunk)
        return frames[:n]
    finally:
        sock.close()

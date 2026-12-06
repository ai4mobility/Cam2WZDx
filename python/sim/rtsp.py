"""Small RTSP server for the dashcam simulator.

Newer Novatek firmware and many other dashcams give live view as RTSP (H.264
video) instead of MJPEG. This server plays a pre-encoded H.264 file in a loop so
the app's RTSP path can be tested on a laptop without an encoder at run time.

Scope, on purpose small:
  * RTP over the RTSP TCP connection only (Transport: RTP/AVP/TCP;interleaved).
  * H.264 only, packetized per RFC 6184 (single NAL units and FU-A fragments).
  * Playback starts in the middle of a group of pictures, like a real camera,
    so a client has to wait for the next key frame.

Make a clip with python/sim/make_h264.py.
"""
from __future__ import annotations

import asyncio
import base64
import random
import struct
import urllib.parse
from pathlib import Path

MTU = 1400


def split_nals(data: bytes) -> list[bytes]:
    """NAL units of an Annex B stream, without their start codes."""
    out, i, n = [], 0, len(data)
    start = -1
    while i + 3 <= n:
        if data[i] == 0 and data[i + 1] == 0 and data[i + 2] == 1:
            if start >= 0:
                end = i - 1 if i > 0 and data[i - 1] == 0 else i
                out.append(data[start:end])
            start = i + 3
            i += 3
        else:
            i += 1
    if start >= 0:
        out.append(data[start:])
    return [x for x in out if x]


def access_units(nals: list[bytes]) -> list[list[bytes]]:
    """Group NAL units into pictures. A picture starts at the first SPS/PPS/SEI/AUD
    after a slice, or at a slice whose first macroblock is 0."""
    units: list[list[bytes]] = []
    cur: list[bytes] = []
    has_slice = False
    for nal in nals:
        t = nal[0] & 0x1F
        is_slice = t in (1, 5)
        first_mb0 = is_slice and len(nal) > 1 and (nal[1] & 0x80) != 0
        if has_slice and (t in (6, 7, 8, 9) or first_mb0):
            units.append(cur)
            cur, has_slice = [], False
        cur.append(nal)
        has_slice = has_slice or is_slice
    if cur:
        units.append(cur)
    return units


class H264File:
    def __init__(self, path: str | Path, fps: float = 15.0):
        self.path = Path(path)
        self.fps = fps
        nals = split_nals(self.path.read_bytes())
        self.sps = next((n for n in nals if n[0] & 0x1F == 7), None)
        self.pps = next((n for n in nals if n[0] & 0x1F == 8), None)
        if self.sps is None or self.pps is None:
            raise ValueError(f"{path}: no SPS/PPS found; is this an Annex B H.264 file?")
        self.units = access_units(nals)
        self.key_idx = [i for i, u in enumerate(self.units) if any(n[0] & 0x1F == 5 for n in u)]

    def sdp(self, host: str) -> str:
        sprop = base64.b64encode(self.sps).decode() + "," + base64.b64encode(self.pps).decode()
        plid = self.sps[1:4].hex()
        return (
            "v=0\r\n"
            f"o=- 0 0 IN IP4 {host}\r\n"
            "s=Cam2WZDx dashcam simulator\r\n"
            "t=0 0\r\n"
            "a=control:*\r\n"
            "m=video 0 RTP/AVP 96\r\n"
            "a=rtpmap:96 H264/90000\r\n"
            f"a=fmtp:96 packetization-mode=1;profile-level-id={plid};sprop-parameter-sets={sprop}\r\n"
            "a=control:trackID=0\r\n"
        )


def rtp_packets(nal: bytes, seq: int, ts: int, ssrc: int, last_in_frame: bool) -> tuple[list[bytes], int]:
    """RTP packets for one NAL unit. Returns (packets, next sequence number)."""
    out = []

    def header(marker: bool) -> bytes:
        nonlocal seq
        h = struct.pack("!BBHII", 0x80, (0x80 if marker else 0) | 96, seq & 0xFFFF, ts & 0xFFFFFFFF, ssrc)
        seq += 1
        return h

    if len(nal) <= MTU:
        out.append(header(last_in_frame) + nal)
        return out, seq
    indicator = (nal[0] & 0xE0) | 28
    ntype = nal[0] & 0x1F
    body = nal[1:]
    chunks = [body[i:i + MTU - 2] for i in range(0, len(body), MTU - 2)]
    for k, chunk in enumerate(chunks):
        fu = ntype | (0x80 if k == 0 else 0) | (0x40 if k == len(chunks) - 1 else 0)
        out.append(header(last_in_frame and k == len(chunks) - 1) + bytes([indicator, fu]) + chunk)
    return out, seq


class RtspServer:
    def __init__(self, video: H264File, paths: tuple[str, ...] = ("/live", "/xxx.mov", "/"), verbose: bool = False):
        self.video = video
        self.paths = paths
        self.verbose = verbose
        self.stats = {"clients": 0, "frames_sent": 0, "described": 0}

    async def handle(self, r: asyncio.StreamReader, w: asyncio.StreamWriter):
        peer = w.get_extra_info("peername")
        self.stats["clients"] += 1
        session = f"{random.randrange(10**7, 10**8)}"
        play: asyncio.Task | None = None
        setup_ok = False
        try:
            while True:
                line = await asyncio.wait_for(r.readline(), 30)
                if not line:
                    break
                if line in (b"\r\n", b"\n"):
                    continue
                parts = line.decode(errors="replace").split()
                if len(parts) < 2:
                    break
                method, url = parts[0], parts[1]
                headers = {}
                while True:
                    h = await asyncio.wait_for(r.readline(), 10)
                    if h in (b"\r\n", b"\n", b""):
                        break
                    k, _, v = h.decode(errors="replace").partition(":")
                    headers[k.strip().lower()] = v.strip()
                cseq = headers.get("cseq", "0")
                if self.verbose:
                    print(f"[rtsp] {peer[0]} {method} {url}")

                def reply(code: int, reason: str, extra: str = "", body: str = "") -> None:
                    head = f"RTSP/1.0 {code} {reason}\r\nCSeq: {cseq}\r\nServer: cam2wzdx-sim\r\n{extra}"
                    if body:
                        head += f"Content-Length: {len(body.encode())}\r\n"
                    w.write((head + "\r\n" + body).encode())

                path = urllib.parse.urlsplit(url).path or "/"
                base_path = path.split("/trackID", 1)[0].rstrip("/") or "/"
                if method != "OPTIONS" and base_path not in self.paths:
                    reply(404, "Not Found")
                    await w.drain()
                    continue
                if method == "OPTIONS":
                    reply(200, "OK", "Public: OPTIONS, DESCRIBE, SETUP, PLAY, TEARDOWN\r\n")
                elif method == "DESCRIBE":
                    self.stats["described"] += 1
                    host = urllib.parse.urlsplit(url).hostname or "127.0.0.1"
                    base = url.rstrip("/") + "/"
                    reply(200, "OK", f"Content-Base: {base}\r\nContent-Type: application/sdp\r\n", self.video.sdp(host))
                elif method == "SETUP":
                    transport = headers.get("transport", "")
                    if "TCP" not in transport.upper():
                        reply(461, "Unsupported Transport")
                    else:
                        setup_ok = True
                        reply(200, "OK", f"Transport: RTP/AVP/TCP;unicast;interleaved=0-1\r\nSession: {session};timeout=60\r\n")
                elif method == "PLAY":
                    if not setup_ok:
                        reply(455, "Method Not Valid In This State")
                    else:
                        reply(200, "OK", f"Session: {session}\r\nRange: npt=0.000-\r\n")
                        await w.drain()
                        if play is None:
                            play = asyncio.ensure_future(self._play(w))
                elif method == "TEARDOWN":
                    reply(200, "OK", f"Session: {session}\r\n")
                    await w.drain()
                    break
                else:
                    reply(501, "Not Implemented")
                await w.drain()
        except (asyncio.TimeoutError, ConnectionError, OSError):
            pass
        finally:
            if play is not None:
                play.cancel()
            try:
                w.close()
            except Exception:
                pass

    async def _play(self, w: asyncio.StreamWriter):
        v = self.video
        seq, ts, ssrc = random.randrange(0, 65535), random.randrange(0, 2**31), random.randrange(1, 2**31)
        step = int(90000 / v.fps)
        # Start a few pictures after a key frame, like a camera that is already recording.
        i = (v.key_idx[0] + 3) % len(v.units) if v.key_idx else 0
        loop = asyncio.get_running_loop()
        t_next = loop.time()
        try:
            while True:
                unit = v.units[i]
                for k, nal in enumerate(unit):
                    packets, seq = rtp_packets(nal, seq, ts, ssrc, k == len(unit) - 1)
                    for p in packets:
                        w.write(b"$\x00" + struct.pack("!H", len(p)) + p)
                await w.drain()
                self.stats["frames_sent"] += 1
                ts += step
                i = (i + 1) % len(v.units)
                t_next += 1.0 / v.fps
                delay = t_next - loop.time()
                if delay > 0:
                    await asyncio.sleep(delay)
                else:
                    t_next = loop.time()
        except (asyncio.CancelledError, ConnectionError, OSError):
            pass

#!/usr/bin/env python3
"""Representative dashcam simulator modeled on a Viofo A229 Pro (Novatek-based) — runs on a Mac.

What it emulates (sources + confidence in simulator/SOURCES.md):
  * MJPEG live view on :8192, multipart/x-mixed-replace, parts delimited by "--arflebarfle"
    (Novatek community code), each with Content-Type + Content-Length headers.
  * Novatek "netapp" HTTP command API on :80  ->  /?custom=1&cmd=<id>[&par=<n>][&str=<s>]
    XML replies <?xml ...?><Function><Cmd>id</Cmd><Status>n</Status>...</Function>
    implemented: 3016 heartbeat, 3014 status table, 3012 FW version, 2001 record on/off,
    3001 mode (0 photo /1 movie /2 playback), 2015 live view start/stop, 2019 live-view URL,
    3015 file list, 3017 free space, 3024 card status, 3029 SSID/pass, 3023 remove last user.
  * One live-view client at a time (Novatek: "only one user can connect at the same time").
    What the real camera does to a 2nd stream client is NOT documented -> --second-client reject|kick.
  * Command server fragility: >3 concurrent HTTP connections get reset (viofosync observation).
  * Live view is low-res (~480p per DashCamTalk) and laggy; optional 2.4 GHz-like bandwidth cap.
  * Optional dashcam-style burned-in stamp (date/time, speed, GPS).

Footage: CMU ROADWork dashcam clips (ODC-By 1.0) listed in footage/playlist.json.
Test instrumentation (not a real-dashcam behaviour, on by default, --no-tag to disable): each JPEG
carries a COM segment "SIMTAG clip=c03 t=12.47 frame=1234" so the scorer can join frames to ground truth.

Other dashcam families (--family), so the app's auto-detect can be tested without hardware:
  novatek       (default) command API + MJPEG live view, as described above
  novatek-rtsp  command API, but cmd 2019 points to an RTSP (H.264) live view and there is no MJPEG
  blackvue      /Config/version.bin and /blackvue_live.cgi on the command port (stream format is a guess)
  mjpeg-only    MJPEG live view and nothing else
  rtsp-only     RTSP live view and nothing else
  closed        a web server that answers 404 to everything (a dashcam with no usable interface)

Usage:  python simulator/dashcam_sim.py --cmd-port 80 --stream-port 8192
        (on macOS 10.14+ a normal user may bind port 80; otherwise use --cmd-port 8080)
"""
from __future__ import annotations

import argparse, asyncio, collections, datetime as dt, json, os, random, threading, time, urllib.parse
from pathlib import Path

import cv2
import numpy as np

try:
    from synthetic import render_scene
    from rtsp import H264File, RtspServer
except ImportError:  # loaded as the sim package rather than a script
    from sim.synthetic import render_scene
    from sim.rtsp import H264File, RtspServer

KIT = Path(__file__).resolve().parent.parent
BOUNDARY = "arflebarfle"


# ----------------------------------------------------------------------------- frames
class FrameSource(threading.Thread):
    """Plays the playlist in real time at --fps, producing JPEG live-view frames."""

    def __init__(self, a):
        super().__init__(daemon=True)
        self.a = a
        if getattr(a, "video", None):      # one video file, no playlist needed
            pl = {"clips": [{"id": Path(a.video).stem[:24], "file": str(Path(a.video).resolve()), "scene": "file"}]}
        else:
            pl = json.load(open(a.playlist))
        base = Path(a.playlist).parent
        self.clips = []
        for c in pl["clips"]:
            raw = c.get("file") or "synthetic"
            path = "" if raw == "synthetic" else str(base / raw)
            scene = c.get("scene")
            if a.scene:
                scene = a.scene
            if scene in (None, "", "file"):
                scene = "file"
            if scene == "file" and (not path or not os.path.exists(path)):
                print(f"[sim] missing footage for {c['id']} ({path or raw}); drawing synthetic cones")
                scene = "cones"
            self.clips.append(
                {
                    "id": c["id"],
                    "path": path,
                    "gps": c.get("gps"),
                    "scene": scene,
                    "duration_s": float(c.get("duration_s") or 30),
                }
            )
        if a.start_clip:
            ids = [c["id"] for c in self.clips]
            k = ids.index(a.start_clip)
            self.clips = self.clips[k:] + self.clips[:k]
        self.cond = threading.Condition()
        self.history = collections.deque(maxlen=max(2, int(a.fps * (a.latency_ms / 1000.0 + 2))))
        self.seq = 0
        self.done = False
        self.recording = True
        self.speed_kmh = 0.0
        self.go = threading.Event()
        if not a.wait_for_client:
            self.go.set()

    def stamp(self, img, gps, t_wall):
        h, w = img.shape[:2]
        txt = t_wall.strftime("%Y/%m/%d %H:%M:%S")
        sp = f"{self.speed_kmh:3.0f}KM/H"
        g = f"N{abs(gps[0]):.5f} {'W' if gps[1] < 0 else 'E'}{abs(gps[1]):.5f}" if gps else "GPS --"
        s = f"{txt}  {sp}  {g}  VIOFO-SIM"
        fs = h / 900.0
        cv2.putText(img, s, (int(0.012 * w), h - int(0.025 * h)), cv2.FONT_HERSHEY_SIMPLEX, fs, (0, 0, 0), 4, cv2.LINE_AA)
        cv2.putText(img, s, (int(0.012 * w), h - int(0.025 * h)), cv2.FONT_HERSHEY_SIMPLEX, fs, (255, 255, 255), 1, cv2.LINE_AA)

    def encode(self, img, tag):
        ok, jpg = cv2.imencode(".jpg", img, [cv2.IMWRITE_JPEG_QUALITY, self.a.jpeg_quality])
        b = jpg.tobytes()
        if self.a.tag and tag:
            com = tag.encode()
            seg = b"\xff\xfe" + (len(com) + 2).to_bytes(2, "big") + com
            b = b[:2] + seg + b[2:]          # COM right after SOI
        return b

    def _emit(self, img, cid, gps, t_clip, t_next, period):
        if self.a.overlay:
            self.stamp(img, gps, dt.datetime.now())
        self.seq += 1
        jpg = self.encode(img, f"SIMTAG clip={cid} t={t_clip:.2f} frame={self.seq}")
        with self.cond:
            self.history.append((time.monotonic(), self.seq, jpg, cid, t_clip))
            self.cond.notify_all()
        t_next += period
        delay = t_next - time.monotonic()
        if delay > 0:
            time.sleep(delay)
        else:
            t_next = time.monotonic()
        return t_next

    def run(self):
        period = 1.0 / self.a.fps
        self.go.wait()
        t_next = time.monotonic()
        start_at = max(0.0, float(self.a.start_at or 0.0))   # first clip of the first pass only
        while True:
            for clip in self.clips:
                cid, gps, scene = clip["id"], clip["gps"], clip["scene"]
                self.speed_kmh = random.uniform(25, 55)
                if scene == "file":
                    cap = cv2.VideoCapture(clip["path"])
                    src_fps = cap.get(cv2.CAP_PROP_FPS) or 30.0
                    n_src = int(cap.get(cv2.CAP_PROP_FRAME_COUNT) or 0)
                    t_clip, start_at = start_at, 0.0
                    src_idx = -1
                    frame = None
                    while True:
                        want = int(t_clip * src_fps)
                        if n_src and want >= n_src:
                            break
                        while src_idx < want:
                            ok, f = cap.read()
                            if not ok:
                                frame = None
                                break
                            frame, src_idx = f, src_idx + 1
                        if frame is None:
                            break
                        img = cv2.resize(frame, (self.a.width, self.a.height), interpolation=cv2.INTER_AREA)
                        t_next = self._emit(img, cid, gps, t_clip, t_next, period)
                        t_clip += period
                    cap.release()
                else:
                    t_clip = 0.0
                    while t_clip < clip["duration_s"]:
                        img = render_scene(scene, self.a.width, self.a.height, t_clip)
                        t_next = self._emit(img, cid, gps, t_clip, t_next, period)
                        t_clip += period
            if not self.a.loop:
                self.done = True
                with self.cond:
                    self.cond.notify_all()
                return

    def latest_due(self, after_seq):
        """Newest frame that is at least latency_ms old and newer than after_seq (models encoder+Wi-Fi lag)."""
        cutoff = time.monotonic() - self.a.latency_ms / 1000.0
        with self.cond:
            for item in reversed(self.history):
                if item[0] <= cutoff:
                    return item if item[1] > after_seq else None
        return None


# ----------------------------------------------------------------------------- state
class Cam:
    def __init__(self, a, src: FrameSource):
        self.a, self.src = a, src
        self.mode = 1            # 0 photo, 1 movie, 2 playback
        self.liveview = True
        self.stream_writer: asyncio.StreamWriter | None = None
        self.stream_peer = None
        self.kick_event: asyncio.Event | None = None
        self.cmd_conns = 0
        self.stats = collections.Counter()
        self.settings = {  # A229P command ids (viofosync command_map.json, from the VIOFO app); values = option index
            2002: 0, 2003: 1, 2004: 1, 2005: 6, 2006: 0, 2007: 1, 2008: 1, 2011: 2, 2012: 1, 2016: 0,
            3007: 0, 3008: 0, 9094: 0}
        self.files = self._files()

    def _files(self):
        out, t0 = [], dt.datetime(2026, 12, 5, 13, 0, 0)
        for k, clip in enumerate(self.src.clips):
            t = t0 + dt.timedelta(seconds=30 * k)
            name = f"{t:%Y_%m%d_%H%M%S}_{k + 1:06d}F.MP4"
            path = clip["path"]
            out.append(dict(name=name, fpath=f"A:\\DCIM\\Movie\\{name}", path=path, time=t,
                            size=os.path.getsize(path) if path and os.path.exists(path) else 0))
        return out


def xml_fn(cmd, status, **extra):
    body = "".join(f"<{k}>{v}</{k}>\n" for k, v in extra.items())
    return f'<?xml version="1.0" encoding="UTF-8" ?>\n<Function>\n<Cmd>{cmd}</Cmd>\n<Status>{status}</Status>\n{body}</Function>\n'


async def http_reply(w, code, ctype, body: bytes, extra_headers=""):
    reason = {200: "OK", 404: "Not Found", 400: "Bad Request", 503: "Service Unavailable"}.get(code, "OK")
    w.write(f"HTTP/1.1 {code} {reason}\r\nContent-Type: {ctype}\r\nContent-Length: {len(body)}\r\n"
            "Connection: close\r\nAccess-Control-Allow-Origin: *\r\n"
            "Access-Control-Allow-Headers: *\r\nAccess-Control-Allow-Methods: GET, OPTIONS\r\n"
            f"{extra_headers}\r\n".encode() + body)
    await w.drain()


async def read_request(r):
    line = await asyncio.wait_for(r.readline(), 10)
    if not line:
        return None, None, {}
    parts = line.decode(errors="replace").split()
    method, target = (parts + ["", ""])[:2]
    headers = {}
    while True:
        h = await asyncio.wait_for(r.readline(), 10)
        if h in (b"\r\n", b"\n", b""):
            break
        k, _, v = h.decode(errors="replace").partition(":")
        headers[k.strip().lower()] = v.strip()
    return method, target, headers


# ----------------------------------------------------------------------------- :80 commands
async def handle_cmd(cam: Cam, r, w):
    peer = w.get_extra_info("peername")
    cam.cmd_conns += 1
    try:
        if cam.cmd_conns > cam.a.max_cmd_conns:          # fragile single-threaded daemon
            cam.stats["cmd_reset"] += 1
            w.transport.abort()
            return
        method, target, headers = await read_request(r)
        if not method:
            return
        if method == "OPTIONS":
            await http_reply(w, 204, "text/plain", b"")
            return
        await asyncio.sleep(random.uniform(*cam.a.cmd_delay_ms) / 1000.0)
        u = urllib.parse.urlsplit(target)
        q = dict(urllib.parse.parse_qsl(u.query, keep_blank_values=True))
        family = cam.a.family
        if family == "closed":
            await http_reply(w, 404, "text/html", b"<html><body>404</body></html>")
            return
        if family == "blackvue":
            path = urllib.parse.unquote(u.path)
            cam.stats[f"blackvue_{path}"] += 1
            if path == "/Config/version.bin":
                await http_reply(w, 200, "text/plain", f"model={cam.a.fw}\nversion=1.000\nlanguage=English\n".encode())
            elif path == "/blackvue_vod.cgi":
                rows = "".join(f"n:/Record/{f['name']},s:1000000\r\n" for f in cam.files)
                await http_reply(w, 200, "text/plain", ("v:1.00\r\n" + rows).encode())
            elif path == "/blackvue_live.cgi":
                await stream_mjpeg(cam, w, peer)
            else:
                await http_reply(w, 404, "text/html", b"<html><body>404</body></html>")
            return
        if q.get("custom") == "1" and "cmd" in q:
            body = await novatek(cam, int(q["cmd"]), q.get("par"), q.get("str"), headers)
            cam.stats[f"cmd_{q['cmd']}"] += 1
            if cam.a.verbose:
                print(f"[cmd] {peer[0]} {target}")
            if isinstance(body, tuple):          # binary
                await http_reply(w, 200, body[0], body[1])
            else:
                await http_reply(w, 200, "text/xml", body.encode())
            return
        path = urllib.parse.unquote(u.path)
        if path in ("/", "/DCIM", "/DCIM/", "/DCIM/Movie", "/DCIM/Movie/"):
            rows = "".join(f'<a href="/DCIM/Movie/{f["name"]}">{f["name"]}</a> {f["size"]}<br>\n' for f in cam.files)
            await http_reply(w, 200, "text/html", f"<html><body><h3>DCIM/Movie</h3>\n{rows}</body></html>".encode())
            return
        for f in cam.files:
            if path.endswith(f["name"]):
                if f["path"] and os.path.exists(f["path"]):
                    await http_reply(w, 200, "video/mp4", Path(f["path"]).read_bytes())
                else:
                    await http_reply(w, 404, "text/plain", b"synthetic clip has no MP4\n")
                return
        await http_reply(w, 404, "text/html", b"<html><body>404</body></html>")
    except (asyncio.TimeoutError, ConnectionError):
        pass
    finally:
        cam.cmd_conns -= 1
        try:
            w.close()
        except Exception:
            pass


async def novatek(cam: Cam, cmd, par, s, headers):
    P = int(par) if par not in (None, "") and par.lstrip("-").isdigit() else None
    if cmd == 3016:
        return xml_fn(cmd, 0)
    if cmd == 3012:
        return xml_fn(cmd, 0, String=cam.a.fw)
    if cmd == 3014:
        st = dict(cam.settings)
        st[2001] = int(cam.src.recording)
        st[3001] = cam.mode
        pairs = "".join(f"<Cmd>{k}</Cmd>\n<Status>{v}</Status>\n" for k, v in sorted(st.items()))
        return f'<?xml version="1.0" encoding="UTF-8" ?>\n<Function>\n{pairs}</Function>\n'
    if cmd == 2001:
        if P is None:
            return xml_fn(cmd, int(cam.src.recording))
        cam.src.recording = bool(P)
        await asyncio.sleep(0.6)    # NT doc: reply only once frames are flowing again (duration guessed)
        return xml_fn(cmd, 0)
    if cmd == 3001:
        if P not in (0, 1, 2):
            return xml_fn(cmd, -21)
        cam.mode = P
        if P == 2:                   # playback mode: live view stops
            await drop_stream(cam, "mode=playback")
        return xml_fn(cmd, 0)
    if cmd == 2015:
        cam.liveview = bool(P) if P is not None else cam.liveview
        if not cam.liveview:
            await drop_stream(cam, "liveview stopped")
        return xml_fn(cmd, 0)
    if cmd == 2019:
        host = headers.get("host", "192.168.1.254").split(":")[0]
        if cam.a.family == "novatek-rtsp":
            return xml_fn(cmd, 0, MovieLiveViewLink=f"rtsp://{host}:{cam.a.rtsp_port}/xxx.mov")
        return xml_fn(cmd, 0, MovieLiveViewLink=f"http://{host}:{cam.a.stream_port}")
    if cmd == 3015:
        rows = "".join(
            f"<File>\n<NAME>{f['name']}</NAME>\n<FPATH>{f['fpath']}</FPATH>\n<SIZE>{f['size']}</SIZE>\n"
            f"<TIMECODE>{int(f['time'].timestamp())}</TIMECODE>\n<TIME>{f['time']:%Y/%m/%d %H:%M:%S}</TIME>\n<ATTR>32</ATTR>\n</File>\n"
            for f in cam.files)
        return f'<?xml version="1.0" encoding="UTF-8" ?>\n<LIST>\n<ALLFile>\n{rows}</ALLFile>\n</LIST>\n'
    if cmd == 3017:
        return xml_fn(cmd, 0, Value=118_000_000_000)
    if cmd == 3024:
        return xml_fn(cmd, 0, Value=1)
    if cmd == 3029:
        return f'<?xml version="1.0" encoding="UTF-8" ?>\n<LIST>\n<SSID>{cam.a.ssid}</SSID>\n<PASSPHRASE>12345678</PASSPHRASE>\n</LIST>\n'
    if cmd == 3023:
        await drop_stream(cam, "cmd 3023 remove last user")
        return xml_fn(cmd, 0)
    if cmd in cam.settings:
        if P is None:
            return xml_fn(cmd, cam.settings[cmd])
        cam.settings[cmd] = P
        return xml_fn(cmd, 0)
    return xml_fn(cmd, -256)          # "command not found" code: GUESSED


async def drop_stream(cam: Cam, why):
    if cam.stream_writer is not None:
        print(f"[live] dropping {cam.stream_peer} ({why})")
        cam.stats["stream_dropped"] += 1
        if cam.kick_event:
            cam.kick_event.set()
        try:
            cam.stream_writer.transport.abort()
        except Exception:
            pass


# ----------------------------------------------------------------------------- :8192 live view
class Bucket:
    def __init__(self, mbps):
        self.rate = mbps * 1e6 / 8.0
        self.tokens = self.rate * 0.05
        self.t = time.monotonic()

    async def spend(self, n):
        if self.rate <= 0:
            return
        while True:
            now = time.monotonic()
            self.tokens = min(self.rate * 0.1, self.tokens + (now - self.t) * self.rate)
            self.t = now
            if self.tokens >= n:
                self.tokens -= n
                return
            await asyncio.sleep((n - self.tokens) / self.rate)


async def handle_stream(cam: Cam, r, w):
    peer = w.get_extra_info("peername")
    try:
        method, target, headers = await read_request(r)
    except (asyncio.TimeoutError, ConnectionError):
        w.close()
        return
    if not method:
        w.close()
        return
    await stream_mjpeg(cam, w, peer)


async def stream_mjpeg(cam: Cam, w, peer):
    """Send the MJPEG live view on an HTTP connection whose request was already read."""
    if cam.mode == 2 or not cam.liveview:
        cam.stats["stream_refused_mode"] += 1
        await http_reply(w, 503, "text/plain", b"live view not running\n")
        w.close()
        return
    if cam.stream_writer is not None:
        if cam.a.second_client == "reject":
            cam.stats["stream_rejected"] += 1
            print(f"[live] REJECT {peer[0]}:{peer[1]} - single client, {cam.stream_peer} is connected")
            await http_reply(w, 503, "text/plain", b"busy: one live-view client at a time\n")
            w.close()
            return
        await drop_stream(cam, f"kicked by new client {peer}")
        await asyncio.sleep(0.05)
    cam.stream_writer, cam.stream_peer = w, f"{peer[0]}:{peer[1]}"
    cam.src.go.set()
    cam.kick_event = kick = asyncio.Event()
    cam.stats["stream_clients"] += 1
    print(f"[live] client {cam.stream_peer} connected ({cam.a.width}x{cam.a.height}@{cam.a.fps}fps, "
          f"q={cam.a.jpeg_quality}, bw={cam.a.bw_mbps or 'unlimited'} Mbit/s, latency={cam.a.latency_ms} ms)")
    bucket = Bucket(cam.a.bw_mbps)
    sent = nbytes = 0
    t0 = time.monotonic()
    last = 0
    try:
        w.write(("HTTP/1.1 200 OK\r\nServer: hfs\r\nConnection: close\r\nCache-Control: no-cache\r\n"
                 "Access-Control-Allow-Origin: *\r\n"
                 f"Content-Type: multipart/x-mixed-replace; boundary={BOUNDARY}\r\n\r\n").encode())
        await w.drain()
        while not kick.is_set():
            item = cam.src.latest_due(last)
            if item is None:
                if cam.src.done:
                    break
                await asyncio.sleep(0.005)
                continue
            _, seq, jpg, cid, tc = item
            last = seq
            part = (f"--{BOUNDARY}\r\nContent-Type: image/jpeg\r\nContent-Length: {len(jpg)}\r\n\r\n").encode() + jpg + b"\r\n"
            for i in range(0, len(part), 8192):           # paced like a slow 2.4 GHz link
                chunk = part[i:i + 8192]
                await bucket.spend(len(chunk))
                w.write(chunk)
                await w.drain()
            sent += 1
            nbytes += len(jpg)
    except (ConnectionError, asyncio.CancelledError, OSError):
        pass
    finally:
        dur = max(1e-6, time.monotonic() - t0)
        print(f"[live] client {cam.stream_peer} gone: {sent} frames in {dur:.1f}s = {sent / dur:.1f} fps, "
              f"avg {nbytes / max(1, sent) / 1024:.1f} KB/frame, {nbytes * 8 / dur / 1e6:.2f} Mbit/s")
        if cam.stream_writer is w:
            cam.stream_writer = cam.stream_peer = cam.kick_event = None
        try:
            w.close()
        except Exception:
            pass


async def main_async(a):
    src = FrameSource(a)
    src.start()
    cam = Cam(a, src)
    servers = []
    fam = a.family
    print(f"Dashcam simulator '{a.fw}' up as family '{fam}'.")
    if fam in ("novatek", "novatek-rtsp", "blackvue", "closed"):
        servers.append(await asyncio.start_server(lambda r, w: handle_cmd(cam, r, w), a.host, a.cmd_port))
        hint = {"blackvue": "/Config/version.bin", "closed": "/ (always 404)"}.get(fam, "/?custom=1&cmd=3016")
        print(f"  Commands:  http://<this-mac>:{a.cmd_port}{hint}")
    if fam in ("novatek", "mjpeg-only"):
        servers.append(await asyncio.start_server(lambda r, w: handle_stream(cam, r, w), a.host, a.stream_port))
        print(f"  Live view: http://<this-mac>:{a.stream_port}/  (MJPEG)")
    if fam == "blackvue":
        print(f"  Live view: http://<this-mac>:{a.cmd_port}/blackvue_live.cgi?direction=F  (MJPEG)")
    if fam in ("novatek-rtsp", "rtsp-only"):
        rtsp = RtspServer(H264File(a.h264, fps=a.fps), verbose=a.verbose)
        cam.rtsp = rtsp
        servers.append(await asyncio.start_server(rtsp.handle, a.host, a.rtsp_port))
        print(f"  Live view: rtsp://<this-mac>:{a.rtsp_port}/live  (H.264 from {a.h264})")
    if a.video:
        print(f"Video: {a.video}  (loop={a.loop})")
    else:
        print(f"Playlist: {len(src.clips)} clips from {a.playlist}  (loop={a.loop})")
    try:
        while True:
            await asyncio.sleep(1)
            if src.done and cam.stream_writer is None:
                print("playlist finished; stats:", dict(cam.stats))
                return
    finally:
        for s in servers:
            s.close()


def parse_args(argv=None):
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--host", default="0.0.0.0")
    p.add_argument("--cmd-port", type=int, default=8080,
                   help="Novatek command port. A real Viofo uses 80; 8080 needs no extra privilege on a laptop")
    p.add_argument("--stream-port", type=int, default=8192)
    p.add_argument("--family", default="novatek",
                   choices=["novatek", "novatek-rtsp", "blackvue", "mjpeg-only", "rtsp-only", "closed"],
                   help="which kind of dashcam to imitate (see the list at the top of this file)")
    p.add_argument("--rtsp-port", type=int, default=8554,
                   help="RTSP live-view port. A real dashcam uses 554; 8554 needs no extra privilege")
    p.add_argument("--h264", default=str(KIT / "sim" / "data" / "cones.h264"),
                   help="H.264 file the RTSP live view plays (make one with python/sim/make_h264.py)")
    p.add_argument("--playlist", default=str(KIT / "footage" / "playlist.json"))
    p.add_argument("--video", default=None,
                   help="play this one video file as the live view, in place of a playlist")
    p.add_argument("--start-clip", default=None, help="e.g. c07")
    p.add_argument("--start-at", type=float, default=0.0,
                   help="seconds into the first video clip to start from (demo aid: begin inside a work zone)")
    p.add_argument("--scene", default=None, choices=["cones", "cones-only", "empty", "file"],
                   help="override playlist scenes. cones draws cones and a vest; file plays MP4s")
    p.add_argument("--width", type=int, default=848)
    p.add_argument("--height", type=int, default=480)
    p.add_argument("--fps", type=float, default=15.0)
    p.add_argument("--jpeg-quality", type=int, default=60)
    p.add_argument("--bw-mbps", type=float, default=8.0, help="2.4 GHz-like link cap; 0 = unlimited")
    p.add_argument("--latency-ms", type=float, default=250.0, help="glass-to-socket delay")
    p.add_argument("--second-client", choices=["reject", "kick"], default="reject")
    p.add_argument("--max-cmd-conns", type=int, default=3)
    p.add_argument("--cmd-delay-ms", type=float, nargs=2, default=[20, 80], metavar=("MIN", "MAX"))
    p.add_argument("--no-overlay", dest="overlay", action="store_false")
    p.add_argument("--no-tag", dest="tag", action="store_false")
    p.add_argument("--loop", action="store_true")
    p.add_argument("--wait-for-client", action="store_true",
                   help="test aid: start the playlist when the first live-view client connects")
    p.add_argument("--fw", default="VIOFO_A229P_SIM_V1.0")
    p.add_argument("--ssid", default="VIOFO_A229P_SIM")
    p.add_argument("-v", "--verbose", action="store_true")
    return p.parse_args(argv)


if __name__ == "__main__":
    try:
        asyncio.run(main_async(parse_args()))
    except KeyboardInterrupt:
        pass

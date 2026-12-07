"""The simulator as other dashcam families, and RTSP video through the checker.

Covers what the app's auto-detect relies on: each family answers only its own
handshake, and an RTSP (H.264) live view can be turned into a clip the checker
decodes. The RTSP client here is a plain-socket stand-in for the app's Dart one.
"""
import base64
import re
import socket
import struct
import subprocess
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

import server.app as appmod
from sim.mjpeg import grab_jpegs
from sim.rtsp import H264File, access_units, rtp_packets, split_nals

PY_ROOT = Path(__file__).resolve().parent.parent
PY = sys.executable
CONES = PY_ROOT / "sim" / "data" / "cones.h264"


def free_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    p = s.getsockname()[1]
    s.close()
    return p


def port_open(port):
    try:
        socket.create_connection(("127.0.0.1", port), timeout=0.5).close()
        return True
    except OSError:
        return False


def start(family):
    ports = dict(cp=free_port(), sp=free_port(), rp=free_port())
    proc = subprocess.Popen(
        [
            PY, "-u", str(PY_ROOT / "sim" / "dashcam_sim.py"), "--host", "127.0.0.1", "--family", family,
            "--cmd-port", str(ports["cp"]), "--stream-port", str(ports["sp"]), "--rtsp-port", str(ports["rp"]),
            "--loop", "--latency-ms", "0", "--fps", "15", "--width", "320", "--height", "180", "--bw-mbps", "0",
        ],
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
    )
    wait_for = {"novatek": "cp", "novatek-rtsp": "rp", "blackvue": "cp", "mjpeg-only": "sp",
                "rtsp-only": "rp", "closed": "cp"}[family]
    for _ in range(100):
        if port_open(ports[wait_for]):
            break
        if proc.poll() is not None:
            pytest.fail(proc.stdout.read().decode(errors="replace"))
        time.sleep(0.1)
    else:
        proc.kill()
        pytest.fail(f"simulator ({family}) did not start")
    return proc, ports


@pytest.fixture
def sim(request):
    proc, ports = start(request.param)
    yield ports
    proc.terminate()
    try:
        proc.wait(5)
    except subprocess.TimeoutExpired:
        proc.kill()


def get(port, path):
    try:
        with urllib.request.urlopen(f"http://127.0.0.1:{port}{path}", timeout=3) as r:
            return r.status, r.read()
    except urllib.error.HTTPError as e:
        return e.code, b""


def rtsp_clip(port, path="/live", seconds=1.5):
    """OPTIONS, DESCRIBE, SETUP, PLAY over one TCP connection; returns (Annex B bytes, sdp)."""
    url = f"rtsp://127.0.0.1:{port}{path}"
    sock = socket.create_connection(("127.0.0.1", port), timeout=5)
    f = sock.makefile("rb")
    cseq = 0

    def call(method, target, extra=""):
        nonlocal cseq
        cseq += 1
        sock.sendall(f"{method} {target} RTSP/1.0\r\nCSeq: {cseq}\r\n{extra}\r\n".encode())

    def reply():
        status = f.readline().decode()
        headers = {}
        while True:
            line = f.readline()
            if line in (b"\r\n", b""):
                break
            k, _, v = line.decode().partition(":")
            headers[k.strip().lower()] = v.strip()
        body = f.read(int(headers.get("content-length", 0)))
        return int(status.split()[1]), headers, body

    try:
        call("OPTIONS", url)
        assert reply()[0] == 200
        call("DESCRIBE", url, "Accept: application/sdp\r\n")
        code, headers, sdp = reply()
        assert code == 200
        track = headers["content-base"] + re.search(rb"m=video.*?a=control:(\S+)", sdp, re.S).group(1).decode()
        call("SETUP", track, "Transport: RTP/AVP/TCP;unicast;interleaved=0-1\r\n")
        code, headers, _ = reply()
        assert code == 200
        session = headers["session"].split(";")[0]
        call("PLAY", url, f"Session: {session}\r\n")
        assert reply()[0] == 200
        out = bytearray()
        started = False
        fu_keep = False
        deadline = time.time() + seconds
        while time.time() < deadline:
            head = f.read(4)
            assert head[0:1] == b"$"
            packet = f.read(struct.unpack("!H", head[2:4])[0])
            if head[1] != 0:
                continue
            payload = packet[12:]
            ntype = payload[0] & 0x1F
            if ntype == 28:
                fu = payload[1]
                real = fu & 0x1F
                if fu & 0x80:
                    started = started or real in (5, 7, 8)
                    fu_keep = started
                    if fu_keep:
                        out += b"\x00\x00\x00\x01" + bytes([(payload[0] & 0xE0) | real])
                if fu_keep:
                    out += payload[2:]
            else:
                started = started or ntype in (5, 7, 8)
                if started:
                    out += b"\x00\x00\x00\x01" + payload
        call("TEARDOWN", url, f"Session: {session}\r\n")
        return bytes(out), sdp.decode()
    finally:
        sock.close()


def test_packetizer_round_trip():
    nals = split_nals(CONES.read_bytes())
    units = access_units(nals)
    assert len(units) == 60
    video = H264File(CONES)
    assert len(video.key_idx) == 4
    big = max(nals, key=len)
    assert len(big) > 1400, "the clip should have a NAL unit that needs fragmenting"
    packets, seq = rtp_packets(big, 10, 0, 1, True)
    assert len(packets) > 1 and seq == 10 + len(packets)
    rebuilt = bytes([(packets[0][12] & 0xE0) | (packets[0][13] & 0x1F)]) + b"".join(p[14:] for p in packets)
    assert rebuilt == big
    assert packets[-1][1] & 0x80 and not packets[0][1] & 0x80


@pytest.mark.parametrize("sim", ["blackvue"], indirect=True)
def test_blackvue_family(sim):
    assert get(sim["cp"], "/Config/version.bin")[0] == 200
    assert get(sim["cp"], "/?custom=1&cmd=3012")[0] == 404, "must not look like a Novatek camera"
    frames = grab_jpegs("127.0.0.1", sim["cp"], n=3, timeout=8, path="/blackvue_live.cgi?direction=F")
    assert len(frames) == 3 and all(f[:2] == b"\xff\xd8" for f in frames)
    assert not port_open(sim["sp"]) and not port_open(sim["rp"])


@pytest.mark.parametrize("sim", ["mjpeg-only"], indirect=True)
def test_mjpeg_only_family(sim):
    assert not port_open(sim["cp"])
    assert len(grab_jpegs("127.0.0.1", sim["sp"], n=2, timeout=8)) == 2


@pytest.mark.parametrize("sim", ["closed"], indirect=True)
def test_closed_family(sim):
    for path in ("/", "/?custom=1&cmd=3012", "/Config/version.bin", "/blackvue_live.cgi"):
        assert get(sim["cp"], path)[0] == 404
    assert not port_open(sim["sp"]) and not port_open(sim["rp"])


@pytest.mark.parametrize("sim", ["novatek-rtsp"], indirect=True)
def test_novatek_rtsp_family_points_to_rtsp(sim):
    code, body = get(sim["cp"], "/?custom=1&cmd=2019")
    assert code == 200
    assert f"rtsp://127.0.0.1:{sim['rp']}/xxx.mov".encode() in body
    assert not port_open(sim["sp"]), "this family has no MJPEG live view"


@pytest.mark.parametrize("sim", ["rtsp-only"], indirect=True)
def test_rtsp_clip_becomes_an_active_verification(sim, tmp_path, monkeypatch):
    clip, sdp = rtsp_clip(sim["rp"])
    assert "H264/90000" in sdp and "sprop-parameter-sets=" in sdp
    first = split_nals(clip)[0][0] & 0x1F
    assert first in (7, 8, 5), "the clip must start at a key frame so it can be decoded"
    monkeypatch.setenv("WZ_BACKEND", "heuristic")   # drawn scenes: not the trained detector, even if its weights are present
    monkeypatch.setattr(appmod, "DATA_DIR", tmp_path)
    monkeypatch.setattr(appmod, "WZDX_ENABLE", False)
    monkeypatch.setattr(appmod, "SAVE_ANNOTATED", False)
    monkeypatch.setattr(appmod, "SAVE_FRAMES", False)
    appmod.reset_runtime()
    body = {
        "device_id": "pass-1",
        "pass_id": "pass-1",
        "lat": 28.0615,
        "lon": -82.4139,
        "source_event_id": "sample-usf-wz-001",
        "road_names": ["Demo Corridor"],
        "direction": "northbound",
        "frame_source": "generic-rtsp/rtsp",
        "clip_b64": base64.b64encode(clip).decode(),
        "clip_codec": "h264",
        "clip_frames": 10,
    }
    with TestClient(appmod.app) as client:
        res = client.post("/verify", json=body)
        assert res.status_code == 200, res.text
        data = res.json()
        assert data["frame_count"] >= 5
        assert data["status"] == "ACTIVE", data
        assert data["backend"] == "heuristic"
        custom = client.get("/feed/wzdx").json()["features"][0]["properties"]["cam2wzdx_verification"]
        assert custom["frame_source"] == "generic-rtsp/rtsp"
        assert "pass-1" not in str(custom)

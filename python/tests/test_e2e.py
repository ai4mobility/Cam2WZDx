"""Simulator JPEGs through the checker and into the verification feed.

Uses the real heuristic detector and the real fake dashcam. No YOLO weights.
"""
import base64
import socket
import subprocess
import sys
import time
import urllib.request
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

import server.app as appmod
from sim.mjpeg import grab_jpegs

PY_ROOT = Path(__file__).resolve().parent.parent
PY = sys.executable


def free_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    p = s.getsockname()[1]
    s.close()
    return p


@pytest.fixture
def sim_frames():
    cp, sp = free_port(), free_port()
    proc = subprocess.Popen(
        [
            PY, "-u", str(PY_ROOT / "sim" / "dashcam_sim.py"),
            "--host", "127.0.0.1", "--cmd-port", str(cp), "--stream-port", str(sp),
            "--loop", "--latency-ms", "0", "--fps", "10", "--width", "424", "--height", "240",
            "--bw-mbps", "0", "--jpeg-quality", "80", "--no-overlay",
        ],
        stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
    )
    for _ in range(100):
        try:
            urllib.request.urlopen(f"http://127.0.0.1:{cp}/?custom=1&cmd=3016", timeout=1)
            break
        except Exception:
            if proc.poll() is not None:
                pytest.fail(proc.stdout.read().decode(errors="replace"))
            time.sleep(0.1)
    else:
        proc.kill()
        pytest.fail("simulator did not start")
    try:
        frames = grab_jpegs("127.0.0.1", sp, n=8, timeout=8)
    finally:
        proc.terminate()
        try:
            proc.wait(5)
        except subprocess.TimeoutExpired:
            proc.kill()
    if len(frames) < 5:
        out = ""
        if proc.stdout:
            out = proc.stdout.read().decode(errors="replace")
        pytest.fail(f"only got {len(frames)} frames\n{out}")
    yield frames


def test_sim_frames_become_an_active_verification(sim_frames, tmp_path, monkeypatch):
    monkeypatch.setenv("WZ_BACKEND", "heuristic")   # drawn scenes: not the trained detector, even if its weights are present
    monkeypatch.setattr(appmod, "DATA_DIR", tmp_path)
    monkeypatch.setattr(appmod, "WZDX_ENABLE", False)
    monkeypatch.setattr(appmod, "SAVE_ANNOTATED", False)
    monkeypatch.setattr(appmod, "SAVE_FRAMES", False)
    appmod.reset_runtime()
    body = {
        "device_id": "e2e",
        "lat": 28.0615,
        "lon": -82.4139,
        "source_event_id": "sample-usf-wz-001",
        "road_names": ["Demo Corridor"],
        "direction": "northbound",
        "reset_vote": True,
        "frames_b64": [base64.b64encode(f).decode() for f in sim_frames],
    }
    with TestClient(appmod.app) as client:
        res = client.post("/verify", json=body)
        assert res.status_code == 200, res.text
        data = res.json()
        assert data["status"] == "ACTIVE", data
        assert data["worker_present"] is True
        assert data["backend"] == "heuristic"
        assert any(f["sim_tag"].startswith("SIMTAG clip=demo") for f in data["frames"])
        feed = client.get("/feed/wzdx").json()
        assert feed["features"][0]["properties"]["cam2wzdx_verification"]["status"] == "ACTIVE"
        assert feed["features"][0]["geometry"]["type"] == "MultiPoint"
        assert feed["features"][0]["geometry"]["coordinates"][0] == [-82.4139, 28.0615]

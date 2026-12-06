"""Checker HTTP: voting, batch verify, and a published feed entry. Detector is stubbed."""
import base64
from pathlib import Path

import cv2
import numpy as np
import pytest
from fastapi.testclient import TestClient

import server.app as appmod
from server.workzone import FrameResult, Voter


class StubDetector:
    backend = "stub"
    weights = "none"
    weights_source = "stub"
    device = "cpu"
    fallback_from = None

    def run(self, bgr):
        pos = float(bgr.mean()) > 127  # bright frame stands in for "work zone"
        objs = [{"label": "Cone", "conf": 0.9, "w": 1.0, "xyxy": [1, 1, 8, 8]}] if pos else []
        if pos:
            objs.append({"label": "Worker", "conf": 0.8, "w": 1.0, "xyxy": [10, 10, 18, 24]})

        class R:
            def plot(self_inner):
                return bgr

        return FrameResult(
            objects=objs,
            evidence=1.7 if pos else 0,
            n_strong=1 if pos else 0,
            frame_wz=pos,
            worker_present=pos,
        ), R()


def jpg(v, tag=None):
    b = cv2.imencode(".jpg", np.full((48, 64, 3), v, np.uint8))[1].tobytes()
    if tag:
        t = tag.encode()
        b = b[:2] + b"\xff\xfe" + (len(t) + 2).to_bytes(2, "big") + t + b[2:]
    return b


@pytest.fixture
def client(tmp_path, monkeypatch):
    monkeypatch.setattr(appmod, "Detector", StubDetector)
    monkeypatch.setattr(appmod, "Voter", lambda: Voter(m=5, n_on=3, n_off=1))
    monkeypatch.setattr(appmod, "DATA_DIR", tmp_path)
    monkeypatch.setattr(appmod, "WZDX_ENABLE", False)
    monkeypatch.setattr(appmod, "SAVE_ANNOTATED", False)
    appmod.reset_runtime()
    with TestClient(appmod.app) as c:
        yield c


def test_status_flow(client, tmp_path):
    seq = [0, 0, 0, 255, 255, 255, 255, 0, 0, 0, 0]
    got = []
    for i, v in enumerate(seq):
        r = client.post(
            "/frames",
            content=jpg(v, f"SIMTAG clip=c01 t={i}.0 frame={i}"),
            headers={"Content-Type": "image/jpeg", "X-Brief": "1", "X-Device-Id": "t1"},
        )
        assert r.status_code == 200, r.text
        got.append(r.json()["status"])
    assert got[:3] == ["UNCERTAIN", "UNCERTAIN", "INACTIVE"]
    assert "ACTIVE" in got[4:7]
    assert got[-1] == "INACTIVE"
    full = client.post(
        "/frames",
        content=jpg(255, "SIMTAG clip=c02 t=1.0 frame=99"),
        headers={"Content-Type": "image/jpeg", "X-Device-Id": "t2"},
    ).json()
    assert full["sim_tag"].startswith("SIMTAG clip=c02")
    assert full["advisory_only"] is True
    assert full["worker_present"] is True
    assert client.post("/frames", content=b"notajpeg", headers={"Content-Type": "image/jpeg"}).status_code == 415
    assert (tmp_path / "detections.csv").read_text().count("\n") == len(seq) + 2
    health = client.get("/health").json()
    assert health["ok"] and health["advisory_only"] and health["backend"] == "stub"


def test_verify_publishes_feed_entry(client):
    frames = [base64.b64encode(jpg(255, f"SIMTAG clip=demo t={i}.0 frame={i}")).decode() for i in range(6)]
    body = {
        "device_id": "emu-1",
        "lat": 28.062,
        "lon": -82.4139,
        "source_event_id": "sample-usf-wz-001",
        "road_names": ["Demo Corridor"],
        "direction": "northbound",
        "reset_vote": True,
        "frames_b64": frames,
    }
    res = client.post("/verify", json=body)
    assert res.status_code == 200, res.text
    data = res.json()
    assert data["status"] == "ACTIVE"
    assert data["worker_present"] is True
    assert data["advisory_only"] is True
    assert data["votes"].startswith("5/") or data["votes"].endswith("/6") or "/" in data["votes"]
    # 6 positive frames, window 5, so 5/5 once the window is full. The reported vote is the last one.
    assert data["votes"] == "5/5"
    assert data["frames"][0]["sim_tag"].startswith("SIMTAG")
    feed = client.get("/feed/wzdx").json()
    assert feed["type"] == "FeatureCollection"
    assert feed["feed_info"]["version"] == "4.2"
    assert len(feed["features"]) == 1
    feature = feed["features"][0]
    assert feature["id"] == data["verification_id"]
    custom = feature["properties"]["cam2wzdx_verification"]
    assert custom["status"] == "ACTIVE"
    assert custom["source_feed_event_id"] == "sample-usf-wz-001"
    assert custom["advisory_only"] is True
    assert "end_date is an assumed freshness horizon" in feed["cam2wzdx_feed"]["notes"][2]
    active = client.get("/wzdx/verification", params={"status": "ACTIVE"}).json()
    assert len(active["features"]) == 1
    hist = client.get("/api/verifications").json()
    assert hist[0]["status"] == "ACTIVE"
    # A second pass (new random id) for the same work zone updates its record.
    body["device_id"] = "emu-2"
    body["frames_b64"] = [base64.b64encode(jpg(0)).decode() for _ in range(5)]
    res2 = client.post("/verify", json=body)
    assert res2.json()["status"] == "INACTIVE"
    feed2 = client.get("/feed/wzdx").json()
    assert len(feed2["features"]) == 1
    custom2 = feed2["features"][0]["properties"]["cam2wzdx_verification"]
    assert custom2["status"] == "INACTIVE"
    assert custom2["pass_count"] == 2
    assert "emu-1" not in str(feed2) and "emu-2" not in str(feed2)
    # A pass somewhere else is a separate record.
    body["source_event_id"] = "another-zone"
    client.post("/verify", json=body)
    assert len(client.get("/feed/wzdx").json()["features"]) == 2


def test_verify_accepts_an_h264_clip_from_an_rtsp_dashcam(client):
    clip = (Path(__file__).resolve().parent.parent / "sim" / "data" / "cones.h264").read_bytes()
    body = {
        "device_id": "pass-rtsp",
        "lat": 28.062,
        "lon": -82.4139,
        "source_event_id": "sample-usf-wz-001",
        "frame_source": "novatek/rtsp",
        "clip_b64": base64.b64encode(clip).decode(),
        "clip_codec": "h264",
        "clip_frames": 8,
    }
    res = client.post("/verify", json=body)
    assert res.status_code == 200, res.text
    data = res.json()
    assert data["frame_count"] == 8
    assert data["frame_source"] == "novatek/rtsp"
    assert data["status"] in ("ACTIVE", "INACTIVE", "UNCERTAIN")
    feature = client.get("/feed/wzdx").json()["features"][0]
    assert feature["properties"]["cam2wzdx_verification"]["frame_source"] == "novatek/rtsp"
    bad = dict(body, clip_b64=base64.b64encode(b"not video").decode())
    assert client.post("/verify", json=bad).status_code == 415
    hevc = dict(body, clip_codec="h265")
    assert client.post("/verify", json=hevc).status_code == 415


def test_verify_rejects_empty(client):
    res = client.post("/verify", json={"lat": 1, "lon": 2, "frames_b64": []})
    assert res.status_code == 400

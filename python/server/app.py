"""Cam2WZDx checker. Advisory only: never a vehicle-control input.

POST /frames     one JPEG (raw body or multipart field `file`). Headers:
                 X-Device-Id, X-Timestamp, X-Source, X-Seq, X-Lat, X-Lon, X-Brief.
                 A GPS fix (headers or a recent POST /gps) publishes into the
                 verification feed.
POST /verify     JSON batch: device_id (a random per-pass id), lat, lon, and either
                 frames_b64 (JPEGs) or clip_b64 (a short H.264 clip from an RTSP
                 dashcam); optional source_event_id, road_names, direction,
                 reset_vote, frame_source.
                 Runs the vote across the batch and publishes one feed feature.
POST /gps        {device_id, lat, lon, ts} kept so a phone can send a fix separately.
GET  /feed/wzdx  WZDx v4.2 GeoJSON verification feed (also /wzdx/verification).
GET  /api/verifications, /api/status, /api/detections, /api/wzdx/nearby, /health

Env: WZ_BACKEND (heuristic|roadwork|world), WZ_WEIGHTS, WZ_DEVICE, WZ_VOTE_M/N/OFF,
     WZDX_URL / WZDX_FILE, WZDX_ENABLE, WZDX_RADIUS_M, CAM2WZDX_DATA_DIR, CAM2WZDX_API_KEY.

Run from the python/ directory:
    uvicorn server.app:app --host 0.0.0.0 --port 8000
"""
from __future__ import annotations

import base64
import csv
import json
import os
import threading
import time
from collections import defaultdict, deque
from contextlib import asynccontextmanager
from datetime import datetime, timezone
from pathlib import Path

import cv2
import numpy as np
from fastapi import Depends, FastAPI, Header, HTTPException, Request
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import HTMLResponse, JSONResponse
from pydantic import BaseModel, Field

from server import wzdx
from server.feed import VerificationStore
from server.workzone import DEFAULT_WEIGHTS, Detector, Voter

HERE = Path(__file__).resolve().parent
DATA_DIR = Path(os.getenv("CAM2WZDX_DATA_DIR", os.getenv("MOSAICO_DATA_DIR", str(HERE / "data"))))
GPS_MAX_AGE_S = float(os.getenv("GPS_MAX_AGE_S", "15"))
WZDX_RADIUS_M = float(os.getenv("WZDX_RADIUS_M", "500"))
SAVE_ANNOTATED = os.getenv("SAVE_ANNOTATED", "1") == "1"
SAVE_FRAMES = os.getenv("SAVE_FRAMES", "1") == "1"
WZDX_ENABLE = os.getenv("WZDX_ENABLE", "1") == "1"
API_KEY = os.getenv("CAM2WZDX_API_KEY") or os.getenv("MOSAICO_API_KEY")
CSV_FIELDS = [
    "server_ts", "device_ts", "device_id", "seq", "source", "sim_tag", "lat", "lon", "gps_age_s",
    "frame_wz", "worker_present", "evidence", "n_objects", "labels", "status", "votes", "backend",
    "weights_source", "inference_ms", "wzdx_events_nearby", "wzdx_nearest_m", "cross_check", "image_path",
]

_csv_lock = threading.Lock()
_det_lock = threading.Lock()
_gps: dict[str, deque] = defaultdict(lambda: deque(maxlen=600))
_recent: deque = deque(maxlen=300)
_last_status: dict[str, dict] = {}
state: dict = {}


def reset_runtime() -> None:
    _gps.clear()
    _recent.clear()
    _last_status.clear()


@asynccontextmanager
async def lifespan(_: FastAPI):
    DATA_DIR.mkdir(parents=True, exist_ok=True)
    state["detector"] = build_detector()
    state["voter"] = Voter()
    state["feed"] = VerificationStore(DATA_DIR / "verification_feed.json")
    d = state["detector"]
    v = state["voter"]
    print(
        f"[cam2wzdx] backend={d.backend} weights_source={d.weights_source} weights={d.weights} "
        f"device={d.device} vote {v.n_on}-of-{v.m} (advisory only)",
        flush=True,
    )
    if d.weights_source == "yolo11n":
        print(
            f"[cam2wzdx] custom weights not found ({d.fallback_from}); using stock {d.weights}. "
            "Stock YOLO11n is COCO-pretrained and is not a work-zone model. "
            f"Place fine-tuned weights at {DEFAULT_WEIGHTS} or set WZ_WEIGHTS.",
            flush=True,
        )
    if d.backend == "heuristic":
        print(
            "[cam2wzdx] color heuristic is the demo detector (no YOLO weights loaded). "
            f"For the ROADWork model, install python/requirements-ml.txt and put weights at {DEFAULT_WEIGHTS}.",
            flush=True,
        )
    yield


def build_detector():
    return Detector()


app = FastAPI(title="Cam2WZDx checker", lifespan=lifespan)
app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_methods=["*"],
    allow_headers=["*"],
)


def require_key(x_api_key: str | None = Header(default=None)) -> None:
    if API_KEY and x_api_key != API_KEY:
        raise HTTPException(401, "bad or missing X-API-Key")


def parse_ts(value: str | None) -> float:
    if not value:
        return time.time()
    try:
        v = float(value)
        return v / 1000.0 if v > 1e12 else v
    except ValueError:
        pass
    try:
        return datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp()
    except ValueError:
        return time.time()


def iso(ts: float) -> str:
    return datetime.fromtimestamp(ts, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def jpeg_comment(body: bytes) -> str:
    """JPEG COM text. The simulator writes SIMTAG there so a scorer can join ground truth."""
    i = 2
    while i + 4 <= len(body) and body[i] == 0xFF:
        marker, ln = body[i + 1], int.from_bytes(body[i + 2 : i + 4], "big")
        if marker == 0xFE:
            return body[i + 4 : i + 2 + ln].decode(errors="replace")
        if marker == 0xDA or ln < 2:
            break
        i += 2 + ln
    return ""


def gps_for(device_id: str, ts: float) -> dict | None:
    best, best_dt = None, None
    for fix in _gps.get(device_id, ()):
        d = abs(fix["ts"] - ts)
        if best_dt is None or d < best_dt:
            best, best_dt = fix, d
    if best is None or best_dt > GPS_MAX_AGE_S:
        return None
    return {**best, "age_s": round(best_dt, 2)}


def alert_text(status: str) -> str:
    if status == "ACTIVE":
        return "Camera sees work-zone activity (advisory)."
    if status == "INACTIVE":
        return "Camera does not see work-zone activity (advisory)."
    return "Not enough agreement to call activity (advisory)."


def _paths():
    frames = DATA_DIR / "frames"
    annot = DATA_DIR / "annotated"
    return frames, annot, DATA_DIR / "detections.csv"


class GpsFix(BaseModel):
    device_id: str = "phone-01"
    lat: float
    lon: float
    ts: float | str | None = None
    speed_mps: float | None = None
    heading_deg: float | None = None


class VerifyIn(BaseModel):
    device_id: str = "phone-01"
    lat: float
    lon: float
    source_event_id: str | None = None
    road_names: list[str] | None = None
    direction: str | None = None
    observed_at: str | None = None
    reset_vote: bool = True
    frames_b64: list[str] = Field(default_factory=list)
    # A random id for this one pass. The app sends the same value as device_id.
    pass_id: str | None = None
    # How the pictures were obtained, e.g. "novatek/mjpeg" or "phone-camera".
    frame_source: str | None = None
    # RTSP dashcams: a short H.264 clip (Annex B) instead of JPEG frames. The
    # phone cannot decode it, so the checker does and samples clip_frames pictures.
    clip_b64: str | None = None
    clip_codec: str | None = None
    clip_frames: int = 10


@app.post("/gps", dependencies=[Depends(require_key)])
async def post_gps(fix: GpsFix):
    ts = parse_ts(str(fix.ts) if fix.ts is not None else None)
    _gps[fix.device_id].append(
        dict(ts=ts, lat=fix.lat, lon=fix.lon, speed_mps=fix.speed_mps, heading_deg=fix.heading_deg)
    )
    return {"ok": True, "device_id": fix.device_id, "stored_ts": iso(ts)}


async def _read_body(request: Request) -> bytes:
    ctype = request.headers.get("content-type", "")
    if ctype.startswith("multipart/"):
        form = await request.form()
        up = form.get("file")
        if up is None:
            raise HTTPException(400, "multipart upload needs a 'file' part")
        return await up.read()
    return await request.body()


def _labels(fr) -> dict:
    labels: dict[str, int] = {}
    for o in fr.objects:
        if o["w"] > 0:
            labels[o["label"]] = labels.get(o["label"], 0) + 1
    return labels


def _top(fr, limit: int = 5):
    ranked = sorted((o for o in fr.objects if o["w"] > 0), key=lambda o: -o["conf"])
    return [{"label": o["label"], "conf": o["conf"], "xyxy": o["xyxy"]} for o in ranked[:limit]]


def _lookup_wzdx(fix: dict | None):
    if not fix or not WZDX_ENABLE:
        return None
    return wzdx.nearby(fix["lat"], fix["lon"], WZDX_RADIUS_M)


def _publish(rec: dict) -> dict | None:
    if rec.get("lat") is None or rec.get("lon") is None:
        return None
    return state["feed"].add(rec)


def analyze_jpeg(body: bytes, device_id: str, dev_ts: float, source: str, seq: str | None,
                 fix: dict | None, publish: bool) -> dict:
    bgr = cv2.imdecode(np.frombuffer(body, np.uint8), cv2.IMREAD_COLOR)
    if bgr is None:
        raise HTTPException(415, "not a decodable JPEG/PNG")
    server_ts = time.time()
    sim_tag = jpeg_comment(body)
    with _det_lock:
        fr, res = state["detector"].run(bgr)
        vote = state["voter"].update(device_id, server_ts, fr.frame_wz)
    status = vote["status"]
    wz = _lookup_wzdx(fix)
    n_ev = len(wz["events"]) if wz and wz.get("feed_ok") else None
    if wz and not wz.get("feed_ok"):
        n_ev = None
    verdict = wzdx.cross_check(status, n_ev if fix else None)
    labels = _labels(fr)
    frames_dir, annot_dir, csv_path = _paths()
    img_path = ""
    if SAVE_FRAMES:
        stem = f"{server_ts:.3f}".replace(".", "_")
        d = frames_dir / device_id
        d.mkdir(parents=True, exist_ok=True)
        img_path = str(d / f"{stem}.jpg")
        Path(img_path).write_bytes(body)
        if SAVE_ANNOTATED:
            ad = annot_dir / device_id
            ad.mkdir(parents=True, exist_ok=True)
            cv2.imwrite(str(ad / f"{stem}.jpg"), res.plot())
    row = {
        "server_ts": iso(server_ts),
        "device_ts": iso(dev_ts),
        "device_id": device_id,
        "seq": seq or "",
        "source": source,
        "sim_tag": sim_tag,
        "lat": fix["lat"] if fix else "",
        "lon": fix["lon"] if fix else "",
        "gps_age_s": fix.get("age_s", "") if fix else "",
        "frame_wz": int(fr.frame_wz),
        "worker_present": int(fr.worker_present),
        "evidence": fr.evidence,
        "n_objects": len(fr.objects),
        "labels": json.dumps(labels, sort_keys=True),
        "status": status,
        "votes": vote["votes"],
        "backend": state["detector"].backend,
        "weights_source": state["detector"].weights_source,
        "inference_ms": fr.inference_ms,
        "wzdx_events_nearby": n_ev if n_ev is not None else "",
        "wzdx_nearest_m": wz["events"][0]["distance_m"] if wz and wz.get("events") else "",
        "cross_check": verdict,
        "image_path": img_path,
    }
    with _csv_lock:
        new = not csv_path.exists()
        csv_path.parent.mkdir(parents=True, exist_ok=True)
        with csv_path.open("a", newline="") as fh:
            w = csv.DictWriter(fh, fieldnames=CSV_FIELDS)
            if new:
                w.writeheader()
            w.writerow(row)
    _recent.appendleft(row)
    prev = _last_status.get(device_id, {}).get("status")
    _last_status[device_id] = {"status": status, "ts": iso(server_ts), "votes": vote["votes"]}
    feature = None
    if publish and fix:
        feature = _publish(
            {
                "device_id": device_id,
                "lat": fix["lat"],
                "lon": fix["lon"],
                "status": status,
                "votes": vote["votes"],
                "worker_present": fr.worker_present,
                "labels": labels,
                "evidence": fr.evidence,
                "backend": state["detector"].backend,
                "weights_source": state["detector"].weights_source,
                "cross_check": verdict,
                "frame_count": 1,
                "observed_at": iso(dev_ts),
                "source_event_id": None,
                "road_names": ["unspecified"],
                "direction": "unknown",
            }
        )
    return {
        "ok": True,
        "advisory_only": True,
        "device_id": device_id,
        "status": status,
        "votes": vote["votes"],
        "vote": vote,
        "frame_wz": bool(fr.frame_wz),
        "worker_present": bool(fr.worker_present),
        "evidence_score": fr.evidence,
        "evidence": _top(fr),
        "labels": labels,
        "inference_ms": fr.inference_ms,
        "backend": state["detector"].backend,
        "weights_source": state["detector"].weights_source,
        "sim_tag": sim_tag,
        "gps": fix,
        "wzdx": None
        if not wz
        else {k: wz.get(k) for k in ("feed_ok", "feed_error", "feed_events_total", "events")},
        "cross_check": verdict,
        "alert_text": alert_text(status),
        "previous_status": prev,
        "verification_id": None if not feature else feature["id"],
        "feed_path": "/feed/wzdx",
    }


@app.post("/frames", dependencies=[Depends(require_key)])
async def frames(
    request: Request,
    x_device_id: str = Header(default="phone-01"),
    x_timestamp: str | None = Header(default=None),
    x_source: str = Header(default="unknown"),
    x_seq: str | None = Header(default=None),
    x_lat: float | None = Header(default=None),
    x_lon: float | None = Header(default=None),
    x_brief: str | None = Header(default=None),
):
    body = await _read_body(request)
    if not body:
        raise HTTPException(400, "empty body")
    dev_ts = parse_ts(x_timestamp) if x_timestamp else time.time()
    if x_lat is not None and x_lon is not None:
        fix = {"lat": x_lat, "lon": x_lon, "age_s": 0.0, "ts": dev_ts}
    else:
        fix = gps_for(x_device_id, dev_ts)
    import asyncio

    result = await asyncio.get_running_loop().run_in_executor(
        None, analyze_jpeg, body, x_device_id, dev_ts, x_source, x_seq, fix, fix is not None
    )
    if x_brief:
        return {
            "ok": True,
            "advisory_only": True,
            "status": result["status"],
            "votes": result["votes"],
            "frame_wz": result["frame_wz"],
            "worker_present": result["worker_present"],
            "alert_text": result["alert_text"],
            "evidence": [f"{o['label']}:{o['conf']:.2f}" for o in result["evidence"]],
        }
    return result


def _decode_frames(blobs: list[str]) -> list[bytes]:
    if not blobs:
        raise HTTPException(400, "frames_b64 is empty")
    if len(blobs) > 20:
        raise HTTPException(400, "at most 20 frames")
    out = []
    for b64 in blobs:
        try:
            raw = base64.b64decode(b64, validate=False)
        except Exception as exc:
            raise HTTPException(400, "frame is not base64") from exc
        if len(raw) > 2_000_000:
            raise HTTPException(413, "frame too large")
        out.append(raw)
    return out


MAX_CLIP_BYTES = 3_000_000


def _decode_clip(clip_b64: str, codec: str | None, want: int) -> list[bytes]:
    """Decode a short H.264 clip and return up to `want` evenly spaced JPEG frames."""
    if (codec or "h264").lower() not in ("h264", "avc"):
        raise HTTPException(415, f"clip codec {codec!r} is not supported; send h264")
    try:
        raw = base64.b64decode(clip_b64, validate=False)
    except Exception as exc:
        raise HTTPException(400, "clip is not base64") from exc
    if not raw:
        raise HTTPException(400, "clip is empty")
    if len(raw) > MAX_CLIP_BYTES:
        raise HTTPException(413, "clip too large")
    want = max(1, min(int(want or 10), 20))
    import tempfile

    frames = []
    with tempfile.NamedTemporaryFile(suffix=".h264") as tmp:
        tmp.write(raw)
        tmp.flush()
        cap = cv2.VideoCapture(tmp.name)
        try:
            while len(frames) < 150:
                ok, bgr = cap.read()
                if not ok:
                    break
                frames.append(bgr)
        finally:
            cap.release()
    if not frames:
        raise HTTPException(415, "clip has no decodable H.264 pictures")
    if len(frames) > want:
        step = (len(frames) - 1) / (want - 1) if want > 1 else 0
        frames = [frames[round(i * step)] for i in range(want)]
    out = []
    for bgr in frames:
        ok, jpg = cv2.imencode(".jpg", bgr, [cv2.IMWRITE_JPEG_QUALITY, 88])
        if ok:
            out.append(jpg.tobytes())
    return out


def verify_batch(payload: dict) -> dict:
    raws = payload["raws"]
    device_id = payload["device_id"]
    fix = {"lat": payload["lat"], "lon": payload["lon"], "age_s": 0.0}
    dev_ts = parse_ts(payload.get("observed_at"))
    if payload.get("reset_vote", True):
        state["voter"].reset(device_id)
    per = []
    worker = False
    labels: dict[str, int] = {}
    evidence = 0.0
    last = None
    # Hold the detector lock across the batch so the vote window is contiguous.
    with _det_lock:
        for i, raw in enumerate(raws):
            # analyze_jpeg also takes the lock; call the inner steps here instead.
            bgr = cv2.imdecode(np.frombuffer(raw, np.uint8), cv2.IMREAD_COLOR)
            if bgr is None:
                raise HTTPException(415, f"frame {i} is not a decodable image")
            fr, _res = state["detector"].run(bgr)
            vote = state["voter"].update(device_id, time.time(), fr.frame_wz)
            lab = _labels(fr)
            for k, v in lab.items():
                labels[k] = max(labels.get(k, 0), v)
            worker = worker or fr.worker_present
            evidence = max(evidence, fr.evidence)
            per.append(
                {
                    "frame_wz": bool(fr.frame_wz),
                    "worker_present": bool(fr.worker_present),
                    "evidence": fr.evidence,
                    "labels": lab,
                    "sim_tag": jpeg_comment(raw),
                    "inference_ms": fr.inference_ms,
                    "status": vote["status"],
                    "votes": vote["votes"],
                }
            )
            last = (fr, vote)
    assert last is not None
    _fr, vote = last
    status = vote["status"]
    wz = _lookup_wzdx(fix)
    n_ev = len(wz["events"]) if wz and wz.get("feed_ok") else None
    verdict = wzdx.cross_check(status, n_ev)
    nearest_id = wz["events"][0]["id"] if wz and wz.get("events") else None
    source_id = payload.get("source_event_id") or nearest_id
    feature = _publish(
        {
            "pass_id": payload.get("pass_id") or device_id,
            "frame_source": payload.get("frame_source"),
            "lat": fix["lat"],
            "lon": fix["lon"],
            "status": status,
            "votes": vote["votes"],
            "worker_present": worker,
            "labels": labels,
            "evidence": round(evidence, 3),
            "backend": state["detector"].backend,
            "weights_source": state["detector"].weights_source,
            "cross_check": verdict,
            "frame_count": len(raws),
            "observed_at": iso(dev_ts),
            "source_event_id": source_id,
            "road_names": payload.get("road_names") or ["unspecified"],
            "direction": payload.get("direction") or "unknown",
        }
    )
    _last_status[device_id] = {"status": status, "ts": iso(time.time()), "votes": vote["votes"]}
    evidence_top = []
    for name, count in sorted(labels.items()):
        evidence_top.append({"label": name, "count": count})
    return {
        "ok": True,
        "advisory_only": True,
        "device_id": device_id,
        "status": status,
        "votes": vote["votes"],
        "vote": vote,
        "worker_present": worker,
        "evidence": evidence_top,
        "evidence_score": round(evidence, 3),
        "frames": per,
        "frame_count": len(raws),
        "frame_source": payload.get("frame_source"),
        "backend": state["detector"].backend,
        "weights_source": state["detector"].weights_source,
        "gps": fix,
        "wzdx": None
        if not wz
        else {k: wz.get(k) for k in ("feed_ok", "feed_error", "feed_events_total", "events")},
        "cross_check": verdict,
        "alert_text": alert_text(status),
        "verification_id": feature["id"] if feature else None,
        "feed_path": "/feed/wzdx",
    }


@app.post("/verify", dependencies=[Depends(require_key)])
async def verify(body: VerifyIn):
    if body.frames_b64 or not body.clip_b64:
        raws = _decode_frames(body.frames_b64)
    else:
        raws = _decode_clip(body.clip_b64, body.clip_codec, body.clip_frames)
    payload = body.model_dump(exclude={"frames_b64", "clip_b64"})
    payload["raws"] = raws
    import asyncio

    return await asyncio.get_running_loop().run_in_executor(None, verify_batch, payload)


@app.get("/feed/wzdx")
@app.get("/wzdx/verification")
async def verification_feed(status: str | None = None):
    doc = state["feed"].geojson(status=status)
    return JSONResponse(doc, media_type="application/geo+json")


@app.get("/api/verifications")
async def api_verifications(limit: int = 50):
    return state["feed"].recent(max(1, min(limit, 200)))


@app.get("/api/status")
async def api_status():
    return _last_status


@app.get("/api/detections")
async def detections(limit: int = 50):
    return list(_recent)[: max(1, min(limit, 300))]


@app.get("/api/wzdx/nearby")
async def api_wzdx(lat: float, lon: float, radius_m: float = WZDX_RADIUS_M):
    return wzdx.nearby(lat, lon, radius_m)


@app.get("/health")
async def health():
    d = state.get("detector")
    return {
        "ok": d is not None,
        "advisory_only": True,
        "backend": getattr(d, "backend", None),
        "weights": getattr(d, "weights", None),
        "weights_source": getattr(d, "weights_source", None),
        "weights_expected": str(DEFAULT_WEIGHTS),
        "device": getattr(d, "device", None),
        "vote": None if "voter" not in state else f"{state['voter'].n_on}-of-{state['voter'].m}",
    }


@app.get("/", response_class=HTMLResponse)
async def index():
    rows = "".join(
        f"<tr><td>{r['server_ts'][11:19]}</td><td>{r['device_id']}</td><td><b>{r['status']}</b></td>"
        f"<td>{r['votes']}</td><td>{r['frame_wz']}</td><td>{r['labels']}</td><td>{r['cross_check']}</td></tr>"
        for r in list(_recent)[:40]
    )
    return (
        "<meta http-equiv=refresh content=2>"
        "<h3>Cam2WZDx checker (advisory only — does not control the vehicle)</h3>"
        "<p><a href='/feed/wzdx'>WZDx verification feed</a> · "
        "<a href='/api/verifications'>verification history</a> · "
        "<a href='/health'>health</a></p>"
        "<table border=1 cellpadding=3><tr><th>time (UTC)</th><th>device</th><th>status</th>"
        f"<th>votes</th><th>frame</th><th>evidence</th><th>cross-check</th></tr>{rows}</table>"
    )

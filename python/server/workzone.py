"""Work-zone checker: per-frame evidence plus a 3-of-5 temporal vote.

Backends (WZ_BACKEND):
  heuristic   Color cones / yellow vest. Default when no custom weights file is
              present, so the laptop demo runs without PyTorch. Not a trained model.
  roadwork    Ultralytics YOLO. Loads WZ_WEIGHTS or
              server/weights/roadwork_yolo11.pt when that file exists, otherwise
              stock yolo11n.pt (COCO). Stock YOLO11n is a load-path fallback, not a
              work-zone detector. Ultralytics is AGPL-3.0 and is imported only for
              this backend (and `world`).
  world       Optional open-vocabulary YOLO-World. Heavy; not used by the demo.

ADVISORY ONLY. A status is a research hint, never a vehicle-control input.
"""
from __future__ import annotations

import os
import time
from collections import deque
from dataclasses import dataclass, field
from pathlib import Path

import numpy as np

HERE = Path(__file__).resolve().parent
DEFAULT_WEIGHTS = HERE / "weights" / "roadwork_yolo11.pt"

# ROADWork category -> evidence weight (1 = typical temporary traffic control / active work).
ROADWORK_WEIGHTS = {
    "Cone": 1.0,
    "Drum": 1.0,
    "Barricade": 1.0,
    "Vertical Panel": 1.0,
    "Tubular Marker": 1.0,
    "Arrow Board": 1.0,
    "Temporary Traffic Control Message Board": 1.0,
    "Temporary Traffic Control Sign": 1.0,
    "Worker": 1.0,
    "Work Equipment": 0.7,
    "Other Roadwork Objects": 0.7,
    "Work Vehicle": 0.5,
    "Fence": 0.5,
    "Barrier": 0.5,
    "Police Officer": 0.0,
    "Police Vehicle": 0.0,
    "Bike Lane": 0.0,
}
WORLD_PROMPTS = {
    "traffic cone": 1.0,
    "orange traffic drum": 1.0,
    "road barricade": 1.0,
    "road work sign": 1.0,
    "orange construction sign": 1.0,
    "arrow board": 1.0,
    "construction worker in safety vest": 1.0,
    "tubular delineator post": 1.0,
    "construction vehicle": 0.5,
    "construction fence": 0.5,
    "jersey barrier": 0.5,
}
WORKER_LABELS = {"worker", "police officer", "construction worker in safety vest"}


@dataclass
class FrameResult:
    objects: list = field(default_factory=list)  # {label, conf, xyxy, w}
    evidence: float = 0.0
    n_strong: int = 0
    frame_wz: bool = False
    worker_present: bool = False
    inference_ms: float = 0.0


def resolve_roadwork_weights(path: Path | None = None) -> tuple[str, str, str | None]:
    """Return (weights, source, missing_path).

    source is `custom` when the file exists, otherwise `yolo11n` (stock name; the
    file is downloaded by Ultralytics on first use). Does not load a model.
    """
    chosen = path or Path(os.getenv("WZ_WEIGHTS", str(DEFAULT_WEIGHTS)))
    if chosen.is_file() and chosen.stat().st_size > 0:
        return str(chosen), "custom", None
    fallback = os.getenv("WZ_FALLBACK_WEIGHTS", "yolo11n.pt")
    return fallback, "yolo11n", str(chosen)


def judge(objects: list, min_conf_pair: float, min_conf_single: float, inference_ms: float = 0.0) -> FrameResult:
    """A frame is a work zone when one strong device is seen, or two weaker ones."""
    fr = FrameResult(inference_ms=round(inference_ms, 1))
    n_pair = 0
    for o in objects:
        label = str(o["label"])
        conf = float(o["conf"])
        w = float(o.get("w", 0.0))
        fr.objects.append(
            {
                "label": label,
                "conf": round(conf, 3),
                "w": w,
                "xyxy": [round(float(v), 1) for v in o.get("xyxy", [0, 0, 0, 0])],
            }
        )
        if w >= 1.0:
            if conf >= min_conf_pair:
                n_pair += 1
            if conf >= min_conf_single:
                fr.n_strong += 1
        fr.evidence += w * conf
        if w > 0 and conf >= 0.5 and label.lower() in WORKER_LABELS:
            fr.worker_present = True
    fr.evidence = round(fr.evidence, 3)
    fr.frame_wz = fr.n_strong >= 1 or n_pair >= 2
    return fr


class _Drawn:
    """Stand-in for ultralytics Results.plot(), used by the heuristic backend."""

    def __init__(self, bgr, objects):
        self._bgr = bgr
        self._objects = objects

    def plot(self):
        import cv2

        img = self._bgr.copy()
        for o in self._objects:
            x1, y1, x2, y2 = [int(v) for v in o["xyxy"]]
            cv2.rectangle(img, (x1, y1), (x2, y2), (0, 180, 0), 2)
            cv2.putText(
                img,
                f"{o['label']} {o['conf']:.2f}",
                (x1, max(12, y1 - 4)),
                cv2.FONT_HERSHEY_SIMPLEX,
                0.4,
                (0, 180, 0),
                1,
                cv2.LINE_AA,
            )
        return img


def _heuristic_objects(bgr: np.ndarray) -> list:
    import cv2

    hsv = cv2.cvtColor(bgr, cv2.COLOR_BGR2HSV)
    # OpenCV hue is 0-179. Drawn cones sit near hue 11; the vest near hue 30.
    # Ranges leave a gap so a vest is not also counted as a cone.
    orange = cv2.inRange(hsv, (0, 100, 80), (20, 255, 255))
    yellow = cv2.inRange(hsv, (23, 100, 80), (42, 255, 255))
    h, w = bgr.shape[:2]
    min_area = max(80.0, (h * w) / 900.0)
    objects = []

    def blobs(mask, label):
        contours, _ = cv2.findContours(mask, cv2.RETR_EXTERNAL, cv2.CHAIN_APPROX_SIMPLE)
        for c in contours:
            area = cv2.contourArea(c)
            if area < min_area:
                continue
            x, y, bw, bh = cv2.boundingRect(c)
            # Area well above the floor is treated as a confident detection.
            conf = 0.9 if area >= min_area * 2 else 0.7
            objects.append(
                {
                    "label": label,
                    "conf": conf,
                    "w": 1.0,
                    "xyxy": [x, y, x + bw, y + bh],
                }
            )

    blobs(orange, "Cone")
    blobs(yellow, "Worker")
    return objects


def _pick_device() -> str:
    forced = os.getenv("WZ_DEVICE")
    if forced:
        return forced
    import torch

    if getattr(torch.backends, "mps", None) and torch.backends.mps.is_available():
        return "mps"
    if torch.cuda.is_available():
        return "cuda"
    return "cpu"


def _load_yolo(weights: str):
    try:
        from ultralytics import YOLO
    except ImportError as exc:
        raise RuntimeError(
            "The YOLO backend is not installed. pip install -r python/requirements-ml.txt "
            "or leave WZ_BACKEND unset to use the heuristic demo detector."
        ) from exc
    return YOLO(weights)


class Detector:
    def __init__(self, backend: str | None = None, weights: str | None = None, conf: float | None = None,
                 imgsz: int | None = None, device: str | None = None):
        self.backend = (backend or os.getenv("WZ_BACKEND") or "").strip().lower()
        self.conf = float(conf if conf is not None else os.getenv("WZ_CONF", "0.25"))
        self.imgsz = int(imgsz or os.getenv("WZ_IMGSZ", "640"))
        self.min_conf_pair = float(os.getenv("WZ_PAIR_CONF", "0.35"))
        self.min_conf_single = float(os.getenv("WZ_SINGLE_CONF", "0.6"))
        self.fallback_from = None
        self.model = None
        self.names = {}
        self.wmap = ROADWORK_WEIGHTS
        if self.backend in ("", "auto"):
            weights_path = Path(weights) if weights else Path(os.getenv("WZ_WEIGHTS", str(DEFAULT_WEIGHTS)))
            self.backend = "roadwork" if weights_path.is_file() else "heuristic"
        if self.backend == "heuristic":
            self.weights = None
            self.weights_source = "heuristic"
            self.device = "cpu"
            return
        if self.backend == "world":
            self.weights = weights or os.getenv("WZ_WEIGHTS", "yolov8s-worldv2.pt")
            self.weights_source = "world"
            self.device = device or _pick_device()
            self.model = _load_yolo(self.weights)
            self.model.set_classes(list(WORLD_PROMPTS))
            self.wmap = WORLD_PROMPTS
            self.names = self.model.names
            return
        # roadwork, yolo, or anything else explicit: YOLO11 path with stock fallback.
        self.backend = "roadwork"
        explicit = Path(weights) if weights else None
        self.weights, self.weights_source, self.fallback_from = resolve_roadwork_weights(explicit)
        self.device = device or _pick_device()
        self.model = _load_yolo(self.weights)
        self.names = self.model.names
        self.wmap = ROADWORK_WEIGHTS

    def run(self, bgr: np.ndarray) -> tuple[FrameResult, object]:
        if self.backend == "heuristic":
            t0 = time.perf_counter()
            objects = _heuristic_objects(bgr)
            ms = (time.perf_counter() - t0) * 1000
            fr = judge(objects, self.min_conf_pair, self.min_conf_single, ms)
            return fr, _Drawn(bgr, fr.objects)
        t0 = time.perf_counter()
        res = self.model.predict(bgr, conf=self.conf, imgsz=self.imgsz, device=self.device, verbose=False)[0]
        ms = (time.perf_counter() - t0) * 1000
        objects = []
        for b in res.boxes:
            label = str(self.names[int(b.cls)])
            objects.append(
                {
                    "label": label,
                    "conf": float(b.conf),
                    "w": self.wmap.get(label, 0.0),
                    "xyxy": b.xyxy[0].tolist(),
                }
            )
        return judge(objects, self.min_conf_pair, self.min_conf_single, ms), res


class Voter:
    """N-of-M temporal vote per device.

    ACTIVE needs at least n_on positive frames in the last m.
    INACTIVE needs a long enough window with at most n_off positives.
    Anything else (including a short window) is UNCERTAIN.
    Frames older than max_age_s are dropped.
    """

    def __init__(self, m: int | None = None, n_on: int | None = None, n_off: int | None = None,
                 max_age_s: float | None = None):
        self.m = int(m or os.getenv("WZ_VOTE_M", "5"))
        self.n_on = int(n_on or os.getenv("WZ_VOTE_N", "3"))
        self.n_off = int(n_off if n_off is not None else os.getenv("WZ_VOTE_OFF", "1"))
        self.max_age_s = float(max_age_s or os.getenv("WZ_VOTE_MAX_AGE_S", "20"))
        self.win: dict[str, deque] = {}

    def reset(self, device: str | None = None):
        if device is None:
            self.win.clear()
        else:
            self.win.pop(device, None)

    def update(self, device: str, ts: float, positive: bool) -> dict:
        d = self.win.setdefault(device, deque(maxlen=self.m))
        while d and ts - d[0][0] > self.max_age_s:
            d.popleft()
        d.append((ts, bool(positive)))
        k = sum(p for _, p in d)
        if k >= self.n_on:
            status = "ACTIVE"
        elif len(d) >= self.n_on and k <= self.n_off:
            status = "INACTIVE"
        else:
            status = "UNCERTAIN"
        return {"status": status, "votes": f"{k}/{len(d)}", "window": self.m, "need": self.n_on}

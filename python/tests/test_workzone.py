"""Voter, heuristic detector, and the YOLO weights fallback (no model is loaded)."""
import cv2

from server.workzone import Voter, judge, resolve_roadwork_weights
from server.workzone import Detector
from sim.synthetic import render_scene


def test_vote_window_reaches_active_then_inactive():
    v = Voter(m=5, n_on=3, n_off=1, max_age_s=20)
    seq = [False, False, False, True, True, True, True, False, False, False, False]
    got = [v.update("d", float(i), p)["status"] for i, p in enumerate(seq)]
    assert got[:3] == ["UNCERTAIN", "UNCERTAIN", "INACTIVE"]
    assert "ACTIVE" in got[4:7]
    assert got[-1] == "INACTIVE"


def test_vote_drops_stale_frames():
    v = Voter(m=5, n_on=3, n_off=1, max_age_s=5)
    v.update("d", 0, True)
    v.update("d", 1, True)
    out = v.update("d", 30, False)
    assert out["votes"] == "0/1"
    assert out["status"] == "UNCERTAIN"


def test_judge_needs_one_strong_or_two_weak():
    one = judge([{"label": "Cone", "conf": 0.9, "w": 1.0, "xyxy": [0, 0, 1, 1]}], 0.35, 0.6)
    assert one.frame_wz and one.n_strong == 1
    two = judge(
        [
            {"label": "Cone", "conf": 0.4, "w": 1.0, "xyxy": [0, 0, 1, 1]},
            {"label": "Drum", "conf": 0.4, "w": 1.0, "xyxy": [1, 1, 2, 2]},
        ],
        0.35,
        0.6,
    )
    assert two.frame_wz and two.n_strong == 0
    weak = judge([{"label": "Barrier", "conf": 0.9, "w": 0.5, "xyxy": [0, 0, 1, 1]}], 0.35, 0.6)
    assert not weak.frame_wz
    worker = judge([{"label": "Worker", "conf": 0.8, "w": 1.0, "xyxy": [0, 0, 2, 2]}], 0.35, 0.6)
    assert worker.worker_present


def test_heuristic_sees_drawn_cones_and_vest_after_jpeg():
    det = Detector(backend="heuristic")
    cones = render_scene("cones", 424, 240)
    ok, jpg = cv2.imencode(".jpg", cones, [cv2.IMWRITE_JPEG_QUALITY, 70])
    assert ok
    decoded = cv2.imdecode(jpg, cv2.IMREAD_COLOR)
    fr, plotted = det.run(decoded)
    assert fr.frame_wz
    assert fr.worker_present
    assert any(o["label"] == "Cone" for o in fr.objects)
    assert plotted.plot().shape == decoded.shape
    empty, _ = det.run(render_scene("empty", 424, 240))
    assert not empty.frame_wz
    assert not empty.worker_present
    only, _ = det.run(render_scene("cones-only", 424, 240))
    assert only.frame_wz and not only.worker_present


def test_missing_weights_fall_back_to_stock_name(tmp_path):
    missing = tmp_path / "roadwork_yolo11.pt"
    weights, source, fallback_from = resolve_roadwork_weights(missing)
    assert weights == "yolo11n.pt"
    assert source == "yolo11n"
    assert fallback_from == str(missing)
    present = tmp_path / "custom.pt"
    present.write_bytes(b"not a real model")
    weights, source, fallback_from = resolve_roadwork_weights(present)
    assert weights == str(present)
    assert source == "custom"
    assert fallback_from is None

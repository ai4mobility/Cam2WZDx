"""Drawn stand-in frames for the fake dashcam.

The default demo does not ship CMU ROADWork clips (they are large and downloaded
on demand). These frames are a gray road, orange cones, and a yellow vest so the
heuristic checker can return ACTIVE without a model file. They are not photographs.
"""
from __future__ import annotations

import numpy as np

try:
    import cv2
except ImportError as exc:  # pragma: no cover
    raise SystemExit("opencv is required: pip install -r python/requirements.txt") from exc


def render_scene(scene: str, width: int, height: int, t: float = 0.0) -> np.ndarray:
    """Return a BGR frame. `scene` is `empty`, `cones` (cones + vest), or `cones-only`."""
    img = np.full((height, width, 3), (74, 72, 70), np.uint8)
    y1 = int(height * 0.42)
    y2 = int(height * 0.62)
    dash_w = max(8, int(width * 0.05))
    gap = max(dash_w + 4, int(width * 0.12))
    # Shift the dashes a little so a live view looks like it is moving.
    shift = int((t * 40) % gap)
    for x in range(-gap, width + gap, gap):
        x0 = x + shift
        cv2.rectangle(img, (x0, y1), (x0 + dash_w, y1 + max(3, height // 80)), (230, 230, 230), -1)
        cv2.rectangle(img, (x0, y2), (x0 + dash_w, y2 + max(3, height // 80)), (230, 230, 230), -1)
    if scene in ("empty", "road", "none"):
        return img

    radius = max(10, int(height * 0.055))
    for i, fx in enumerate((0.16, 0.30, 0.46, 0.68, 0.82)):
        cx = int(width * fx)
        cy = int(height * (0.70 if i % 2 == 0 else 0.78))
        pts = np.array([[cx, cy - radius], [cx - radius, cy + radius], [cx + radius, cy + radius]], np.int32)
        cv2.fillConvexPoly(img, pts, (0, 100, 255))
        base = max(3, radius // 5)
        cv2.rectangle(img, (cx - radius // 2, cy + radius), (cx + radius // 2, cy + radius + base), (20, 70, 180), -1)

    if scene == "cones-only":
        return img

    ww = max(16, int(width * 0.055))
    wh = max(36, int(height * 0.20))
    wx = int(width * 0.50)
    wy = int(height * 0.34)
    cv2.rectangle(img, (wx, wy), (wx + ww, wy + wh), (0, 255, 255), -1)
    cv2.circle(img, (wx + ww // 2, wy - max(6, ww // 3)), max(6, ww // 2), (30, 30, 30), -1)
    return img

"""FDOT WZDx feed client and a small proximity check.

Default feed (public, no API key):
    https://api.depot.fdot.gov/wzdx-latest
Override with WZDX_URL, or set WZDX_FILE to a local GeoJSON for offline use.

Distance is the minimum haversine to a vertex of the event geometry. FDOT
currently publishes MultiPoint geometries, so that is exact for those events.
For a long LineString it can over-estimate the distance between vertices.
The phone app measures distance to LineString segments when it builds a geofence;
this server-side cross-check stays vertex-based and is only a hint.
"""
from __future__ import annotations

import json
import math
import os
import threading
import time
from typing import Any

DEFAULT_URL = "https://api.depot.fdot.gov/wzdx-latest"

_lock = threading.Lock()
_cache: dict[str, Any] = {"t": 0.0, "events": [], "feed_info": {}, "error": None, "key": None}


def haversine_m(lat1: float, lon1: float, lat2: float, lon2: float) -> float:
    r = 6371000.0
    p1, p2 = math.radians(lat1), math.radians(lat2)
    dphi = p2 - p1
    dl = math.radians(lon2 - lon1)
    a = math.sin(dphi / 2) ** 2 + math.cos(p1) * math.cos(p2) * math.sin(dl / 2) ** 2
    return 2 * r * math.asin(min(1.0, math.sqrt(a)))


def reset_cache() -> None:
    with _lock:
        _cache.update(t=0.0, events=[], feed_info={}, error=None, key=None)


def _flatten(coords: Any) -> list[tuple[float, float]]:
    """Return [(lon, lat), ...] from any GeoJSON coordinate nesting."""
    if not coords:
        return []
    if isinstance(coords[0], (int, float)):
        return [(float(coords[0]), float(coords[1]))]
    out: list[tuple[float, float]] = []
    for c in coords:
        out.extend(_flatten(c))
    return out


def parse_feed(doc: dict) -> tuple[list[dict], dict]:
    feed_info = doc.get("feed_info") or doc.get("road_event_feed_info") or {}
    events = []
    for f in doc.get("features", []):
        props = f.get("properties", {}) or {}
        core = props.get("core_details", {}) or {}
        pts = _flatten((f.get("geometry") or {}).get("coordinates"))
        if not pts:
            continue
        events.append(
            {
                "id": f.get("id") or core.get("road_event_id") or core.get("name"),
                "event_type": core.get("event_type"),
                "road_names": core.get("road_names"),
                "direction": core.get("direction"),
                "description": core.get("description"),
                "vehicle_impact": props.get("vehicle_impact"),
                "start_date": props.get("start_date"),
                "end_date": props.get("end_date"),
                "start_position_verified": props.get("is_start_position_verified"),
                "end_position_verified": props.get("is_end_position_verified"),
                "start_date_verified": props.get("is_start_date_verified"),
                "end_date_verified": props.get("is_end_date_verified"),
                "points": pts,
            }
        )
    return events, feed_info


def cross_check(status: str, n_events: int | None) -> str:
    """Compare a camera verdict with how many FDOT events sit inside the radius."""
    if n_events is None:
        return "no_gps_or_feed"
    if status == "ACTIVE":
        return "camera_active_feed_lists_event" if n_events else "camera_active_not_in_feed"
    if status == "INACTIVE" and n_events:
        return "feed_lists_event_camera_sees_none"
    if status == "INACTIVE":
        return "agree_none"
    return "uncertain"


def load_feed(force: bool = False) -> dict:
    """Fetch or reuse the cached feed. Never raises; errors land in the cache."""
    url = os.getenv("WZDX_URL", DEFAULT_URL)
    path = os.getenv("WZDX_FILE") or ""
    ttl = float(os.getenv("WZDX_TTL_S", "60"))
    key = path or url
    with _lock:
        if not force and _cache["key"] == key and _cache["events"] and time.time() - _cache["t"] < ttl:
            return _cache
        try:
            if path:
                with open(path) as fh:
                    doc = json.load(fh)
            else:
                import requests

                r = requests.get(url, timeout=15)
                r.raise_for_status()
                doc = r.json()
            events, info = parse_feed(doc)
            _cache.update(t=time.time(), events=events, feed_info=info, error=None, key=key)
        except Exception as exc:
            _cache.update(t=time.time(), error=f"{type(exc).__name__}: {exc}", key=key)
        return _cache


def nearby(lat: float, lon: float, radius_m: float = 500.0) -> dict:
    cache = load_feed()
    hits = []
    for ev in cache["events"]:
        d = min(haversine_m(lat, lon, plat, plon) for plon, plat in ev["points"])
        if d <= radius_m:
            e = {k: v for k, v in ev.items() if k != "points"}
            e["distance_m"] = round(d, 1)
            hits.append(e)
    hits.sort(key=lambda e: e["distance_m"])
    return {
        "feed_ok": cache["error"] is None,
        "feed_error": cache["error"],
        "feed_publisher": (cache["feed_info"] or {}).get("publisher"),
        "feed_update_date": (cache["feed_info"] or {}).get("update_date"),
        "feed_events_total": len(cache["events"]),
        "radius_m": radius_m,
        "events": hits,
    }

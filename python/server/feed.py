"""Our own WZDx v4.2 GeoJSON feed of camera verifications.

We cannot write to FDOT's feed. This is a separate advisory feed. It follows the
WZDx v4.2 work-zone feature shape (feed_info, core_details, dates, vehicle_impact,
location_method, the four verified flags, worker_presence, MultiPoint geometry).

Fields that are NOT in the spec are grouped under `cam2wzdx_verification` on each
feature and `cam2wzdx_feed` on the collection. See `SPEC_NOTES`.
"""
from __future__ import annotations

import json
import threading
import uuid
from datetime import datetime, timedelta, timezone
from pathlib import Path

DIRECTIONS = {
    "northbound",
    "southbound",
    "eastbound",
    "westbound",
    "undefined",
    "unknown",
    "inner-loop",
    "outer-loop",
}

DATA_SOURCE_ID = "cam2wzdx-usf"
PUBLISHER = "University of South Florida Cam2WZDx"
VALID_MINUTES_DEFAULT = 30

SPEC_NOTES = [
    "Features are visual verifications from a phone and a dashcam, not an agency work-zone inventory.",
    "Geometry is a MultiPoint of the capture location (WZDx allows MultiPoint). It is not the full work-zone extent.",
    "end_date is an assumed freshness horizon (cam2wzdx_verification.end_date_assumed), not an observed end of work.",
    "start_date is the observation time, not the time the work zone originally began.",
    "vehicle_impact is unknown. This system does not estimate lane closures and does not control the vehicle.",
    "Filter on cam2wzdx_verification.status == ACTIVE before treating a feature as confirmed work-zone activity.",
    "road_event_feed_info duplicates feed_info for readers that still use the deprecated WZDx name.",
    "Ultralytics YOLO11 (AGPL-3.0), when enabled, runs only on this server. It is not part of the phone app.",
]


def iso(dt: datetime | None = None) -> str:
    t = dt or datetime.now(timezone.utc)
    if t.tzinfo is None:
        t = t.replace(tzinfo=timezone.utc)
    return t.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def parse_time(value: str | None) -> datetime:
    if not value:
        return datetime.now(timezone.utc)
    try:
        return datetime.fromisoformat(value.replace("Z", "+00:00")).astimezone(timezone.utc)
    except ValueError:
        return datetime.now(timezone.utc)


def _direction(value: str | None) -> str:
    if value and value.lower() in DIRECTIONS:
        return value.lower()
    return "unknown"


def _confidence(status: str, worker_present: bool, votes: str) -> str:
    try:
        k, n = votes.split("/")
        strong = int(k) >= 3 and int(n) >= 3
    except (ValueError, AttributeError):
        strong = False
    if worker_present and strong:
        return "high"
    if worker_present:
        return "medium"
    if status == "UNCERTAIN":
        return "low"
    return "low"


def build_feature(rec: dict, *, feature_id: str, created: str, start_date: str, now: str,
                  valid_minutes: int = VALID_MINUTES_DEFAULT) -> dict:
    """Build one WZDx RoadEventFeature. `rec` is the checker verdict plus GPS."""
    observed = parse_time(rec.get("observed_at") or now)
    end = observed + timedelta(minutes=valid_minutes)
    status = rec.get("status") or "UNCERTAIN"
    worker = bool(rec.get("worker_present"))
    lat = float(rec["lat"])
    lon = float(rec["lon"])
    road_names = rec.get("road_names") or ["unspecified"]
    if isinstance(road_names, str):
        road_names = [road_names]
    road_names = [str(n) for n in road_names if str(n).strip()] or ["unspecified"]
    source_id = rec.get("source_event_id") or None
    related = []
    if source_id:
        related.append({"type": "related-work-zone", "id": str(source_id)})
    active = status == "ACTIVE"
    description = (
        f"Cam2WZDx visual verification: {status}. "
        "Advisory research record from a dashcam frame check. "
        "Not a lane closure and not a vehicle-control message. "
        f"Observation time {iso(observed)}."
    )
    verification = {
        "spec_note": "Cam2WZDx extension. Not part of WZDx v4.2.",
        "status": status,
        "votes": rec.get("votes") or "",
        "worker_seen": worker,
        "evidence_labels": rec.get("labels") or {},
        "evidence_score": rec.get("evidence"),
        "backend": rec.get("backend"),
        "weights_source": rec.get("weights_source"),
        "source_feed_event_id": source_id,
        "cross_check": rec.get("cross_check"),
        "pass_count": rec.get("pass_count") or 1,
        "frame_source": rec.get("frame_source"),
        "frame_count": rec.get("frame_count"),
        "advisory_only": True,
        "end_date_assumed": True,
        "assumed_valid_minutes": valid_minutes,
    }
    props = {
        "core_details": {
            "event_type": "work-zone",
            "data_source_id": DATA_SOURCE_ID,
            "road_names": road_names,
            "direction": _direction(rec.get("direction")),
            "name": f"Cam2WZDx verification {status}",
            "description": description,
            "creation_date": created,
            "update_date": now,
        },
        "start_date": start_date,
        "end_date": iso(end),
        "is_start_date_verified": active,
        "is_end_date_verified": False,
        "is_start_position_verified": True,
        "is_end_position_verified": False,
        "location_method": "other",
        "vehicle_impact": "unknown",
        "cam2wzdx_verification": verification,
    }
    # A camera pass can show that workers are there. It cannot show that nobody is: workers can be
    # out of view or too small in the picture. So worker_presence is written only when a worker
    # was seen, and is left out otherwise. "Not seen" is never published as "not present".
    if worker:
        props["worker_presence"] = {
            "are_workers_present": True,
            "method": "camera-monitoring",
            "worker_presence_last_confirmed_date": iso(observed),
            "confidence": _confidence(status, worker, rec.get("votes") or ""),
            "definition": ["humans-in-right-of-way"],
        }
    if related:
        props["core_details"]["related_road_events"] = related
    return {
        "id": feature_id,
        "type": "Feature",
        "properties": props,
        "geometry": {"type": "MultiPoint", "coordinates": [[lon, lat]]},
    }


def feed_document(features: list[dict], now: str | None = None) -> dict:
    stamp = now or iso()
    lons = [f["geometry"]["coordinates"][0][0] for f in features]
    lats = [f["geometry"]["coordinates"][0][1] for f in features]
    info = {
        "feed_info_id": "cam2wzdx-usf-verification",
        "update_date": stamp,
        "publisher": PUBLISHER,
        "contact_name": "Cam2WZDx research prototype",
        "version": "4.2",
        "license": "https://www.apache.org/licenses/LICENSE-2.0",
        "data_sources": [
            {
                "data_source_id": DATA_SOURCE_ID,
                "organization_name": "University of South Florida",
                "update_date": stamp,
                "update_frequency": 60,
                "contact_name": "Cam2WZDx research prototype",
            }
        ],
    }
    doc = {
        "feed_info": info,
        "road_event_feed_info": info,
        "type": "FeatureCollection",
        "features": features,
        "cam2wzdx_feed": {
            "advisory_only": True,
            "spec_version_targeted": "4.2",
            "custom_fields": ["cam2wzdx_verification", "cam2wzdx_feed"],
            "notes": SPEC_NOTES,
        },
    }
    if lons and lats:
        doc["bbox"] = [min(lons), min(lats), max(lons), max(lats)]
    return doc


class VerificationStore:
    """Latest feature per work zone, plus a short history of every submission.

    A record is keyed by the work zone (the source feed's event id, or a ~100 m
    location cell when there is none), not by who sent it. Each pass arrives
    with a random one-time id, so the feed never carries a phone, vehicle or
    driver identifier, and a later pass updates the zone's record and raises its
    pass_count.
    """

    def __init__(self, path: Path, valid_minutes: int = VALID_MINUTES_DEFAULT):
        self.path = Path(path)
        self.valid_minutes = valid_minutes
        self.events: dict[str, dict] = {}
        self.created: dict[str, tuple[str, str]] = {}  # key -> (feature id, created iso)
        self.starts: dict[str, str] = {}
        self.history: list[dict] = []
        self.passes: dict[str, int] = {}
        self._lock = threading.Lock()
        self._load()

    def _key(self, source_event_id: str | None, lat: float, lon: float) -> str:
        if source_event_id:
            return f"event|{source_event_id}"
        return f"cell|{round(lat, 3):.3f}|{round(lon, 3):.3f}"

    def add(self, rec: dict) -> dict:
        with self._lock:
            now = iso()
            key = self._key(rec.get("source_event_id"), float(rec["lat"]), float(rec["lon"]))
            self.passes[key] = self.passes.get(key, 0) + 1
            rec = {**rec, "pass_count": self.passes[key]}
            if key in self.created:
                fid, created = self.created[key]
                start = self.starts[key]
            else:
                fid, created = f"cam2wzdx-{uuid.uuid4()}", now
                start = iso(parse_time(rec.get("observed_at")))
                self.created[key] = (fid, created)
                self.starts[key] = start
            feature = build_feature(
                rec, feature_id=fid, created=created, start_date=start, now=now, valid_minutes=self.valid_minutes
            )
            self.events[key] = feature
            self.history.append(
                {
                    "id": fid,
                    "pass_id": rec.get("pass_id") or rec.get("device_id"),
                    "frame_source": rec.get("frame_source"),
                    "status": rec.get("status"),
                    "votes": rec.get("votes"),
                    "worker_present": bool(rec.get("worker_present")),
                    "lat": rec.get("lat"),
                    "lon": rec.get("lon"),
                    "observed_at": rec.get("observed_at") or now,
                    "source_event_id": rec.get("source_event_id"),
                    "cross_check": rec.get("cross_check"),
                    "backend": rec.get("backend"),
                    "road_names": rec.get("road_names"),
                }
            )
            self.history = self.history[-200:]
            self._save_locked()
            return feature

    def geojson(self, status: str | None = None) -> dict:
        with self._lock:
            features = list(self.events.values())
        if status:
            want = status.upper()
            features = [
                f for f in features if f["properties"]["cam2wzdx_verification"]["status"] == want
            ]
        return feed_document(features)

    def recent(self, limit: int = 50) -> list[dict]:
        with self._lock:
            return list(reversed(self.history[-limit:]))

    def _load(self):
        if not self.path.is_file():
            return
        try:
            doc = json.loads(self.path.read_text())
        except (OSError, json.JSONDecodeError):
            return
        self.events = doc.get("events") or {}
        self.history = doc.get("history") or []
        self.created = {k: tuple(v) for k, v in (doc.get("created") or {}).items()}
        self.starts = doc.get("starts") or {}
        self.passes = doc.get("passes") or {}

    def _save_locked(self):
        self.path.parent.mkdir(parents=True, exist_ok=True)
        payload = {
            "events": self.events,
            "history": self.history,
            "created": self.created,
            "starts": self.starts,
            "passes": self.passes,
        }
        tmp = self.path.with_suffix(".tmp")
        tmp.write_text(json.dumps(payload))
        tmp.replace(self.path)

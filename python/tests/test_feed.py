"""WZDx verification feature shape, upsert, and the custom-field notes."""
from server.feed import SPEC_NOTES, VerificationStore, build_feature


def _rec(**extra):
    rec = {
        "device_id": "phone-1",
        "lat": 28.062,
        "lon": -82.4139,
        "status": "ACTIVE",
        "votes": "8/10",
        "worker_present": True,
        "labels": {"Cone": 4, "Worker": 1},
        "evidence": 3.2,
        "backend": "heuristic",
        "weights_source": "heuristic",
        "cross_check": "camera_active_feed_lists_event",
        "frame_count": 10,
        "observed_at": "2026-12-06T18:00:00Z",
        "source_event_id": "fdot-123",
        "road_names": ["Demo Corridor"],
        "direction": "northbound",
    }
    rec.update(extra)
    return rec


def test_feature_has_wzdx_required_fields_and_named_extensions():
    feature = build_feature(_rec(), feature_id="cam2wzdx-test", created="2026-12-06T18:00:00Z",
                            start_date="2026-12-06T18:00:00Z", now="2026-12-06T18:00:01Z")
    assert feature["type"] == "Feature"
    assert feature["geometry"]["type"] == "MultiPoint"
    assert feature["geometry"]["coordinates"] == [[-82.4139, 28.062]]
    props = feature["properties"]
    core = props["core_details"]
    for key in ("event_type", "data_source_id", "road_names", "direction"):
        assert core[key]
    assert core["event_type"] == "work-zone"
    assert core["direction"] == "northbound"
    assert core["related_road_events"][0]["type"] == "related-work-zone"
    for key in (
        "start_date", "end_date", "vehicle_impact", "location_method",
        "is_start_date_verified", "is_end_date_verified",
        "is_start_position_verified", "is_end_position_verified",
    ):
        assert key in props
    assert props["vehicle_impact"] == "unknown"
    assert props["is_end_position_verified"] is False
    assert props["is_end_date_verified"] is False
    assert props["worker_presence"]["are_workers_present"] is True
    assert props["worker_presence"]["method"] == "camera-monitoring"
    custom = props["cam2wzdx_verification"]
    assert custom["status"] == "ACTIVE"
    assert custom["advisory_only"] is True
    assert custom["end_date_assumed"] is True
    assert custom["source_feed_event_id"] == "fdot-123"
    assert "Cam2WZDx extension" in custom["spec_note"]


def test_unknown_direction_and_inactive_do_not_claim_verified_work():
    feature = build_feature(
        _rec(status="INACTIVE", worker_present=False, direction="sideways", source_event_id=None),
        feature_id="id2", created="2026-12-06T18:00:00Z", start_date="2026-12-06T18:00:00Z",
        now="2026-12-06T18:00:01Z",
    )
    props = feature["properties"]
    assert props["core_details"]["direction"] == "unknown"
    assert "related_road_events" not in props["core_details"]
    assert props["is_start_date_verified"] is False
    assert "worker_presence" not in props          # not seen is not published as not present
    assert props["cam2wzdx_verification"]["worker_seen"] is False
    assert props["cam2wzdx_verification"]["status"] == "INACTIVE"


def test_active_without_a_worker_leaves_worker_presence_out():
    feature = build_feature(
        _rec(status="ACTIVE", worker_present=False),
        feature_id="id3", created="2026-12-06T18:00:00Z", start_date="2026-12-06T18:00:00Z",
        now="2026-12-06T18:00:01Z",
    )
    props = feature["properties"]
    assert props["is_start_date_verified"] is True
    assert "worker_presence" not in props
    assert props["cam2wzdx_verification"]["worker_seen"] is False


def test_store_upserts_and_filters(tmp_path):
    store = VerificationStore(tmp_path / "feed.json", valid_minutes=15)
    first = store.add(_rec())
    second = store.add(_rec(status="INACTIVE", worker_present=False, votes="1/10"))
    assert first["id"] == second["id"]
    assert second["properties"]["cam2wzdx_verification"]["status"] == "INACTIVE"
    assert second["properties"]["core_details"]["creation_date"] == first["properties"]["core_details"]["creation_date"]
    assert second["properties"]["cam2wzdx_verification"]["pass_count"] == 2
    # A pass from another vehicle updates the same work zone record. The feed
    # carries no phone or vehicle id.
    third = store.add(_rec(device_id="another-pass", status="INACTIVE", worker_present=False))
    assert third["id"] == first["id"]
    assert third["properties"]["cam2wzdx_verification"]["pass_count"] == 3
    assert "device_id" not in third["properties"]["cam2wzdx_verification"]
    assert "another-pass" not in str(store.geojson())
    other = store.add(_rec(source_event_id="other"))
    assert other["id"] != first["id"]
    doc = store.geojson()
    assert doc["type"] == "FeatureCollection"
    assert doc["feed_info"]["version"] == "4.2"
    assert doc["road_event_feed_info"]["publisher"] == doc["feed_info"]["publisher"]
    assert len(doc["features"]) == 2
    assert doc["cam2wzdx_feed"]["notes"] == SPEC_NOTES
    only = store.geojson(status="active")
    assert len(only["features"]) == 1
    assert only["features"][0]["properties"]["cam2wzdx_verification"]["status"] == "ACTIVE"
    # Reload from disk.
    again = VerificationStore(tmp_path / "feed.json")
    assert len(again.geojson()["features"]) == 2
    assert len(again.recent()) == 4
    assert again.add(_rec())["properties"]["cam2wzdx_verification"]["pass_count"] == 4

"""FDOT-style feed parsing and the vertex proximity check. No network."""
import json

from server.wzdx import cross_check, haversine_m, nearby, parse_feed, reset_cache


def test_haversine_is_about_111_m_per_millidegree():
    d = haversine_m(28.0, -82.0, 28.001, -82.0)
    assert 100 < d < 120


def test_parse_and_nearby(tmp_path, monkeypatch):
    doc = {
        "feed_info": {"publisher": "FDOT", "update_date": "2026-12-01T00:00:00Z"},
        "type": "FeatureCollection",
        "features": [
            {
                "id": "evt-near",
                "type": "Feature",
                "properties": {
                    "core_details": {
                        "event_type": "work-zone",
                        "road_names": ["I-275"],
                        "direction": "northbound",
                        "description": "near",
                    }
                },
                "geometry": {"type": "MultiPoint", "coordinates": [[-82.41, 28.06], [-82.40, 28.07]]},
            },
            {
                "id": "evt-far",
                "type": "Feature",
                "properties": {"core_details": {"event_type": "work-zone", "road_names": ["Far"]}},
                "geometry": {"type": "Point", "coordinates": [-80.0, 25.0]},
            },
        ],
    }
    events, info = parse_feed(doc)
    assert info["publisher"] == "FDOT"
    assert {e["id"] for e in events} == {"evt-near", "evt-far"}
    path = tmp_path / "feed.geojson"
    path.write_text(json.dumps(doc))
    monkeypatch.setenv("WZDX_FILE", str(path))
    reset_cache()
    hit = nearby(28.06, -82.41, radius_m=500)
    assert hit["feed_ok"]
    assert hit["feed_publisher"] == "FDOT"
    assert [e["id"] for e in hit["events"]] == ["evt-near"]
    assert hit["events"][0]["distance_m"] < 50
    reset_cache()


def test_cross_check_labels():
    assert cross_check("ACTIVE", None) == "no_gps_or_feed"
    assert cross_check("ACTIVE", 1) == "camera_active_feed_lists_event"
    assert cross_check("ACTIVE", 0) == "camera_active_not_in_feed"
    assert cross_check("INACTIVE", 2) == "feed_lists_event_camera_sees_none"
    assert cross_check("INACTIVE", 0) == "agree_none"
    assert cross_check("UNCERTAIN", 0) == "uncertain"

import 'package:cam2wzdx/src/geo.dart';
import 'package:cam2wzdx/src/wzdx_parse.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('haversine is about 111 m per 0.001 degree of latitude', () {
    final d = haversineMeters(const LatLng(28, -82), const LatLng(28.001, -82));
    expect(d, inInclusiveRange(100, 120));
  });

  test('point on a segment is near zero and a point off the line is not', () {
    final zone = WorkZone(
      id: 'line',
      name: 'line',
      direction: 'northbound',
      description: '',
      kind: GeomKind.line,
      parts: const [
        [LatLng(0, 0), LatLng(0, 0.001)],
      ],
    );
    expect(zone.distanceMeters(const LatLng(0, 0.0005)), lessThan(5));
    expect(zone.distanceMeters(const LatLng(0.001, 0.0005)), inInclusiveRange(100, 125));
  });

  test('polygon contains its interior', () {
    final zone = WorkZone(
      id: 'poly',
      name: 'poly',
      direction: 'unknown',
      description: '',
      kind: GeomKind.polygon,
      parts: const [
        [LatLng(0, 0), LatLng(0, 1), LatLng(1, 1), LatLng(1, 0)],
      ],
    );
    expect(zone.containsPoint(const LatLng(0.5, 0.5)), isTrue);
    expect(zone.distanceMeters(const LatLng(0.5, 0.5)), 0);
    expect(zone.containsPoint(const LatLng(2, 2)), isFalse);
  });

  test('entry fires once until the fix leaves the exit radius', () {
    final zone = WorkZone(
      id: 'pt',
      name: 'pt',
      direction: 'unknown',
      description: '',
      kind: GeomKind.points,
      parts: const [
        [LatLng(0, 0)],
      ],
    );
    final tracker = GeofenceTracker([zone], radiusM: 100);
    expect(tracker.update(const LatLng(0.002, 0)).entered, isEmpty);
    final entered = tracker.update(const LatLng(0.0004, 0));
    expect(entered.entered, hasLength(1));
    expect(entered.inside, isTrue);
    final still = tracker.update(const LatLng(0.0010, 0));
    expect(still.entered, isEmpty);
    expect(still.inside, isTrue);
    final left = tracker.update(const LatLng(0.002, 0));
    expect(left.inside, isFalse);
    final again = tracker.update(const LatLng(0.0004, 0));
    expect(again.entered, hasLength(1));
  });

  test('parses LineString, MultiPoint, and Polygon features', () {
    final zones = parseWzdx({
      'type': 'FeatureCollection',
      'features': [
        {
          'id': 'line',
          'properties': {
            'core_details': {'road_names': ['Demo'], 'direction': 'northbound'},
          },
          'geometry': {
            'type': 'LineString',
            'coordinates': [
              [-82.4, 28.0],
              [-82.4, 28.01],
            ],
          },
        },
        {
          'id': 'pts',
          'properties': {'core_details': {}},
          'geometry': {
            'type': 'MultiPoint',
            'coordinates': [
              [-82.0, 27.0],
            ],
          },
        },
        {
          'id': 'box',
          'properties': {'core_details': {}},
          'geometry': {
            'type': 'Polygon',
            'coordinates': [
              [
                [0, 0],
                [1, 0],
                [1, 1],
                [0, 1],
                [0, 0],
              ],
            ],
          },
        },
      ],
    });
    expect(zones.map((z) => z.id), ['line', 'pts', 'box']);
    expect(zones.first.name, 'Demo');
    expect(zones.first.kind, GeomKind.line);
    expect(zones[1].kind, GeomKind.points);
    expect(zones[2].containsPoint(const LatLng(0.5, 0.5)), isTrue);
  });
}

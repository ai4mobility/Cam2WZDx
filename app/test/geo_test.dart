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

  group('direction of travel', () {
    WorkZone zone(GeomKind kind, List<LatLng> pts, String direction) => WorkZone(
          id: 'z',
          name: 'z',
          direction: direction,
          description: '',
          kind: kind,
          parts: [pts],
        );

    test('bearings', () {
      expect(bearingDeg(const LatLng(28, -82), const LatLng(28.01, -82)), closeTo(0, 0.01));
      expect(bearingDeg(const LatLng(28, -82), const LatLng(28, -81.99)), closeTo(90, 0.01));
      expect(bearingDeg(const LatLng(28, -82), const LatLng(27.99, -82)), closeTo(180, 0.01));
      expect(bearingDiff(350, 10), 20);
      expect(bearingDiff(10, 350), 20);
      expect(bearingDiff(0, 180), 180);
    });

    test('a line gives the bearing of its nearest segment, in coordinate order', () {
      // North for 400 m, then a turn to the east.
      final z = zone(GeomKind.line,
          const [LatLng(28.060, -82.414), LatLng(28.064, -82.414), LatLng(28.064, -82.410)], 'unknown');
      expect(z.expectedCourse(const LatLng(28.061, -82.4141))!.bearing, closeTo(0, 0.5));
      expect(z.expectedCourse(const LatLng(28.0641, -82.412))!.bearing, closeTo(90, 0.5));
      expect(z.expectedCourse(const LatLng(28.061, -82.414))!.allows(40), isTrue);
      expect(z.expectedCourse(const LatLng(28.061, -82.414))!.allows(180), isFalse);
    });

    test('a single point falls back to the direction word, with a wider tolerance', () {
      final z = zone(GeomKind.points, const [LatLng(28.06, -82.414)], 'Southbound');
      final c = z.expectedCourse(const LatLng(28.06, -82.414))!;
      expect(c.bearing, 180);
      expect(c.allows(110), isTrue);
      expect(c.allows(90), isFalse);
      expect(zone(GeomKind.points, const [LatLng(28.06, -82.414)], 'unknown').expectedCourse(const LatLng(28.06, -82.414)), isNull);
    });

    test('a begin and end point pair gives the bearing between them', () {
      final z = zone(GeomKind.points, const [LatLng(28.06, -82.414), LatLng(28.06, -82.410)], 'unknown');
      expect(z.expectedCourse(const LatLng(28.06, -82.412))!.bearing, closeTo(90, 0.5));
    });

    test('the tracker ignores a zone for the other direction until the course matches', () {
      final z = zone(GeomKind.line, const [LatLng(28.060, -82.414), LatLng(28.064, -82.414)], 'northbound');
      final tracker = GeofenceTracker([z], radiusM: 120);
      final south = tracker.update(const LatLng(28.062, -82.414), courseDeg: 180);
      expect(south.entered, isEmpty);
      expect(south.opposite, [z]);
      expect(south.inside, isFalse);
      // A U-turn inside the radius: now heading north, so it counts.
      final north = tracker.update(const LatLng(28.0621, -82.414), courseDeg: 2);
      expect(north.entered, [z]);
      // Unknown course (first fix) or unknown zone direction: not blocked.
      expect(GeofenceTracker([z], radiusM: 120).update(const LatLng(28.062, -82.414)).entered, [z]);
      final vague = zone(GeomKind.points, const [LatLng(28.062, -82.414)], 'unknown');
      expect(GeofenceTracker([vague], radiusM: 120).update(const LatLng(28.062, -82.414), courseDeg: 180).entered, [vague]);
      // Check turned off.
      expect(
        GeofenceTracker([z], radiusM: 120, directionCheck: false)
            .update(const LatLng(28.062, -82.414), courseDeg: 180)
            .entered,
        [z],
      );
    });
  });
}

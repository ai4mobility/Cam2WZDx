import 'dart:convert';

import 'package:cam2wzdx/src/geo.dart';
import 'package:cam2wzdx/src/replay.dart';
import 'package:cam2wzdx/src/wzdx_parse.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('parses GeoJSON and GPX and walks the line', () {
    final route = parseRoute({
      'type': 'Feature',
      'properties': {'name': 'short', 'speed_mps': 10},
      'geometry': {
        'type': 'LineString',
        'coordinates': [
          [-82.0, 28.0],
          [-82.0, 28.001],
        ],
      },
    });
    expect(route.name, 'short');
    expect(route.speedMps, 10);
    expect(route.pointAt(0).lat, closeTo(28, 1e-9));
    expect(route.lengthM, inInclusiveRange(100, 120));
    final mid = route.pointAt(route.lengthM / 2);
    expect(mid.lat, closeTo(28.0005, 0.0002));

    final gpx = parseGpx('''
      <gpx><trk><trkseg>
        <trkpt lon="-82.0" lat="28.0"></trkpt>
        <trkpt lat="28.002" lon="-82.0"/>
      </trkseg></trk></gpx>
    ''');
    expect(gpx.points, hasLength(2));
    expect(gpx.points.last.lat, closeTo(28.002, 1e-9));
  });

  test('bundled replay enters the bundled sample work zone once', () async {
    final zones = parseWzdx(jsonDecode(await rootBundle.loadString('assets/sample_wzdx.geojson')));
    final route = parseRoute(jsonDecode(await rootBundle.loadString('assets/replay_route.geojson')));
    final gpx = parseGpx(await rootBundle.loadString('assets/replay_route.gpx'));
    expect(zones, hasLength(1));
    expect(route.speedMps, 25);
    expect(gpx.points.length, route.points.length);

    final tracker = GeofenceTracker(zones, radiusM: 120);
    var sawOutside = false;
    var entries = 0;
    final steps = (route.lengthM / 20).ceil();
    for (var i = 0; i <= steps; i++) {
      final p = route.pointAt(i * 20);
      final update = tracker.update(p);
      if (i == 0) sawOutside = update.entered.isEmpty && !update.inside;
      entries += update.entered.length;
    }
    expect(sawOutside, isTrue);
    expect(entries, 1);
    expect(tracker.update(route.pointAt(route.lengthM)).inside, isFalse);
  });
}

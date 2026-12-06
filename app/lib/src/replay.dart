import 'geo.dart';

class ReplayRoute {
  ReplayRoute(this.points, {this.speedMps = 25, this.name = 'replay'})
      : assert(points.length >= 2);
  final List<LatLng> points;
  final double speedMps;
  final String name;

  late final double lengthM = _length();

  double _length() {
    var sum = 0.0;
    for (var i = 1; i < points.length; i++) {
      sum += haversineMeters(points[i - 1], points[i]);
    }
    return sum;
  }

  LatLng pointAt(double distanceM) {
    if (distanceM <= 0) return points.first;
    var left = distanceM;
    for (var i = 1; i < points.length; i++) {
      final seg = haversineMeters(points[i - 1], points[i]);
      if (left <= seg || i == points.length - 1) {
        final t = seg == 0 ? 0.0 : (left / seg).clamp(0.0, 1.0);
        return LatLng(
          points[i - 1].lat + (points[i].lat - points[i - 1].lat) * t,
          points[i - 1].lon + (points[i].lon - points[i - 1].lon) * t,
        );
      }
      left -= seg;
    }
    return points.last;
  }
}

class GeoFix {
  const GeoFix({required this.lat, required this.lon, required this.time, this.speedMps});
  final double lat;
  final double lon;
  final DateTime time;
  final double? speedMps;

  LatLng get point => LatLng(lat, lon);
}

ReplayRoute parseRoute(Object? decoded, {double defaultSpeed = 25}) {
  if (decoded is! Map) {
    throw const FormatException('route must be a JSON object');
  }
  if (decoded['type'] == 'FeatureCollection') {
    final features = decoded['features'];
    if (features is List && features.isNotEmpty) {
      return parseRoute(features.first, defaultSpeed: defaultSpeed);
    }
    throw const FormatException('route collection is empty');
  }
  Map geom;
  var speed = defaultSpeed;
  var name = 'replay';
  if (decoded['type'] == 'Feature') {
    final props = decoded['properties'];
    if (props is Map) {
      final s = props['speed_mps'];
      if (s is num) speed = s.toDouble();
      if (props['name'] != null) name = props['name'].toString();
    }
    final g = decoded['geometry'];
    if (g is! Map) throw const FormatException('feature has no geometry');
    geom = g;
  } else {
    geom = decoded;
  }
  if (geom['type'] != 'LineString') {
    throw const FormatException('replay route needs a LineString');
  }
  final coords = geom['coordinates'];
  if (coords is! List) throw const FormatException('route coordinates missing');
  final pts = <LatLng>[];
  for (final c in coords) {
    if (c is List && c.length >= 2 && c[0] is num && c[1] is num) {
      pts.add(LatLng((c[1] as num).toDouble(), (c[0] as num).toDouble()));
    }
  }
  if (pts.length < 2) throw const FormatException('route needs at least two points');
  return ReplayRoute(pts, speedMps: speed, name: name);
}

/// Minimal GPX reader: every `trkpt` in document order.
ReplayRoute parseGpx(String xml, {double speedMps = 25, String name = 'gpx'}) {
  final pts = <LatLng>[];
  final tags = RegExp(r'<trkpt\b([^>]*)/?>', caseSensitive: false);
  final latRe = RegExp(r'''lat\s*=\s*["']([^"']+)["']''', caseSensitive: false);
  final lonRe = RegExp(r'''lon\s*=\s*["']([^"']+)["']''', caseSensitive: false);
  for (final m in tags.allMatches(xml)) {
    final attrs = m.group(1) ?? '';
    final lat = latRe.firstMatch(attrs);
    final lon = lonRe.firstMatch(attrs);
    if (lat == null || lon == null) continue;
    pts.add(LatLng(double.parse(lat.group(1)!), double.parse(lon.group(1)!)));
  }
  if (pts.length < 2) throw const FormatException('GPX has fewer than two track points');
  return ReplayRoute(pts, speedMps: speedMps, name: name);
}

class ReplayLocationSource {
  ReplayLocationSource(this.route);
  final ReplayRoute route;

  Stream<GeoFix> fixes({Duration tick = const Duration(milliseconds: 300)}) async* {
    final step = route.speedMps * tick.inMilliseconds / 1000.0;
    var traveled = 0.0;
    while (true) {
      final p = route.pointAt(traveled);
      yield GeoFix(lat: p.lat, lon: p.lon, time: DateTime.now().toUtc(), speedMps: route.speedMps);
      if (traveled >= route.lengthM) break;
      await Future<void>.delayed(tick);
      traveled += step;
    }
  }
}

import 'dart:math' as math;

/// A WGS84 point. Latitude and longitude are decimal degrees.
class LatLng {
  const LatLng(this.lat, this.lon);
  final double lat;
  final double lon;

  @override
  String toString() => '${lat.toStringAsFixed(5)},${lon.toStringAsFixed(5)}';
}

double haversineMeters(LatLng a, LatLng b) {
  const r = 6371000.0;
  final p1 = a.lat * math.pi / 180;
  final p2 = b.lat * math.pi / 180;
  final dphi = p2 - p1;
  final dl = (b.lon - a.lon) * math.pi / 180;
  final h = math.sin(dphi / 2) * math.sin(dphi / 2) +
      math.cos(p1) * math.cos(p2) * math.sin(dl / 2) * math.sin(dl / 2);
  return 2 * r * math.asin(math.min(1, math.sqrt(h)));
}

/// Distance from [p] to the segment AB, in meters, using a local flat projection.
double distanceToSegmentMeters(LatLng p, LatLng a, LatLng b) {
  final scaleLat = 111320.0;
  final scaleLon = 111320.0 * math.cos(p.lat * math.pi / 180);
  final ax = (a.lon - p.lon) * scaleLon;
  final ay = (a.lat - p.lat) * scaleLat;
  final bx = (b.lon - p.lon) * scaleLon;
  final by = (b.lat - p.lat) * scaleLat;
  final dx = bx - ax;
  final dy = by - ay;
  final len2 = dx * dx + dy * dy;
  var t = len2 == 0 ? 0.0 : (-ax * dx + -ay * dy) / len2;
  if (t < 0) {
    t = 0;
  } else if (t > 1) {
    t = 1;
  }
  final cx = ax + t * dx;
  final cy = ay + t * dy;
  return math.sqrt(cx * cx + cy * cy);
}

enum GeomKind { line, points, polygon }

class WorkZone {
  const WorkZone({
    required this.id,
    required this.name,
    required this.direction,
    required this.description,
    required this.kind,
    required this.parts,
  });

  final String id;
  final String name;
  final String direction;
  final String description;
  final GeomKind kind;
  final List<List<LatLng>> parts;

  double distanceMeters(LatLng p) {
    if (kind == GeomKind.polygon && _insidePolygon(p)) return 0;
    var best = double.infinity;
    for (final part in parts) {
      if (part.isEmpty) continue;
      if (kind == GeomKind.points || part.length == 1) {
        for (final q in part) {
          final d = haversineMeters(p, q);
          if (d < best) best = d;
        }
        continue;
      }
      for (var i = 1; i < part.length; i++) {
        final d = distanceToSegmentMeters(p, part[i - 1], part[i]);
        if (d < best) best = d;
      }
      if (kind == GeomKind.polygon) {
        final d = distanceToSegmentMeters(p, part.last, part.first);
        if (d < best) best = d;
      }
    }
    return best;
  }

  bool containsPoint(LatLng p) => kind == GeomKind.polygon && _insidePolygon(p);

  bool _insidePolygon(LatLng p) {
    for (final ring in parts) {
      if (_pointInRing(p, ring)) return true;
    }
    return false;
  }
}

bool _pointInRing(LatLng p, List<LatLng> ring) {
  var inside = false;
  for (var i = 0, j = ring.length - 1; i < ring.length; j = i++) {
    final yi = ring[i].lat;
    final yj = ring[j].lat;
    final xi = ring[i].lon;
    final xj = ring[j].lon;
    final intersect = (yi > p.lat) != (yj > p.lat) &&
        (p.lon < (xj - xi) * (p.lat - yi) / ((yj - yi) == 0 ? 1e-12 : (yj - yi)) + xi);
    if (intersect) inside = !inside;
  }
  return inside;
}

class GeofenceUpdate {
  const GeofenceUpdate({
    required this.entered,
    required this.inside,
    required this.nearest,
    required this.distanceM,
  });

  final List<WorkZone> entered;
  final bool inside;
  final WorkZone? nearest;
  final double? distanceM;
}

/// Enter at [radiusM]. Leave only after the distance grows past radius * [exitFactor],
/// so a fix that jitters on the boundary does not capture twice.
class GeofenceTracker {
  GeofenceTracker(this.zones, {required this.radiusM, this.exitFactor = 1.5});

  final List<WorkZone> zones;
  final double radiusM;
  final double exitFactor;
  final Set<String> _inside = {};

  GeofenceUpdate update(LatLng p) {
    final entered = <WorkZone>[];
    WorkZone? nearest;
    double? nearestD;
    var any = false;
    for (final zone in zones) {
      final d = zone.distanceMeters(p);
      if (nearestD == null || d < nearestD) {
        nearest = zone;
        nearestD = d;
      }
      final was = _inside.contains(zone.id);
      final bool now;
      if (zone.kind == GeomKind.polygon) {
        now = zone.containsPoint(p);
      } else if (was) {
        now = d <= radiusM * exitFactor;
      } else {
        now = d <= radiusM;
      }
      if (now && !was) {
        _inside.add(zone.id);
        entered.add(zone);
      } else if (!now && was) {
        _inside.remove(zone.id);
      }
      if (now) any = true;
    }
    return GeofenceUpdate(entered: entered, inside: any, nearest: nearest, distanceM: nearestD);
  }
}

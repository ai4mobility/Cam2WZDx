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

/// Compass bearing from [a] to [b] in degrees, 0 = north, 90 = east.
double bearingDeg(LatLng a, LatLng b) {
  final p1 = a.lat * math.pi / 180;
  final p2 = b.lat * math.pi / 180;
  final dl = (b.lon - a.lon) * math.pi / 180;
  final y = math.sin(dl) * math.cos(p2);
  final x = math.cos(p1) * math.sin(p2) - math.sin(p1) * math.cos(p2) * math.cos(dl);
  return (math.atan2(y, x) * 180 / math.pi + 360) % 360;
}

/// Smallest angle between two bearings, 0 to 180 degrees.
double bearingDiff(double a, double b) {
  final d = (a - b).abs() % 360;
  return d > 180 ? 360 - d : d;
}

/// The way traffic moves through a work zone, and how far off a vehicle's
/// course may be and still count as "the same direction".
class ExpectedCourse {
  const ExpectedCourse(this.bearing, this.toleranceDeg);
  final double bearing;
  final double toleranceDeg;

  bool allows(double courseDeg) => bearingDiff(bearing, courseDeg) <= toleranceDeg;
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

  /// Which way traffic in this work zone is heading near [p], or null when
  /// the record does not say. WZDx lists a road event's coordinates in the
  /// direction of travel, so a line (or a begin/end point pair) gives the
  /// bearing directly. Otherwise the record's direction word is used
  /// ("northbound"), with a wider tolerance because roads curve.
  ExpectedCourse? expectedCourse(LatLng p) {
    if (kind == GeomKind.line) {
      double? best;
      double? bearing;
      for (final part in parts) {
        for (var i = 1; i < part.length; i++) {
          if (haversineMeters(part[i - 1], part[i]) < 1) continue;
          final d = distanceToSegmentMeters(p, part[i - 1], part[i]);
          if (best == null || d < best) {
            best = d;
            bearing = bearingDeg(part[i - 1], part[i]);
          }
        }
      }
      if (bearing != null) return ExpectedCourse(bearing, 60);
    }
    if (kind == GeomKind.points && parts.isNotEmpty && parts.first.length >= 2) {
      final a = parts.first.first;
      final b = parts.first.last;
      if (haversineMeters(a, b) >= 30) return ExpectedCourse(bearingDeg(a, b), 60);
    }
    final cardinal = switch (direction.toLowerCase()) {
      'northbound' => 0.0,
      'eastbound' => 90.0,
      'southbound' => 180.0,
      'westbound' => 270.0,
      _ => null,
    };
    return cardinal == null ? null : ExpectedCourse(cardinal, 80);
  }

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
    this.opposite = const [],
  });

  /// Work zones within range that serve the other direction of travel.
  final List<WorkZone> opposite;
  final List<WorkZone> entered;
  final bool inside;
  final WorkZone? nearest;
  final double? distanceM;
}

/// Enter at [radiusM]. Leave only after the distance grows past radius * [exitFactor],
/// so a fix that jitters on the boundary does not capture twice.
class GeofenceTracker {
  GeofenceTracker(this.zones, {required this.radiusM, this.exitFactor = 1.5, this.directionCheck = true});

  final List<WorkZone> zones;
  final double radiusM;
  final double exitFactor;

  /// When on, a zone is entered only if the vehicle is heading the way the
  /// zone's traffic flows, so work on the other side of the road is ignored.
  final bool directionCheck;
  final Set<String> _inside = {};

  /// [courseDeg] is the vehicle's direction of travel, or null if not known
  /// yet (then direction is not checked).
  GeofenceUpdate update(LatLng p, {double? courseDeg}) {
    final entered = <WorkZone>[];
    final opposite = <WorkZone>[];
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
        final expected = directionCheck && courseDeg != null ? zone.expectedCourse(p) : null;
        if (expected != null && !expected.allows(courseDeg!)) {
          // Checked again on the next fix, in case the vehicle turns onto it.
          opposite.add(zone);
          continue;
        }
        _inside.add(zone.id);
        entered.add(zone);
      } else if (!now && was) {
        _inside.remove(zone.id);
      }
      if (now) any = true;
    }
    return GeofenceUpdate(
      entered: entered,
      inside: any,
      nearest: nearest,
      distanceM: nearestD,
      opposite: opposite,
    );
  }
}

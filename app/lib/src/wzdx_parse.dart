import 'geo.dart';

class _Built {
  _Built(this.kind, this.parts);
  final GeomKind kind;
  final List<List<LatLng>> parts;
}

LatLng? _point(Object? coords) {
  if (coords is! List || coords.length < 2) return null;
  final lon = coords[0];
  final lat = coords[1];
  if (lon is! num || lat is! num) return null;
  return LatLng(lat.toDouble(), lon.toDouble());
}

List<LatLng> _positions(Object? coords) {
  if (coords is! List) return const [];
  final out = <LatLng>[];
  for (final c in coords) {
    final p = _point(c);
    if (p != null) out.add(p);
  }
  return out;
}

_Built? _geometry(Map geom) {
  final type = geom['type']?.toString();
  final coords = geom['coordinates'];
  switch (type) {
    case 'LineString':
      final line = _positions(coords);
      if (line.length < 2) return null;
      return _Built(GeomKind.line, [line]);
    case 'MultiLineString':
      final parts = <List<LatLng>>[];
      if (coords is List) {
        for (final part in coords) {
          final line = _positions(part);
          if (line.length >= 2) parts.add(line);
        }
      }
      if (parts.isEmpty) return null;
      return _Built(GeomKind.line, parts);
    case 'Point':
      final p = _point(coords);
      if (p == null) return null;
      return _Built(GeomKind.points, [
        [p]
      ]);
    case 'MultiPoint':
      final pts = _positions(coords);
      if (pts.isEmpty) return null;
      return _Built(GeomKind.points, [pts]);
    case 'Polygon':
      if (coords is! List || coords.isEmpty) return null;
      final ring = _positions(coords.first);
      if (ring.length < 3) return null;
      return _Built(GeomKind.polygon, [ring]);
    case 'MultiPolygon':
      final parts = <List<LatLng>>[];
      if (coords is List) {
        for (final poly in coords) {
          if (poly is List && poly.isNotEmpty) {
            final ring = _positions(poly.first);
            if (ring.length >= 3) parts.add(ring);
          }
        }
      }
      if (parts.isEmpty) return null;
      return _Built(GeomKind.polygon, parts);
    default:
      return null;
  }
}

/// Reads a WZDx FeatureCollection. LineString and MultiPoint are the spec
/// geometries; Polygon is accepted so a hand-drawn geofence still loads.
List<WorkZone> parseWzdx(Object? decoded) {
  if (decoded is! Map) return const [];
  final features = decoded['features'];
  if (features is! List) return const [];
  final zones = <WorkZone>[];
  for (final raw in features) {
    if (raw is! Map) continue;
    final props = raw['properties'];
    final core = props is Map ? props['core_details'] : null;
    final coreMap = core is Map ? core : const {};
    final names = coreMap['road_names'];
    final name = names is List && names.isNotEmpty
        ? names.map((e) => '$e').join(', ')
        : (coreMap['name'] ?? raw['id'] ?? 'work zone').toString();
    final id = (raw['id'] ?? coreMap['name'] ?? 'event-${zones.length}').toString();
    final geom = raw['geometry'];
    if (geom is! Map) continue;
    final built = _geometry(geom);
    if (built == null) continue;
    zones.add(WorkZone(
      id: id,
      name: name,
      direction: (coreMap['direction'] ?? 'unknown').toString(),
      description: (coreMap['description'] ?? '').toString(),
      kind: built.kind,
      parts: built.parts,
    ));
  }
  return zones;
}

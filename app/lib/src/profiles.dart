import 'dart:convert';

/// Which port setting a step uses. Lets one override reach every step of that
/// kind (the laptop simulator serves the command API on 8080, not 80).
enum PortRole { cmd, stream, rtsp }

PortRole _role(Object? raw, PortRole fallback) {
  switch (raw) {
    case 'cmd':
      return PortRole.cmd;
    case 'stream':
      return PortRole.stream;
    case 'rtsp':
      return PortRole.rtsp;
    default:
      return fallback;
  }
}

/// One HTTP GET on the dashcam (a command, a status read, a link lookup).
class HttpStep {
  const HttpStep({required this.port, required this.path, this.pattern, this.role = PortRole.cmd});
  final int port;
  final String path;
  final String? pattern;
  final PortRole role;

  static HttpStep? parse(Object? raw) {
    if (raw is! Map) return null;
    final port = raw['port'];
    final path = raw['path'];
    if (port is! int || path is! String) return null;
    return HttpStep(
      port: port,
      path: path,
      pattern: raw['pattern'] is String ? raw['pattern'] as String : null,
      role: _role(raw['role'], PortRole.cmd),
    );
  }
}

/// How to tell that a host is this family: an HTTP GET whose body contains
/// [expect], or a TCP port that accepts a connection.
class ProbeSpec {
  const ProbeSpec({required this.kind, required this.port, this.path = '/', this.expect = ''});
  final String kind;
  final int port;
  final String path;
  final String expect;
}

/// One way to get pictures: `snapshot` (a GET that returns one JPEG), `mjpeg`
/// (a multipart JPEG stream) or `rtsp` (H.264 video).
class FrameSourceSpec {
  const FrameSourceSpec({required this.type, required this.port, required this.path, required this.role});
  final String type;
  final int port;
  final String path;
  final PortRole role;

  static FrameSourceSpec? parse(Object? raw) {
    if (raw is! Map) return null;
    final type = raw['type'];
    final port = raw['port'];
    final path = raw['path'];
    if (type is! String || port is! int || path is! String) return null;
    if (type != 'snapshot' && type != 'mjpeg' && type != 'rtsp') return null;
    final fallback = type == 'rtsp'
        ? PortRole.rtsp
        : type == 'mjpeg'
            ? PortRole.stream
            : PortRole.cmd;
    return FrameSourceSpec(type: type, port: port, path: path, role: _role(raw['role'], fallback));
  }
}

class DashcamProfile {
  const DashcamProfile({
    required this.id,
    required this.name,
    required this.status,
    required this.hosts,
    required this.sources,
    this.probe,
    this.prepare = const [],
    this.liveLink,
    this.recording,
    this.notes = '',
  });

  final String id;
  final String name;
  final String status;
  final List<String> hosts;
  final ProbeSpec? probe;
  final List<HttpStep> prepare;
  final HttpStep? liveLink;
  final HttpStep? recording;
  final List<FrameSourceSpec> sources;
  final String notes;

  static DashcamProfile? parse(Object? raw) {
    if (raw is! Map) return null;
    final id = raw['id'];
    if (id is! String || id.isEmpty) return null;
    ProbeSpec? probe;
    final p = raw['probe'];
    if (p is Map && p['port'] is int) {
      probe = ProbeSpec(
        kind: p['kind'] == 'tcp' ? 'tcp' : 'http',
        port: p['port'] as int,
        path: p['path'] is String ? p['path'] as String : '/',
        expect: p['expect'] is String ? p['expect'] as String : '',
      );
    }
    return DashcamProfile(
      id: id,
      name: (raw['name'] ?? id).toString(),
      status: (raw['status'] ?? 'unverified').toString(),
      hosts: [
        if (raw['hosts'] is List)
          for (final h in raw['hosts'] as List)
            if (h is String && h.isNotEmpty) h,
      ],
      probe: probe,
      prepare: [
        if (raw['prepare'] is List)
          for (final s in raw['prepare'] as List)
            if (HttpStep.parse(s) != null) HttpStep.parse(s)!,
      ],
      liveLink: HttpStep.parse(raw['live_link']),
      recording: HttpStep.parse(raw['recording']),
      sources: [
        if (raw['sources'] is List)
          for (final s in raw['sources'] as List)
            if (FrameSourceSpec.parse(s) != null) FrameSourceSpec.parse(s)!,
      ],
      notes: (raw['notes'] ?? '').toString(),
    );
  }
}

class ProfileSet {
  const ProfileSet(this.profiles);
  final List<DashcamProfile> profiles;

  static ProfileSet parse(String text) {
    final doc = jsonDecode(text);
    final list = doc is Map ? doc['profiles'] : null;
    if (list is! List) throw const FormatException('dashcam profiles: no "profiles" list');
    final out = <DashcamProfile>[];
    for (final raw in list) {
      final p = DashcamProfile.parse(raw);
      if (p != null) out.add(p);
    }
    if (out.isEmpty) throw const FormatException('dashcam profiles: list is empty');
    return ProfileSet(out);
  }

  DashcamProfile? byId(String id) {
    for (final p in profiles) {
      if (p.id == id) return p;
    }
    return null;
  }
}

/// Where one dashcam lives. A port of 0 means "use the profile's own port".
class DashcamTarget {
  const DashcamTarget({required this.host, this.cmdPort = 0, this.streamPort = 0, this.rtspPort = 0});
  final String host;
  final int cmdPort;
  final int streamPort;
  final int rtspPort;

  int port(PortRole role, int profilePort) {
    final override = switch (role) {
      PortRole.cmd => cmdPort,
      PortRole.stream => streamPort,
      PortRole.rtsp => rtspPort,
    };
    return override > 0 ? override : profilePort;
  }

  Uri httpUri(PortRole role, int profilePort, String path) =>
      Uri.parse('http://$host:${port(role, profilePort)}${path.startsWith('/') ? path : '/$path'}');

  Uri sourceUri(FrameSourceSpec s) {
    final scheme = s.type == 'rtsp' ? 'rtsp' : 'http';
    final path = s.path.startsWith('/') ? s.path : '/${s.path}';
    return Uri.parse('$scheme://$host:${port(s.role, s.port)}$path');
  }
}

/// True for RFC 1918 and loopback IPv4 addresses. The app only probes hosts on
/// the local network, never a public address.
bool isPrivateHost(String host) {
  final parts = host.split('.');
  if (parts.length != 4) return host == 'localhost';
  final n = [for (final p in parts) int.tryParse(p)];
  if (n.any((v) => v == null || v < 0 || v > 255)) return false;
  final a = n[0]!;
  final b = n[1]!;
  return a == 10 || a == 127 || (a == 172 && b >= 16 && b <= 31) || (a == 192 && b == 168);
}

bool sameSlash24(String a, String b) {
  final pa = a.split('.');
  final pb = b.split('.');
  if (pa.length != 4 || pb.length != 4) return false;
  return pa[0] == pb[0] && pa[1] == pb[1] && pa[2] == pb[2];
}

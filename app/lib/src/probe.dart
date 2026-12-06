import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'dashcam.dart';
import 'profiles.dart';

/// One thing the test tried, and how it went.
class ProbeStep {
  const ProbeStep({required this.name, required this.ok, required this.detail, required this.ms});
  final String name;
  final bool ok;
  final String detail;
  final int ms;

  Map<String, Object?> toJson() => {'name': name, 'ok': ok, 'detail': detail, 'ms': ms};
}

/// The dashcam the test settled on. Ports are 0 unless the camera answered on
/// a port other than the profile's own.
class DashcamChoice {
  const DashcamChoice({
    required this.profileId,
    required this.host,
    this.cmdPort = 0,
    this.streamPort = 0,
    this.rtspPort = 0,
  });
  final String profileId;
  final String host;
  final int cmdPort;
  final int streamPort;
  final int rtspPort;

  DashcamTarget get target =>
      DashcamTarget(host: host, cmdPort: cmdPort, streamPort: streamPort, rtspPort: rtspPort);
}

class ProbeReport {
  ProbeReport({required this.startedAt, required this.hostsTried});

  final DateTime startedAt;
  final List<String> hostsTried;
  final List<ProbeStep> steps = [];
  final Map<String, List<int>> openPorts = {};

  String? gateway;
  String? wifiName;
  DashcamChoice? choice;
  String? profileName;
  String? profileStatus;
  String? sourceType;
  String? sourceUrl;
  int? frameBytes;
  String? frameSize;
  int? clipFrames;
  String? codec;

  /// Dashcam recording state before and after live view (null = not known).
  bool? recordingBefore;
  bool? recordingAfter;

  /// First JPEG the dashcam returned, for the on-screen preview. Not saved.
  Uint8List? preview;

  bool get framesOk => sourceType != null;

  String get verdict {
    if (framesOk) {
      final what = sourceType == 'rtsp' ? 'a video clip' : 'JPEG frames';
      return 'Works: $profileName gives $what ($sourceType).';
    }
    if (choice != null) {
      return 'Found $profileName, but could not get frames from it.';
    }
    if (openPorts.isEmpty) {
      return 'No dashcam answered. Is the phone on the dashcam Wi-Fi, and is the dashcam app closed?';
    }
    return 'Something answered, but it is not a dashcam family the app knows.';
  }

  Map<String, Object?> toJson() => {
        'report': 'cam2wzdx-dashcam-test',
        'version': 1,
        'started_at': startedAt.toUtc().toIso8601String(),
        'verdict': verdict,
        'frames_ok': framesOk,
        'wifi_name': wifiName,
        'gateway': gateway,
        'hosts_tried': hostsTried,
        'open_ports': openPorts,
        'profile': choice?.profileId,
        'profile_name': profileName,
        'profile_status': profileStatus,
        'host': choice?.host,
        'cmd_port': choice?.cmdPort,
        'stream_port': choice?.streamPort,
        'rtsp_port': choice?.rtspPort,
        'source_type': sourceType,
        'source_url': sourceUrl,
        'frame_bytes': frameBytes,
        'frame_size': frameSize,
        'clip_frames': clipFrames,
        'codec': codec,
        'recording_before': recordingBefore,
        'recording_after': recordingAfter,
        'steps': [for (final s in steps) s.toJson()],
      };

  String toPrettyJson() => const JsonEncoder.withIndent('  ').convert(toJson());
}

/// Width x height from a JPEG's frame header, or null.
String? jpegSize(List<int> b) {
  var i = 2;
  while (i + 9 < b.length) {
    if (b[i] != 0xFF) {
      i++;
      continue;
    }
    final marker = b[i + 1];
    if (marker == 0xFF) {
      i++;
      continue;
    }
    if (marker == 0xD8 || (marker >= 0xD0 && marker <= 0xD7) || marker == 0x01) {
      i += 2;
      continue;
    }
    final len = (b[i + 2] << 8) | b[i + 3];
    final isSof = marker >= 0xC0 && marker <= 0xCF && marker != 0xC4 && marker != 0xC8 && marker != 0xCC;
    if (isSof) {
      final h = (b[i + 5] << 8) | b[i + 6];
      final w = (b[i + 7] << 8) | b[i + 8];
      return '${w}x$h';
    }
    if (len < 2) return null;
    i += 2 + len;
  }
  return null;
}

/// Finds out what is on the dashcam Wi-Fi and how to get frames from it.
class DashcamProber {
  DashcamProber({required this.profiles, required this.transport});

  final ProfileSet profiles;
  final DashcamTransport transport;

  static const _scanPorts = [80, 554, 8192, 8080, 7878, 8554];
  static const _quick = Duration(milliseconds: 2500);

  /// Hosts worth trying, most likely first: what the user typed, the Wi-Fi
  /// gateway (a dashcam is its own gateway), then each profile's usual address.
  /// A public-looking profile address is tried only if it is the gateway.
  static List<String> candidateHosts({
    required ProfileSet profiles,
    String? userHost,
    String? gateway,
  }) {
    final out = <String>[];
    void add(String? h) {
      final v = h?.trim() ?? '';
      if (v.isNotEmpty && !out.contains(v)) out.add(v);
    }

    add(userHost);
    add(gateway);
    for (final p in profiles.profiles) {
      for (final h in p.hosts) {
        if (isPrivateHost(h) || h == gateway) add(h);
      }
    }
    return out;
  }

  Future<bool> _portOpen(String host, int port) async {
    try {
      final conn = await transport.connect(host, port, timeout: const Duration(milliseconds: 1500));
      await conn.close();
      return true;
    } on Object {
      return false;
    }
  }

  Future<bool?> _recording(DashcamProfile p, DashcamTarget t) async {
    final step = p.recording;
    if (step == null || step.pattern == null) return null;
    try {
      final body = utf8.decode(
        await transport.getBytes(t.httpUri(step.role, step.port, step.path), timeout: _quick),
        allowMalformed: true,
      );
      final m = RegExp(step.pattern!).firstMatch(body);
      if (m == null) return null;
      return m.group(1) != '0';
    } on Object {
      return null;
    }
  }

  Future<bool> _matches(DashcamProfile p, String host, int port, ProbeReport report) async {
    final probe = p.probe!;
    final clock = Stopwatch()..start();
    var ok = false;
    var detail = '';
    try {
      if (probe.kind == 'tcp') {
        ok = await _portOpen(host, port);
        detail = ok ? 'port $port is open' : 'port $port is closed';
      } else {
        final path = probe.path.startsWith('/') ? probe.path : '/${probe.path}';
        final body = await transport.getBytes(Uri.parse('http://$host:$port$path'), timeout: _quick);
        final text = utf8.decode(body, allowMalformed: true);
        ok = probe.expect.isEmpty || text.contains(probe.expect);
        detail = ok ? 'answered on port $port' : 'answered on port $port, but not like ${p.name}';
      }
    } on Object catch (e) {
      detail = _short(e);
    }
    report.steps.add(ProbeStep(name: 'Is $host a ${p.name}?', ok: ok, detail: detail, ms: clock.elapsedMilliseconds));
    return ok;
  }

  /// Tries the profile's sources on [target]. Fills [report] and returns true
  /// when one of them gives pictures.
  Future<bool> _testSources(DashcamProfile p, DashcamTarget target, ProbeReport report) async {
    final adapter = ProfileAdapter(profile: p, target: target, transport: transport, clipSeconds: 1.5);
    await adapter.prepare();
    for (final s in await adapter.sources()) {
      final clock = Stopwatch()..start();
      // Skip a closed port quickly instead of waiting for a long HTTP timeout.
      final port = s.uri.hasPort ? s.uri.port : (s.type == 'rtsp' ? 554 : 80);
      final known = report.openPorts[s.uri.host] ?? const <int>[];
      if (!known.contains(port) && !await _portOpen(s.uri.host, port)) {
        report.steps.add(ProbeStep(
          name: 'Get ${s.type == 'rtsp' ? 'video' : 'a frame'} from ${s.uri}',
          ok: false,
          detail: 'port $port is closed',
          ms: clock.elapsedMilliseconds,
        ));
        continue;
      }
      try {
        final got = await adapter.read(s, 1);
        report.sourceType = s.type;
        report.sourceUrl = s.uri.toString();
        if (got.isClip) {
          report.codec = got.clipCodec;
          report.frameBytes = got.clip!.length;
          report.steps.add(ProbeStep(
            name: 'Get video from ${s.uri}',
            ok: true,
            detail: '${got.clipCodec} clip, ${(got.clip!.length / 1024).toStringAsFixed(0)} KB',
            ms: clock.elapsedMilliseconds,
          ));
        } else {
          final jpg = got.jpegs.first;
          report.preview = jpg;
          report.frameBytes = jpg.length;
          report.frameSize = jpegSize(jpg);
          report.codec = 'jpeg';
          report.steps.add(ProbeStep(
            name: 'Get a frame from ${s.uri}',
            ok: true,
            detail: '${report.frameSize ?? 'JPEG'}, ${(jpg.length / 1024).toStringAsFixed(0)} KB',
            ms: clock.elapsedMilliseconds,
          ));
        }
        return true;
      } on Object catch (e) {
        report.steps.add(ProbeStep(
          name: 'Get ${s.type == 'rtsp' ? 'video' : 'a frame'} from ${s.uri}',
          ok: false,
          detail: _short(e),
          ms: clock.elapsedMilliseconds,
        ));
      }
    }
    return false;
  }

  /// [overrides] carries non-default ports to try as well (the simulator
  /// serves commands on 8080). Only its ports are used, not its host.
  Future<ProbeReport> run({
    required List<String> hosts,
    DashcamTarget overrides = const DashcamTarget(host: ''),
    String? gateway,
    String? wifiName,
  }) async {
    final report = ProbeReport(startedAt: DateTime.now(), hostsTried: List.of(hosts))
      ..gateway = gateway
      ..wifiName = wifiName;

    // 1. Which hosts are there at all?
    final scan = <int>{..._scanPorts, overrides.cmdPort, overrides.streamPort, overrides.rtspPort}..remove(0);
    final alive = <String>[];
    final clock = Stopwatch()..start();
    final scans = await Future.wait([
      for (final host in hosts) Future.wait([for (final port in scan) _portOpen(host, port)]),
    ]);
    for (var h = 0; h < hosts.length; h++) {
      final host = hosts[h];
      final open = <int>[];
      var i = 0;
      for (final port in scan) {
        if (scans[h][i++]) open.add(port);
      }
      if (open.isNotEmpty) {
        alive.add(host);
        report.openPorts[host] = open;
      }
      report.steps.add(ProbeStep(
        name: 'Look for a device at $host',
        ok: open.isNotEmpty,
        detail: open.isEmpty ? 'no answer' : 'open ports: ${open.join(', ')}',
        ms: clock.elapsedMilliseconds,
      ));
    }

    // 2. Known families, by their own handshake.
    for (final host in alive) {
      for (final p in profiles.profiles) {
        final probe = p.probe;
        if (probe == null) continue;
        // An open port alone says little, so a port-only check counts only at
        // the family's own address.
        if (probe.kind == 'tcp' && !p.hosts.contains(host)) continue;
        final ports = <int>{probe.port, if (probe.kind == 'http' && overrides.cmdPort > 0) overrides.cmdPort};
        for (final port in ports) {
          if (!(report.openPorts[host] ?? const []).contains(port) && probe.kind == 'http') {
            continue;
          }
          if (!await _matches(p, host, port, report)) continue;
          final target = DashcamTarget(
            host: host,
            cmdPort: port == probe.port ? 0 : port,
            streamPort: overrides.streamPort,
            rtspPort: overrides.rtspPort,
          );
          report
            ..choice = DashcamChoice(
              profileId: p.id,
              host: host,
              cmdPort: target.cmdPort,
              streamPort: target.streamPort,
              rtspPort: target.rtspPort,
            )
            ..profileName = p.name
            ..profileStatus = p.status;
          report.recordingBefore = await _recording(p, target);
          final ok = await _testSources(p, target, report);
          report.recordingAfter = await _recording(p, target);
          if (ok) return report;
          break;
        }
        if (report.choice?.profileId == p.id && report.choice?.host == host) break;
      }
      if (report.framesOk) return report;
    }

    // 3. No family gave frames: try the generic sources on every live host.
    for (final host in alive) {
      for (final p in profiles.profiles) {
        if (p.probe != null || p.sources.isEmpty) continue;
        final target = DashcamTarget(
          host: host,
          cmdPort: overrides.cmdPort,
          streamPort: overrides.streamPort,
          rtspPort: overrides.rtspPort,
        );
        if (await _testSources(p, target, report)) {
          report
            ..choice = DashcamChoice(
              profileId: p.id,
              host: host,
              cmdPort: target.cmdPort,
              streamPort: target.streamPort,
              rtspPort: target.rtspPort,
            )
            ..profileName = p.name
            ..profileStatus = p.status;
          return report;
        }
      }
    }
    return report;
  }
}

String _short(Object e) {
  final s = e.toString().replaceAll('\n', ' ');
  return s.length > 160 ? '${s.substring(0, 160)}…' : s;
}

// Replay a drive through the sample work zone on a laptop, using the app's own
// logic: find the dashcam, watch the position, grab frames on entering the
// work zone, send them to the checker, and print the verdict.
//
// Start the simulated dashcam and the checker first (see the README), then
// from the app/ folder:
//
//   dart run tool/drive.dart --host 127.0.0.1 --cmd-port 8080 --rtsp-port 8554
//   dart run tool/drive.dart ... --reverse     # drive the other way: no capture
//
// The verified record is then at <server>/feed/wzdx.
import 'dart:convert';
import 'dart:io';

import 'package:cam2wzdx/src/dashcam.dart';
import 'package:cam2wzdx/src/monitor.dart';
import 'package:cam2wzdx/src/profiles.dart';
import 'package:cam2wzdx/src/replay.dart';
import 'package:cam2wzdx/src/settings.dart';
import 'package:cam2wzdx/src/setup.dart';
import 'package:cam2wzdx/src/upload_queue.dart';
import 'package:cam2wzdx/src/wzdx_parse.dart';

Future<void> main(List<String> args) async {
  String? opt(String name) {
    final i = args.indexOf(name);
    return i >= 0 && i + 1 < args.length ? args[i + 1] : null;
  }

  if (args.contains('--help') || args.contains('-h')) {
    stdout.writeln('usage: dart run tool/drive.dart [--server URL] [--host IP] [--cmd-port N] '
        '[--stream-port N] [--rtsp-port N] [--reverse] [--tick-ms N] [--save-frames DIR]');
    return;
  }
  final settings = AppSettings(
    serverUrl: opt('--server') ?? 'http://127.0.0.1:8000',
    dashcamHost: opt('--host') ?? '',
    cmdPort: int.tryParse(opt('--cmd-port') ?? '') ?? 0,
    streamPort: int.tryParse(opt('--stream-port') ?? '') ?? 0,
    rtspPort: int.tryParse(opt('--rtsp-port') ?? '') ?? 0,
  );
  final reverse = args.contains('--reverse');
  final tick = Duration(milliseconds: int.tryParse(opt('--tick-ms') ?? '') ?? 150);

  final profiles = ProfileSet.parse(File('assets/dashcam_profiles.json').readAsStringSync());
  final zones = parseWzdx(jsonDecode(File('assets/sample_wzdx.geojson').readAsStringSync()));
  var route = parseRoute(jsonDecode(File('assets/replay_route.geojson').readAsStringSync()));
  if (reverse) route = ReplayRoute(route.points.reversed.toList(), speedMps: route.speedMps, name: route.name);

  stdout.writeln('Looking for the dashcam...');
  final setup = await setUpDashcam(settings: settings, profiles: profiles, transport: HttpDashcamTransport());
  stdout.writeln(setup.description);
  for (final z in zones) {
    stdout.writeln('Work zone in the feed: ${z.name} (${z.direction})');
  }
  stdout.writeln('Driving the replay route${reverse ? ' in reverse' : ''}, ${route.lengthM.round()} m');

  var results = 0;
  String? lastMessage;
  final saveDir = opt('--save-frames');
  final session = MonitorSession(
    zones: zones,
    dashcam: saveDir == null ? setup.adapter : _SavingAdapter(setup.adapter, Directory(saveDir)),
    queue: UploadQueue(transport: HttpUploadTransport(), store: MemoryUploadStore()),
    verifyUrl: settings.verifyUrl,
    frameCount: settings.frameCount,
    radiusM: settings.geofenceRadiusM,
    onUpdate: (snap) {
      final m = snap.message;
      if (m == null || m == lastMessage) return;
      lastMessage = m;
      final d = snap.distanceM;
      stdout.writeln('  ${d == null ? '' : '${d.round().toString().padLeft(4)} m to the work zone  '}$m');
    },
    onRecord: (r) {
      results++;
      stdout.writeln('RESULT  ${r.status}${r.votes == null ? '' : ' ${r.votes}'}'
          '${r.workerPresent == true ? ', workers seen' : ''}'
          '${r.source == null ? '' : '  (frames via ${r.source})'}');
      if (r.status == 'ERROR' || r.status == 'QUEUED') stdout.writeln('        ${r.detail}');
    },
  );
  for (var d = 0.0; d <= route.lengthM; d += 15) {
    final p = route.pointAt(d);
    await session.onFix(GeoFix(lat: p.lat, lon: p.lon, time: DateTime.now().toUtc(), speedMps: route.speedMps));
    await Future<void>.delayed(tick);
  }
  if (results == 0) {
    stdout.writeln('No capture on this drive.');
  } else {
    stdout.writeln('Verified record: ${settings.serverUrl}/feed/wzdx');
  }
  exit(0);
}

/// Keeps a copy of what was captured, to look at after a demo. The phone app
/// never does this.
class _SavingAdapter implements DashcamAdapter {
  _SavingAdapter(this.inner, this.dir);
  final DashcamAdapter inner;
  final Directory dir;
  int _pass = 0;

  @override
  Future<Capture> capture(int n) async {
    final got = await inner.capture(n);
    _pass++;
    dir.createSync(recursive: true);
    for (var i = 0; i < got.jpegs.length; i++) {
      File('${dir.path}/pass${_pass}_frame${(i + 1).toString().padLeft(2, '0')}.jpg').writeAsBytesSync(got.jpegs[i]);
    }
    if (got.isClip) File('${dir.path}/pass$_pass.${got.clipCodec ?? 'h264'}').writeAsBytesSync(got.clip!);
    stdout.writeln('  saved the captured frames to ${dir.path}');
    return got;
  }
}

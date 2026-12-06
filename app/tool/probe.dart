// Test a dashcam from a laptop, with the same code the phone app uses.
//
// Join the laptop to the dashcam's Wi-Fi (close the dashcam's phone app first),
// then from the app/ folder:
//
//   dart run tool/probe.dart                       # try the usual dashcam addresses
//   dart run tool/probe.dart --host 192.168.1.254  # try one address first
//   dart run tool/probe.dart --host 127.0.0.1 --cmd-port 8080 --only   # the simulator
//
// It prints what it found and writes dashcam-test-report.json.
import 'dart:io';

import 'package:cam2wzdx/src/dashcam.dart';
import 'package:cam2wzdx/src/probe.dart';
import 'package:cam2wzdx/src/profiles.dart';

Future<void> main(List<String> args) async {
  String? opt(String name) {
    final i = args.indexOf(name);
    return i >= 0 && i + 1 < args.length ? args[i + 1] : null;
  }

  if (args.contains('--help') || args.contains('-h')) {
    stdout.writeln('usage: dart run tool/probe.dart [--host IP] [--cmd-port N] [--stream-port N] '
        '[--rtsp-port N] [--only] [--profiles FILE] [--out FILE] [--save-frame FILE]');
    return;
  }
  final profiles = ProfileSet.parse(File(opt('--profiles') ?? 'assets/dashcam_profiles.json').readAsStringSync());
  // --only: test just the --host address, not the usual dashcam addresses too.
  final hosts = args.contains('--only') && opt('--host') != null
      ? [opt('--host')!]
      : DashcamProber.candidateHosts(profiles: profiles, userHost: opt('--host'));
  final prober = DashcamProber(profiles: profiles, transport: HttpDashcamTransport());
  final report = await prober.run(
    hosts: hosts,
    overrides: DashcamTarget(
      host: '',
      cmdPort: int.tryParse(opt('--cmd-port') ?? '') ?? 0,
      streamPort: int.tryParse(opt('--stream-port') ?? '') ?? 0,
      rtspPort: int.tryParse(opt('--rtsp-port') ?? '') ?? 0,
    ),
  );
  for (final s in report.steps) {
    stdout.writeln('${s.ok ? 'ok  ' : 'fail'}  ${s.name}  (${s.detail}, ${s.ms} ms)');
  }
  stdout.writeln('\n${report.verdict}');
  if (report.recordingBefore != null || report.recordingAfter != null) {
    stdout.writeln('Recording before the test: ${report.recordingBefore}, after: ${report.recordingAfter}');
  }
  final out = opt('--out') ?? 'dashcam-test-report.json';
  File(out).writeAsStringSync('${report.toPrettyJson()}\n');
  stdout.writeln('Report saved to $out');
  final frame = opt('--save-frame');
  if (frame != null && report.preview != null) {
    File(frame).writeAsBytesSync(report.preview!);
    stdout.writeln('First frame saved to $frame');
  }
  exit(report.framesOk ? 0 : 1);
}

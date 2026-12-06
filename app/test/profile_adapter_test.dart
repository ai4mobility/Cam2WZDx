import 'package:cam2wzdx/src/dashcam.dart';
import 'package:cam2wzdx/src/profiles.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  final profiles = bundledProfiles();
  final novatek = profiles.byId('novatek')!;

  test('the bundled profile file parses and every profile is usable or says why not', () {
    expect(profiles.profiles.map((p) => p.id),
        containsAll(['novatek', 'blackvue', 'ambarella', 'ddpai', 'generic-mjpeg', 'generic-rtsp']));
    for (final p in profiles.profiles) {
      expect(p.name, isNotEmpty);
      expect(['sim', 'unverified', 'detect-only', 'verified'], contains(p.status), reason: p.id);
      if (p.status != 'detect-only') expect(p.sources, isNotEmpty, reason: p.id);
      expect(p.probe != null || p.sources.isNotEmpty, isTrue, reason: '${p.id} can never be detected');
    }
  });

  test('port overrides apply by role, and 0 means the profile port', () {
    const real = DashcamTarget(host: '192.168.1.254');
    const sim = DashcamTarget(host: '10.0.2.2', cmdPort: 8080, rtspPort: 8554);
    final mjpeg = novatek.sources.firstWhere((s) => s.type == 'mjpeg');
    final rtsp = novatek.sources.firstWhere((s) => s.type == 'rtsp');
    expect(real.sourceUri(mjpeg).toString(), 'http://192.168.1.254:8192/');
    expect(real.sourceUri(rtsp).toString(), 'rtsp://192.168.1.254:554/xxx.mov');
    expect(sim.sourceUri(mjpeg).toString(), 'http://10.0.2.2:8192/');
    expect(sim.sourceUri(rtsp).toString(), 'rtsp://10.0.2.2:8554/xxx.mov');
    expect(sim.httpUri(PortRole.cmd, 80, '/?custom=1&cmd=3016').toString(), 'http://10.0.2.2:8080/?custom=1&cmd=3016');
    // BlackVue serves live view on its command port.
    final bv = profiles.byId('blackvue')!.sources.single;
    expect(sim.sourceUri(bv).toString(), 'http://10.0.2.2:8080/blackvue_live.cgi?direction=F');
  });

  test('only private addresses count as local', () {
    expect(isPrivateHost('192.168.1.254'), isTrue);
    expect(isPrivateHost('10.99.77.1'), isTrue);
    expect(isPrivateHost('172.20.0.1'), isTrue);
    expect(isPrivateHost('193.168.0.1'), isFalse);
    expect(isPrivateHost('8.8.8.8'), isFalse);
    expect(isPrivateHost('example.com'), isFalse);
  });

  test('Novatek: warm-up commands, then the MJPEG link the camera reports', () async {
    final net = FakeNet();
    addNovatek(net, '10.0.2.2', cmd: 8080, link: 'http://10.0.2.2:8192');
    final adapter = ProfileAdapter(
      profile: novatek,
      target: const DashcamTarget(host: '10.0.2.2', cmdPort: 8080),
      transport: net,
    );
    final got = await adapter.capture(3);
    expect(got.jpegs, hasLength(3));
    expect(got.source, 'novatek/mjpeg');
    expect(got.attempts, isEmpty);
    expect(net.gets.any((u) => u.contains('cmd=3016')), isTrue);
    expect(net.gets.any((u) => u.contains('cmd=2015') && u.contains('par=1')), isTrue);
    expect(net.streamCalls.single, 'http://10.0.2.2:8192/');
  });

  test('falls through to the next source and remembers which one worked', () async {
    final net = FakeNet();
    addNovatek(net, '192.168.1.254', mjpeg: false); // newer firmware: no MJPEG port
    final adapter = ProfileAdapter(
      profile: profiles.byId('generic-mjpeg')!,
      target: const DashcamTarget(host: '192.168.1.254'),
      transport: net,
    );
    net.streams.add('192.168.1.254:80/video');
    final first = await adapter.capture(2);
    expect(first.jpegs, hasLength(2));
    expect(first.attempts, hasLength(2), reason: 'two sources failed before /video worked');
    net.streamCalls.clear();
    final second = await adapter.capture(2);
    expect(second.attempts, isEmpty);
    expect(net.streamCalls.single, 'http://192.168.1.254/video');
  });

  test('a detect-only family explains itself instead of failing silently', () async {
    final adapter = ProfileAdapter(
      profile: profiles.byId('ddpai')!,
      target: const DashcamTarget(host: '193.168.0.1'),
      transport: FakeNet(),
    );
    await expectLater(
      adapter.capture(1),
      throwsA(isA<DashcamException>().having((e) => e.message, 'message', contains('cannot read frames'))),
    );
  });

  test('the phone camera takes over when the dashcam gives nothing', () async {
    final dashcam = ProfileAdapter(
      profile: novatek,
      target: const DashcamTarget(host: '192.168.1.254'),
      transport: FakeNet(),
    );
    final adapter = FallbackAdapter(primary: dashcam, fallback: _Phone());
    final got = await adapter.capture(2);
    expect(got.source, 'phone-camera');
    expect(got.jpegs, hasLength(2));
    expect(got.attempts.single, startsWith('dashcam:'));
  });
}

class _Phone implements DashcamAdapter {
  @override
  Future<Capture> capture(int n) async =>
      Capture(source: 'phone-camera', jpegs: List.generate(n, (i) => jpeg(i)));
}

import 'dart:convert';
import 'dart:io';

import 'package:cam2wzdx/src/dashcam.dart';
import 'package:cam2wzdx/src/probe.dart';
import 'package:cam2wzdx/src/profiles.dart';
import 'package:cam2wzdx/src/settings.dart';
import 'package:cam2wzdx/src/setup.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

void main() {
  final profiles = bundledProfiles();
  DashcamProber prober(FakeNet net) => DashcamProber(profiles: profiles, transport: net);

  test('candidate hosts: user address, gateway, then private profile addresses only', () {
    final hosts = DashcamProber.candidateHosts(profiles: profiles, userHost: ' 10.0.2.2 ', gateway: '192.168.1.254');
    expect(hosts.take(2), ['10.0.2.2', '192.168.1.254']);
    expect(hosts, containsAll(['10.99.77.1', '192.168.42.1']));
    expect(hosts, isNot(contains('193.168.0.1')), reason: 'a public-looking address is never probed blindly');
    expect(hosts.toSet().length, hosts.length);
    // ...unless the phone's own gateway is that address (it is on a DDPAI camera's Wi-Fi).
    expect(DashcamProber.candidateHosts(profiles: profiles, gateway: '193.168.0.1'), contains('193.168.0.1'));
  });

  test('finds a Novatek dashcam at its usual address and reports that recording continued', () async {
    final net = FakeNet();
    addNovatek(net, '192.168.1.254');
    final report = await prober(net).run(hosts: ['10.0.2.2', '192.168.1.254', '10.99.77.1']);
    expect(report.framesOk, isTrue);
    expect(report.choice!.profileId, 'novatek');
    expect(report.choice!.host, '192.168.1.254');
    expect(report.choice!.cmdPort, 0, reason: 'default port needs no override');
    expect(report.sourceType, 'mjpeg');
    expect(report.frameBytes, 5);
    expect(report.preview, isNotNull);
    expect(report.recordingBefore, isTrue);
    expect(report.recordingAfter, isTrue);
    expect(report.verdict, startsWith('Works'));
    final json = jsonDecode(report.toPrettyJson()) as Map<String, dynamic>;
    expect(json['profile'], 'novatek');
    expect(json['open_ports'], {'192.168.1.254': [80, 8192]});
    expect((json['steps'] as List).first['ok'], isFalse, reason: '10.0.2.2 did not answer');
  });

  test('finds the simulator on its non-standard ports and keeps them as overrides', () async {
    final net = FakeNet();
    addNovatek(net, '10.0.2.2', cmd: 8080);
    final report = await prober(net).run(
      hosts: ['10.0.2.2'],
      overrides: const DashcamTarget(host: '', cmdPort: 8080, streamPort: 8192),
    );
    expect(report.choice!.profileId, 'novatek');
    expect(report.choice!.cmdPort, 8080);
    expect(report.sourceUrl, 'http://10.0.2.2:8192/');
  });

  test('an unknown camera that streams MJPEG is used through the generic profile', () async {
    final net = FakeNet()
      ..open.add('192.168.1.1:8080')
      ..streams.add('192.168.1.1:8080/?action=stream');
    final report = await prober(net).run(hosts: ['192.168.1.1']);
    expect(report.framesOk, isTrue);
    expect(report.choice!.profileId, 'generic-mjpeg');
    expect(report.sourceUrl, 'http://192.168.1.1:8080/?action=stream');
  });

  test('a Novatek camera with RTSP-only live view yields a video clip', () async {
    final server = FakeRtspServer([
      rtp(nal(5, 50), 1, marker: true),
      for (var i = 0; i < 30; i++) rtp(nal(1, 40), 2 + i, marker: true),
    ]);
    await server.start();
    addTearDown(server.stop);
    final net = FakeNet();
    addNovatek(net, '192.168.1.254', mjpeg: false, link: 'rtsp://192.168.1.254:554/xxx.mov');
    net.open.add('192.168.1.254:554');
    net.rtsp['192.168.1.254:554'] = () async => RawConn.socket(await Socket.connect('127.0.0.1', server.port));
    final report = await prober(net).run(hosts: ['192.168.1.254']);
    expect(report.framesOk, isTrue);
    expect(report.sourceType, 'rtsp');
    expect(report.codec, 'h264');
    expect(report.preview, isNull);
    expect(report.verdict, contains('video clip'));
  });

  test('a web server that is not a dashcam is reported as unknown', () async {
    final net = FakeNet()..open.add('192.168.1.1:80');
    final report = await prober(net).run(hosts: ['192.168.1.1']);
    expect(report.framesOk, isFalse);
    expect(report.choice, isNull);
    expect(report.verdict, contains('not a dashcam family the app knows'));
  });

  test('an open port alone does not make any host a DDPAI or Ambarella camera', () async {
    final net = FakeNet()..open.addAll(['192.168.1.1:80', '192.168.1.1:7878']);
    final report = await prober(net).run(hosts: ['192.168.1.1']);
    expect(report.choice, isNull);
  });

  test('a recognized family the app cannot read yet is named in the verdict', () async {
    final net = FakeNet()..open.add('193.168.0.1:80');
    final report = await prober(net).run(hosts: ['193.168.0.1']);
    expect(report.framesOk, isFalse);
    expect(report.choice!.profileId, 'ddpai');
    expect(report.verdict, 'Found DDPAI, but could not get frames from it.');
  });

  test('nothing on the network gives a plain next step', () async {
    final report = await prober(FakeNet()).run(hosts: ['192.168.1.254']);
    expect(report.verdict, contains('No dashcam answered'));
  });

  test('jpegSize reads width and height from the frame header', () {
    final b = [0xFF, 0xD8, 0xFF, 0xE0, 0, 4, 1, 2, 0xFF, 0xC0, 0, 11, 8, 0x01, 0xE0, 0x03, 0x50, 1, 1, 0x11, 0, 0xFF, 0xD9];
    expect(jpegSize(b), '848x480');
    expect(jpegSize(jpeg(1)), isNull);
  });

  group('setUpDashcam', () {
    test('auto finds the dashcam', () async {
      final net = FakeNet();
      addNovatek(net, '192.168.1.254');
      final setup = await setUpDashcam(
        settings: const AppSettings(dashcamHost: '', cmdPort: 0, streamPort: 0),
        profiles: profiles,
        transport: net,
        gateway: '192.168.1.254',
      );
      expect(setup.description, contains('Novatek'));
      expect((await setup.adapter.capture(2)).source, 'novatek/mjpeg');
    });

    test('auto with no dashcam fails with advice, or uses the phone camera when allowed', () async {
      const settings = AppSettings(dashcamHost: '', cmdPort: 0, streamPort: 0);
      await expectLater(
        setUpDashcam(settings: settings, profiles: profiles, transport: FakeNet()),
        throwsA(isA<StateError>().having((e) => e.message, 'message', contains('Test this dashcam'))),
      );
      final setup = await setUpDashcam(
        settings: settings,
        profiles: profiles,
        transport: FakeNet(),
        phoneCamera: _Phone(),
      );
      expect(setup.description, contains('phone camera'));
      expect((await setup.adapter.capture(1)).source, 'phone-camera');
    });

    test('a fixed profile skips detection', () async {
      final net = FakeNet();
      addNovatek(net, '10.0.2.2', cmd: 8080);
      final setup = await setUpDashcam(
        settings: const AppSettings(profile: 'novatek', dashcamHost: '10.0.2.2', cmdPort: 8080, streamPort: 8192),
        profiles: profiles,
        transport: net,
      );
      expect(net.connects, isEmpty, reason: 'no port scan');
      expect((await setup.adapter.capture(1)).jpegs, hasLength(1));
    });
  });
}

class _Phone implements DashcamAdapter {
  @override
  Future<Capture> capture(int n) async =>
      Capture(source: 'phone-camera', jpegs: List.generate(n, (i) => jpeg(i)));
}

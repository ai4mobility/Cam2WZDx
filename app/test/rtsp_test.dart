import 'dart:io';

import 'package:cam2wzdx/src/dashcam.dart';
import 'package:cam2wzdx/src/rtsp.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

const _sc = [0, 0, 0, 1];

void main() {
  test('depacketizer waits for a key frame, then keeps single, STAP-A and FU-A units', () {
    final d = H264Depacketizer();
    final p1 = nal(1, 20);
    final sps = [0x67, 9, 9];
    final pps = [0x68, 8];
    final idr = nal(5, 3000);
    final next = nal(1, 30);

    d.addRtp(rtp(p1, 1)); // before any key frame: dropped
    expect(d.length, 0);
    expect(d.started, isFalse);

    // SPS + PPS in one STAP-A packet.
    d.addRtp(rtp([24, 0, sps.length, ...sps, 0, pps.length, ...pps], 2));
    // The key frame split into three FU-A fragments.
    final body = idr.sublist(1);
    final ind = (idr[0] & 0xE0) | 28;
    d.addRtp(rtp([ind, 0x80 | 5, ...body.sublist(0, 1000)], 3));
    d.addRtp(rtp([ind, 5, ...body.sublist(1000, 2000)], 4));
    d.addRtp(rtp([ind, 0x40 | 5, ...body.sublist(2000)], 5, marker: true));
    d.addRtp(rtp(next, 6, marker: true));

    expect(d.take(), [..._sc, ...sps, ..._sc, ...pps, ..._sc, ...idr, ..._sc, ...next]);
    expect(d.hasKeyframe, isTrue);
    expect(d.frames, 2);
  });

  test('depacketizer skips RTP padding, CSRC entries and header extensions', () {
    final d = H264Depacketizer();
    final idr = nal(5, 10);
    final packet = [
      0x80 | 0x20 | 0x10 | 1, 96, 0, 1, 0, 0, 0, 1, 0, 0, 0, 9,
      1, 2, 3, 4, // one CSRC
      0xBE, 0xDE, 0, 1, 7, 7, 7, 7, // extension, one 32-bit word
      ...idr,
      0, 0, 3, // padding, last byte is its length
    ];
    d.addRtp(packet);
    expect(d.take(), [..._sc, ...idr]);
  });

  test('a fragment whose start was missed is dropped, not glued to the clip', () {
    final d = H264Depacketizer();
    d.addRtp(rtp(nal(5, 10), 1));
    final before = d.length;
    d.addRtp(rtp([0x7C, 1, 9, 9, 9], 2)); // FU-A middle piece without a start
    expect(d.length, before);
  });

  group('readRtspClip', () {
    late FakeRtspServer server;

    Future<RawConn> open() async => RawConn.socket(await Socket.connect('127.0.0.1', server.port));

    tearDown(() => server.stop());

    test('plays over TCP and returns a clip that starts at the key frame', () async {
      final idr = nal(5, 50);
      final p = nal(1, 40);
      server = FakeRtspServer([
        rtp(nal(1, 30), 1), // tail of the previous group of pictures: must be dropped
        rtp(idr, 2, marker: true),
        for (var i = 0; i < 4; i++) rtp(p, 3 + i, marker: true),
      ]);
      await server.start();
      final conn = await open();
      final url = Uri.parse('rtsp://127.0.0.1:${server.port}/live');
      final clip = await readRtspClip(conn, url, maxDuration: const Duration(milliseconds: 600), maxFrames: 5);
      await conn.close();

      expect(clip.codec, 'h264');
      expect(clip.frames, 5);
      // In-band parameter sets from the SDP come first, then the key frame.
      expect(clip.data.sublist(0, 4 + 3 + 4 + 2), [..._sc, 0x67, 1, 2, ..._sc, 0x68, 3]);
      expect(clip.data.sublist(13, 13 + 4 + idr.length), [..._sc, ...idr]);
      expect(server.requests.map((r) => r.split(' ').first), containsAllInOrder(['OPTIONS', 'DESCRIBE', 'SETUP', 'PLAY']));
      // SETUP goes to the video track from the SDP, not the audio track.
      expect(server.requests.firstWhere((r) => r.startsWith('SETUP')), endsWith('/live/trackID=0'));
    });

    test('says so when the camera streams H.265', () async {
      server = FakeRtspServer(const [], codec: 'H265');
      await server.start();
      final conn = await open();
      await expectLater(
        readRtspClip(conn, Uri.parse('rtsp://127.0.0.1:${server.port}/live')),
        throwsA(isA<DashcamException>().having((e) => e.message, 'message', contains('H265'))),
      );
      await conn.close();
    });

    test('reports a password-protected stream', () async {
      server = FakeRtspServer(const [], describeStatus: 401);
      await server.start();
      final conn = await open();
      await expectLater(
        readRtspClip(conn, Uri.parse('rtsp://127.0.0.1:${server.port}/live')),
        throwsA(isA<DashcamException>().having((e) => e.message, 'message', contains('password'))),
      );
      await conn.close();
    });

    test('fails clearly when no key frame arrives', () async {
      server = FakeRtspServer([rtp(nal(1, 30), 1)]);
      await server.start();
      final conn = await open();
      await expectLater(
        readRtspClip(conn, Uri.parse('rtsp://127.0.0.1:${server.port}/live'),
            maxDuration: const Duration(milliseconds: 200)),
        throwsA(isA<DashcamException>().having((e) => e.message, 'message', contains('key frame'))),
      );
      await conn.close();
    }, timeout: const Timeout(Duration(seconds: 20)));
  });
}

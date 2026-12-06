import 'dart:convert';
import 'dart:typed_data';

import 'package:cam2wzdx/src/dashcam.dart';
import 'package:cam2wzdx/src/geo.dart';
import 'package:cam2wzdx/src/monitor.dart';
import 'package:cam2wzdx/src/records.dart';
import 'package:cam2wzdx/src/replay.dart';
import 'package:cam2wzdx/src/upload_queue.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final zone = WorkZone(
    id: 'sample-usf-wz-001',
    name: 'Demo Corridor',
    direction: 'northbound',
    description: '',
    kind: GeomKind.line,
    parts: const [
      [LatLng(28.060, -82.4139), LatLng(28.064, -82.4139)],
    ],
  );

  MonitorSession session({
    required DashcamAdapter camera,
    required UploadQueue queue,
    List<String>? records,
    List<String>? messages,
    bool directionCheck = true,
    String Function()? passId,
  }) =>
      MonitorSession(
        zones: [zone],
        dashcam: camera,
        queue: queue,
        verifyUrl: 'http://10.0.2.2:8000/verify',
        frameCount: 4,
        radiusM: 120,
        directionCheck: directionCheck,
        passId: passId,
        onUpdate: (snap) => messages?.add(snap.message ?? ''),
        onRecord: (r) => records?.add(r.status),
      );

  test('geofence entry captures once, queues when the checker is down, then uploads', () async {
    final camera = _Camera();
    final transport = _Uploader()..failNext = true;
    final queue = UploadQueue(transport: transport, store: MemoryUploadStore());
    final records = <String>[];
    final s = session(camera: camera, queue: queue, records: records);

    await s.onFix(_fix(28.058));
    expect(camera.calls, 0);

    await s.onFix(_fix(28.062));
    expect(camera.calls, 1);
    expect(records, ['QUEUED']);
    expect(queue.pending, hasLength(1));
    final body = queue.pending.single.body;
    expect(body['source_event_id'], 'sample-usf-wz-001');
    expect(body['road_names'], ['Demo Corridor']);
    expect((body['frames_b64'] as List), hasLength(4));
    expect(body['reset_vote'], isTrue);
    expect(body['frame_source'], 'test/mjpeg');
    expect(body.containsKey('clip_b64'), isFalse);

    await s.onFix(_fix(28.0622));
    expect(camera.calls, 1, reason: 'still inside, no second capture');

    await s.flushQueue();
    expect(records, ['QUEUED', 'ACTIVE']);
    expect(queue.pending, isEmpty);

    // Leave to the north, come around, and drive north through it again.
    await s.onFix(_fix(28.070));
    await s.onFix(_fix(28.050));
    await s.onFix(_fix(28.058));
    await s.onFix(_fix(28.062));
    expect(camera.calls, 2);
    expect(records.last, 'ACTIVE');
  });

  test('each pass gets a new random id and no fixed device id is sent', () async {
    final transport = _Uploader();
    final queue = UploadQueue(transport: transport, store: MemoryUploadStore());
    final s = session(camera: _Camera(), queue: queue);
    await s.onFix(_fix(28.058));
    await s.onFix(_fix(28.062));
    await s.onFix(_fix(28.070));
    await s.onFix(_fix(28.050));
    await s.onFix(_fix(28.058));
    await s.onFix(_fix(28.062));
    expect(transport.bodies, hasLength(2));
    final ids = [for (final b in transport.bodies) b['device_id'] as String];
    expect(ids[0], isNot(ids[1]));
    for (final b in transport.bodies) {
      expect(b['device_id'], matches(RegExp(r'^[0-9a-f]{32}$')));
      expect(b['pass_id'], b['device_id']);
    }
    expect(newPassId(), isNot(newPassId()));
  });

  test('driving the other way past a northbound work zone does not capture', () async {
    final camera = _Camera();
    final queue = UploadQueue(transport: _Uploader(), store: MemoryUploadStore());
    final messages = <String>[];
    final s = session(camera: camera, queue: queue, messages: messages);
    await s.onFix(_fix(28.070));
    await s.onFix(_fix(28.066));
    await s.onFix(_fix(28.062)); // inside the radius, heading south
    await s.onFix(_fix(28.058));
    expect(camera.calls, 0);
    expect(messages, contains(contains('other direction')));

    // With the check turned off, the same drive captures.
    final loose = _Camera();
    final s2 = session(camera: loose, queue: queue, directionCheck: false);
    await s2.onFix(_fix(28.070));
    await s2.onFix(_fix(28.066));
    await s2.onFix(_fix(28.062));
    expect(loose.calls, 1);
  });

  test('an RTSP dashcam sends a clip for the checker to decode', () async {
    final transport = _Uploader();
    final queue = UploadQueue(transport: transport, store: MemoryUploadStore());
    final records = <CaptureRecord>[];
    final s = MonitorSession(
      zones: [zone],
      dashcam: _ClipCamera(),
      queue: queue,
      verifyUrl: 'http://10.0.2.2:8000/verify',
      frameCount: 6,
      radiusM: 120,
      onUpdate: (_) {},
      onRecord: records.add,
    );
    await s.onFix(_fix(28.058));
    await s.onFix(_fix(28.062));
    final body = transport.bodies.single;
    expect(body.containsKey('frames_b64'), isFalse);
    expect(base64Decode(body['clip_b64'] as String), [0, 0, 0, 1, 0x65, 1]);
    expect(body['clip_codec'], 'h264');
    expect(body['clip_frames'], 6);
    expect(records.single.source, 'novatek/rtsp');
    expect(records.single.thumbs, isEmpty);
  });
}

GeoFix _fix(double lat) => GeoFix(lat: lat, lon: -82.4139, time: DateTime.utc(2026, 12, 6, 18));

class _Camera implements DashcamAdapter {
  int calls = 0;

  @override
  Future<Capture> capture(int n) async {
    calls++;
    return Capture(
      source: 'test/mjpeg',
      jpegs: List.generate(n, (i) => Uint8List.fromList([0xFF, 0xD8, i, 0xFF, 0xD9])),
    );
  }
}

class _ClipCamera implements DashcamAdapter {
  @override
  Future<Capture> capture(int n) async => Capture(
        source: 'novatek/rtsp',
        clip: Uint8List.fromList([0, 0, 0, 1, 0x65, 1]),
        clipCodec: 'h264',
      );
}

class _Uploader implements UploadTransport {
  bool failNext = false;
  final bodies = <Map<String, dynamic>>[];

  @override
  Future<Map<String, dynamic>> postJson(Uri url, Map<String, dynamic> body) async {
    if (!failNext) bodies.add(body);
    if (failNext) {
      failNext = false;
      throw RetryableUploadException('no route');
    }
    return {
      'status': 'ACTIVE',
      'votes': '4/4',
      'worker_present': false,
      'verification_id': 'cam2wzdx-test',
      'alert_text': 'Camera sees work-zone activity (advisory).',
      'evidence': [
        {'label': 'Cone', 'count': 4},
      ],
    };
  }
}

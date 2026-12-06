import 'dart:typed_data';

import 'package:cam2wzdx/src/dashcam.dart';
import 'package:cam2wzdx/src/geo.dart';
import 'package:cam2wzdx/src/monitor.dart';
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

  test('geofence entry captures once, queues when the checker is down, then uploads', () async {
    final camera = _Camera();
    final transport = _Uploader()..failNext = true;
    final queue = UploadQueue(transport: transport, store: MemoryUploadStore());
    final records = <String>[];
    final session = MonitorSession(
      zones: [zone],
      dashcam: camera,
      queue: queue,
      deviceId: 'phone',
      verifyUrl: 'http://10.0.2.2:8000/verify',
      frameCount: 4,
      radiusM: 120,
      onUpdate: (_) {},
      onRecord: (r) => records.add(r.status),
    );

    await session.onFix(_fix(28.058));
    expect(camera.calls, 0);

    await session.onFix(_fix(28.062));
    expect(camera.calls, 1);
    expect(records, ['QUEUED']);
    expect(queue.pending, hasLength(1));
    final body = queue.pending.single.body;
    expect(body['source_event_id'], 'sample-usf-wz-001');
    expect(body['road_names'], ['Demo Corridor']);
    expect((body['frames_b64'] as List), hasLength(4));
    expect(body['reset_vote'], isTrue);

    await session.onFix(_fix(28.0622));
    expect(camera.calls, 1, reason: 'still inside, no second capture');

    await session.flushQueue();
    expect(records, ['QUEUED', 'ACTIVE']);
    expect(queue.pending, isEmpty);

    await session.onFix(_fix(28.070));
    await session.onFix(_fix(28.062));
    expect(camera.calls, 2);
    expect(records.last, 'ACTIVE');
  });
}

GeoFix _fix(double lat) => GeoFix(lat: lat, lon: -82.4139, time: DateTime.utc(2026, 12, 6, 18));

class _Camera implements DashcamAdapter {
  int calls = 0;

  @override
  Future<Uint8List> getFrame() async => (await getFrames(1)).first;

  @override
  Future<List<Uint8List>> getFrames(int n) async {
    calls++;
    return List.generate(n, (i) => Uint8List.fromList([0xFF, 0xD8, i, 0xFF, 0xD9]));
  }
}

class _Uploader implements UploadTransport {
  bool failNext = false;

  @override
  Future<Map<String, dynamic>> postJson(Uri url, Map<String, dynamic> body) async {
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

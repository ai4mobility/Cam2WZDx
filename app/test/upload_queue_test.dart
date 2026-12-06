import 'dart:io';

import 'package:cam2wzdx/src/queue_store_io.dart';
import 'package:cam2wzdx/src/upload_queue.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a retryable failure is queued and a later flush delivers it', () async {
    final transport = _Scripted();
    final store = MemoryUploadStore();
    final queue = UploadQueue(transport: transport, store: store);
    transport.failNext = true;
    final queued = await queue.submit('http://checker/verify', {'frames_b64': ['abc']});
    expect(queued.delivered, isFalse);
    expect(queue.pending, hasLength(1));
    expect(store.jobs, hasLength(1));

    final flushed = await queue.flush();
    expect(flushed, hasLength(1));
    expect(flushed.single.response['status'], 'ACTIVE');
    expect(queue.pending, isEmpty);
    expect((await store.load()), isEmpty);
  });

  test('a 400 is not queued', () async {
    final transport = _Scripted()..fatal = true;
    final queue = UploadQueue(transport: transport, store: MemoryUploadStore());
    expect(
      () => queue.submit('http://checker/verify', {'frames_b64': []}),
      throwsA(isA<FatalUploadException>()),
    );
    expect(queue.pending, isEmpty);
  });

  test('file store round-trips a job', () async {
    final dir = Directory.systemTemp.createTempSync('c2w-queue');
    final store = FileUploadStore(dir);
    await store.save([
      UploadJob(id: '1', url: 'http://checker/verify', body: {'lat': 1.5, 'frames_b64': ['qq']}),
    ]);
    final loaded = await FileUploadStore(dir).load();
    expect(loaded.single.id, '1');
    expect(loaded.single.body['lat'], 1.5);
    expect(loaded.single.body['frames_b64'], ['qq']);
    dir.deleteSync(recursive: true);
  });
}

class _Scripted implements UploadTransport {
  bool failNext = false;
  bool fatal = false;

  @override
  Future<Map<String, dynamic>> postJson(Uri url, Map<String, dynamic> body) async {
    if (fatal) throw FatalUploadException('HTTP 400');
    if (failNext) {
      failNext = false;
      throw RetryableUploadException('offline');
    }
    return {'status': 'ACTIVE', 'votes': '3/5', 'advisory_only': true};
  }
}

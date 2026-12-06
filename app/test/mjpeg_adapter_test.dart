import 'dart:convert';
import 'dart:typed_data';

import 'package:cam2wzdx/src/dashcam.dart';
import 'package:cam2wzdx/src/mjpeg.dart';
import 'package:flutter_test/flutter_test.dart';

Uint8List jpeg(int n) => Uint8List.fromList([0xFF, 0xD8, n, 0xFF, 0xD9]);

List<int> stream(String variant, List<Uint8List> frames) {
  final out = <int>[];
  if (variant == 'with_http') {
    out.addAll(utf8.encode('HTTP/1.1 200 OK\r\nContent-Type: multipart/x-mixed-replace; boundary=arflebarfle\r\n\r\n'));
  }
  for (final frame in frames) {
    if (variant == 'crlf_len' || variant == 'with_http') {
      out.addAll(utf8.encode('--arflebarfle\r\nContent-Type: image/jpeg\r\nContent-Length: ${frame.length}\r\n\r\n'));
      out.addAll(frame);
      out.addAll(const [13, 10]);
    } else if (variant == 'no_len') {
      out.addAll(utf8.encode('--b\r\nContent-Type: image/jpeg\r\n\r\n'));
      out.addAll(frame);
    } else {
      out.addAll([0, 0xFF, 0x12]);
      out.addAll(utf8.encode('junk\r\n--b\r\n\r\n'));
      out.addAll(frame);
    }
  }
  return out;
}

void main() {
  final frames = [jpeg(1), jpeg(2), jpeg(3)];

  test('parser accepts length, no length, garbage, and split chunks', () {
    for (final variant in ['crlf_len', 'no_len', 'garbage', 'with_http']) {
      for (final chunk in [1, 5, 100000]) {
        final parser = MjpegParser();
        final data = stream(variant, frames);
        for (var i = 0; i < data.length; i += chunk) {
          final end = i + chunk > data.length ? data.length : i + chunk;
          parser.add(data.sublist(i, end));
        }
        final got = parser.take();
        expect(got, frames, reason: '$variant chunk $chunk');
      }
    }
  });

  test('Novatek adapter issues heartbeat, live view, and the link from cmd 2019', () async {
    final transport = _Scripted();
    final adapter = NovatekHttpAdapter(host: '10.0.2.2', cmdPort: 8080, streamPort: 8192, transport: transport);
    final got = await adapter.getFrames(3);
    expect(got, hasLength(3));
    expect(transport.urls.any((u) => u.contains('cmd=3016')), isTrue);
    expect(transport.urls.any((u) => u.contains('cmd=2015') && u.contains('par=1')), isTrue);
    expect(transport.urls.any((u) => u.contains('cmd=2019')), isTrue);
    expect(transport.streams.single.toString(), 'http://10.0.2.2:8192/');
    final one = await adapter.getFrame();
    expect(one, isNotEmpty);
  });

  test('fake dashcam adapter reads the stream and skips the command API', () async {
    final transport = _Scripted();
    final adapter = FakeDashcamAdapter(host: '10.0.2.2', streamPort: 8192, transport: transport);
    final got = await adapter.getFrames(2);
    expect(got, hasLength(2));
    expect(transport.urls, isEmpty);
    expect(transport.streams.single.toString(), 'http://10.0.2.2:8192/');
  });
}

class _Scripted implements DashcamTransport {
  final urls = <String>[];
  final streams = <Uri>[];

  @override
  Future<List<int>> getBytes(Uri url) async {
    urls.add(url.toString());
    if (url.query.contains('cmd=2019')) {
      return utf8.encode('<MovieLiveViewLink>http://10.0.2.2:8192</MovieLiveViewLink>');
    }
    return utf8.encode('<Status>0</Status>');
  }

  @override
  Future<List<Uint8List>> mjpegFrames(Uri url, {required int count}) async {
    streams.add(url);
    return List.generate(count, (i) => jpeg(i + 1));
  }
}

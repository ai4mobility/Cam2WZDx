import 'dart:convert';
import 'dart:typed_data';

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
}

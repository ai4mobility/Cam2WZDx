import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'mjpeg.dart';

/// "Get a frame / get N frames" in front of whatever is serving the dashcam.
abstract class DashcamAdapter {
  Future<Uint8List> getFrame();
  Future<List<Uint8List>> getFrames(int n);
}

class DashcamException implements Exception {
  DashcamException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Bytes from the dashcam. Tests pass a scripted implementation.
abstract class DashcamTransport {
  Future<List<int>> getBytes(Uri url);
  Future<List<Uint8List>> mjpegFrames(Uri url, {required int count});
}

class HttpDashcamTransport implements DashcamTransport {
  HttpDashcamTransport({http.Client? client}) : _client = client ?? http.Client();
  final http.Client _client;

  @override
  Future<List<int>> getBytes(Uri url) async {
    final res = await _client.get(url).timeout(const Duration(seconds: 8));
    if (res.statusCode != 200) {
      throw DashcamException('HTTP ${res.statusCode} for $url');
    }
    return res.bodyBytes;
  }

  @override
  Future<List<Uint8List>> mjpegFrames(Uri url, {required int count}) {
    return _readMjpeg(url, count: count, headers: const {});
  }
}

/// Sends dashcam HTTP to a local proxy that is bound to the dashcam Wi-Fi.
/// Uploads do not use this transport, so they stay on the default network.
class ProxiedDashcamTransport implements DashcamTransport {
  ProxiedDashcamTransport({required this.proxyPort, http.Client? client})
      : _client = client ?? http.Client();
  final int proxyPort;
  final http.Client _client;

  Uri get _proxy => Uri.parse('http://127.0.0.1:$proxyPort/tunnel');

  Map<String, String> _headers(Uri upstream) => {'X-Upstream-Url': upstream.toString()};

  @override
  Future<List<int>> getBytes(Uri url) async {
    final res = await _client.get(_proxy, headers: _headers(url)).timeout(const Duration(seconds: 8));
    if (res.statusCode != 200) {
      throw DashcamException('HTTP ${res.statusCode} for $url');
    }
    return res.bodyBytes;
  }

  @override
  Future<List<Uint8List>> mjpegFrames(Uri url, {required int count}) {
    return _readMjpeg(_proxy, count: count, headers: _headers(url));
  }
}

Future<List<Uint8List>> _readMjpeg(
  Uri url, {
  required int count,
  required Map<String, String> headers,
}) async {
  final owned = http.Client();
  try {
    final req = http.Request('GET', url);
    req.headers.addAll(headers);
    final res = await owned.send(req).timeout(const Duration(seconds: 8));
    if (res.statusCode != 200) {
      throw DashcamException('Live view HTTP ${res.statusCode} for $url');
    }
    final parser = MjpegParser();
    final out = <Uint8List>[];
    await for (final chunk in res.stream.timeout(const Duration(seconds: 12))) {
      parser.add(chunk);
      out.addAll(parser.take());
      if (out.length >= count) break;
    }
    return out.length > count ? out.sublist(0, count) : out;
  } finally {
    owned.close();
  }
}

Uri commandUri(String host, int port, int cmd, {int? par}) {
  return Uri(
    scheme: 'http',
    host: host,
    port: port,
    path: '/',
    queryParameters: {
      'custom': '1',
      'cmd': '$cmd',
      if (par != null) 'par': '$par',
    },
  );
}

Uri streamUri(String host, int port) => Uri(scheme: 'http', host: host, port: port, path: '/');

/// Generic Novatek / Viofo-style HTTP: heartbeat, start live view, then MJPEG.
class NovatekHttpAdapter implements DashcamAdapter {
  NovatekHttpAdapter({
    required this.host,
    required this.cmdPort,
    required this.streamPort,
    required this.transport,
  });

  final String host;
  final int cmdPort;
  final int streamPort;
  final DashcamTransport transport;

  Future<void> _bestEffort(int cmd, {int? par}) async {
    try {
      await transport.getBytes(commandUri(host, cmdPort, cmd, par: par));
    } on Object {
      // A missing heartbeat should not hide a stream that is already running.
    }
  }

  @override
  Future<Uint8List> getFrame() async {
    final frames = await getFrames(1);
    return frames.first;
  }

  @override
  Future<List<Uint8List>> getFrames(int n) async {
    if (n < 1) throw DashcamException('frame count must be at least 1');
    await _bestEffort(3016);
    await _bestEffort(2015, par: 1);
    var stream = streamUri(host, streamPort);
    try {
      final body = utf8.decode(
        await transport.getBytes(commandUri(host, cmdPort, 2019)),
        allowMalformed: true,
      );
      final match = RegExp(r'MovieLiveViewLink>([^<]+)').firstMatch(body);
      if (match != null) {
        final parsed = Uri.parse(match.group(1)!.trim());
        stream = parsed.path.isEmpty ? parsed.replace(path: '/') : parsed;
      }
    } on Object {
      stream = streamUri(host, streamPort);
    }
    final frames = await transport.mjpegFrames(stream, count: n);
    if (frames.isEmpty) {
      throw DashcamException('Dashcam returned no frames from $stream');
    }
    return frames;
  }
}

/// The laptop fake dashcam speaks the same live-view URL and does not require
/// the command API. Kept separate so tests can tell the two paths apart.
class FakeDashcamAdapter implements DashcamAdapter {
  FakeDashcamAdapter({
    required this.host,
    required this.streamPort,
    required this.transport,
  });

  final String host;
  final int streamPort;
  final DashcamTransport transport;

  @override
  Future<Uint8List> getFrame() async => (await getFrames(1)).first;

  @override
  Future<List<Uint8List>> getFrames(int n) async {
    if (n < 1) throw DashcamException('frame count must be at least 1');
    final frames = await transport.mjpegFrames(streamUri(host, streamPort), count: n);
    if (frames.isEmpty) {
      throw DashcamException('Fake dashcam returned no frames from ${streamUri(host, streamPort)}');
    }
    return frames;
  }
}

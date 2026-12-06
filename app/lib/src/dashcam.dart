import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'mjpeg.dart';
import 'profiles.dart';
import 'rtsp.dart';

/// What one capture produced: JPEG frames, or (for RTSP dashcams) a short
/// H.264 clip that the checker decodes. [source] names how the pictures were
/// obtained, for example `novatek/mjpeg` or `phone-camera`.
class Capture {
  const Capture({
    required this.source,
    this.jpegs = const [],
    this.clip,
    this.clipCodec,
    this.attempts = const [],
  });

  final String source;
  final List<Uint8List> jpegs;
  final Uint8List? clip;
  final String? clipCodec;

  /// Sources that were tried and failed before this one worked.
  final List<String> attempts;

  bool get isClip => clip != null && clip!.isNotEmpty;
}

/// "Get pictures of the road ahead" in front of whatever is serving them.
abstract class DashcamAdapter {
  Future<Capture> capture(int n);
}

class DashcamException implements Exception {
  DashcamException(this.message);
  final String message;
  @override
  String toString() => message;
}

/// A raw two-way byte connection (used for RTSP and for port checks).
class RawConn {
  RawConn({
    required Stream<List<int>> input,
    required void Function(List<int> data) write,
    required Future<void> Function() close,
    List<int> leftover = const [],
  })  : _it = StreamIterator(input),
        _write = write,
        _close = close,
        _pending = List.of(leftover);

  factory RawConn.socket(Socket socket, {List<int> leftover = const []}) => RawConn(
        input: socket,
        write: socket.add,
        close: () async => socket.destroy(),
        leftover: leftover,
      );

  final StreamIterator<List<int>> _it;
  final void Function(List<int> data) _write;
  final Future<void> Function() _close;
  List<int> _pending;

  /// Next chunk, or null when the peer closed. Throws [TimeoutException].
  Future<List<int>?> read({Duration timeout = const Duration(seconds: 5)}) async {
    if (_pending.isNotEmpty) {
      final out = _pending;
      _pending = [];
      return out;
    }
    final more = await _it.moveNext().timeout(timeout);
    return more ? _it.current : null;
  }

  /// Put bytes back so the next [read] returns them first.
  void unread(List<int> data) {
    if (data.isNotEmpty) _pending = [...data, ..._pending];
  }

  void write(List<int> data) => _write(data);

  Future<void> close() async {
    try {
      await _it.cancel().timeout(const Duration(seconds: 1));
    } on Object {
      // The socket is destroyed next either way.
    }
    await _close();
  }
}

/// Bytes from the dashcam. Tests pass a scripted implementation.
abstract class DashcamTransport {
  Future<List<int>> getBytes(Uri url, {Duration timeout = const Duration(seconds: 8)});
  Future<List<Uint8List>> mjpegFrames(Uri url, {required int count});
  Future<RawConn> connect(String host, int port, {Duration timeout = const Duration(seconds: 5)});
}

class HttpDashcamTransport implements DashcamTransport {
  HttpDashcamTransport({http.Client? client}) : _client = client ?? http.Client();
  final http.Client _client;

  @override
  Future<List<int>> getBytes(Uri url, {Duration timeout = const Duration(seconds: 8)}) async {
    final res = await _client.get(url).timeout(timeout);
    if (res.statusCode != 200) {
      throw DashcamException('HTTP ${res.statusCode} for $url');
    }
    return res.bodyBytes;
  }

  @override
  Future<List<Uint8List>> mjpegFrames(Uri url, {required int count}) {
    return _readMjpeg(url, count: count, headers: const {});
  }

  @override
  Future<RawConn> connect(String host, int port, {Duration timeout = const Duration(seconds: 5)}) async {
    final socket = await Socket.connect(host, port, timeout: timeout);
    socket.setOption(SocketOption.tcpNoDelay, true);
    return RawConn.socket(socket);
  }
}

/// Sends dashcam traffic to a local proxy that is bound to the dashcam Wi-Fi.
/// Uploads do not use this transport, so they stay on the default network.
class ProxiedDashcamTransport implements DashcamTransport {
  ProxiedDashcamTransport({required this.proxyPort, http.Client? client})
      : _client = client ?? http.Client();
  final int proxyPort;
  final http.Client _client;

  Uri get _proxy => Uri.parse('http://127.0.0.1:$proxyPort/tunnel');

  Map<String, String> _headers(Uri upstream) => {'X-Upstream-Url': upstream.toString()};

  @override
  Future<List<int>> getBytes(Uri url, {Duration timeout = const Duration(seconds: 8)}) async {
    final res = await _client.get(_proxy, headers: _headers(url)).timeout(timeout);
    if (res.statusCode != 200) {
      throw DashcamException('HTTP ${res.statusCode} for $url');
    }
    return res.bodyBytes;
  }

  @override
  Future<List<Uint8List>> mjpegFrames(Uri url, {required int count}) {
    return _readMjpeg(_proxy, count: count, headers: _headers(url));
  }

  /// Asks the proxy for a raw TCP tunnel (`CONNECT host:port`), used for RTSP.
  @override
  Future<RawConn> connect(String host, int port, {Duration timeout = const Duration(seconds: 5)}) async {
    final socket = await Socket.connect('127.0.0.1', proxyPort, timeout: timeout);
    socket.setOption(SocketOption.tcpNoDelay, true);
    final conn = RawConn.socket(socket);
    conn.write(ascii.encode('CONNECT $host:$port HTTP/1.1\r\nHost: $host:$port\r\n\r\n'));
    final head = <int>[];
    while (true) {
      final chunk = await conn.read(timeout: timeout + const Duration(seconds: 3));
      if (chunk == null) {
        await conn.close();
        throw DashcamException('Proxy closed while opening $host:$port');
      }
      head.addAll(chunk);
      final end = _headEnd(head);
      if (end < 0) {
        if (head.length > 8192) {
          await conn.close();
          throw DashcamException('Proxy sent no reply for $host:$port');
        }
        continue;
      }
      final status = ascii.decode(head.sublist(0, end), allowInvalid: true).split('\r\n').first;
      if (!status.contains(' 200')) {
        await conn.close();
        throw DashcamException('Cannot reach $host:$port ($status)');
      }
      conn.unread(head.sublist(end + 4));
      return conn;
    }
  }
}

int _headEnd(List<int> b) {
  for (var i = 0; i + 3 < b.length; i++) {
    if (b[i] == 13 && b[i + 1] == 10 && b[i + 2] == 13 && b[i + 3] == 10) return i;
  }
  return -1;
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

bool looksLikeJpeg(List<int> b) => b.length > 4 && b[0] == 0xFF && b[1] == 0xD8;

/// One resolved way to get pictures from a dashcam.
class ResolvedSource {
  const ResolvedSource(this.type, this.uri);
  final String type;
  final Uri uri;

  @override
  String toString() => '$type $uri';
}

/// Reads any dashcam described by a [DashcamProfile]: runs the profile's
/// warm-up commands, then tries its frame sources in order until one works.
class ProfileAdapter implements DashcamAdapter {
  ProfileAdapter({
    required this.profile,
    required this.target,
    required this.transport,
    this.clipSeconds = 2.5,
  });

  final DashcamProfile profile;
  final DashcamTarget target;
  final DashcamTransport transport;
  final double clipSeconds;

  /// The source that worked last time is tried first.
  String? _lastGood;

  Future<void> prepare() async {
    for (final step in profile.prepare) {
      try {
        await transport.getBytes(
          target.httpUri(step.role, step.port, step.path),
          timeout: const Duration(seconds: 4),
        );
      } on Object {
        // A missing heartbeat should not hide a stream that is already running.
      }
    }
  }

  /// The profile's sources as full URLs, with the camera's own live-view link
  /// (when it reports one) first.
  Future<List<ResolvedSource>> sources() async {
    final out = <ResolvedSource>[];
    final link = profile.liveLink;
    if (link != null && link.pattern != null) {
      try {
        final body = utf8.decode(
          await transport.getBytes(
            target.httpUri(link.role, link.port, link.path),
            timeout: const Duration(seconds: 4),
          ),
          allowMalformed: true,
        );
        final match = RegExp(link.pattern!).firstMatch(body);
        if (match != null && match.groupCount >= 1) {
          var uri = Uri.parse(match.group(1)!.trim());
          if (uri.path.isEmpty) uri = uri.replace(path: '/');
          if (uri.scheme == 'rtsp') {
            out.add(ResolvedSource('rtsp', uri));
          } else if (uri.scheme == 'http') {
            out.add(ResolvedSource('mjpeg', uri));
          }
        }
      } on Object {
        // No link: use the profile's fixed sources.
      }
    }
    for (final s in profile.sources) {
      final r = ResolvedSource(s.type, target.sourceUri(s));
      if (!out.any((o) => o.toString() == r.toString())) out.add(r);
    }
    final good = _lastGood;
    if (good != null) {
      final i = out.indexWhere((o) => o.toString() == good);
      if (i > 0) out.insert(0, out.removeAt(i));
    }
    return out;
  }

  /// Reads [n] frames (or one clip) from a single source. Throws on failure.
  Future<Capture> read(ResolvedSource s, int n) async {
    final label = '${profile.id}/${s.type}';
    switch (s.type) {
      case 'snapshot':
        final frames = <Uint8List>[];
        for (var i = 0; i < n; i++) {
          final bytes = await transport.getBytes(s.uri, timeout: const Duration(seconds: 5));
          if (!looksLikeJpeg(bytes)) throw DashcamException('snapshot did not return a JPEG');
          frames.add(Uint8List.fromList(bytes));
          if (i + 1 < n) await Future<void>.delayed(const Duration(milliseconds: 150));
        }
        return Capture(source: label, jpegs: frames);
      case 'mjpeg':
        final frames = await transport.mjpegFrames(s.uri, count: n);
        if (frames.isEmpty) throw DashcamException('no JPEG frames in the stream');
        return Capture(source: label, jpegs: frames);
      case 'rtsp':
        final port = s.uri.hasPort ? s.uri.port : 554;
        final conn = await transport.connect(s.uri.host, port);
        try {
          final clip = await readRtspClip(
            conn,
            s.uri,
            maxDuration: Duration(milliseconds: (clipSeconds * 1000).round()),
          );
          return Capture(source: label, clip: clip.data, clipCodec: clip.codec);
        } finally {
          await conn.close();
        }
      default:
        throw DashcamException('unknown source type ${s.type}');
    }
  }

  @override
  Future<Capture> capture(int n) async {
    if (n < 1) throw DashcamException('frame count must be at least 1');
    await prepare();
    final attempts = <String>[];
    for (final s in await sources()) {
      try {
        final got = await read(s, n);
        _lastGood = s.toString();
        return Capture(
          source: got.source,
          jpegs: got.jpegs,
          clip: got.clip,
          clipCodec: got.clipCodec,
          attempts: attempts,
        );
      } on Object catch (e) {
        attempts.add('$s: $e');
      }
    }
    if (attempts.isEmpty) {
      throw DashcamException('${profile.name}: the app cannot read frames from this dashcam family yet');
    }
    throw DashcamException('No frame source worked on ${target.host}. ${attempts.join(' | ')}');
  }
}

/// Tries the dashcam first. If it cannot give pictures, uses [fallback]
/// (the phone's own camera) so the pass is not lost.
class FallbackAdapter implements DashcamAdapter {
  FallbackAdapter({this.primary, required this.fallback});
  final DashcamAdapter? primary;
  final DashcamAdapter fallback;

  @override
  Future<Capture> capture(int n) async {
    final first = primary;
    if (first == null) return fallback.capture(n);
    try {
      return await first.capture(n);
    } on Object catch (e) {
      final got = await fallback.capture(n);
      return Capture(
        source: got.source,
        jpegs: got.jpegs,
        clip: got.clip,
        clipCodec: got.clipCodec,
        attempts: ['dashcam: $e', ...got.attempts],
      );
    }
  }
}

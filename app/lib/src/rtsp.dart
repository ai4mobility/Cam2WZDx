import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'dashcam.dart';

/// A short piece of live video as an H.264 Annex B byte stream (start codes
/// between NAL units), beginning at a key frame. The checker decodes it.
class RtspClip {
  const RtspClip({required this.data, required this.codec, required this.frames, required this.hasKeyframe});
  final Uint8List data;
  final String codec;
  final int frames;
  final bool hasKeyframe;
}

/// What DESCRIBE said about the stream.
class RtspInfo {
  const RtspInfo({required this.codec, required this.trackUrl, required this.parameterSets});
  final String codec;
  final String trackUrl;
  final List<Uint8List> parameterSets;
}

class _Response {
  _Response(this.status, this.headers, this.body);
  final int status;
  final Map<String, String> headers;
  final List<int> body;
}

/// Buffered reads over a [RawConn].
class _Reader {
  _Reader(this.conn);
  final RawConn conn;
  final List<int> _buf = [];
  int _pos = 0;

  int get available => _buf.length - _pos;

  Future<bool> _fill(Duration timeout) async {
    final chunk = await conn.read(timeout: timeout);
    if (chunk == null) return false;
    if (_pos > 65536) {
      _buf.removeRange(0, _pos);
      _pos = 0;
    }
    _buf.addAll(chunk);
    return true;
  }

  Future<int?> peek(Duration timeout) async {
    while (available < 1) {
      if (!await _fill(timeout)) return null;
    }
    return _buf[_pos];
  }

  Future<List<int>?> take(int n, Duration timeout) async {
    while (available < n) {
      if (!await _fill(timeout)) return null;
    }
    final out = _buf.sublist(_pos, _pos + n);
    _pos += n;
    return out;
  }

  /// Bytes up to and including the blank line that ends a header block.
  Future<String?> head(Duration timeout) async {
    while (true) {
      for (var i = _pos; i + 3 < _buf.length; i++) {
        if (_buf[i] == 13 && _buf[i + 1] == 10 && _buf[i + 2] == 13 && _buf[i + 3] == 10) {
          final text = latin1.decode(_buf.sublist(_pos, i));
          _pos = i + 4;
          return text;
        }
      }
      if (available > 65536) throw DashcamException('RTSP reply has no end');
      if (!await _fill(timeout)) return null;
    }
  }
}

class _Session {
  _Session(this.conn, this.url) : reader = _Reader(conn);
  final RawConn conn;
  final Uri url;
  final _Reader reader;
  int _cseq = 0;
  String? session;

  static const _timeout = Duration(seconds: 5);

  void send(String method, String target, [Map<String, String> headers = const {}]) {
    _cseq++;
    final b = StringBuffer('$method $target RTSP/1.0\r\nCSeq: $_cseq\r\nUser-Agent: Cam2WZDx\r\n');
    if (session != null) b.write('Session: $session\r\n');
    headers.forEach((k, v) => b.write('$k: $v\r\n'));
    b.write('\r\n');
    conn.write(latin1.encode(b.toString()));
  }

  Future<_Response> response() async {
    // Skip any interleaved data that arrives before the reply.
    while (true) {
      final first = await reader.peek(_timeout);
      if (first == null) throw DashcamException('RTSP server closed the connection');
      if (first != 0x24) break;
      final hdr = await reader.take(4, _timeout);
      if (hdr == null) throw DashcamException('RTSP server closed the connection');
      await reader.take((hdr[2] << 8) | hdr[3], _timeout);
    }
    final text = await reader.head(_timeout);
    if (text == null) throw DashcamException('RTSP server closed the connection');
    final lines = text.split('\r\n');
    final parts = lines.first.split(' ');
    if (parts.length < 2 || !parts.first.startsWith('RTSP/')) {
      throw DashcamException('Not an RTSP reply: ${lines.first}');
    }
    final headers = <String, String>{};
    for (final line in lines.skip(1)) {
      final i = line.indexOf(':');
      if (i > 0) headers[line.substring(0, i).trim().toLowerCase()] = line.substring(i + 1).trim();
    }
    final len = int.tryParse(headers['content-length'] ?? '') ?? 0;
    final body = len > 0 ? (await reader.take(len, _timeout) ?? const <int>[]) : const <int>[];
    return _Response(int.tryParse(parts[1]) ?? 0, headers, body);
  }

  Future<_Response> call(String method, String target, [Map<String, String> headers = const {}]) async {
    send(method, target, headers);
    final res = await response();
    if (res.status == 401) throw DashcamException('RTSP needs a username and password ($method)');
    if (res.status != 200) throw DashcamException('RTSP $method returned ${res.status}');
    final s = res.headers['session'];
    if (s != null && s.isNotEmpty) session = s.split(';').first.trim();
    return res;
  }
}

String _withoutUserInfo(Uri url) => url.replace(userInfo: '').toString();

RtspInfo _parseSdp(String sdp, String base) {
  var inVideo = false;
  String? codec;
  String? control;
  final sets = <Uint8List>[];
  for (final raw in const LineSplitter().convert(sdp)) {
    final line = raw.trim();
    if (line.startsWith('m=')) {
      if (inVideo) break;
      inVideo = line.startsWith('m=video');
      continue;
    }
    if (!inVideo) continue;
    if (line.startsWith('a=rtpmap:')) {
      final name = line.substring(line.indexOf(' ') + 1).split('/').first.toUpperCase();
      codec ??= name;
    } else if (line.startsWith('a=control:')) {
      control = line.substring('a=control:'.length).trim();
    } else if (line.startsWith('a=fmtp:')) {
      final m = RegExp(r'sprop-parameter-sets=([^;\s]+)').firstMatch(line);
      if (m != null) {
        for (final part in m.group(1)!.split(',')) {
          try {
            sets.add(base64.decode(base64.normalize(part)));
          } on FormatException {
            // Ignore a malformed parameter set; in-band ones still work.
          }
        }
      }
    }
  }
  if (codec == null) throw DashcamException('RTSP stream has no video track');
  String track;
  if (control == null || control == '*') {
    track = base;
  } else if (control.startsWith('rtsp://')) {
    track = control;
  } else {
    track = base.endsWith('/') ? '$base$control' : '$base/$control';
  }
  return RtspInfo(codec: codec, trackUrl: track, parameterSets: sets);
}

/// Turns RTP payloads (RFC 6184) into an Annex B byte stream.
class H264Depacketizer {
  H264Depacketizer({this.maxBytes = 1500000});

  final int maxBytes;
  final BytesBuilder _out = BytesBuilder(copy: false);
  static const _start = [0, 0, 0, 1];

  bool started = false;
  bool hasKeyframe = false;
  int frames = 0;
  bool _fuOpen = false;

  int get length => _out.length;
  bool get full => _out.length >= maxBytes;

  Uint8List take() => _out.toBytes();

  void addParameterSets(List<Uint8List> sets) {
    for (final s in sets) {
      if (s.isEmpty) continue;
      _out.add(_start);
      _out.add(s);
    }
  }

  /// [packet] is one whole RTP packet.
  void addRtp(List<int> packet) {
    if (packet.length < 12 || (packet[0] >> 6) != 2) return;
    final cc = packet[0] & 0x0F;
    final hasExt = (packet[0] & 0x10) != 0;
    final hasPad = (packet[0] & 0x20) != 0;
    var off = 12 + cc * 4;
    if (hasExt) {
      if (packet.length < off + 4) return;
      off += 4 + (((packet[off + 2] << 8) | packet[off + 3]) * 4);
    }
    var end = packet.length;
    if (hasPad && end > off) end -= packet[end - 1];
    if (end <= off) return;
    _payload(packet, off, end);
  }

  void _payload(List<int> p, int off, int end) {
    final type = p[off] & 0x1F;
    if (type >= 1 && type <= 23) {
      _nal(p[off], p, off + 1, end);
    } else if (type == 24) {
      var i = off + 1;
      while (i + 2 <= end) {
        final size = (p[i] << 8) | p[i + 1];
        i += 2;
        if (size < 1 || i + size > end) break;
        _nal(p[i], p, i + 1, i + size);
        i += size;
      }
    } else if (type == 28 && end - off >= 2) {
      final fu = p[off + 1];
      final header = (p[off] & 0xE0) | (fu & 0x1F);
      if ((fu & 0x80) != 0) {
        _fuOpen = _begin(header, off + 2 < end ? p[off + 2] : 0);
        if (_fuOpen) _out.add([header]);
      }
      if (_fuOpen) _out.add(p.sublist(off + 2, end));
      if ((fu & 0x40) != 0) _fuOpen = false;
    }
  }

  void _nal(int header, List<int> p, int from, int to) {
    if (!_begin(header, from < to ? p[from] : 0)) return;
    _out.add([header]);
    _out.add(p.sublist(from, to));
  }

  /// Writes a start code if this NAL unit should be kept. Nothing is kept
  /// before the first key frame, so the clip can be decoded from its start.
  bool _begin(int header, int firstPayloadByte) {
    final type = header & 0x1F;
    if (type == 5) hasKeyframe = true;
    if (!started) {
      if (type != 5 && type != 7 && type != 8) return false;
      started = true;
    }
    if (full) return false;
    // A slice whose first macroblock is 0 starts a new picture.
    if ((type == 1 || type == 5) && (firstPayloadByte & 0x80) != 0) frames++;
    _out.add(_start);
    return true;
  }
}

/// Asks the camera what it streams, without starting playback.
Future<RtspInfo> rtspDescribe(RawConn conn, Uri url) async {
  final s = _Session(conn, url);
  final target = _withoutUserInfo(url);
  await s.call('OPTIONS', target);
  final res = await s.call('DESCRIBE', target, const {'Accept': 'application/sdp'});
  final base = res.headers['content-base'] ?? res.headers['content-location'] ?? target;
  return _parseSdp(utf8.decode(res.body, allowMalformed: true), base);
}

/// Plays the stream over the same TCP connection and returns a short clip.
Future<RtspClip> readRtspClip(
  RawConn conn,
  Uri url, {
  Duration maxDuration = const Duration(milliseconds: 2500),
  int maxBytes = 1500000,
  int maxFrames = 45,
}) async {
  final s = _Session(conn, url);
  final target = _withoutUserInfo(url);
  await s.call('OPTIONS', target);
  final desc = await s.call('DESCRIBE', target, const {'Accept': 'application/sdp'});
  final base = desc.headers['content-base'] ?? desc.headers['content-location'] ?? target;
  final info = _parseSdp(utf8.decode(desc.body, allowMalformed: true), base);
  if (info.codec != 'H264') {
    throw DashcamException('Live view is ${info.codec}; only H.264 is supported so far');
  }
  await s.call('SETUP', info.trackUrl, const {'Transport': 'RTP/AVP/TCP;unicast;interleaved=0-1'});
  s.send('PLAY', target, const {'Range': 'npt=0.000-'});

  final depack = H264Depacketizer(maxBytes: maxBytes)..addParameterSets(info.parameterSets);
  final clock = Stopwatch()..start();
  // A key frame can take a second or two to arrive, so wait longer for the first one.
  final hardStop = maxDuration + const Duration(seconds: 4);
  try {
    while (true) {
      if (depack.full || depack.frames >= maxFrames) break;
      if (depack.hasKeyframe && clock.elapsed >= maxDuration) break;
      if (clock.elapsed >= hardStop) break;
      final first = await s.reader.peek(const Duration(seconds: 4));
      if (first == null) break;
      if (first == 0x24) {
        final hdr = await s.reader.take(4, const Duration(seconds: 4));
        if (hdr == null) break;
        final body = await s.reader.take((hdr[2] << 8) | hdr[3], const Duration(seconds: 4));
        if (body == null) break;
        if (hdr[1] == 0) depack.addRtp(body);
      } else {
        final res = await s.response();
        if (res.status == 401) throw DashcamException('RTSP needs a username and password (PLAY)');
        if (res.status != 200) throw DashcamException('RTSP PLAY returned ${res.status}');
      }
    }
  } on TimeoutException {
    // Use what arrived.
  }
  try {
    s.send('TEARDOWN', target);
  } on Object {
    // The connection is closed by the caller either way.
  }
  if (!depack.hasKeyframe) {
    throw DashcamException('RTSP stream sent no key frame in ${clock.elapsed.inMilliseconds} ms');
  }
  return RtspClip(data: depack.take(), codec: 'h264', frames: depack.frames, hasKeyframe: true);
}

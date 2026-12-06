import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:cam2wzdx/src/dashcam.dart';
import 'package:cam2wzdx/src/profiles.dart';

Uint8List jpeg(int n) => Uint8List.fromList([0xFF, 0xD8, n, 0xFF, 0xD9]);

ProfileSet bundledProfiles() => ProfileSet.parse(File('assets/dashcam_profiles.json').readAsStringSync());

/// A pretend network. `http` maps "host:port/path?query" to a reply body,
/// `streams` lists MJPEG URLs that give frames, `open` lists "host:port"
/// that accept a TCP connection, `rtsp` maps "host:port" to a handler.
class FakeNet implements DashcamTransport {
  final Map<String, String> http = {};
  final Set<String> streams = {};
  final Set<String> open = {};
  final Map<String, Future<RawConn> Function()> rtsp = {};
  final List<String> gets = [];
  final List<String> streamCalls = [];
  final List<String> connects = [];

  String _key(Uri u) => '${u.host}:${u.port}${u.path}${u.hasQuery ? '?${u.query}' : ''}';

  @override
  Future<List<int>> getBytes(Uri url, {Duration timeout = const Duration(seconds: 8)}) async {
    gets.add(url.toString());
    final body = http[_key(url)];
    if (body == null) throw DashcamException('HTTP 404 for $url');
    return utf8.encode(body);
  }

  @override
  Future<List<Uint8List>> mjpegFrames(Uri url, {required int count}) async {
    streamCalls.add(url.toString());
    if (!streams.contains(_key(url))) throw DashcamException('Live view HTTP 404 for $url');
    return List.generate(count, (i) => jpeg(i + 1));
  }

  @override
  Future<RawConn> connect(String host, int port, {Duration timeout = const Duration(seconds: 5)}) async {
    connects.add('$host:$port');
    final handler = rtsp['$host:$port'];
    if (handler != null) return handler();
    if (!open.contains('$host:$port')) throw const SocketException('refused');
    return RawConn(input: const Stream.empty(), write: (_) {}, close: () async {});
  }
}

/// A Novatek-like camera at [host]: command API on [cmd], MJPEG on [stream].
void addNovatek(FakeNet net, String host, {int cmd = 80, int stream = 8192, bool mjpeg = true, String? link}) {
  net.open.add('$host:$cmd');
  net.http['$host:$cmd/?custom=1&cmd=3012'] = '<Function><Cmd>3012</Cmd><Status>0</Status><String>SIM</String></Function>';
  net.http['$host:$cmd/?custom=1&cmd=3016'] = '<Function><Cmd>3016</Cmd><Status>0</Status></Function>';
  net.http['$host:$cmd/?custom=1&cmd=2015&par=1'] = '<Function><Cmd>2015</Cmd><Status>0</Status></Function>';
  net.http['$host:$cmd/?custom=1&cmd=3014'] = '<Function><Cmd>2001</Cmd>\n<Status>1</Status><Cmd>3001</Cmd><Status>1</Status></Function>';
  if (link != null) {
    net.http['$host:$cmd/?custom=1&cmd=2019'] = '<Function><MovieLiveViewLink>$link</MovieLiveViewLink></Function>';
  }
  if (mjpeg) {
    net.open.add('$host:$stream');
    net.streams.add('$host:$stream/');
  }
}

/// H.264 NAL units for a tiny fake stream. Content is not real video; the
/// tests only check how the bytes are framed.
List<int> nal(int type, int length, {bool firstSlice = true}) =>
    [0x60 | type, firstSlice ? 0x88 : 0x08, ...List.filled(length - 2, type)];

List<int> rtp(List<int> payload, int seq, {bool marker = false}) => [
      0x80,
      (marker ? 0x80 : 0) | 96,
      (seq >> 8) & 0xFF,
      seq & 0xFF,
      0, 0, 0, 1,
      0, 0, 0, 9,
      ...payload,
    ];

List<int> interleaved(List<int> packet, {int channel = 0}) =>
    [0x24, channel, (packet.length >> 8) & 0xFF, packet.length & 0xFF, ...packet];

/// A one-connection RTSP server on loopback that sends [packets] after PLAY.
class FakeRtspServer {
  FakeRtspServer(this.packets, {this.codec = 'H264', this.describeStatus = 200});
  final List<List<int>> packets;
  final String codec;
  final int describeStatus;
  final List<String> requests = [];
  late final ServerSocket _server;

  int get port => _server.port;

  Future<void> start() async {
    _server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    _server.listen(_serve);
  }

  Future<void> stop() => _server.close();

  void _serve(Socket s) {
    // The client hangs up as soon as it has its clip; late writes are expected to fail.
    s.done.catchError((Object _) {});
    final buf = <int>[];
    s.listen((data) {
      buf.addAll(data);
      while (true) {
        final text = latin1.decode(buf);
        final end = text.indexOf('\r\n\r\n');
        if (end < 0) return;
        final head = text.substring(0, end);
        buf.removeRange(0, end + 4);
        final method = head.split(' ').first;
        final url = head.split(' ')[1];
        final cseq = RegExp(r'CSeq: (\d+)').firstMatch(head)!.group(1);
        requests.add('$method $url');
        String reply(int code, [String extra = '', String body = '']) =>
            'RTSP/1.0 $code X\r\nCSeq: $cseq\r\n$extra${body.isEmpty ? '' : 'Content-Length: ${body.length}\r\n'}\r\n$body';
        switch (method) {
          case 'DESCRIBE':
            final sdp = 'v=0\r\nm=audio 0 RTP/AVP 97\r\na=rtpmap:97 PCMU/8000\r\na=control:trackID=1\r\n'
                'm=video 0 RTP/AVP 96\r\na=rtpmap:96 $codec/90000\r\n'
                'a=fmtp:96 packetization-mode=1;sprop-parameter-sets=${base64.encode([0x67, 1, 2])},${base64.encode([0x68, 3])}\r\n'
                'a=control:trackID=0\r\n';
            s.add(latin1.encode(describeStatus == 200
                ? reply(200, 'Content-Base: $url/\r\nContent-Type: application/sdp\r\n', sdp)
                : reply(describeStatus)));
          case 'SETUP':
            s.add(latin1.encode(reply(200, 'Session: 4242;timeout=60\r\nTransport: RTP/AVP/TCP;interleaved=0-1\r\n')));
          case 'PLAY':
            // RTCP on channel 1 first, then the reply, then the video.
            s.add(interleaved([0x80, 200, 0, 1, 0, 0, 0, 1], channel: 1));
            s.add(latin1.encode(reply(200, 'Session: 4242\r\n')));
            for (final p in packets) {
              s.add(interleaved(p));
            }
          default:
            s.add(latin1.encode(reply(200)));
        }
      }
    }, onError: (_) {}, cancelOnError: true);
  }
}

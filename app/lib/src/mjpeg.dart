import 'dart:typed_data';

/// Pull JPEGs out of a multipart MJPEG byte stream.
///
/// Same idea as `python/sim/mjpeg.py`: a JPEG starts at FFD8. If the part
/// header carried Content-Length, that many bytes are the frame; otherwise the
/// frame runs until FFD9. Boundary names are ignored.
class MjpegParser {
  MjpegParser({this.maxBytes = 2000000});

  final int maxBytes;
  final List<Uint8List> _ready = [];

  List<int> _buf = [];
  int _state = 0;
  int _cl = -1;
  int _rem = 0;
  int _prev = 0;
  String _line = '';
  int dropped = 0;

  void add(List<int> data) {
    var i = 0;
    while (i < data.length) {
      if (_state == 0) {
        final b = data[i];
        i++;
        if (_prev == 0xFF && b == 0xD8) {
          _buf = [0xFF, 0xD8];
          if (2 < _cl && _cl <= maxBytes) {
            _state = 1;
            _rem = _cl - 2;
          } else if (_cl > maxBytes) {
            dropped++;
            _buf = [];
            _cl = -1;
            _prev = 0;
            continue;
          } else {
            _state = 2;
          }
          _prev = 0;
          _line = '';
          continue;
        }
        if (b == 10) {
          final s = _line;
          _line = '';
          if (s.startsWith('--')) {
            _cl = -1;
          } else if (s.toLowerCase().startsWith('content-length:')) {
            _cl = int.tryParse(s.substring(15).trim()) ?? _cl;
          }
        } else if (b != 13 && _line.length < 159) {
          _line += String.fromCharCode(b);
        }
        _prev = b;
      } else if (_state == 1) {
        final take = (data.length - i) < _rem ? (data.length - i) : _rem;
        _buf.addAll(data.sublist(i, i + take));
        i += take;
        _rem -= take;
        if (_rem == 0) _emit();
      } else {
        final b = data[i];
        i++;
        if (_buf.length >= maxBytes) {
          dropped++;
          _reset();
          continue;
        }
        _buf.add(b);
        if (_prev == 0xFF && b == 0xD9) {
          _emit();
          continue;
        }
        _prev = b;
      }
    }
  }

  List<Uint8List> take() {
    final out = List<Uint8List>.from(_ready);
    _ready.clear();
    return out;
  }

  void _emit() {
    if (_buf.length >= 4 && _buf[_buf.length - 2] == 0xFF && _buf[_buf.length - 1] == 0xD9) {
      _ready.add(Uint8List.fromList(_buf));
    } else {
      dropped++;
    }
    _reset();
  }

  void _reset() {
    _buf = [];
    _state = 0;
    _cl = -1;
    _prev = 0;
    _line = '';
    _rem = 0;
  }
}

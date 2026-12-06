import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Android foreground service. No-ops when the channel is not registered
/// (tests, desktop, iOS). The notification is what lets monitoring continue
/// while the phone is in a pocket; it does not drive the vehicle.
class ForegroundBridge {
  static const _channel = MethodChannel('edu.usf.cam2wzdx/foreground');

  static Future<void> start(String text) => _invoke('start', {'text': text});
  static Future<void> update(String text) => _invoke('update', {'text': text});
  static Future<void> stop() => _invoke('stop', const {});

  static Future<void> _invoke(String method, Map<String, Object> args) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    try {
      await _channel.invokeMethod<void>(method, args);
    } on MissingPluginException {
      return;
    }
  }
}

/// Asks Android to join the dashcam's internet-less Wi-Fi and opens a localhost
/// proxy bound to that network. Checker uploads stay on the process default
/// network (cellular, when the dashcam AP has no internet).
class DashcamWifiBridge {
  static const _channel = MethodChannel('edu.usf.cam2wzdx/dashcam');

  static Future<int> startProxy({
    required String ssid,
    required String password,
    required String allowedHost,
  }) async {
    final res = await _channel.invokeMapMethod<String, dynamic>('start', {
      'ssid': ssid,
      'password': password,
      'allowedHost': allowedHost,
    });
    final port = res?['port'];
    if (port is int && port > 0) return port;
    throw StateError('Dashcam Wi-Fi proxy did not start');
  }

  static Future<void> stop() async {
    try {
      await _channel.invokeMethod<void>('stop');
    } on MissingPluginException {
      return;
    }
  }
}

import 'package:shared_preferences/shared_preferences.dart';

import 'settings.dart';

/// Settings saved by the first prototype named an adapter, not a profile.
String _fromOldAdapter(String? adapter) => switch (adapter) {
      'novatek' => 'novatek',
      'fake' => 'generic-mjpeg',
      _ => 'auto',
    };

class SettingsStore {
  static Future<AppSettings> load() async {
    final p = await SharedPreferences.getInstance();
    return AppSettings(
      serverUrl: p.getString('c2w.serverUrl') ?? AppSettings.defaultServerUrl,
      dashcamHost: p.getString('c2w.dashcamHost') ?? AppSettings.defaultDashcamHost,
      cmdPort: p.getInt('c2w.cmdPort') ?? AppSettings.defaultCmdPort,
      streamPort: p.getInt('c2w.streamPort') ?? AppSettings.defaultStreamPort,
      frameCount: p.getInt('c2w.frameCount') ?? 10,
      replayMode: p.getBool('c2w.replayMode') ?? false,
      bindWifi: p.getBool('c2w.bindWifi') ?? false,
      dashcamSsid: p.getString('c2w.dashcamSsid') ?? '',
      dashcamPassword: p.getString('c2w.dashcamPassword') ?? '',
      feedUrl: p.getString('c2w.feedUrl') ?? AppSettings.defaultFeedUrl,
      sampleFeedOnly: p.getBool('c2w.sampleFeedOnly') ?? true,
      geofenceRadiusM: p.getDouble('c2w.radius') ?? 120,
      profile: p.getString('c2w.profile') ?? _fromOldAdapter(p.getString('c2w.adapter')),
      rtspPort: p.getInt('c2w.rtspPort') ?? AppSettings.defaultRtspPort,
      phoneCameraFallback: p.getBool('c2w.phoneCamera') ?? false,
      directionCheck: p.getBool('c2w.directionCheck') ?? true,
      routeFormat: p.getString('c2w.routeFormat') ?? 'geojson',
    );
  }

  static Future<void> save(AppSettings s) async {
    final p = await SharedPreferences.getInstance();
    await p.setString('c2w.serverUrl', s.serverUrl);
    await p.setString('c2w.dashcamHost', s.dashcamHost);
    await p.setInt('c2w.cmdPort', s.cmdPort);
    await p.setInt('c2w.streamPort', s.streamPort);
    await p.setInt('c2w.frameCount', s.frameCount);
    await p.setBool('c2w.replayMode', s.replayMode);
    await p.setBool('c2w.bindWifi', s.bindWifi);
    await p.setString('c2w.dashcamSsid', s.dashcamSsid);
    await p.setString('c2w.dashcamPassword', s.dashcamPassword);
    await p.setString('c2w.feedUrl', s.feedUrl);
    await p.setBool('c2w.sampleFeedOnly', s.sampleFeedOnly);
    await p.setDouble('c2w.radius', s.geofenceRadiusM);
    await p.setString('c2w.profile', s.profile);
    await p.setInt('c2w.rtspPort', s.rtspPort);
    await p.setBool('c2w.phoneCamera', s.phoneCameraFallback);
    await p.setBool('c2w.directionCheck', s.directionCheck);
    // The fixed device id is no longer used; each pass gets a random id.
    await p.remove('c2w.deviceId');
    await p.remove('c2w.adapter');
    await p.setString('c2w.routeFormat', s.routeFormat);
  }
}

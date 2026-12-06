import 'package:shared_preferences/shared_preferences.dart';

import 'settings.dart';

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
      deviceId: p.getString('c2w.deviceId') ?? 'cam2wzdx-phone',
      adapter: p.getString('c2w.adapter') ?? 'novatek',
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
    await p.setString('c2w.deviceId', s.deviceId);
    await p.setString('c2w.adapter', s.adapter);
    await p.setString('c2w.routeFormat', s.routeFormat);
  }
}

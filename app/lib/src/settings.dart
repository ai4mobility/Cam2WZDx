class AppSettings {
  const AppSettings({
    this.serverUrl = defaultServerUrl,
    this.dashcamHost = defaultDashcamHost,
    this.cmdPort = defaultCmdPort,
    this.streamPort = defaultStreamPort,
    this.frameCount = 10,
    this.replayMode = false,
    this.bindWifi = false,
    this.dashcamSsid = '',
    this.dashcamPassword = '',
    this.feedUrl = defaultFeedUrl,
    this.sampleFeedOnly = true,
    this.geofenceRadiusM = 120,
    this.profile = 'auto',
    this.rtspPort = defaultRtspPort,
    this.phoneCameraFallback = false,
    this.directionCheck = true,
    this.routeFormat = 'geojson',
  });

  static const defaultServerUrl = String.fromEnvironment('SERVER_URL', defaultValue: 'http://10.0.2.2:8000');
  static const defaultDashcamHost = String.fromEnvironment('DASHCAM_HOST', defaultValue: '10.0.2.2');
  static const defaultCmdPort = int.fromEnvironment('DASHCAM_CMD_PORT', defaultValue: 8080);
  static const defaultStreamPort = int.fromEnvironment('DASHCAM_STREAM_PORT', defaultValue: 8192);
  static const defaultRtspPort = int.fromEnvironment('DASHCAM_RTSP_PORT', defaultValue: 0);
  static const defaultFeedUrl = String.fromEnvironment(
    'WZDX_URL',
    defaultValue: 'https://api.depot.fdot.gov/wzdx-latest',
  );
  static const demoAutorun = bool.fromEnvironment('DEMO_AUTORUN', defaultValue: false);

  final String serverUrl;
  final String dashcamHost;
  final int cmdPort;
  final int streamPort;
  final int frameCount;
  final bool replayMode;
  final bool bindWifi;
  final String dashcamSsid;
  final String dashcamPassword;
  final String feedUrl;
  final bool sampleFeedOnly;
  final double geofenceRadiusM;

  /// A dashcam profile id from assets/dashcam_profiles.json, or `auto` to
  /// detect the dashcam each time monitoring starts.
  final String profile;

  /// RTSP live-view port. 0 means the profile's own port (554 on a real dashcam).
  final int rtspPort;

  /// Use the phone's own camera when the dashcam gives no pictures.
  final bool phoneCameraFallback;

  /// Capture only when driving the way the work zone's traffic flows.
  final bool directionCheck;
  final String routeFormat;

  String get verifyUrl {
    final base = serverUrl.endsWith('/') ? serverUrl.substring(0, serverUrl.length - 1) : serverUrl;
    return '$base/verify';
  }

  AppSettings copyWith({
    String? serverUrl,
    String? dashcamHost,
    int? cmdPort,
    int? streamPort,
    int? frameCount,
    bool? replayMode,
    bool? bindWifi,
    String? dashcamSsid,
    String? dashcamPassword,
    String? feedUrl,
    bool? sampleFeedOnly,
    double? geofenceRadiusM,
    String? profile,
    int? rtspPort,
    bool? phoneCameraFallback,
    bool? directionCheck,
    String? routeFormat,
  }) {
    return AppSettings(
      serverUrl: serverUrl ?? this.serverUrl,
      dashcamHost: dashcamHost ?? this.dashcamHost,
      cmdPort: cmdPort ?? this.cmdPort,
      streamPort: streamPort ?? this.streamPort,
      frameCount: frameCount ?? this.frameCount,
      replayMode: replayMode ?? this.replayMode,
      bindWifi: bindWifi ?? this.bindWifi,
      dashcamSsid: dashcamSsid ?? this.dashcamSsid,
      dashcamPassword: dashcamPassword ?? this.dashcamPassword,
      feedUrl: feedUrl ?? this.feedUrl,
      sampleFeedOnly: sampleFeedOnly ?? this.sampleFeedOnly,
      geofenceRadiusM: geofenceRadiusM ?? this.geofenceRadiusM,
      profile: profile ?? this.profile,
      rtspPort: rtspPort ?? this.rtspPort,
      phoneCameraFallback: phoneCameraFallback ?? this.phoneCameraFallback,
      directionCheck: directionCheck ?? this.directionCheck,
      routeFormat: routeFormat ?? this.routeFormat,
    );
  }
}

import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;

import '../src/dashcam.dart';
import '../src/feed_cache.dart';
import '../src/feed_loader.dart';
import '../src/history_log.dart';
import '../src/location.dart';
import '../src/monitor.dart';
import '../src/phone_camera.dart';
import '../src/platform_bridge.dart';
import '../src/profiles.dart';
import '../src/queue_store.dart';
import '../src/records.dart';
import '../src/replay.dart';
import '../src/settings.dart';
import '../src/settings_store.dart';
import '../src/setup.dart';
import '../src/upload_queue.dart';
import 'history_page.dart';
import 'settings_page.dart';

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  AppSettings settings = const AppSettings();
  bool ready = false;
  bool running = false;
  String phase = 'Idle';
  String? error;
  String feedDetail = 'Work zones load when you start.';
  String dashcamDetail = '';
  PhoneCameraAdapter? _phoneCamera;
  MonitorSnapshot? snap;
  final List<CaptureRecord> history = [];
  MonitorSession? _session;
  StreamSubscription<GeoFix>? _sub;
  Timer? _flushTimer;
  UploadQueue? _queue;

  @override
  void initState() {
    super.initState();
    unawaited(_boot());
  }

  Future<void> _boot() async {
    try {
      final loaded = await SettingsStore.load();
      final past = await HistoryLog.load();
      if (!mounted) return;
      setState(() {
        settings = loaded;
        history
          ..clear()
          ..addAll(past);
        ready = true;
      });
      if (AppSettings.demoAutorun) {
        settings = settings.copyWith(replayMode: true, sampleFeedOnly: true);
        await _start();
      }
    } on Object catch (e) {
      if (!mounted) return;
      setState(() {
        ready = true;
        error = e.toString();
      });
    }
  }

  Future<void> _openSettings() async {
    final next = await Navigator.push<AppSettings>(
      context,
      MaterialPageRoute(builder: (_) => SettingsPage(initial: settings)),
    );
    if (next != null && mounted) setState(() => settings = next);
  }

  Future<void> _start() async {
    setState(() {
      running = true;
      error = null;
      phase = 'Loading work zones';
    });
    try {
      final feed = await loadWorkZones(
        client: _HttpFeedClient(),
        cache: await openFeedCache(),
        url: settings.feedUrl,
        sampleOnly: settings.sampleFeedOnly,
        loadSample: () => rootBundle.loadString('assets/sample_wzdx.geojson'),
      );
      if (feed.zones.isEmpty) {
        throw StateError('No work zones in the feed.');
      }
      if (settings.bindWifi || !settings.replayMode) {
        await ensureAndroidLocationPermission();
      }
      await ForegroundBridge.start('Advisory work-zone monitoring');
      if (mounted) setState(() => phase = 'Looking for the dashcam');
      final transport = await _dashcamTransport();
      final wantPhone = settings.phoneCameraFallback || settings.profile == phoneCameraOnly;
      final phoneCamera = wantPhone ? (_phoneCamera ??= PhoneCameraAdapter()) : null;
      final setup = await setUpDashcam(
        settings: settings,
        profiles: ProfileSet.parse(await rootBundle.loadString('assets/dashcam_profiles.json')),
        transport: transport,
        gateway: await DashcamWifiBridge.gateway(),
        phoneCamera: phoneCamera,
      );
      final DashcamAdapter adapter = setup.adapter;
      final queue = UploadQueue(transport: HttpUploadTransport(), store: await openUploadStore());
      await queue.restore();
      _queue = queue;
      final session = MonitorSession(
        zones: feed.zones,
        dashcam: adapter,
        queue: queue,
        verifyUrl: settings.verifyUrl,
        directionCheck: settings.directionCheck,
        frameCount: settings.frameCount,
        radiusM: settings.geofenceRadiusM,
        onUpdate: (snapshot) {
          if (!mounted) return;
          setState(() {
            snap = snapshot;
            phase = snapshot.message ?? snapshot.phase;
          });
          final text = snapshot.message ?? snapshot.phase;
          unawaited(ForegroundBridge.update(text));
        },
        onRecord: (record) {
          history.insert(0, record);
          if (history.length > 50) history.removeLast();
          unawaited(HistoryLog.save(history));
          if (mounted) setState(() {});
        },
      );
      _session = session;
      final fixes = settings.replayMode ? await _replayFixes() : gpsFixes();
      _sub = fixes.listen(
        (fix) {
          unawaited(session.onFix(fix));
        },
        onError: (Object e) {
          if (!mounted) return;
          setState(() => error = e.toString());
        },
        onDone: () {
          _sub = null;
          unawaited(_stop(finished: settings.replayMode));
        },
      );
      _flushTimer = Timer.periodic(const Duration(seconds: 20), (_) {
        unawaited(_session?.flushQueue());
      });
      if (!mounted) return;
      setState(() {
        feedDetail = feed.detail;
        dashcamDetail = setup.description;
        phase = settings.replayMode ? 'Playing the replay route' : 'Waiting for GPS';
      });
    } on Object catch (e) {
      await ForegroundBridge.stop();
      if (settings.bindWifi) await DashcamWifiBridge.stop();
      if (!mounted) return;
      setState(() {
        running = false;
        phase = 'Idle';
        error = e.toString();
      });
    }
  }

  Future<DashcamTransport> _dashcamTransport() async {
    if (settings.profile == phoneCameraOnly) return HttpDashcamTransport();
    if (!settings.bindWifi) return HttpDashcamTransport();
    if (settings.dashcamSsid.trim().isEmpty) {
      throw StateError('Enter the dashcam Wi-Fi SSID before binding.');
    }
    final port = await DashcamWifiBridge.startProxy(
      ssid: settings.dashcamSsid.trim(),
      password: settings.dashcamPassword,
      allowedHost: settings.dashcamHost,
    );
    return ProxiedDashcamTransport(proxyPort: port);
  }

  Future<Stream<GeoFix>> _replayFixes() async {
    final asset = settings.routeFormat == 'gpx' ? 'assets/replay_route.gpx' : 'assets/replay_route.geojson';
    final text = await rootBundle.loadString(asset);
    final route = settings.routeFormat == 'gpx' ? parseGpx(text) : parseRoute(jsonDecode(text));
    return ReplayLocationSource(route).fixes();
  }

  Future<void> _stop({bool finished = false}) async {
    _flushTimer?.cancel();
    _flushTimer = null;
    await _sub?.cancel();
    _sub = null;
    _session = null;
    await ForegroundBridge.stop();
    if (settings.bindWifi) {
      await DashcamWifiBridge.stop();
    }
    await _phoneCamera?.dispose();
    _phoneCamera = null;
    if (!mounted) return;
    setState(() {
      running = false;
      phase = finished ? 'Replay finished' : 'Idle';
    });
  }

  @override
  void dispose() {
    _flushTimer?.cancel();
    unawaited(_sub?.cancel());
    unawaited(_phoneCamera?.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final latest = snap?.latest;
    return Scaffold(
      appBar: AppBar(
        title: const Text('Cam2WZDx'),
        actions: [
          IconButton(
            tooltip: 'Settings',
            onPressed: ready ? _openSettings : null,
            icon: const Icon(Icons.settings),
          ),
        ],
      ),
      body: !ready
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Material(
                  color: scheme.secondaryContainer,
                  borderRadius: BorderRadius.circular(12),
                  child: const Padding(
                    padding: EdgeInsets.all(12),
                    child: Text(
                      'Advisory only. Cam2WZDx never controls the vehicle. A verdict is a visual check for research, not a driving instruction.',
                    ),
                  ),
                ),
                const SizedBox(height: 12),
                SegmentedButton<bool>(
                  segments: const [
                    ButtonSegment(value: false, label: Text('GPS'), icon: Icon(Icons.my_location)),
                    ButtonSegment(value: true, label: Text('Replay'), icon: Icon(Icons.route)),
                  ],
                  selected: {settings.replayMode},
                  onSelectionChanged: running
                      ? null
                      : (value) => setState(() => settings = settings.copyWith(replayMode: value.first)),
                ),
                const SizedBox(height: 8),
                Text(
                  'Checker ${settings.serverUrl}. '
                  'Dashcam: ${settings.profile == 'auto' ? 'found automatically' : settings.profile}'
                  '${settings.dashcamHost.isEmpty ? '' : ', tried first at ${settings.dashcamHost}'}. '
                  'On the Android emulator the Mac is 10.0.2.2. Choose Replay, then start.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
                const SizedBox(height: 12),
                FilledButton.icon(
                  onPressed: running ? () => _stop() : _start,
                  icon: Icon(running ? Icons.stop : Icons.play_arrow),
                  label: Text(running ? 'Stop monitoring' : 'Start monitoring'),
                ),
                const SizedBox(height: 12),
                _Card(
                  title: phase,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(feedDetail),
                      if (dashcamDetail.isNotEmpty) Text(dashcamDetail),
                      const SizedBox(height: 6),
                      Text(_positionLine()),
                      if (snap?.zone != null) Text('Nearest: ${snap!.zone!.name}'),
                      if (error != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text(error!, style: TextStyle(color: scheme.error)),
                        ),
                    ],
                  ),
                ),
                if (latest != null) ...[
                  const SizedBox(height: 12),
                  _Card(
                    title: 'Latest result',
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Chip(
                              label: Text(latest.status),
                              backgroundColor: statusColor(latest.status, scheme).withValues(alpha: 0.15),
                              side: BorderSide(color: statusColor(latest.status, scheme)),
                            ),
                            const SizedBox(width: 8),
                            if (latest.votes != null) Text(latest.votes!),
                          ],
                        ),
                        if (latest.detail.isNotEmpty) Text(latest.detail),
                        if (latest.workerPresent != null)
                          Text(latest.workerPresent! ? 'Worker-like object seen' : 'No worker-like object'),
                        if (latest.evidence.isNotEmpty) Text(latest.evidence),
                        if (latest.crossCheck != null && latest.crossCheck!.isNotEmpty)
                          Text('FDOT cross-check: ${latest.crossCheck}'),
                        if (latest.verificationId != null)
                          Text('Feed id ${latest.verificationId}', style: Theme.of(context).textTheme.bodySmall),
                        if (latest.thumbs.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          SizedBox(
                            height: 72,
                            child: ListView.separated(
                              scrollDirection: Axis.horizontal,
                              itemCount: latest.thumbs.length,
                              separatorBuilder: (_, __) => const SizedBox(width: 8),
                              itemBuilder: (_, i) => ClipRRect(
                                borderRadius: BorderRadius.circular(6),
                                child: Image.memory(
                                  latest.thumbs[i],
                                  height: 72,
                                  width: 96,
                                  fit: BoxFit.cover,
                                  errorBuilder: (_, __, ___) => const ColoredBox(
                                    color: Color(0xFFE5E7EB),
                                    child: SizedBox(width: 96, height: 72),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                Row(
                  children: [
                    Text('History', style: Theme.of(context).textTheme.titleMedium),
                    const Spacer(),
                    if ((snap?.queueDepth ?? _queue?.pending.length ?? 0) > 0)
                      TextButton(
                        onPressed: () => _session?.flushQueue(),
                        child: Text('Upload queue (${snap?.queueDepth ?? _queue?.pending.length})'),
                      ),
                    TextButton(
                      onPressed: () {
                        Navigator.push(
                          context,
                          MaterialPageRoute(builder: (_) => HistoryPage(records: List.of(history))),
                        );
                      },
                      child: const Text('All'),
                    ),
                  ],
                ),
                if (history.isEmpty)
                  const Text('Captures show up here.')
                else
                  for (final r in history.take(5))
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: Icon(Icons.circle, size: 12, color: statusColor(r.status, scheme)),
                      title: Text('${r.status}${r.zoneName == null ? '' : ' · ${r.zoneName}'}'),
                      subtitle: Text(r.detail),
                    ),
              ],
            ),
    );
  }

  String _positionLine() {
    final fix = snap?.fix;
    if (fix == null) return 'No position yet.';
    final dist = snap?.distanceM;
    final distText = dist == null ? '' : ' · ${dist.toStringAsFixed(0)} m to nearest zone';
    return '${fix.lat.toStringAsFixed(5)}, ${fix.lon.toStringAsFixed(5)}$distText';
  }
}

class _Card extends StatelessWidget {
  const _Card({required this.title, required this.child});
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 6),
            child,
          ],
        ),
      ),
    );
  }
}

class _HttpFeedClient implements FeedClient {
  @override
  Future<String> get(Uri url) async {
    final res = await http.get(url);
    if (res.statusCode != 200) {
      throw StateError('WZDx feed HTTP ${res.statusCode}');
    }
    return res.body;
  }
}

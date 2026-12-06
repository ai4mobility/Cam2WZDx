import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../src/probe.dart';
import '../src/profiles.dart';
import '../src/settings.dart';
import '../src/settings_store.dart';
import '../src/setup.dart';
import 'dashcam_test_page.dart';

class SettingsPage extends StatefulWidget {
  const SettingsPage({super.key, required this.initial});
  final AppSettings initial;

  @override
  State<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends State<SettingsPage> {
  late final TextEditingController _server;
  late final TextEditingController _host;
  late final TextEditingController _cmd;
  late final TextEditingController _stream;
  late final TextEditingController _frames;
  late final TextEditingController _ssid;
  late final TextEditingController _password;
  late final TextEditingController _feed;
  late final TextEditingController _radius;
  late final TextEditingController _rtsp;
  late bool _replay;
  late bool _bind;
  late bool _sample;
  late bool _phoneCamera;
  late bool _direction;
  late String _profile;
  late String _route;
  String? _error;
  List<DashcamProfile> _profiles = const [];

  @override
  void initState() {
    super.initState();
    final s = widget.initial;
    _server = TextEditingController(text: s.serverUrl);
    _host = TextEditingController(text: s.dashcamHost);
    _cmd = TextEditingController(text: '${s.cmdPort}');
    _stream = TextEditingController(text: '${s.streamPort}');
    _frames = TextEditingController(text: '${s.frameCount}');
    _ssid = TextEditingController(text: s.dashcamSsid);
    _password = TextEditingController(text: s.dashcamPassword);
    _feed = TextEditingController(text: s.feedUrl);
    _radius = TextEditingController(text: s.geofenceRadiusM.toStringAsFixed(0));
    _rtsp = TextEditingController(text: '${s.rtspPort}');
    _replay = s.replayMode;
    _bind = s.bindWifi;
    _sample = s.sampleFeedOnly;
    _phoneCamera = s.phoneCameraFallback;
    _direction = s.directionCheck;
    _profile = s.profile;
    _route = s.routeFormat;
    rootBundle.loadString('assets/dashcam_profiles.json').then((text) {
      if (mounted) setState(() => _profiles = ProfileSet.parse(text).profiles);
    }).catchError((Object _) {});
  }

  @override
  void dispose() {
    for (final c in [_server, _host, _cmd, _stream, _frames, _ssid, _password, _feed, _radius, _rtsp]) {
      c.dispose();
    }
    super.dispose();
  }

  /// The form as settings, or null (with [_error] set) when a number is bad.
  AppSettings? _read() {
    final cmd = int.tryParse(_cmd.text.trim());
    final stream = int.tryParse(_stream.text.trim());
    final rtsp = int.tryParse(_rtsp.text.trim());
    final frames = int.tryParse(_frames.text.trim());
    final radius = double.tryParse(_radius.text.trim());
    if (cmd == null || stream == null || rtsp == null || frames == null || radius == null || frames < 1 || frames > 20) {
      setState(() => _error = 'Ports, frame count (1–20), and radius must be numbers.');
      return null;
    }
    return AppSettings(
      serverUrl: _server.text.trim(),
      dashcamHost: _host.text.trim(),
      cmdPort: cmd,
      streamPort: stream,
      rtspPort: rtsp,
      frameCount: frames,
      replayMode: _replay,
      bindWifi: _bind,
      dashcamSsid: _ssid.text.trim(),
      dashcamPassword: _password.text,
      feedUrl: _feed.text.trim(),
      sampleFeedOnly: _sample,
      geofenceRadiusM: radius,
      profile: _profile,
      phoneCameraFallback: _phoneCamera,
      directionCheck: _direction,
      routeFormat: _route,
    );
  }

  Future<void> _save() async {
    final next = _read();
    if (next == null) return;
    await SettingsStore.save(next);
    if (!mounted) return;
    Navigator.pop(context, next);
  }

  Future<void> _testDashcam() async {
    final current = _read();
    if (current == null) return;
    final choice = await Navigator.push<DashcamChoice>(
      context,
      MaterialPageRoute(builder: (_) => DashcamTestPage(settings: current)),
    );
    if (choice == null || !mounted) return;
    setState(() {
      _profile = choice.profileId;
      _host.text = choice.host;
      _cmd.text = '${choice.cmdPort}';
      _stream.text = '${choice.streamPort}';
      _rtsp.text = '${choice.rtspPort}';
      _error = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text('Applies the next time you start monitoring. The emulator reaches the Mac at 10.0.2.2.'),
          const SizedBox(height: 12),
          TextField(controller: _server, decoration: const InputDecoration(labelText: 'Checker URL')),
          TextField(controller: _frames, decoration: const InputDecoration(labelText: 'Frames per capture'), keyboardType: TextInputType.number),
          const Divider(height: 32),
          Text('Dashcam', style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 8),
          DropdownButtonFormField<String>(
            key: ValueKey(_profile),
            initialValue: _profile,
            isExpanded: true,
            decoration: const InputDecoration(labelText: 'Dashcam type'),
            items: [
              const DropdownMenuItem(value: 'auto', child: Text('Auto: find the dashcam each time')),
              for (final p in _profiles)
                DropdownMenuItem(value: p.id, child: Text(p.name, overflow: TextOverflow.ellipsis)),
              if (_profile != 'auto' && _profile != phoneCameraOnly && !_profiles.any((p) => p.id == _profile))
                DropdownMenuItem(value: _profile, child: Text(_profile)),
              const DropdownMenuItem(value: phoneCameraOnly, child: Text('No dashcam: use the phone camera')),
            ],
            onChanged: (v) => setState(() => _profile = v ?? 'auto'),
          ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: _testDashcam,
            icon: const Icon(Icons.search),
            label: const Text('Test this dashcam'),
          ),
          TextField(controller: _host, decoration: const InputDecoration(labelText: 'Dashcam address (blank = find it)')),
          TextField(controller: _cmd, decoration: const InputDecoration(labelText: 'Command port (0 = usual port)'), keyboardType: TextInputType.number),
          TextField(controller: _stream, decoration: const InputDecoration(labelText: 'MJPEG live-view port (0 = usual port)'), keyboardType: TextInputType.number),
          TextField(controller: _rtsp, decoration: const InputDecoration(labelText: 'RTSP live-view port (0 = usual port)'), keyboardType: TextInputType.number),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Use the phone camera if the dashcam gives no pictures'),
            subtitle: const Text('Rear camera, stills only, no sound. The phone must be mounted with the app on screen.'),
            value: _phoneCamera,
            onChanged: (v) => setState(() => _phoneCamera = v),
          ),
          const Divider(height: 32),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Replay a recorded route'),
            subtitle: const Text('Off uses the phone GPS.'),
            value: _replay,
            onChanged: (v) => setState(() => _replay = v),
          ),
          DropdownButtonFormField<String>(
            initialValue: _route,
            decoration: const InputDecoration(labelText: 'Bundled replay file'),
            items: const [
              DropdownMenuItem(value: 'geojson', child: Text('GeoJSON')),
              DropdownMenuItem(value: 'gpx', child: Text('GPX')),
            ],
            onChanged: (v) => setState(() => _route = v ?? 'geojson'),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Use the bundled sample work zone'),
            subtitle: const Text('Off loads the FDOT WZDx feed, then a cache, then the sample.'),
            value: _sample,
            onChanged: (v) => setState(() => _sample = v),
          ),
          TextField(controller: _feed, decoration: const InputDecoration(labelText: 'FDOT WZDx URL')),
          TextField(controller: _radius, decoration: const InputDecoration(labelText: 'Geofence radius (m)'), keyboardType: TextInputType.number),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Only capture in the work zone\'s direction of travel'),
            subtitle: const Text('Ignores work on the other side of the road.'),
            value: _direction,
            onChanged: (v) => setState(() => _direction = v),
          ),
          const Divider(height: 32),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Bind dashcam Wi-Fi'),
            subtitle: const Text('Android only. Dashcam traffic uses that Wi-Fi. Uploads stay on cellular, or queue if there is no route to the checker.'),
            value: _bind,
            onChanged: (v) => setState(() => _bind = v),
          ),
          TextField(controller: _ssid, decoration: const InputDecoration(labelText: 'Dashcam Wi-Fi SSID')),
          TextField(controller: _password, obscureText: true, decoration: const InputDecoration(labelText: 'Dashcam Wi-Fi password')),
          if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
          const SizedBox(height: 16),
          FilledButton(onPressed: _save, child: const Text('Save')),
        ],
      ),
    );
  }
}

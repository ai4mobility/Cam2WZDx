import 'package:material_ui/material_ui.dart';

import '../src/settings.dart';
import '../src/settings_store.dart';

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
  late final TextEditingController _device;
  late bool _replay;
  late bool _bind;
  late bool _sample;
  late String _adapter;
  late String _route;
  String? _error;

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
    _device = TextEditingController(text: s.deviceId);
    _replay = s.replayMode;
    _bind = s.bindWifi;
    _sample = s.sampleFeedOnly;
    _adapter = s.adapter;
    _route = s.routeFormat;
  }

  @override
  void dispose() {
    for (final c in [_server, _host, _cmd, _stream, _frames, _ssid, _password, _feed, _radius, _device]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _save() async {
    final cmd = int.tryParse(_cmd.text.trim());
    final stream = int.tryParse(_stream.text.trim());
    final frames = int.tryParse(_frames.text.trim());
    final radius = double.tryParse(_radius.text.trim());
    if (cmd == null || stream == null || frames == null || radius == null || frames < 1 || frames > 20) {
      setState(() => _error = 'Ports, frame count (1–20), and radius must be numbers.');
      return;
    }
    final next = AppSettings(
      serverUrl: _server.text.trim(),
      dashcamHost: _host.text.trim(),
      cmdPort: cmd,
      streamPort: stream,
      frameCount: frames,
      replayMode: _replay,
      bindWifi: _bind,
      dashcamSsid: _ssid.text.trim(),
      dashcamPassword: _password.text,
      feedUrl: _feed.text.trim(),
      sampleFeedOnly: _sample,
      geofenceRadiusM: radius,
      deviceId: _device.text.trim().isEmpty ? 'cam2wzdx-phone' : _device.text.trim(),
      adapter: _adapter,
      routeFormat: _route,
    );
    await SettingsStore.save(next);
    if (!mounted) return;
    Navigator.pop(context, next);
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
          TextField(controller: _host, decoration: const InputDecoration(labelText: 'Dashcam host')),
          TextField(controller: _cmd, decoration: const InputDecoration(labelText: 'Command port'), keyboardType: TextInputType.number),
          TextField(controller: _stream, decoration: const InputDecoration(labelText: 'Live-view port'), keyboardType: TextInputType.number),
          TextField(controller: _frames, decoration: const InputDecoration(labelText: 'Frames per capture'), keyboardType: TextInputType.number),
          const SizedBox(height: 8),
          DropdownButtonFormField<String>(
            initialValue: _adapter,
            decoration: const InputDecoration(labelText: 'Dashcam adapter'),
            items: const [
              DropdownMenuItem(value: 'novatek', child: Text('Novatek HTTP (command API + MJPEG)')),
              DropdownMenuItem(value: 'fake', child: Text('Fake dashcam (MJPEG only)')),
            ],
            onChanged: (v) => setState(() => _adapter = v ?? 'novatek'),
          ),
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
          TextField(controller: _device, decoration: const InputDecoration(labelText: 'Device id')),
          if (_error != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
          const SizedBox(height: 16),
          FilledButton(onPressed: _save, child: const Text('Save')),
        ],
      ),
    );
  }
}

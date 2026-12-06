import 'dart:io';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../src/dashcam.dart';
import '../src/platform_bridge.dart';
import '../src/probe.dart';
import '../src/profiles.dart';
import '../src/settings.dart';

/// Finds out what dashcam is on the Wi-Fi, how the app can get pictures from
/// it, and why not if it cannot. Returns a [DashcamChoice] when the user taps
/// "Use this dashcam".
class DashcamTestPage extends StatefulWidget {
  const DashcamTestPage({super.key, required this.settings});
  final AppSettings settings;

  @override
  State<DashcamTestPage> createState() => _DashcamTestPageState();
}

class _DashcamTestPageState extends State<DashcamTestPage> {
  bool _running = false;
  String? _error;
  String? _savedTo;
  ProbeReport? _report;

  Future<void> _run() async {
    setState(() {
      _running = true;
      _error = null;
      _savedTo = null;
      _report = null;
    });
    final s = widget.settings;
    var bound = false;
    try {
      final profiles = ProfileSet.parse(await rootBundle.loadString('assets/dashcam_profiles.json'));
      DashcamTransport transport = HttpDashcamTransport();
      if (s.bindWifi) {
        if (s.dashcamSsid.trim().isEmpty) {
          throw StateError('Enter the dashcam Wi-Fi name in Settings first.');
        }
        final port = await DashcamWifiBridge.startProxy(
          ssid: s.dashcamSsid.trim(),
          password: s.dashcamPassword,
          allowedHost: s.dashcamHost,
        );
        bound = true;
        transport = ProxiedDashcamTransport(proxyPort: port);
      }
      final gateway = await DashcamWifiBridge.gateway();
      final report = await DashcamProber(profiles: profiles, transport: transport).run(
        hosts: DashcamProber.candidateHosts(profiles: profiles, userHost: s.dashcamHost, gateway: gateway),
        overrides: DashcamTarget(host: '', cmdPort: s.cmdPort, streamPort: s.streamPort, rtspPort: s.rtspPort),
        gateway: gateway,
        wifiName: s.bindWifi ? s.dashcamSsid.trim() : null,
      );
      String? saved;
      try {
        final dir = await getApplicationDocumentsDirectory();
        final stamp = report.startedAt.toUtc().toIso8601String().replaceAll(RegExp(r'[:.]'), '-');
        final file = File('${dir.path}/dashcam-test-$stamp.json');
        await file.writeAsString('${report.toPrettyJson()}\n');
        saved = file.path;
      } on Object {
        // The report can still be copied from the screen.
      }
      if (!mounted) return;
      setState(() {
        _report = report;
        _savedTo = saved;
      });
    } on Object catch (e) {
      if (!mounted) return;
      setState(() => _error = e.toString());
    } finally {
      if (bound) await DashcamWifiBridge.stop();
      if (mounted) setState(() => _running = false);
    }
  }

  String _recording(ProbeReport r) {
    final before = r.recordingBefore;
    final after = r.recordingAfter;
    if (before == null || after == null) return 'Recording during live view: not known for this dashcam.';
    if (before && after) return 'The dashcam kept recording during live view.';
    if (before && !after) return 'Warning: the dashcam stopped recording during live view.';
    return 'The dashcam was not recording before the test.';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final r = _report;
    return Scaffold(
      appBar: AppBar(title: const Text('Test this dashcam')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          const Text(
            'Close the dashcam\'s own phone app first: most dashcams serve one app at a time. '
            'Either turn on "Bind dashcam Wi-Fi" in Settings, or join the dashcam Wi-Fi yourself. '
            'The test takes up to a minute. Nothing is uploaded.',
          ),
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: _running ? null : _run,
            icon: const Icon(Icons.search),
            label: Text(_running ? 'Testing…' : 'Run the test'),
          ),
          if (_running) const Padding(padding: EdgeInsets.only(top: 12), child: LinearProgressIndicator()),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(top: 12),
              child: Text(_error!, style: TextStyle(color: scheme.error)),
            ),
          if (r != null) ...[
            const SizedBox(height: 16),
            Text(r.verdict, style: Theme.of(context).textTheme.titleMedium),
            if (r.profileStatus == 'unverified')
              const Padding(
                padding: EdgeInsets.only(top: 4),
                child: Text('This dashcam family has not been checked on real hardware before. Please share the report.'),
              ),
            const SizedBox(height: 4),
            Text(_recording(r)),
            if (r.preview != null) ...[
              const SizedBox(height: 12),
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Image.memory(
                  r.preview!,
                  fit: BoxFit.contain,
                  errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                ),
              ),
            ],
            const SizedBox(height: 12),
            if (r.framesOk && r.choice != null)
              FilledButton(
                onPressed: () => Navigator.pop(context, r.choice),
                child: const Text('Use this dashcam'),
              ),
            OutlinedButton.icon(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: r.toPrettyJson()));
                if (!context.mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Report copied.')));
              },
              icon: const Icon(Icons.copy),
              label: const Text('Copy the report'),
            ),
            if (_savedTo != null)
              Text('Saved on this phone: $_savedTo', style: Theme.of(context).textTheme.bodySmall),
            const Divider(height: 32),
            Text('What the test tried', style: Theme.of(context).textTheme.titleSmall),
            for (final s in r.steps)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: Icon(
                  s.ok ? Icons.check_circle : Icons.cancel,
                  color: s.ok ? const Color(0xFF1F7A4D) : scheme.outline,
                  size: 20,
                ),
                title: Text(s.name),
                subtitle: Text('${s.detail} · ${s.ms} ms'),
              ),
          ],
        ],
      ),
    );
  }
}

import 'package:material_ui/material_ui.dart';

import '../src/records.dart';

class HistoryPage extends StatelessWidget {
  const HistoryPage({super.key, required this.records});

  final List<CaptureRecord> records;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Capture history')),
      body: records.isEmpty
          ? const Center(child: Text('No captures yet.'))
          : ListView.separated(
              itemCount: records.length,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (context, i) {
                final r = records[i];
                final when = MaterialLocalizations.of(context).formatTimeOfDay(
                  TimeOfDay.fromDateTime(r.time),
                );
                return ListTile(
                  leading: _StatusDot(status: r.status),
                  title: Text('${r.status}${r.votes == null ? '' : '  ${r.votes}'}'),
                  subtitle: Text(
                    [
                      when,
                      if (r.zoneName != null) r.zoneName,
                      if (r.workerPresent == true) 'worker seen',
                      if (r.evidence.isNotEmpty) r.evidence,
                      if (r.detail.isNotEmpty) r.detail,
                      if (r.source != null) 'via ${r.source}',
                    ].whereType<String>().join(' · '),
                  ),
                  isThreeLine: true,
                );
              },
            ),
    );
  }
}

class _StatusDot extends StatelessWidget {
  const _StatusDot({required this.status});
  final String status;

  @override
  Widget build(BuildContext context) {
    return CircleAvatar(
      radius: 16,
      backgroundColor: statusColor(status, Theme.of(context).colorScheme),
      child: Text(
        status.isEmpty ? '?' : status[0],
        style: const TextStyle(color: Colors.white, fontSize: 12),
      ),
    );
  }
}

Color statusColor(String status, ColorScheme scheme) {
  switch (status) {
    case 'ACTIVE':
      return const Color(0xFFC2410C);
    case 'INACTIVE':
      return const Color(0xFF1F7A4D);
    case 'UNCERTAIN':
      return const Color(0xFF9A6700);
    case 'QUEUED':
      return scheme.primary;
    case 'ERROR':
      return scheme.error;
    default:
      return scheme.outline;
  }
}

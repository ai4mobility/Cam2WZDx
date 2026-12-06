import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'dashcam.dart';
import 'geo.dart';
import 'records.dart';
import 'replay.dart';
import 'upload_queue.dart';

class MonitorSnapshot {
  const MonitorSnapshot({
    required this.phase,
    this.fix,
    this.zone,
    this.distanceM,
    this.latest,
    this.message,
    this.queueDepth = 0,
  });

  final String phase;
  final GeoFix? fix;
  final WorkZone? zone;
  final double? distanceM;
  final CaptureRecord? latest;
  final String? message;
  final int queueDepth;
}

/// A fresh random ID for one pass through one work zone. The checker needs
/// something to group a pass's frames by; a random value does that without
/// identifying the phone, the vehicle or the driver.
String newPassId() {
  final r = math.Random.secure();
  return [for (var i = 0; i < 16; i++) r.nextInt(256).toRadixString(16).padLeft(2, '0')].join();
}

/// Geofence entry → grab frames → post or queue. No Flutter imports, so tests
/// drive it with a fake dashcam and a fake uploader.
class MonitorSession {
  MonitorSession({
    required List<WorkZone> zones,
    required this.dashcam,
    required this.queue,
    required this.verifyUrl,
    required this.frameCount,
    required this.radiusM,
    required this.onUpdate,
    this.onRecord,
    this.directionCheck = true,
    String Function()? passId,
  })  : passId = passId ?? newPassId,
        tracker = GeofenceTracker(zones, radiusM: radiusM, directionCheck: directionCheck);

  final DashcamAdapter dashcam;
  final UploadQueue queue;
  final String Function() passId;
  final bool directionCheck;
  final String verifyUrl;
  final int frameCount;
  final double radiusM;
  final void Function(MonitorSnapshot snapshot) onUpdate;
  final void Function(CaptureRecord record)? onRecord;
  final GeofenceTracker tracker;

  bool _busy = false;
  CaptureRecord? latest;
  LatLng? _courseFrom;
  double? _course;

  /// Direction of travel from the last two fixes that are at least 5 m apart.
  /// Works the same for GPS and for replay, and ignores GPS jitter at a stop.
  double? _updateCourse(LatLng p) {
    final from = _courseFrom;
    if (from == null) {
      _courseFrom = p;
    } else if (haversineMeters(from, p) >= 5) {
      _course = bearingDeg(from, p);
      _courseFrom = p;
    }
    return _course;
  }

  Future<void> onFix(GeoFix fix) async {
    final update = tracker.update(fix.point, courseDeg: _updateCourse(fix.point));
    if (_busy) {
      _emit(phase: 'capturing', fix: fix, zone: update.nearest, distanceM: update.distanceM, message: 'Grabbing dashcam frames');
      return;
    }
    if (update.entered.isEmpty) {
      final other = update.opposite.isNotEmpty && !update.inside;
      _emit(
        phase: update.inside ? 'inside' : 'outside',
        fix: fix,
        zone: update.nearest,
        distanceM: update.distanceM,
        message: update.inside
            ? 'Inside a work zone'
            : other
                ? 'Work zone is for the other direction of travel. Not captured.'
                : 'Outside work zones',
      );
      return;
    }
    await _capture(update.entered.first, fix, update.distanceM);
  }

  Future<void> flushQueue() async {
    final flushed = await queue.flush();
    for (final item in flushed) {
      final names = item.job.body['road_names'];
      final record = CaptureRecord(
        time: DateTime.now(),
        status: (item.response['status'] ?? 'UNCERTAIN').toString(),
        votes: item.response['votes']?.toString(),
        zoneName: names is List && names.isNotEmpty ? names.first.toString() : null,
        zoneId: item.job.body['source_event_id']?.toString(),
        workerPresent: item.response['worker_present'] is bool ? item.response['worker_present'] as bool : null,
        detail: (item.response['alert_text'] ?? 'Uploaded a queued capture').toString(),
        verificationId: item.response['verification_id']?.toString(),
        evidence: evidenceText(item.response),
        crossCheck: item.response['cross_check']?.toString(),
        source: item.job.body['frame_source']?.toString(),
      );
      latest = record;
      onRecord?.call(record);
    }
    if (flushed.isNotEmpty) {
      _emit(phase: 'result', message: 'Uploaded ${flushed.length} queued capture${flushed.length == 1 ? '' : 's'}');
    }
  }

  Future<void> _capture(WorkZone zone, GeoFix fix, double? distanceM) async {
    _busy = true;
    try {
      _emit(phase: 'capturing', fix: fix, zone: zone, distanceM: distanceM, message: 'Grabbing dashcam frames');
      final shot = await dashcam.capture(frameCount);
      final frames = shot.jpegs;
      final id = passId();
      final outcome = await queue.submit(verifyUrl, {
        // The checker's field is still called device_id; it now carries a
        // random per-pass value, never a phone or vehicle identifier.
        'device_id': id,
        'pass_id': id,
        'lat': fix.lat,
        'lon': fix.lon,
        'source_event_id': zone.id,
        'road_names': [zone.name],
        'direction': zone.direction,
        'observed_at': fix.time.toUtc().toIso8601String(),
        'reset_vote': true,
        'frame_source': shot.source,
        if (shot.isClip) ...{
          'clip_b64': base64Encode(shot.clip!),
          'clip_codec': shot.clipCodec ?? 'h264',
          'clip_frames': frameCount,
        } else
          'frames_b64': [for (final frame in frames) base64Encode(frame)],
      });
      final record = outcome.delivered
          ? CaptureRecord(
              time: DateTime.now(),
              status: (outcome.response?['status'] ?? 'UNCERTAIN').toString(),
              votes: outcome.response?['votes']?.toString(),
              zoneName: zone.name,
              zoneId: zone.id,
              workerPresent: outcome.response?['worker_present'] is bool ? outcome.response!['worker_present'] as bool : null,
              detail: (outcome.response?['alert_text'] ?? '').toString(),
              verificationId: outcome.response?['verification_id']?.toString(),
              evidence: evidenceText(outcome.response),
              crossCheck: outcome.response?['cross_check']?.toString(),
              thumbs: [for (final frame in frames.take(4)) Uint8List.fromList(frame)],
              source: shot.source,
            )
          : CaptureRecord(
              time: DateTime.now(),
              status: 'QUEUED',
              zoneName: zone.name,
              zoneId: zone.id,
              detail: outcome.error ?? 'Queued until the checker is reachable',
              thumbs: [for (final frame in frames.take(4)) Uint8List.fromList(frame)],
              source: shot.source,
            );
      latest = record;
      onRecord?.call(record);
      _emit(phase: 'result', fix: fix, zone: zone, distanceM: distanceM, message: record.detail);
    } on Object catch (e) {
      final record = CaptureRecord(
        time: DateTime.now(),
        status: 'ERROR',
        zoneName: zone.name,
        zoneId: zone.id,
        detail: e.toString(),
      );
      latest = record;
      onRecord?.call(record);
      _emit(phase: 'error', fix: fix, zone: zone, distanceM: distanceM, message: e.toString());
    } finally {
      _busy = false;
    }
  }

  void _emit({
    required String phase,
    GeoFix? fix,
    WorkZone? zone,
    double? distanceM,
    String? message,
  }) {
    onUpdate(MonitorSnapshot(
      phase: phase,
      fix: fix,
      zone: zone,
      distanceM: distanceM,
      latest: latest,
      message: message,
      queueDepth: queue.pending.length,
    ));
  }
}

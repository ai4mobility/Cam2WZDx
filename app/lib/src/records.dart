import 'dart:convert';
import 'dart:typed_data';

import 'package:shared_preferences/shared_preferences.dart';

class CaptureRecord {
  CaptureRecord({
    required this.time,
    required this.status,
    this.votes,
    this.zoneName,
    this.zoneId,
    this.workerPresent,
    this.detail = '',
    this.verificationId,
    this.evidence = '',
    this.crossCheck,
    this.thumbs = const [],
    this.source,
  });

  final DateTime time;
  final String status;
  final String? votes;
  final String? zoneName;
  final String? zoneId;
  final bool? workerPresent;
  final String detail;
  final String? verificationId;
  final String evidence;
  final String? crossCheck;
  final List<Uint8List> thumbs;

  /// How the pictures were obtained, for example `novatek/mjpeg` or `phone-camera`.
  final String? source;

  Map<String, dynamic> toJson() => {
        'time': time.toUtc().toIso8601String(),
        'status': status,
        'votes': votes,
        'zoneName': zoneName,
        'zoneId': zoneId,
        'workerPresent': workerPresent,
        'detail': detail,
        'verificationId': verificationId,
        'evidence': evidence,
        'crossCheck': crossCheck,
        'source': source,
      };

  static CaptureRecord fromJson(Map<String, dynamic> json) {
    return CaptureRecord(
      time: DateTime.tryParse(json['time']?.toString() ?? '')?.toLocal() ?? DateTime.now(),
      status: (json['status'] ?? 'UNKNOWN').toString(),
      votes: json['votes']?.toString(),
      zoneName: json['zoneName']?.toString(),
      zoneId: json['zoneId']?.toString(),
      workerPresent: json['workerPresent'] is bool ? json['workerPresent'] as bool : null,
      detail: (json['detail'] ?? '').toString(),
      verificationId: json['verificationId']?.toString(),
      evidence: (json['evidence'] ?? '').toString(),
      crossCheck: json['crossCheck']?.toString(),
      source: json['source']?.toString(),
    );
  }
}

String evidenceText(Map<String, dynamic>? response) {
  final ev = response?['evidence'];
  if (ev is! List) return '';
  return ev.map((e) {
    if (e is Map) {
      final label = e['label'];
      if (e['conf'] != null) return '$label ${e['conf']}';
      if (e['count'] != null) return '$label ×${e['count']}';
      return '$label';
    }
    return '$e';
  }).join(', ');
}

class HistoryLog {
  static const _key = 'c2w.history';

  static Future<List<CaptureRecord>> load() async {
    final p = await SharedPreferences.getInstance();
    final raw = p.getString(_key);
    if (raw == null || raw.isEmpty) return [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      return decoded.whereType<Map>().map((e) {
        return CaptureRecord.fromJson(e.map((k, v) => MapEntry(k.toString(), v)));
      }).toList();
    } on Object {
      return [];
    }
  }

  static Future<void> save(List<CaptureRecord> items) async {
    final p = await SharedPreferences.getInstance();
    final trimmed = items.take(50).map((r) => r.toJson()).toList();
    await p.setString(_key, jsonEncode(trimmed));
  }
}

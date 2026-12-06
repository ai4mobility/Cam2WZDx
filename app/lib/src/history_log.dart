import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'records.dart';

/// The last 50 captures, kept on the phone. Separate from records.dart so the
/// monitoring logic has no Flutter imports and also runs from the command line.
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

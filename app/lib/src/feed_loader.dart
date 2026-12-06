import 'dart:convert';

import 'geo.dart';
import 'wzdx_parse.dart';

class FeedLoad {
  const FeedLoad({required this.zones, required this.source, required this.detail});
  final List<WorkZone> zones;
  final String source;
  final String detail;
}

abstract class FeedClient {
  Future<String> get(Uri url);
}

abstract class FeedCache {
  Future<String?> read();
  Future<void> write(String body);
}

class MemoryFeedCache implements FeedCache {
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String body) async {
    value = body;
  }
}

/// Live FDOT feed, then the last cached copy, then the bundled sample.
Future<FeedLoad> loadWorkZones({
  required FeedClient client,
  required FeedCache cache,
  required String url,
  required bool sampleOnly,
  required Future<String> Function() loadSample,
}) async {
  if (!sampleOnly) {
    try {
      final body = await client.get(Uri.parse(url)).timeout(const Duration(seconds: 12));
      final zones = parseWzdx(jsonDecode(body));
      if (zones.isNotEmpty) {
        await cache.write(body);
        return FeedLoad(
          zones: zones,
          source: 'fdot',
          detail: 'Live FDOT WZDx feed (${zones.length} events)',
        );
      }
    } on Object {
      // Fall through to the cache, then the sample.
    }
    final cached = await cache.read();
    if (cached != null && cached.isNotEmpty) {
      try {
        final zones = parseWzdx(jsonDecode(cached));
        if (zones.isNotEmpty) {
          return FeedLoad(
            zones: zones,
            source: 'cache',
            detail: 'Cached WZDx feed (${zones.length} events). The live feed was unreachable.',
          );
        }
      } on Object {
        // Corrupt cache; use the sample.
      }
    }
  }
  final sample = parseWzdx(jsonDecode(await loadSample()));
  final why = sampleOnly ? 'Bundled sample work zone' : 'Live feed and cache unavailable. Bundled sample';
  return FeedLoad(zones: sample, source: 'sample', detail: '$why (${sample.length} events)');
}

import 'package:cam2wzdx/src/feed_loader.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const sample = '''
  {"type":"FeatureCollection","features":[{"id":"sample","properties":{"core_details":{"road_names":["Demo"]}},
    "geometry":{"type":"LineString","coordinates":[[-82.41,28.06],[-82.41,28.07]]}}]}
  ''';

  test('sample-only mode does not call the network', () async {
    final client = _Client(() => throw StateError('should not be called'));
    final load = await loadWorkZones(
      client: client,
      cache: MemoryFeedCache(),
      url: 'https://example.test/wzdx',
      sampleOnly: true,
      loadSample: () async => sample,
    );
    expect(load.source, 'sample');
    expect(load.zones.single.name, 'Demo');
    expect(client.calls, 0);
  });

  test('a live feed is cached and a later failure uses the cache', () async {
    final cache = MemoryFeedCache();
    final live = _Client(() => '{"type":"FeatureCollection","features":[{"id":"live","properties":{"core_details":{"road_names":["I-275"]}},"geometry":{"type":"MultiPoint","coordinates":[[-82.4,28.1]]}}]}');
    final first = await loadWorkZones(
      client: live,
      cache: cache,
      url: 'https://example.test/wzdx',
      sampleOnly: false,
      loadSample: () async => sample,
    );
    expect(first.source, 'fdot');
    expect(first.zones.single.id, 'live');

    final down = _Client(() => throw StateError('offline'));
    final second = await loadWorkZones(
      client: down,
      cache: cache,
      url: 'https://example.test/wzdx',
      sampleOnly: false,
      loadSample: () async => sample,
    );
    expect(second.source, 'cache');
    expect(second.zones.single.id, 'live');
  });

  test('total failure falls back to the sample', () async {
    final load = await loadWorkZones(
      client: _Client(() => throw StateError('offline')),
      cache: MemoryFeedCache(),
      url: 'https://example.test/wzdx',
      sampleOnly: false,
      loadSample: () async => sample,
    );
    expect(load.source, 'sample');
  });
}

class _Client implements FeedClient {
  _Client(this._body);
  final String Function() _body;
  int calls = 0;

  @override
  Future<String> get(Uri url) async {
    calls++;
    return _body();
  }
}

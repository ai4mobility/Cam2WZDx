import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'feed_loader.dart';

class FileFeedCache implements FeedCache {
  FileFeedCache(this.file);
  final File file;

  @override
  Future<String?> read() async {
    if (!await file.exists()) return null;
    return file.readAsString();
  }

  @override
  Future<void> write(String body) async {
    await file.parent.create(recursive: true);
    await file.writeAsString(body);
  }
}

Future<FeedCache> openFeedCache() async {
  try {
    final dir = await getApplicationDocumentsDirectory();
    return FileFeedCache(File('${dir.path}/wzdx_cache.json'));
  } on Object {
    return MemoryFeedCache();
  }
}

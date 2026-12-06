import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import 'upload_queue.dart';

class FileUploadStore implements UploadStore {
  FileUploadStore(this.directory);
  final Directory directory;
  File get _file => File('${directory.path}/cam2wzdx_upload_queue.json');

  @override
  Future<List<UploadJob>> load() async {
    if (!await _file.exists()) return [];
    final raw = jsonDecode(await _file.readAsString());
    if (raw is! List) return [];
    return raw.whereType<Map>().map((e) => UploadJob.fromJson(e.map((k, v) => MapEntry(k.toString(), v)))).toList();
  }

  @override
  Future<void> save(List<UploadJob> jobs) async {
    await directory.create(recursive: true);
    await _file.writeAsString(jsonEncode(jobs.map((j) => j.toJson()).toList()));
  }
}

Future<UploadStore> openUploadStore() async {
  try {
    final dir = await getApplicationDocumentsDirectory();
    return FileUploadStore(dir);
  } on Object {
    return MemoryUploadStore();
  }
}

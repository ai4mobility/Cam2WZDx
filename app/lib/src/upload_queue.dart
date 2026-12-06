import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;

class RetryableUploadException implements Exception {
  RetryableUploadException(this.message);
  final String message;
  @override
  String toString() => message;
}

class FatalUploadException implements Exception {
  FatalUploadException(this.message);
  final String message;
  @override
  String toString() => message;
}

class UploadJob {
  UploadJob({
    required this.id,
    required this.url,
    required this.body,
    this.attempts = 0,
    this.lastError,
  });

  final String id;
  final String url;
  final Map<String, dynamic> body;
  int attempts;
  String? lastError;

  UploadJob copy() => UploadJob(
        id: id,
        url: url,
        body: jsonDecode(jsonEncode(body)) as Map<String, dynamic>,
        attempts: attempts,
        lastError: lastError,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'url': url,
        'body': body,
        'attempts': attempts,
        'lastError': lastError,
      };

  static UploadJob fromJson(Map<String, dynamic> json) {
    final rawBody = json['body'];
    return UploadJob(
      id: json['id'].toString(),
      url: json['url'].toString(),
      body: rawBody is Map ? rawBody.map((k, v) => MapEntry(k.toString(), v)) : <String, dynamic>{},
      attempts: json['attempts'] is int ? json['attempts'] as int : 0,
      lastError: json['lastError']?.toString(),
    );
  }
}

abstract class UploadStore {
  Future<void> save(List<UploadJob> jobs);
  Future<List<UploadJob>> load();
}

class MemoryUploadStore implements UploadStore {
  List<UploadJob> jobs = [];

  @override
  Future<List<UploadJob>> load() async => jobs.map((j) => j.copy()).toList();

  @override
  Future<void> save(List<UploadJob> jobs) async {
    this.jobs = jobs.map((j) => j.copy()).toList();
  }
}

abstract class UploadTransport {
  Future<Map<String, dynamic>> postJson(Uri url, Map<String, dynamic> body);
}

class HttpUploadTransport implements UploadTransport {
  HttpUploadTransport({http.Client? client}) : _client = client ?? http.Client();
  final http.Client _client;

  @override
  Future<Map<String, dynamic>> postJson(Uri url, Map<String, dynamic> body) async {
    try {
      final res = await _client
          .post(
            url,
            headers: const {'content-type': 'application/json'},
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 30));
      if (res.statusCode >= 500) {
        throw RetryableUploadException('HTTP ${res.statusCode}');
      }
      if (res.statusCode >= 400) {
        throw FatalUploadException('HTTP ${res.statusCode}: ${res.body}');
      }
      final decoded = jsonDecode(res.body);
      if (decoded is Map<String, dynamic>) return decoded;
      if (decoded is Map) return decoded.map((k, v) => MapEntry(k.toString(), v));
      throw FatalUploadException('Checker returned a non-object');
    } on RetryableUploadException {
      rethrow;
    } on FatalUploadException {
      rethrow;
    } on TimeoutException {
      throw RetryableUploadException('Timed out reaching the checker');
    } on Object catch (e) {
      throw RetryableUploadException(e.toString());
    }
  }
}

class UploadOutcome {
  UploadOutcome.delivered(this.response, {this.jobId})
      : delivered = true,
        error = null;
  UploadOutcome.queued(this.error, {this.jobId})
      : delivered = false,
        response = null;
  UploadOutcome.failed(this.error)
      : delivered = false,
        response = null,
        jobId = null;

  final bool delivered;
  final Map<String, dynamic>? response;
  final String? error;
  final String? jobId;
}

class FlushedUpload {
  FlushedUpload(this.job, this.response);
  final UploadJob job;
  final Map<String, dynamic> response;
}

class UploadQueue {
  UploadQueue({required this.transport, required this.store, List<UploadJob>? pending})
      : pending = pending ?? [];

  final UploadTransport transport;
  final UploadStore store;
  final List<UploadJob> pending;

  Future<void> restore() async {
    pending
      ..clear()
      ..addAll(await store.load());
  }

  Future<UploadOutcome> submit(String url, Map<String, dynamic> body) async {
    try {
      final json = await transport.postJson(Uri.parse(url), body);
      return UploadOutcome.delivered(json);
    } on RetryableUploadException catch (e) {
      final job = UploadJob(
        id: DateTime.now().toUtc().microsecondsSinceEpoch.toString(),
        url: url,
        body: body,
        attempts: 1,
        lastError: e.message,
      );
      pending.add(job);
      await store.save(pending);
      return UploadOutcome.queued(e.message, jobId: job.id);
    }
  }

  Future<List<FlushedUpload>> flush() async {
    final delivered = <FlushedUpload>[];
    final keep = <UploadJob>[];
    for (final job in List<UploadJob>.from(pending)) {
      try {
        final json = await transport.postJson(Uri.parse(job.url), job.body);
        delivered.add(FlushedUpload(job, json));
      } on RetryableUploadException catch (e) {
        job.attempts += 1;
        job.lastError = e.message;
        keep.add(job);
      }
    }
    pending
      ..clear()
      ..addAll(keep);
    await store.save(pending);
    return delivered;
  }
}

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../l10n/l10n.dart';
import 'model_catalog.dart';

class GeminiException implements Exception {
  GeminiException(this.message, [this.status, this.retryAfterSeconds]);
  final String message;
  final int? status;
  final int? retryAfterSeconds;
  @override
  String toString() => status == null ? message : '[$status] $message';
}

typedef UploadedFile = ({String uri, String name, String mimeType});

/// Thin REST client for the Gemini API (generateContent, Files API, Interactions).
class GeminiClient {
  GeminiClient(this.apiKey, {http.Client? client}) : _http = client ?? http.Client();

  final String apiKey;
  final http.Client _http;
  static const _base = 'https://generativelanguage.googleapis.com';

  Map<String, String> get _headers => {
    'x-goog-api-key': apiKey,
    'Content-Type': 'application/json',
  };

  Never _fail(http.Response r) {
    String msg = r.body;
    try {
      msg = (jsonDecode(r.body) as Map)['error']['message'] as String;
    } catch (_) {}
    throw GeminiException(msg, r.statusCode, int.tryParse(r.headers['retry-after'] ?? ''));
  }

  // Some endpoints report a failed operation inside a successful HTTP response.
  int? _errorCode(Object? error) {
    if (error is! Map) return null;
    const limits = {'429', 'resource_exhausted', 'rate_limit_exceeded', 'quota_exceeded', 'too_many_requests'};
    for (final field in ['code', 'status', 'type']) {
      if (limits.contains(error[field]?.toString().toLowerCase())) return 429;
    }
    return int.tryParse('${error['code']}');
  }

  /// Returns the text of the first candidate. With [schema], the reply is JSON.
  Future<String> generate({
    required String model,
    required String prompt,
    String? system,
    Map<String, dynamic>? schema,
    double? temperature,
    Duration timeout = const Duration(minutes: 3),
    Future<void>? abortTrigger,
  }) async {
    final body = {
      if (system != null) 'systemInstruction': {'parts': [{'text': system}]},
      'contents': [
        {'role': 'user', 'parts': [{'text': prompt}]},
      ],
      'generationConfig': {
        'temperature': ?temperature,
        if (schema != null) 'responseMimeType': 'application/json',
        'responseSchema': ?schema,
      },
    };
    final r = await _send(
      'POST',
      Uri.parse('$_base/v1beta/models/$model:generateContent'),
      headers: _headers,
      timeout: timeout,
      abortTrigger: abortTrigger,
      body: jsonEncode(body),
    );
    if (r.statusCode != 200) _fail(r);
    final j = jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
    if (j['error'] case final Map error) {
      throw GeminiException(error['message']?.toString() ?? tr('Could not read the response from Gemini.'), _errorCode(error));
    }
    final parts = (((j['candidates'] as List?)?.firstOrNull as Map?)?['content'] as Map?)?['parts'] as List?;
    if (parts == null || parts.isEmpty) {
      throw GeminiException(tr('The model returned nothing ({0})', [j['promptFeedback'] ?? 'empty']));
    }
    return parts.map((p) => (p as Map)['text'] ?? '').join();
  }

  /// Every model this key can call; also how Settings checks a key.
  Future<List<RemoteModel>> listModels() async {
    final out = <RemoteModel>[];
    String? page;
    do {
      final r = await _http
          .get(Uri.parse('$_base/v1beta/models?pageSize=1000${page == null ? '' : '&pageToken=$page'}'), headers: _headers)
          .timeout(const Duration(seconds: 20));
      if (r.statusCode != 200) _fail(r);
      final j = jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
      for (final m in (j['models'] as List? ?? const []).cast<Map<String, dynamic>>()) {
        out.add(RemoteModel(
          (m['name'] as String).replaceFirst('models/', ''),
          (m['displayName'] as String?) ?? '',
          ((m['supportedGenerationMethods'] as List?) ?? const []).cast<String>(),
        ));
      }
      page = j['nextPageToken'] as String?;
    } while (page != null && page.isNotEmpty);
    return out;
  }

  /// Some clients cannot abort a pending connection. Stop waiting even in that case.
  Future<T> _untilAborted<T>(Future<T> work, Future<void>? abortTrigger) {
    if (abortTrigger == null) return work;
    return Future.any([work, abortTrigger.then<T>((_) => throw http.RequestAbortedException())]);
  }

  Future<http.Response> _send(
    String method,
    Uri uri, {
    required Map<String, String> headers,
    required Duration timeout,
    required Future<void>? abortTrigger,
    String? body,
    Uint8List? bytes,
    void Function(http.Response)? onLateResponse,
  }) async {
    final abort = Completer<void>();
    if (abortTrigger != null) {
      unawaited(abortTrigger.then((_) {
        if (!abort.isCompleted) abort.complete();
      }));
      // Allow a cancellation between upload steps to arrive before sending.
      await Future<void>.value();
      if (abort.isCompleted) throw http.RequestAbortedException();
    }
    final request = http.AbortableRequest(method, uri, abortTrigger: abort.future)..headers.addAll(headers);
    if (body != null) request.body = body;
    if (bytes != null) request.bodyBytes = bytes;
    final response = _http.send(request).then(http.Response.fromStream);
    try {
      return await _untilAborted(response, abort.future).timeout(timeout);
    } catch (e) {
      if (e is TimeoutException && !abort.isCompleted) abort.complete();
      if (abort.isCompleted && onLateResponse != null) response.then(onLateResponse).ignore();
      rethrow;
    }
  }

  /// Uploads bytes with the resumable Files API and waits until the file is ACTIVE.
  Future<UploadedFile> uploadFile(
    Uint8List bytes, {
    required String mimeType,
    String displayName = 'audio',
    Future<void>? abortTrigger,
  }) async {
    final start = await _send(
      'POST',
      Uri.parse('$_base/upload/v1beta/files'),
      timeout: const Duration(seconds: 30),
      abortTrigger: abortTrigger,
      headers: {
        'x-goog-api-key': apiKey,
        'X-Goog-Upload-Protocol': 'resumable',
        'X-Goog-Upload-Command': 'start',
        'X-Goog-Upload-Header-Content-Length': '${bytes.length}',
        'X-Goog-Upload-Header-Content-Type': mimeType,
        'Content-Type': 'application/json',
      },
      body: jsonEncode({'file': {'display_name': displayName}}),
    );
    if (start.statusCode != 200) _fail(start);
    final uploadUrl = start.headers['x-goog-upload-url'];
    if (uploadUrl == null) throw GeminiException(tr('Upload URL missing'));

    final up = await _send(
      'POST',
      Uri.parse(uploadUrl),
      timeout: const Duration(minutes: 10),
      abortTrigger: abortTrigger,
      headers: {
        'Content-Length': '${bytes.length}',
        'X-Goog-Upload-Offset': '0',
        'X-Goog-Upload-Command': 'upload, finalize',
      },
      bytes: bytes,
      // The server may have finished saving a file just as the user stopped.
      onLateResponse: (r) {
        if (r.statusCode != 200) return;
        final name = (jsonDecode(r.body) as Map)['file']?['name'];
        if (name is String) unawaited(deleteFile(name));
      },
    );
    if (up.statusCode != 200) _fail(up);
    var file = (jsonDecode(up.body) as Map<String, dynamic>)['file'] as Map<String, dynamic>;

    final name = file['name'] as String;
    try {
      for (var i = 0; i < 60 && file['state'] == 'PROCESSING'; i++) {
        final delay = Completer<void>();
        final timer = Timer(const Duration(seconds: 2), delay.complete);
        await _untilAborted(delay.future, abortTrigger).whenComplete(timer.cancel);
        final g = await _send(
          'GET',
          Uri.parse('$_base/v1beta/$name'),
          headers: _headers,
          timeout: const Duration(seconds: 30),
          abortTrigger: abortTrigger,
        );
        if (g.statusCode != 200) _fail(g);
        file = jsonDecode(g.body) as Map<String, dynamic>;
      }
      if (file['state'] == 'FAILED' || file['state'] == 'PROCESSING') {
        throw GeminiException(tr('File processing failed'));
      }
      return (uri: file['uri'] as String, name: name, mimeType: (file['mimeType'] as String?) ?? mimeType);
    } catch (_) {
      await _untilAborted(deleteFile(name), abortTrigger);
      rethrow;
    }
  }

  Future<void> deleteFile(String name) async {
    try {
      await _http.delete(Uri.parse('$_base/v1beta/$name'), headers: _headers).timeout(const Duration(seconds: 30));
    } catch (_) {}
  }

  /// Gemini Transcribe 1 over the Interactions API; returns the raw interaction JSON.
  Future<Map<String, dynamic>> transcribe({
    required String model,
    String? fileUri,
    Uint8List? data,
    required String mimeType,
    List<String> languageCodes = const [],
    List<String> vocabulary = const [],
    bool diarize = true,
    Future<void>? abortTrigger,
  }) async {
    final body = {
      'model': model,
      'input': [
        {'type': 'audio', 'uri': ?fileUri, if (data != null) 'data': base64Encode(data), 'mime_type': mimeType},
      ],
      'generation_config': {
        'transcription_config': {
          'language_codes': languageCodes,
          if (vocabulary.isNotEmpty) 'custom_vocabulary': vocabulary.take(1000).toList(),
          'mode': {
            'type': 'verbatim',
            if (diarize) 'diarization_mode': 'speaker',
            'timestamp_granularities': ['word'],
          },
        },
      },
    };
    final r = await _send(
      'POST',
      Uri.parse('$_base/v1beta/interactions'),
      headers: _headers,
      timeout: const Duration(minutes: 20),
      abortTrigger: abortTrigger,
      body: jsonEncode(body),
    );
    if (r.statusCode != 200) _fail(r);
    final result = jsonDecode(utf8.decode(r.bodyBytes)) as Map<String, dynamic>;
    // A failed interaction can arrive in a successful HTTP response. Treating
    // it as silence could publish an incomplete transcript and delete audio.
    final error = result['error'];
    final status = result['status']?.toString().toLowerCase();
    if (error != null || const {'failed', 'cancelled', 'canceled', 'incomplete', 'in_progress'}.contains(status)) {
      final message = error is Map ? error['message'] : error;
      final code = _errorCode(error);
      throw GeminiException(message?.toString() ?? tr('Gemini did not finish transcribing this segment.'), code);
    }
    return result;
  }

  void close() => _http.close();
}

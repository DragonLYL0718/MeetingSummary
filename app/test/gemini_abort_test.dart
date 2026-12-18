import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:meeting_summary/ai/gemini_client.dart';

void main() {
  final aborted = throwsA(isA<http.RequestAbortedException>());

  GeminiClient setup(http.Client httpClient) {
    final client = GeminiClient('test', client: httpClient);
    addTearDown(client.close);
    return client;
  }

  test('an already cancelled upload sends nothing', () async {
    var requests = 0;
    final client = setup(MockClient((request) async {
      requests++;
      return http.Response('', 400);
    }));
    await expectLater(
      client.uploadFile(Uint8List(32), mimeType: 'audio/wav', abortTrigger: Future<void>.value()),
      aborted,
    );
    expect(requests, 0);
  });

  testWidgets('a late upload URL cannot start sending audio after cancellation', (tester) async {
    final abort = Completer<void>();
    final start = Completer<http.Response>();
    final paths = <String>[];
    final client = setup(MockClient((request) async {
      paths.add(request.url.path);
      return start.future;
    }));
    final result = expectLater(
      client.uploadFile(Uint8List(32), mimeType: 'audio/wav', abortTrigger: abort.future),
      aborted,
    );
    await tester.pump();
    abort.complete();
    await result;
    start.complete(http.Response('', 200, headers: {'x-goog-upload-url': 'https://example.org/upload'}));
    await tester.pump();
    expect(paths, ['/upload/v1beta/files']);
  });

  testWidgets('an upload that finishes after cancellation is cleaned up', (tester) async {
    final abort = Completer<void>();
    final upload = Completer<http.Response>();
    final requests = <String>[];
    final client = setup(MockClient((request) async {
      requests.add('${request.method} ${request.url.path}');
      return switch (request.url.path) {
        '/upload/v1beta/files' => http.Response('', 200, headers: {'x-goog-upload-url': 'https://example.org/upload'}),
        '/upload' => upload.future,
        _ => http.Response('', 200),
      };
    }));
    final result = expectLater(
      client.uploadFile(Uint8List(32), mimeType: 'audio/wav', abortTrigger: abort.future),
      aborted,
    );
    await tester.pump();
    abort.complete();
    await result;
    upload.complete(http.Response('{"file":{"name":"files/a","state":"PROCESSING"}}', 200));
    await tester.pump();
    expect(requests, ['POST /upload/v1beta/files', 'POST /upload', 'DELETE /v1beta/files/a']);
  });

  for (final polling in [false, true]) {
    testWidgets('cancel during ${polling ? 'poll' : 'poll delay'} without waiting for cleanup', (tester) async {
      final abort = Completer<void>();
      final requests = <String>[];
      final cleanup = Completer<http.Response>();
      final client = setup(MockClient((request) async {
        requests.add('${request.method} ${request.url.path}');
        return switch (request.url.path) {
          '/upload/v1beta/files' => http.Response('', 200, headers: {'x-goog-upload-url': 'https://example.org/upload'}),
          '/upload' => http.Response('{"file":{"name":"files/a","state":"PROCESSING"}}', 200),
          '/v1beta/files/a' when request.method == 'DELETE' => cleanup.future,
          '/v1beta/files/a' => Completer<http.Response>().future,
          _ => throw StateError('Unexpected request ${request.url}'),
        };
      }));
      final result = expectLater(
        client.uploadFile(Uint8List(32), mimeType: 'audio/wav', abortTrigger: abort.future),
        aborted,
      );
      await tester.pump();
      if (polling) await tester.pump(const Duration(seconds: 2));
      abort.complete();
      await result;
      await tester.pump();
      expect(requests, [
        'POST /upload/v1beta/files',
        'POST /upload',
        if (polling) 'GET /v1beta/files/a',
        'DELETE /v1beta/files/a',
      ]);
      cleanup.complete(http.Response('', 200));
      await tester.pump();
    });
  }

  for (final timeout in [false, true]) {
    testWidgets('${timeout ? 'timing out' : 'cancelling'} aborts only the active transcription', (tester) async {
      final abort = Completer<void>();
      var transportAborted = false;
      final client = setup(MockClient.streaming((request, body) async {
        if (request.url.path == '/v1beta/models') {
          return http.StreamedResponse(Stream.value('{"models":[]}'.codeUnits), 200);
        }
        unawaited((request as http.AbortableRequest).abortTrigger!.then((_) => transportAborted = true));
        return Completer<http.StreamedResponse>().future;
      }));
      final result = expectLater(
        client.transcribe(model: 'test', fileUri: 'test', mimeType: 'audio/wav', abortTrigger: abort.future),
        timeout ? throwsA(isA<TimeoutException>()) : aborted,
      );
      await tester.pump();
      if (timeout) {
        await tester.pump(const Duration(minutes: 20));
      } else {
        abort.complete();
      }
      await result;
      await tester.pump();
      expect(transportAborted, isTrue);
      expect(await client.listModels(), isEmpty);
    });
  }
}

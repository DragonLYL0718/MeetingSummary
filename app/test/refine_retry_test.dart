import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:meeting_summary/ai/gemini_client.dart';
import 'package:meeting_summary/ai/gemini_retry.dart';
import 'package:meeting_summary/ai/refiner.dart';
import 'package:meeting_summary/audio/wav.dart';

void main() {
  Refiner setup(Future<http.Response> Function(http.Request) handle, {Future<void> Function(Duration)? waitToRetry, String fallback = ''}) {
    final client = GeminiClient('test', client: MockClient(handle));
    addTearDown(client.close);
    return Refiner(client, model: 'test', fallbackModel: fallback, waitToRetry: waitToRetry);
  }

  test('inline refinement uses the fallback for the limited chunk and all later chunks', () async {
    final calls = <String>[];
    final progress = <RefineProgress>[];
    final refiner = setup((request) async {
      calls.add(jsonDecode(request.body)['model'] as String);
      if (calls.length == 1) {
        return http.Response('{"status":"failed","error":{"code":"rate_limit_exceeded"}}', 200);
      }
      return http.Response('{"output_text":"Test"}', 200);
    }, fallback: 'backup', waitToRetry: (_) async => fail('A model switch should not wait'));
    final pcm = Uint8List((Refiner.chunkSize(true).inMilliseconds + 1) * bytesPerMs);
    final result = await refiner.refine(pcm, inline: true, onProgress: progress.add);
    expect(result, hasLength(2));
    expect(calls, ['test', 'backup', 'backup']);
    expect(progress.first.activeFallback, isNull);
    expect(progress.skip(1).map((p) => p.activeFallback), everyElement('backup'));
    expect(progress.last.totalRetries, 1);
  });

  test('a Files API rate limit does not retry the same upload under another model', () async {
    var calls = 0;
    final refiner = setup((request) async {
      expect(request.url.path, '/upload/v1beta/files');
      calls++;
      return http.Response('limited', 429);
    }, fallback: 'backup', waitToRetry: (_) async => fail('Unexpected retry'));
    await expectLater(refiner.refine(Uint8List(32)), throwsA(isA<GeminiRateLimit>()));
    expect(calls, 1);
  });

  test('inline retries only the current chunk and reports its range and retry counts', () async {
    var calls = 0;
    final progress = <RefineProgress>[];
    final refiner = setup((request) async {
      expect(request.url.path, '/v1beta/interactions');
      if (++calls == 1) return http.Response('busy', 503);
      if (calls == 2) return http.Response('{"output_text":"First"}', 200);
      // Only the short tail should be sent again.
      expect(request.contentLength, lessThan(1024));
      return switch (calls) {
        3 => throw http.ClientException('offline'),
        4 => throw TimeoutException('timeout'),
        _ => http.Response('{"output_text":"Last"}', 200),
      };
    }, waitToRetry: (_) async {});
    final offset = const Duration(minutes: 5).inMilliseconds;
    final segments = await refiner.refine(
      Uint8List((offset + 1) * bytesPerMs),
      inline: true,
      onProgress: progress.add,
    );
    expect(calls, 5);
    expect(segments.map((s) => s.text), ['First', 'Last']);
    expect(segments.last.startMs, offset);
    final attempts = progress.where((p) => p.stage == RefineStage.transcribing && p.retryAt == null);
    expect(attempts.map((p) => (p.completed, p.startMs, p.endMs, p.retries, p.totalRetries)), [
      (0, 0, offset, 0, 0),
      (0, 0, offset, 1, 1),
      (1, offset, offset + 1, 0, 1),
      (1, offset, offset + 1, 1, 2),
      (1, offset, offset + 1, 2, 3),
    ]);
    expect(progress.map((p) => p.total), everyElement(2));
    expect(progress.last.stage, RefineStage.saving);
    expect(progress.last.completed, 2);
    expect(progress.last.totalRetries, 3);
  });

  test('persistent overload backs off until recovery and reuses the active upload', () async {
    var uploads = 0;
    var transcriptions = 0;
    final deleted = <String>[];
    final cleanupStarted = Completer<void>();
    final finishCleanup = Completer<http.Response>();
    final delays = <int>[];
    final progress = <RefineProgress>[];
    final refiner = setup((request) async {
      if (request.method == 'DELETE') {
        deleted.add(request.url.path);
        if (request.url.path == '/v1beta/files/2') {
          cleanupStarted.complete();
          return finishCleanup.future;
        }
        return http.Response('', 200);
      }
      switch (request.url.path) {
        case '/upload/v1beta/files':
          return http.Response('', 200, headers: {'x-goog-upload-url': 'https://example.org/upload'});
        case '/upload':
          final state = ++uploads == 1 ? 'FAILED' : 'ACTIVE';
          return http.Response('{"file":{"name":"files/$uploads","uri":"test","state":"$state"}}', 200);
        case '/v1beta/interactions':
          return switch (++transcriptions) {
            2 => http.Response('busy', 503, headers: {'retry-after': '12'}),
            7 => http.Response('busy', 503, headers: {'retry-after': '180'}),
            >= 8 => http.Response('{"output_text":"Recovered"}', 200),
            _ => http.Response('unavailable', 503),
          };
        default:
          throw StateError('Unexpected request ${request.url}');
      }
    }, waitToRetry: (delay) async => delays.add(delay.inSeconds));
    final result = await refiner.refine(Uint8List(32), onProgress: progress.add);
    expect(result.single.text, 'Recovered');
    expect(uploads, 2);
    expect(transcriptions, 8);
    expect(delays, [2, 5, 12, 20, 40, 60, 60, 180]);
    final waits = progress.where((p) => p.retryAt != null).toList();
    expect(waits.first.stage, RefineStage.uploading);
    expect(waits.skip(1).map((p) => p.stage), everyElement(RefineStage.transcribing));
    expect(waits[1].reason, contains('503'));
    expect(waits[2].reason, contains('503'));
    expect(waits.map((p) => p.retries), [0, 1, 2, 3, 4, 5, 6, 7]);
    expect(progress.last.totalRetries, 8);
    // Cleanup runs independently, so the user can save before DELETE returns.
    await cleanupStarted.future;
    expect(deleted, ['/v1beta/files/1', '/v1beta/files/2']);
    finishCleanup.complete(http.Response('', 200));
  });

  for (final waiting in [false, true]) {
    testWidgets('stop during ${waiting ? 'backoff' : 'transcription'} cancels retries and cleans up', (tester) async {
      final control = RefineControl();
      final progress = <RefineProgress>[];
      final response = Completer<http.Response>();
      final cleanup = Completer<http.Response>();
      final requests = <String>[];
      final refiner = setup((request) async {
        requests.add('${request.method} ${request.url.path}');
        return switch (request.url.path) {
          '/upload/v1beta/files' => http.Response('', 200, headers: {'x-goog-upload-url': 'https://example.org/upload'}),
          '/upload' => http.Response('{"file":{"name":"files/a","uri":"test","state":"ACTIVE"}}', 200),
          '/v1beta/interactions' => waiting ? http.Response('busy', 503) : response.future,
          '/v1beta/files/a' => cleanup.future,
          _ => throw StateError('Unexpected request ${request.url}'),
        };
      });
      final stopped = expectLater(
        refiner.refine(Uint8List(32), control: control, onProgress: progress.add),
        throwsA(isA<RefineStopped>()),
      );
      await tester.pump();
      expect(progress.last.stage, RefineStage.transcribing);
      expect(progress.last.retryAt != null, waiting);
      control.stop();
      await tester.pump();
      await stopped;
      response.complete(http.Response('{"output_text":"Too late"}', 200));
      cleanup.complete(http.Response('', 200));
      await tester.pump(const Duration(minutes: 1));
      expect(progress.last.stage, RefineStage.transcribing);
      expect(progress.last.totalRetries, 0);
      expect(requests, ['POST /upload/v1beta/files', 'POST /upload', 'POST /v1beta/interactions', 'DELETE /v1beta/files/a']);
    });
  }

  test('a silent chunk gets two retries and an invalid request fails immediately', () async {
    var calls = 0;
    final refiner = setup((request) async {
      if (++calls <= 3) return http.Response('{}', 200);
      return http.Response('invalid request', 400);
    }, waitToRetry: (_) async {});
    expect(await refiner.refine(Uint8List(32), inline: true), isEmpty);
    expect(calls, 3);
    await expectLater(
      refiner.refine(Uint8List(32), inline: true),
      throwsA(isA<GeminiException>().having((e) => e.status, 'status', 400)),
    );
    expect(calls, 4);
  });
}

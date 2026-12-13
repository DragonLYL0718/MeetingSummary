import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:meeting_summary/ai/gemini_client.dart';
import 'package:meeting_summary/ai/refiner.dart';
import 'package:meeting_summary/audio/wav.dart';

void main() {
  Refiner setup(Future<http.Response> Function(http.Request) handle) {
    final client = GeminiClient('test', client: MockClient(handle));
    addTearDown(client.close);
    return Refiner(client, model: 'test', waitToRetry: (_) async {});
  }

  test('inline retries only the current chunk and preserves its offset', () async {
    var calls = 0;
    final refiner = setup((request) async {
      expect(request.url.path, '/v1beta/interactions');
      if (++calls == 1) return http.Response('{"output_text":"First"}', 200);
      // Only the short tail should be sent again.
      expect(request.contentLength, lessThan(1024));
      return switch (calls) {
        2 => throw http.ClientException('offline'),
        3 => throw TimeoutException('timeout'),
        _ => http.Response('{"output_text":"Last"}', 200),
      };
    });
    final offset = const Duration(minutes: 5).inMilliseconds;
    final segments = await refiner.refine(Uint8List((offset + 1) * bytesPerMs), inline: true);
    expect(calls, 4);
    expect(segments.map((s) => s.text), ['First', 'Last']);
    expect(segments.last.startMs, offset);
  });

  test('upload and transcription share a retry limit and clean up both files', () async {
    var uploads = 0;
    var transcriptions = 0;
    final deleted = <String>[];
    final refiner = setup((request) async {
      if (request.method == 'DELETE') {
        deleted.add(request.url.path);
        return http.Response('', 200);
      }
      switch (request.url.path) {
        case '/upload/v1beta/files':
          return http.Response('', 200, headers: {'x-goog-upload-url': 'https://example.org/upload'});
        case '/upload':
          final state = ++uploads == 1 ? 'FAILED' : 'ACTIVE';
          return http.Response('{"file":{"name":"files/$uploads","uri":"test","state":"$state"}}', 200);
        case '/v1beta/interactions':
          transcriptions++;
          return http.Response('unavailable', 503);
        default:
          throw StateError('Unexpected request ${request.url}');
      }
    });
    await expectLater(refiner.refine(Uint8List(32)), throwsA(isA<GeminiException>()));
    expect(uploads, 2);
    expect(transcriptions, 2);
    expect(deleted, ['/v1beta/files/1', '/v1beta/files/2']);
  });
}

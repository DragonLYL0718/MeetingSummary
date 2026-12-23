import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:meeting_summary/ai/gemini_client.dart';
import 'package:meeting_summary/ai/gemini_retry.dart';
import 'package:meeting_summary/ai/languages.dart';
import 'package:meeting_summary/ai/translator.dart';
import 'package:meeting_summary/core/lang.dart';

http.Response _answer(String text) => http.Response(jsonEncode({
  'candidates': [
    {'content': {'parts': [{'text': text}]}},
  ],
}), 200, headers: {'content-type': 'application/json; charset=utf-8'});

void main() {
  const french = Lang('fr', 'Français');
  late List<String> models;
  late List<String> prompts;
  setUp(() {
    models = [];
    prompts = [];
  });

  GeminiClient client(FutureOr<http.Response> Function(int call) respond) {
    final gemini = GeminiClient('test', client: MockClient((request) async {
      models.add(request.url.pathSegments.last.split(':').first);
      prompts.add(jsonDecode(request.body)['contents'][0]['parts'][0]['text'] as String);
      return respond(models.length);
    }));
    addTearDown(gemini.close);
    return gemini;
  }

  test('live captions retry the same line once and keep the fallback without duplicating context', () async {
    final translated = <String>[];
    final switches = <String>[];
    final translator = LiveTranslator.gemini(
      client((call) => call == 1 ? http.Response('limited', 429) : _answer('line $call')),
      model: 'primary', fallbackModel: 'backup', onModelChanged: switches.add,
    );
    translator.translate('First', french.encode(), translated.add);
    translator.translate('Second', french.encode(), translated.add);
    await translator.finish();
    expect(models, ['primary', 'backup', 'backup']);
    expect(switches, ['backup']);
    expect(prompts[0], prompts[1]);
    expect(prompts[2], 'Earlier lines (context only):\nFirst\n\nLine to translate:\nSecond');
    expect(translated, ['line 2', 'line 3']);
  });

  for (final fallback in ['', 'backup']) {
    test('exhausted live translation drops queued and future captions (fallback "$fallback")', () async {
      final statuses = <String?>[];
      final translated = <String>[];
      final translator = LiveTranslator.gemini(
        client((_) => http.Response('limited', 429)),
        model: 'primary', fallbackModel: fallback, onStatus: statuses.add,
      );
      translator.translate('First', french.encode(), translated.add);
      translator.translate('Queued', french.encode(), translated.add);
      await Future<void>.delayed(Duration.zero);
      translator.translate('Later', french.encode(), translated.add);
      await translator.finish();
      expect(models, ['primary', if (fallback.isNotEmpty) fallback]);
      expect(translated, isEmpty);
      expect(statuses.single, contains('429'));
      expect(statuses.single, contains('primary'));
      if (fallback.isNotEmpty) expect(statuses.single, contains(fallback));
    });
  }

  testWidgets('a late rate limit after recording closes cannot send a fallback request', (tester) async {
    final response = Completer<http.Response>();
    final statuses = <String?>[];
    final translator = LiveTranslator.gemini(
      client((_) => response.future), model: 'primary', fallbackModel: 'backup', onStatus: statuses.add,
    );
    translator.translate('Final', french.encode(), (_) => fail('Unexpected translation'));
    final finished = translator.finish();
    await tester.pump();
    await tester.pump(const Duration(seconds: 3));
    await finished;
    response.complete(http.Response('limited', 429));
    await tester.pump();
    expect(models, ['primary']);
    expect(statuses, isEmpty);
  });

  test('UI translation keeps the fallback for later batches and counts each batch once', () async {
    final sources = [for (var i = 0; i < 61; i++) 'Label $i'];
    final done = <int>[];
    final translated = await translateStrings(
      client((call) => call == 1 ? http.Response('limited', 429) : _answer(prompts.last)),
      sources, model: 'primary', fallbackModel: 'backup', target: french, onProgress: done.add,
    );
    expect(models, ['primary', 'backup', 'backup']);
    expect(prompts.first, prompts[1]);
    expect(done, [60, 61]);
    expect(translated.keys, sources);
  });

  test('UI translation stops on a later fallback rate limit', () async {
    await expectLater(translateStrings(
      client((call) => call == 2 ? _answer(prompts.last) : http.Response('limited', 429)),
      List.filled(130, 'Title'), model: 'primary', fallbackModel: 'backup', target: french,
    ), throwsA(isA<GeminiRateLimit>()));
    expect(models, ['primary', 'backup', 'backup']);
  });

  test('language recognition uses the fallback with the same input', () async {
    final found = await resolveLanguages(
      client((call) => call == 1 ? http.Response('limited', 429) : _answer('[{"code":"fr","name":"French"}]')),
      'French', model: 'primary', fallbackModel: 'backup',
    );
    expect(models, ['primary', 'backup']);
    expect(prompts, ['French', 'French']);
    expect(found.single.code, 'fr');
  });

  test('language recognition does not switch on a non-quota failure', () async {
    await expectLater(resolveLanguages(
      client((_) => http.Response('unavailable', 503)),
      'French', model: 'primary', fallbackModel: 'backup',
    ), throwsA(isA<GeminiException>().having((e) => e.status, 'status', 503)));
    expect(models, ['primary']);
  });

  test('stale UI batches and dismissed language requests skip the fallback', () async {
    var current = true;
    final gemini = client((_) {
      current = false;
      return http.Response('limited', 429);
    });
    final translated = await translateStrings(gemini, ['Title'],
        model: 'primary', fallbackModel: 'backup', target: french, isCurrent: () => current);
    expect(translated, isEmpty);
    current = true;
    final found = await resolveLanguages(gemini, 'French',
        model: 'primary', fallbackModel: 'backup', isCurrent: () => current);
    expect(found, isEmpty);
    expect(models, ['primary', 'primary']);
  });
}

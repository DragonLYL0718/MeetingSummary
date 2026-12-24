import 'dart:async';
import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:meeting_summary/ai/gemini_client.dart';
import 'package:meeting_summary/ai/gemini_retry.dart';
import 'package:meeting_summary/data/database.dart';
import 'package:meeting_summary/data/repo.dart';
import 'package:meeting_summary/settings/settings.dart';
import 'package:meeting_summary/state/services.dart';

void main() {
  late AppDatabase db;
  late Repo repo;
  late Jobs jobs;
  late GeminiControl control;
  late List<String> bodies;
  late List<String> models;
  late List<int> delays;

  final success = http.Response(jsonEncode({
    'candidates': [
      {'content': {'parts': [{'text': '{"title":"Review","actions":[{"text":"Send draft"}]}'}]}},
    ],
  }), 200);

  Future<void> setup(Future<http.Response> Function(int attempt) respond, {Future<void> Function()? wait, String fallback = ''}) async {
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    control = GeminiControl();
    bodies = [];
    models = [];
    delays = [];
    final client = GeminiClient('test', client: MockClient((request) async {
      expect(request.url.path, matches(r'^/v1beta/models/(test|backup):generateContent$'));
      models.add(request.url.pathSegments.last.split(':').first);
      bodies.add(request.body);
      return respond(bodies.length);
    }));
    addTearDown(client.close);
    final container = ProviderContainer(overrides: [
      dbProvider.overrideWithValue(db),
      initialSettingsProvider.overrideWithValue(AppSettings(geminiKey: 'test', summaryModel: 'test', summaryFallbackModel: fallback)),
      geminiProvider.overrideWithValue(client),
      jobsProvider.overrideWith((ref) => Jobs(ref, waitToRetry: (delay) async {
        delays.add(delay.inSeconds);
        await wait?.call();
      })),
    ]);
    addTearDown(container.dispose);
    jobs = container.read(jobsProvider);
    repo = container.read(repoProvider);
    await repo.insertRecording(RecordingsCompanion.insert(
      id: 'r', title: 'Test meeting', startedAt: 1, createdAt: 1, updatedAt: 1,
    ));
  }

  Future<String> generate({String? projectId}) => jobs.createSummary(
    projectId: projectId, recordingIds: ['r'], templateId: 'meeting', extra: 'Include owners', control: control,
  );

  Future<void> expectNoPublication() async {
    expect(bodies, hasLength(1));
    expect(jobs.busy, isFalse);
    expect(await db.select(db.summaries).get(), isEmpty);
    expect(await db.select(db.actionItems).get(), isEmpty);
  }

  test('summary retries past the backoff cap and saves the summary and to-do once', () async {
    await setup((attempt) async => switch (attempt) {
      <= 7 => http.Response('busy', 503),
      8 => http.Response('busy', 503, headers: {'retry-after': '180'}),
      9 => throw TimeoutException('timeout'),
      10 => throw http.ClientException('offline'),
      _ => success,
    });
    final id = await generate();
    expect(delays, [2, 5, 10, 20, 40, 60, 60, 180, 60, 60]);
    expect(bodies, hasLength(11));
    expect(bodies, everyElement(bodies.first));
    expect(bodies.first, contains('Include owners'));
    final summary = await db.select(db.summaries).getSingle();
    final action = await db.select(db.actionItems).getSingle();
    expect(summary.id, id);
    expect(summary.title, 'Review');
    expect(action.summaryId, id);
    expect(action.body, 'Send draft');
    expect(jobs.busy, isFalse);
  });

  test('a rate limit switches immediately, keeps the same input and saves only the successful model', () async {
    await setup((attempt) async => switch (attempt) {
      1 => http.Response('rate limited', 429, headers: {'retry-after': '180'}),
      2 => http.Response('busy', 503),
      _ => success,
    }, fallback: 'backup');
    await generate();
    expect(models, ['test', 'backup', 'backup']);
    expect(delays, hasLength(1));
    expect(bodies, everyElement(bodies.first));
    expect((await db.select(db.summaries).getSingle()).model, 'backup');
    expect(await db.select(db.actionItems).get(), hasLength(1));
    expect(jobs.busy, isFalse);
  });

  for (final fallback in ['', 'test', 'backup']) {
    test('429 stops after exhausting distinct models (fallback "$fallback")', () async {
      await setup((attempt) async => attempt <= 2 ? http.Response('quota', 429) : success, fallback: fallback);
      await expectLater(generate(), throwsA(isA<GeminiRateLimit>().having((e) => e.message, 'message', contains('429'))));
      expect(models, ['test', if (fallback == 'backup') 'backup']);
      expect(delays, isEmpty);
      expect(jobs.busy, isFalse);
      expect(await db.select(db.summaries).get(), isEmpty);
      expect(await db.select(db.actionItems).get(), isEmpty);
    });
  }

  test('deleting a recording before a 429 arrives prevents sending it to the fallback', () async {
    await setup((attempt) async {
      await repo.deleteRecording('r');
      return http.Response('quota', 429);
    }, fallback: 'backup');
    await expectLater(generate(), throwsStateError);
    expect(delays, isEmpty);
    await expectNoPublication();
  });

  test('deleting a recording during backoff prevents resending its prompt', () async {
    await setup(
      (attempt) async => attempt == 1 ? http.Response('busy', 503) : success,
      wait: () => repo.deleteRecording('r'),
    );
    await expectLater(generate(), throwsA(isA<StateError>()));
    expect(delays, [2]);
    await expectNoPublication();
  });

  test('deleting the project during generation prevents a late summary from being saved', () async {
    late String projectId;
    await setup((_) async {
      await repo.deleteProject(projectId);
      return success;
    });
    projectId = await repo.createProject('Test project');
    await repo.moveRecordings(['r'], projectId);
    await expectLater(generate(projectId: projectId), throwsA(isA<StateError>()));
    expect((await repo.recording('r'))!.projectId, isNull);
    await expectNoPublication();
  });

  test('a failed to-do insert rolls back the summary without retrying Gemini', () async {
    await setup((_) async => success);
    await db.customStatement('''
      CREATE TRIGGER fail_todo BEFORE INSERT ON action_items
      BEGIN SELECT RAISE(ABORT, 'simulated write failure'); END
    ''');
    await expectLater(generate(), throwsA(predicate((e) => e.toString().contains('simulated write failure'))));
    expect(delays, isEmpty);
    await expectNoPublication();
  });

  for (final code in [400, 403]) {
    test('summary fails immediately on HTTP $code', () async {
      await setup((attempt) async => attempt == 1 ? http.Response('invalid', code) : success, fallback: 'backup');
      await expectLater(generate(), throwsA(isA<GeminiException>().having((e) => e.status, 'status', code)));
      expect(bodies, hasLength(1));
      expect(delays, isEmpty);
      expect(jobs.busy, isFalse);
    });
  }

  for (final waiting in [false, true]) {
    test('stop during ${waiting ? 'backoff' : 'generation'} prevents retries and late writes', () async {
      final started = Completer<void>();
      final release = Completer<void>();
      await setup((_) async {
        if (waiting) return http.Response('busy', 503);
        started.complete();
        await release.future;
        return success;
      }, wait: () {
        started.complete();
        return release.future;
      });
      final stopped = expectLater(generate(), throwsA(isA<GeminiStopped>()));
      await started.future;
      expect(jobs.busy, isTrue);
      control.stop();
      await stopped;
      expect(jobs.busy, isFalse);
      release.complete();
      await Future<void>.delayed(Duration.zero);
      expect(bodies, hasLength(1));
      expect(delays, waiting ? [2] : <int>[]);
      expect(await db.select(db.summaries).get(), isEmpty);
      expect(await db.select(db.actionItems).get(), isEmpty);
    });
  }
}

import 'dart:async';
import 'dart:io';
import 'dart:math' show sin;
import 'dart:typed_data' show Int16List;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_summary/ai/gemini_client.dart';
import 'package:meeting_summary/ai/gemini_retry.dart';
import 'package:meeting_summary/ai/refiner.dart';
import 'package:meeting_summary/audio/audio_store.dart';
import 'package:meeting_summary/audio/audio_store_web.dart';
import 'package:meeting_summary/audio/wav.dart';
import 'package:meeting_summary/core/models.dart';
import 'package:meeting_summary/data/database.dart';
import 'package:meeting_summary/data/refine_checkpoint.dart';
import 'package:meeting_summary/data/repo.dart';
import 'package:meeting_summary/data/voice_store.dart';
import 'package:meeting_summary/l10n/l10n.dart';
import 'package:meeting_summary/l10n/zh.dart';
import 'package:meeting_summary/settings/settings.dart';
import 'package:meeting_summary/state/services.dart';
import 'package:meeting_summary/state/voices.dart';
import 'package:meeting_summary/ui/pages/live.dart';
import 'package:meeting_summary/ui/refine_panel.dart';
import 'package:meeting_summary/ui/theme.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Repo repo;
  late Jobs jobs;
  late AudioStore audio;
  late Future<http.Response> Function() transcribe;
  late List<Duration> retries;
  late List<String> requests;

  ProviderContainer setup(
    AudioPolicy policy, {
    bool hasKey = true,
    String fallback = '',
    Future<void> Function(Duration)? wait,
    Future<List<double>> Function(Uint8List)? encode,
  }) {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    audio = createAudioStore(db);
    retries = [];
    requests = [];
    transcribe = () async => http.Response('{"output_text":"Success"}', 200);
    final client = GeminiClient(
      'test',
      client: MockClient((request) async {
        requests.add(request.url.path);
        return switch (request.url.path) {
          '/upload/v1beta/files' => http.Response(
            '',
            200,
            headers: {'x-goog-upload-url': 'https://example.org/upload'},
          ),
          '/upload' => http.Response('{"file":{"uri":"test","name":"files/test","state":"ACTIVE"}}', 200),
          '/v1beta/interactions' => await transcribe(),
          '/v1beta/files/test' => http.Response('', 200),
          _ => throw StateError('Unexpected request ${request.url}'),
        };
      }),
    );
    addTearDown(client.close);
    final container = ProviderContainer(
      overrides: [
        dbProvider.overrideWithValue(db),
        audioStoreProvider.overrideWithValue(audio),
        initialSettingsProvider.overrideWithValue(AppSettings(audioPolicy: policy, geminiKey: hasKey ? 'test' : '', refineFallbackModel: fallback)),
        geminiProvider.overrideWithValue(hasKey ? client : null),
        if (encode != null) voiceServiceProvider.overrideWith((ref) => VoiceService(ref.watch(repoProvider), encode)),
        jobsProvider.overrideWith((ref) => Jobs(ref, waitToRetry: (delay) async {
          retries.add(delay);
          await wait?.call(delay);
        })),
      ],
    );
    addTearDown(container.dispose);
    repo = container.read(repoProvider);
    jobs = container.read(jobsProvider);
    return container;
  }

  Future<void> record({String? text, String kind = 'live', int durationMs = 1000, Uint8List? pcm}) async {
    if (pcm != null) durationMs = pcm.length ~/ bytesPerMs;
    final sink = await audio.create('a');
    await sink.add(pcm ?? Uint8List(durationMs * bytesPerMs));
    await sink.close();
    await repo.insertRecording(
      RecordingsCompanion.insert(
        id: 'a',
        title: 'Test',
        startedAt: 1,
        endedAt: Value(1 + durationMs),
        durationMs: Value(durationMs),
        audioPath: Value(sink.ref),
        createdAt: 1,
        updatedAt: 1,
      ),
    );
    if (text != null) {
      await repo.saveTranscript(id: kind, recordingId: 'a', kind: kind, model: 'test', segments: '[]', plainText: text);
    }
  }

  Future<SaveResult?> save({String? projectId, Future<bool?> Function()? decide}) => jobs.saveRecording(
    'a',
    projectId: projectId,
    title: 'Saved',
    keepAudioIfEmpty: decide ?? () async => fail('Unexpected choice'),
  );

  test('text only without a key keeps the only copy while waiting for a decision', () async {
    setup(AudioPolicy.none, hasKey: false);
    await record(text: '  \n ');
    final choice = Completer<bool?>();
    final started = Completer<void>();
    final saving = save(
      decide: () {
        started.complete();
        return choice.future;
      },
    );
    await started.future;
    expect(jobs.busy, isTrue);
    expect(await audio.exists('db:a'), isTrue);
    choice.complete(true);
    expect(await saving, SaveResult.saved);
    expect(jobs.busy, isFalse);
    expect(await audio.exists('db:a'), isTrue);
  });

  test('text only keeps missing transcripts on cancellation and honors explicit discard', () async {
    setup(AudioPolicy.none);
    await record();
    expect(await save(decide: () async => null), isNull);
    expect(await audio.exists('db:a'), isTrue);
    expect(await save(decide: () async => false), SaveResult.discarded);
    expect(await audio.exists('db:a'), isFalse);
    expect((await repo.recording('a'))!.deleted, isTrue);
  });

  testWidgets('the save dialog offers a retry instead of silently dropping the audio', (tester) async {
    final container = setup(AudioPolicy.none, hasKey: false);
    await tester.runAsync(() => record());
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildTheme(Brightness.light),
          home: Scaffold(
            body: Consumer(
              builder: (context, ref, _) => TextButton(
                onPressed: () => showSaveSheet(context, ref, recordingId: 'a'),
                child: const Text('Stop'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Stop'));
    await tester.pumpAndSettle();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    // The save button remains busy behind the confirmation dialog.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('No live transcript'), findsOneWidget);
    await tester.tap(find.text('Keep audio for retry'));
    await tester.pumpAndSettle();
    expect(find.text('Save recording'), findsNothing);
    expect(await audio.exists('db:a'), isTrue);
    expect(jobs.busy, isFalse);
  });

  test('project text-only preference deletes audio when usable live text exists', () async {
    setup(AudioPolicy.keep);
    final projectId = await repo.createProject('Private');
    await repo.updateProject(projectId, const ProjectsCompanion(audioPolicy: Value('none')));
    await record(text: 'Words');
    expect(await save(projectId: projectId), SaveResult.saved);
    expect(await audio.exists('db:a'), isFalse);
    expect((await repo.bestTranscript('a'))!.plainText, 'Words');
  });

  for (final keep in [true, false]) {
    test('partial captions require a decision after changing projects (keep $keep)', () async {
      setup(AudioPolicy.keep, hasKey: false);
      final project = await repo.createProject('Synthetic meeting');
      await repo.updateProject(project, const ProjectsCompanion(audioPolicy: Value('none')));
      await record(text: 'Later part');
      Future<SaveResult?> decide(bool? choice) => jobs.saveRecording(
        'a',
        projectId: project,
        title: 'Saved',
        incomplete: true,
        keepAudioIfEmpty: () async => choice,
      );
      expect(await decide(null), isNull);
      expect(await audio.exists('db:a'), isTrue);
      expect(await decide(keep), SaveResult.saved);
      expect(await audio.exists('db:a'), keep);
      expect((await repo.bestTranscript('a'))!.plainText, 'Later part');
      expect((await repo.recording('a'))!.deleted, isFalse);
      expect(requests, isEmpty);
    });
  }

  test('recording defaults prevent a later change from deleting or uploading audio on save', () async {
    setup(AudioPolicy.none);
    await record(text: 'Words');
    final result = await jobs.saveRecording(
      'a',
      projectId: null,
      title: 'Saved',
      defaults: (audioPolicy: AudioPolicy.keep, autoRefine: false),
      keepAudioIfEmpty: () async => fail('Unexpected choice'),
    );
    expect(result, SaveResult.saved);
    expect(await audio.exists('db:a'), isTrue);
    expect(requests, isEmpty);
  });

  test('refinement keeps its initial default but honors a move to a project with an override', () async {
    final container = setup(AudioPolicy.keep);
    final settings = container.read(settingsProvider.notifier);
    await settings.openAccount(repo);
    await record();
    transcribe = () async {
      await repo.saveSettings({'audio_policy': 'afterRefine'});
      await settings.refreshFromAccount();
      return http.Response('{"output_text":"Success"}', 200);
    };
    await jobs.refine('a');
    expect(container.read(settingsProvider).audioPolicy, AudioPolicy.afterRefine);
    expect(await audio.exists('db:a'), isTrue);

    await repo.saveSettings({'audio_policy': 'keep'});
    await settings.refreshFromAccount();
    final projectId = await repo.createProject('Private');
    await repo.updateProject(projectId, const ProjectsCompanion(audioPolicy: Value('afterRefine')));
    transcribe = () async {
      await repo.moveRecordings(['a'], projectId);
      return http.Response('{"output_text":"Success"}', 200);
    };
    await jobs.refine('a');
    expect(await audio.exists('db:a'), isFalse);
  });

  Future<String> speakerMeeting(VoiceOptions options, Future<List<double>> Function(Uint8List) encode) async {
    final container = setup(AudioPolicy.afterRefine, encode: encode);
    await container.read(voiceServiceProvider).saveOptions(options);
    final project = await repo.createProject('Synthetic meeting');
    final pcm = Int16List(15 * sampleRate);
    for (var i = 0; i < pcm.length; i++) {
      if (i < 7 * sampleRate || i >= 8 * sampleRate) pcm[i] = (5000 * sin(i * 0.1)).round();
    }
    await record(pcm: pcm.buffer.asUint8List());
    await repo.moveRecordings(['a'], project);
    transcribe = () async => http.Response(
      '{"steps":[{"content":[{"type":"text","text":"Hello again","annotations":['
      '{"type":"word_info","text":"Hello","start_offset":0,"end_offset":7,"speaker":"spk:0"},'
      '{"type":"word_info","text":"again","start_offset":8,"end_offset":15,"speaker":"spk:0"}]}]}]}',
      200,
    );
    return project;
  }

  test('refinement learns a new speaker before expiring the source audio', () async {
    var calls = 0;
    final project = await speakerMeeting(
      const VoiceOptions(enabled: true, autoLearn: true, learn: false),
      (_) async => ++calls == 1 ? [1.0, 0.0] : [0.9, 0.43589],
    );
    await jobs.refine('a');
    final library = await repo.voices();
    final person = library.people.single;
    expect(person.provisional, isTrue);
    expect(person.projects, {project});
    expect(person.global, isFalse);
    expect(library.samples, hasLength(2));
    for (final sample in library.samples) {
      expect(sample.personId, person.id);
      expect(sample.learned, isTrue);
      expect(sample.recordingId, 'a');
    }
    expect(requests.where((path) => path == '/v1beta/interactions'), hasLength(1));
    expect((await repo.bestTranscript('a'))!.plainText, 'Hello\nagain');
    expect(await audio.exists('db:a'), isFalse);
  });

  test('learning from confirmations alone never enrolls a speaker during refinement', () async {
    var calls = 0;
    await speakerMeeting(const VoiceOptions(enabled: true, learn: true), (_) async {
      calls++;
      return [1.0, 0.0];
    });
    await jobs.refine('a');
    expect(calls, 0);
    expect((await repo.voices()).people, isEmpty);
    expect((await repo.voices()).samples, isEmpty);
    expect(await audio.exists('db:a'), isFalse);
  });

  test('a voice model error does not prevent publication or change audio retention', () async {
    var calls = 0;
    await speakerMeeting(const VoiceOptions(enabled: true, autoLearn: true), (_) async {
      calls++;
      throw StateError('Synthetic model failure');
    });
    await jobs.refine('a');
    expect(calls, greaterThan(0));
    expect((await repo.voices()).people, isEmpty);
    expect((await repo.voices()).samples, isEmpty);
    expect((await repo.recording('a'))!.refineStatus, 'done');
    expect((await repo.bestTranscript('a'))!.plainText, 'Hello\nagain');
    expect(await audio.exists('db:a'), isFalse);
  });

  test('empty refinement preserves an earlier transcript and audio even after a background save', () async {
    setup(AudioPolicy.afterRefine);
    await record(text: 'Original', kind: 'refined');
    final response = Completer<http.Response>();
    transcribe = () => response.future;
    expect(await save(), SaveResult.refining);
    expect(jobs.busy, isTrue);
    response.complete(http.Response('{"output_text":"   "}', 200));
    await repo.watchRecording('a').firstWhere((r) => r?.refineStatus == 'failed');
    expect(retries, [const Duration(seconds: 2), const Duration(seconds: 5)]);
    expect((await repo.bestTranscript('a'))!.plainText, 'Original');
    expect(await audio.exists('db:a'), isTrue);
    await expectLater(jobs.refine('a'), throwsA(isA<GeminiException>()));
    expect(jobs.busy, isFalse);
  });

  test('refinement stays running and reuses the upload after switching models', () async {
    setup(AudioPolicy.afterRefine, fallback: 'backup');
    await record(text: 'Original', kind: 'refined');
    var attempts = 0;
    transcribe = () async {
      final rec = (await repo.recording('a'))!;
      expect(rec.refineStatus, 'running');
      expect(rec.refineError, isEmpty);
      expect(await audio.exists(rec.audioPath), isTrue);
      expect((await repo.bestTranscript('a'))!.plainText, 'Original');
      return switch (++attempts) {
        1 => http.Response('busy', 429, headers: {'retry-after': '12'}),
        2 => http.Response('{"output_text":" "}', 200),
        _ => http.Response('{"output_text":"Recovered"}', 200),
      };
    };

    await jobs.refine('a');
    expect(retries, [const Duration(seconds: 5)]);
    expect(requests, [
      '/upload/v1beta/files',
      '/upload',
      '/v1beta/interactions',
      '/v1beta/interactions',
      '/v1beta/interactions',
      '/v1beta/files/test',
    ]);
    expect((await repo.recording('a'))!.refineStatus, 'done');
    expect((await repo.bestTranscript('a'))!.plainText, 'Recovered');
    expect((await repo.bestTranscript('a'))!.model, 'backup');
    expect(await audio.exists('db:a'), isFalse);
  });

  test('both models limited keeps the audio, transcript and completed chunks for manual resume', () async {
    setup(AudioPolicy.afterRefine, fallback: 'backup');
    final offset = Refiner.chunkSize(false).inMilliseconds;
    await record(text: 'Original', kind: 'refined', durationMs: offset + 1000);
    var calls = 0;
    transcribe = () async => switch (++calls) {
      1 => http.Response('{"output_text":"First"}', 200),
      <= 4 => http.Response('limited', 429),
      _ => http.Response('{"output_text":"Last"}', 200),
    };
    await expectLater(jobs.refine('a'), throwsA(isA<GeminiRateLimit>()));
    expect(calls, 3);
    expect(retries, isEmpty);
    expect(jobs.busy, isFalse);
    final rec = (await repo.recording('a'))!;
    expect(rec.refineStatus, 'failed');
    expect(rec.refineError, contains('429'));
    expect(await audio.exists(rec.audioPath), isTrue);
    expect((await repo.bestTranscript('a'))!.plainText, 'Original');
    final checkpoint = (await repo.refineCheckpoint('a'))!;
    expect(checkpoint.completed, 1);
    expect(checkpoint.modelsUsed, [Models.refine]);
    await jobs.refine('a');
    expect(calls, 5);
    final result = (await repo.bestTranscript('a'))!;
    expect(result.plainText, 'First\nLast');
    expect(result.model, '${Models.refine} + backup');
    expect(await repo.refineCheckpoint('a'), isNull);
    expect(await audio.exists(rec.audioPath), isFalse);
  });

  test('a rejected key fails immediately without deleting the local recording', () async {
    setup(AudioPolicy.afterRefine);
    await record();
    transcribe = () async => http.Response('forbidden', 403);
    await expectLater(jobs.refine('a'), throwsA(isA<GeminiException>()));
    expect(retries, isEmpty);
    expect(requests.last, '/v1beta/files/test');
    final rec = (await repo.recording('a'))!;
    expect(rec.refineStatus, 'failed');
    expect(rec.refineError, contains('403'));
    expect(await audio.exists(rec.audioPath), isTrue);
  });

  test('deleting the audio during refinement prevents another attempt', () async {
    setup(AudioPolicy.keep);
    await record();
    transcribe = () async {
      await repo.deleteAudio(await repo.recording('a'));
      return http.Response('unavailable', 503);
    };
    await expectLater(jobs.refine('a'), throwsStateError);
    expect(requests.where((path) => path == '/v1beta/interactions'), hasLength(1));
    expect(requests.last, '/v1beta/files/test');
    expect(jobs.busy, isFalse);
  });

  test('refinement inherits global languages unless the project overrides them', () async {
    setup(AudioPolicy.keep);
    final project = (await repo.project(await repo.createProject('Test')))!;
    const settings = AppSettings(languageCodes: 'en-US|English,fr-FR|Français');
    expect(refineLanguages(project, settings), ['en-US', 'fr-FR']);
    expect(refineLanguages(project, const AppSettings()), isEmpty);
    expect(refineLanguages(project.copyWith(languageCodes: 'de-DE|Deutsch'), settings), ['de-DE']);
  });

  test('stopping a busy second chunk keeps the first across job restarts and protects the old transcript', () async {
    final blocked = Completer<void>();
    final waiting = Completer<void>();
    final container = setup(AudioPolicy.afterRefine, wait: (delay) async {
      if (retries.length == 4) {
        waiting.complete();
        await blocked.future;
      }
    });
    final offset = Refiner.chunkSize(false).inMilliseconds;
    await record(text: 'Original', kind: 'refined', durationMs: offset + 1000);
    var calls = 0;
    transcribe = () async => ++calls == 1
        ? http.Response('{"output_text":"First"}', 200)
        : http.Response('busy', 503);
    expect(await save(), SaveResult.refining);
    await waiting.future;
    final progress = container.read(refinementsProvider)['a']!;
    expect((progress.completed, progress.total, progress.retries), (1, 2, 3));
    expect((progress.startMs, progress.endMs), (offset, offset + 1000));
    expect(progress.reason, contains('503'));
    expect(progress.retryAt, isNotNull);
    expect(jobs.busy, isTrue);
    final active = jobs.refine('a');
    expect(jobs.refine('a'), same(active));
    jobs.stopRefinement('a');
    await expectLater(active, throwsA(isA<RefineStopped>()));
    blocked.complete();
    expect(jobs.busy, isFalse);
    expect(container.read(refinementsProvider), isEmpty);
    expect((await repo.recording('a'))!.refineStatus, 'stopped');
    expect((await repo.recording('a'))!.refineError, isEmpty);
    expect((await repo.bestTranscript('a'))!.plainText, 'Original');
    expect(await audio.exists('db:a'), isTrue);
    expect((await repo.refineCheckpoint('a'))!.completed, 1);
    expect(calls, 5);
    expect(requests.where((path) => path == '/upload'), hasLength(2));

    // A new Jobs instance can continue even if a previous process left 'running' behind.
    container.invalidate(jobsProvider);
    await repo.updateRecording('a', const RecordingsCompanion(refineStatus: Value('running')));
    transcribe = () async => http.Response('{"output_text":"Last"}', 200);
    await container.read(jobsProvider).refine('a');
    expect(requests.where((path) => path == '/upload'), hasLength(3));
    final result = (await repo.bestTranscript('a'))!;
    expect(result.plainText, 'First\nLast');
    expect(Segment.decodeList(result.segments).last.startMs, offset);
    expect(await repo.refineCheckpoint('a'), isNull);
    expect(await audio.exists('db:a'), isFalse);
  });

  test('an explicit error on the last chunk is never mistaken for silence', () async {
    setup(AudioPolicy.afterRefine);
    await record(text: 'Original', durationMs: Refiner.chunkSize(false).inMilliseconds + 1000);
    var calls = 0;
    transcribe = () async => ++calls == 1
        ? http.Response('{"output_text":"First"}', 200)
        : http.Response('{"status":"failed","error":{"code":403,"message":"Denied"}}', 200);
    await expectLater(jobs.refine('a'), throwsA(isA<GeminiException>()));
    expect((await repo.refineCheckpoint('a'))!.completed, 1);
    expect((await repo.recording('a'))!.refineError, contains('403'));
    expect((await repo.bestTranscript('a'))!.plainText, 'Original');
    expect(await audio.exists('db:a'), isTrue);
    expect(calls, 2);
  });

  test('stopping an in-flight request prevents a late response from publishing or deleting audio', () async {
    setup(AudioPolicy.afterRefine);
    await record(text: 'Original');
    final started = Completer<void>();
    final lateResult = Completer<http.Response>();
    transcribe = () {
      started.complete();
      return lateResult.future;
    };
    final result = jobs.refine('a');
    await started.future;
    jobs.stopRefinement('a');
    await expectLater(result, throwsA(isA<RefineStopped>()));
    lateResult.complete(http.Response('{"output_text":"Too late"}', 200));
    expect((await repo.recording('a'))!.refineStatus, 'stopped');
    expect((await repo.bestTranscript('a'))!.plainText, 'Original');
    expect(await audio.exists('db:a'), isTrue);
    expect(jobs.busy, isFalse);
  });

  testWidgets('a background retry shows segment, countdown and stop controls after navigation', (tester) async {
    final container = setup(AudioPolicy.keep, wait: (_) => Completer<void>().future);
    transcribe = () async => http.Response('busy', 503);
    final rec = (await tester.runAsync(() async {
      await record();
      return repo.recording('a');
    }))!;
    Widget panel(double width) => UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Scaffold(
          body: SizedBox(
            width: width,
            child: RefinePanel(recording: rec, project: null, onResume: () {}),
          ),
        ),
      ),
    );
    final saving = save();
    await tester.pump();
    await tester.pumpWidget(panel(320));
    await tester.pumpAndSettle();
    expect(await saving, SaveResult.refining);
    expect(find.text('Transcription paused · Segment 1 of 1'), findsOneWidget);
    expect(find.text('00:00 – 00:01'), findsOneWidget);
    expect(find.text('Completed 0 of 1 segments'), findsOneWidget);
    expect(find.text('Retries this segment: 0 · Total: 0'), findsOneWidget);
    expect(find.text('Gemini is busy (503).'), findsOneWidget);
    expect(find.textContaining('Retry 1 in'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    expect(jobs.busy, isTrue);
    await tester.pumpWidget(panel(760));
    await tester.tap(find.text('Stop refinement'));
    // The SQLite stream opened in runAsync also needs a real event-loop turn.
    for (var i = 0; i < 10 && jobs.busy; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(milliseconds: 100));
    }
    await tester.pumpAndSettle();
    expect(find.text('Refinement stopped'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
    expect(jobs.busy, isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('Chinese recovery panel shows where a failed job can resume', (tester) async {
    final container = setup(AudioPolicy.keep);
    L10n.use('zh', '简体中文', zh);
    addTearDown(() => L10n.use('en', 'English', const {}));
    final chunk = Refiner.chunkSize(false).inMilliseconds;
    final rec = (await tester.runAsync(() async {
      await record();
      await repo.saveRefineCheckpoint('a', RefineCheckpoint(
        audioPath: 'db:a',
        pcmBytes: (chunk + 12000) * bytesPerMs,
        chunkMs: chunk,
        model: Models.refine,
        languageCodes: const [],
        vocabulary: const [],
        completed: 1,
        segments: [Segment(startMs: 0, endMs: 500, text: 'First')],
      ));
      return repo.recording('a');
    }))!;
    var resumed = false;
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.dark),
        home: Scaffold(
          body: SizedBox(
            width: 320,
            child: RefinePanel(
              recording: rec.copyWith(refineStatus: 'failed', refineError: '[403] Denied'),
              project: null,
              onResume: () => resumed = true,
            ),
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('14:00 – 14:12'), findsOneWidget);
    expect(find.text('已完成 1/2 段'), findsOneWidget);
    expect(find.text('停在第 2/2 段'), findsOneWidget);
    expect(find.text('[403] Denied'), findsOneWidget);
    expect(find.text('从第 2 段继续，已完成的片段不会重复转录。'), findsOneWidget);
    await tester.tap(find.text('继续精修'));
    expect(resumed, isTrue);
  });

  for (final policy in AudioPolicy.values) {
    test('a failed transcription keeps audio and a successful retry respects ${policy.name}', () async {
      setup(policy);
      await record();
      final success = transcribe;
      transcribe = () async => http.Response('invalid request', 400);
      await expectLater(jobs.refine('a'), throwsA(isA<GeminiException>()));
      expect(requests.where((path) => path == '/v1beta/interactions'), hasLength(1));
      expect((await repo.recording('a'))!.refineStatus, 'failed');
      expect(await audio.exists('db:a'), isTrue);
      expect(await repo.bestTranscript('a'), isNull);
      expect(jobs.busy, isFalse);
      transcribe = success;
      await jobs.refine('a');
      expect((await repo.bestTranscript('a'))!.plainText, 'Success');
      expect(await audio.exists('db:a'), policy == AudioPolicy.keep);
      expect(jobs.busy, isFalse);
    });
  }

  test('an imported file survives an empty result until retry succeeds', () async {
    setup(AudioPolicy.none);
    final temp = await Directory.systemTemp.createTemp('meeting-import-');
    addTearDown(() => temp.delete(recursive: true));
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const pathProvider = MethodChannel('plugins.flutter.io/path_provider');
    const decoder = MethodChannel('meeting_summary/audio_decode');
    messenger.setMockMethodCallHandler(pathProvider, (call) async => temp.path);
    messenger.setMockMethodCallHandler(decoder, (call) async {
      await File(call.arguments['dst'] as String).writeAsBytes(Uint8List(32000));
      return null;
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(pathProvider, null);
      messenger.setMockMethodCallHandler(decoder, null);
    });
    final success = transcribe;
    transcribe = () async => http.Response('{}', 200);
    final id = await jobs.importAudio(XFile('${temp.path}/example.wav'));
    final rec = await repo.watchRecording(id).firstWhere((r) => r?.refineStatus == 'failed');
    expect(await audio.exists(rec!.audioPath), isTrue);
    transcribe = success;
    await jobs.refine(id);
    expect(await audio.exists(rec.audioPath), isFalse);
    expect((await repo.bestTranscript(id))?.plainText, 'Success');
  });
}

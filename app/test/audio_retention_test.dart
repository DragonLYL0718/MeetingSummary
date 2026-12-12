import 'dart:async';
import 'dart:io';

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
import 'package:meeting_summary/audio/audio_store.dart';
import 'package:meeting_summary/audio/audio_store_web.dart';
import 'package:meeting_summary/data/database.dart';
import 'package:meeting_summary/data/repo.dart';
import 'package:meeting_summary/settings/settings.dart';
import 'package:meeting_summary/state/services.dart';
import 'package:meeting_summary/ui/pages/live.dart';
import 'package:meeting_summary/ui/theme.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Repo repo;
  late Jobs jobs;
  late AudioStore audio;
  late Future<http.Response> Function() transcribe;

  ProviderContainer setup(AudioPolicy policy, {bool hasKey = true}) {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    audio = createAudioStore(db);
    transcribe = () async => http.Response('{"output_text":"Success"}', 200);
    final client = GeminiClient(
      'test',
      client: MockClient((request) async {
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
        initialSettingsProvider.overrideWithValue(AppSettings(audioPolicy: policy, geminiKey: hasKey ? 'test' : '')),
        geminiProvider.overrideWithValue(hasKey ? client : null),
      ],
    );
    addTearDown(container.dispose);
    repo = container.read(repoProvider);
    jobs = container.read(jobsProvider);
    return container;
  }

  Future<void> record({String? text, String kind = 'live'}) async {
    final sink = await audio.create('a');
    await sink.add(Uint8List(32000));
    await sink.close();
    await repo.insertRecording(
      RecordingsCompanion.insert(
        id: 'a',
        title: 'Test',
        startedAt: 1,
        endedAt: const Value(1001),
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

  test('empty refinement preserves an earlier transcript and audio even after a background save', () async {
    setup(AudioPolicy.afterRefine);
    await record(text: 'Original', kind: 'refined');
    final response = Completer<http.Response>();
    transcribe = () => response.future;
    expect(await save(), SaveResult.refining);
    expect(jobs.busy, isTrue);
    response.complete(http.Response('{"output_text":"   "}', 200));
    await repo.watchRecording('a').firstWhere((r) => r?.refineStatus == 'failed');
    expect((await repo.bestTranscript('a'))!.plainText, 'Original');
    expect(await audio.exists('db:a'), isTrue);
    await expectLater(jobs.refine('a'), throwsA(isA<GeminiException>()));
    expect(jobs.busy, isFalse);
  });

  for (final policy in AudioPolicy.values) {
    test('a failed transcription keeps audio and a successful retry respects ${policy.name}', () async {
      setup(policy);
      await record();
      final success = transcribe;
      transcribe = () async => http.Response('offline', 503);
      await expectLater(jobs.refine('a'), throwsA(isA<GeminiException>()));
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

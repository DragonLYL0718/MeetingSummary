import 'dart:async';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_summary/audio/audio_store.dart';
import 'package:meeting_summary/audio/audio_store_web.dart';
import 'package:meeting_summary/audio/mic.dart';
import 'package:meeting_summary/core/models.dart';
import 'package:meeting_summary/data/database.dart';
import 'package:meeting_summary/local/packs.dart';
import 'package:meeting_summary/local/runtime.dart';
import 'package:meeting_summary/settings/settings.dart';
import 'package:meeting_summary/state/recording.dart';
import 'package:meeting_summary/state/services.dart';
import 'package:record/record.dart';

class _Recorder extends RecordPlatform {
  final samples = StreamController<Uint8List>.broadcast();

  @override
  Future<void> create(String recorderId) async {}

  @override
  Future<bool> hasPermission(String recorderId, {bool request = true}) async => true;

  @override
  Stream<RecordState> onStateChanged(String recorderId) => const Stream.empty();

  @override
  Future<Stream<Uint8List>> startStream(String recorderId, RecordConfig config) async => samples.stream;

  @override
  Future<bool> isRecording(String recorderId) async => false;

  @override
  Future<String?> stop(String recorderId) async => null;

  @override
  Future<void> dispose(String recorderId) async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Packs extends LocalPacks {
  _Packs(this.catalog);
  final List<ModelPack> catalog;

  @override
  PackState build() => PackState(packs: catalog);

  @override
  Future<void> download(ModelPack pack) async => fail('Unexpected automatic download');

  void install(String id) {
    state = PackState(packs: catalog, statuses: {...state.statuses, id: const PackStatus(installed: true)});
  }
}

class _Worker implements LocalRuntime {
  late ModelPack pack;
  late void Function(Map<String, dynamic>) event;
  final frames = <int>[];
  final requests = <String>[];
  bool closed = false;

  @override
  Future<void> open(ModelPack model, void Function(Map<String, dynamic>) onEvent) async {
    pack = model;
    event = onEvent;
  }

  @override
  Future<void> feed(Uint8List bytes) async => frames.add(bytes.first);

  @override
  Future<String> request(String method, [String? text]) async {
    if (method == 'finish') return '';
    requests.add(text!);
    return pack.target == 'en' ? 'Good morning' : '早上好';
  }

  @override
  void dispose() => closed = true;
}

void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const background = MethodChannel('meeting_summary/background');
  late List<ModelPack> catalog;
  late _Recorder input;
  late _Packs packs;
  late List<_Worker> workers;
  late ProviderContainer container;
  late RecordingController controller;
  RecState current() => container.read(recordingControllerProvider);

  Future<void> frame(int marker) async {
    input.samples.add(Uint8List(Mic.frameBytes)..[0] = marker);
    await Future<void>.delayed(Duration.zero);
  }

  setUpAll(() async => catalog = await bundledCatalog());
  setUp(() {
    messenger.setMockMethodCallHandler(background, (_) async => null);
    final original = RecordPlatform.instance;
    input = _Recorder();
    RecordPlatform.instance = input;
    packs = _Packs(catalog);
    workers = [];
    final db = AppDatabase(NativeDatabase.memory());
    container = ProviderContainer(overrides: [
      dbProvider.overrideWithValue(db),
      audioStoreProvider.overrideWithValue(createAudioStore(db)),
      initialSettingsProvider.overrideWithValue(const AppSettings(
        transcriptionEngine: LiveEngine.local,
        translationEngine: LiveEngine.local,
        languageCodes: 'en-US|English',
        translateTo: 'zh-Hans|简体中文',
        liveTranslate: true,
        audioPolicy: AudioPolicy.none,
      )),
      localPacksProvider.overrideWith(() => packs),
      localRuntimeProvider.overrideWithValue(() {
        final worker = _Worker();
        workers.add(worker);
        return worker;
      }),
      geminiProvider.overrideWith((_) => fail('Unexpected Gemini client')),
    ]);
    controller = container.read(recordingControllerProvider.notifier);
    addTearDown(() async {
      messenger.setMockMethodCallHandler(background, null);
      container.dispose();
      RecordPlatform.instance = original;
      await input.samples.close();
      await db.close();
    });
  });

  test('local captions join an ongoing recording, retain the gap and translate only new text without a key', () async {
    final repo = container.read(repoProvider);
    final project = await repo.createProject('Synthetic');
    await repo.updateProject(project, const ProjectsCompanion(languageCodes: Value('ja-JP|日本語,en-US|English')));
    await controller.start(projectId: project);
    await frame(1);
    await frame(2);
    expect(current().status, RecStatus.recording);
    expect(current().localSource?.code, 'ja-JP');
    expect(current().elapsedMs, 200);
    expect(workers, isEmpty);

    packs.install('vosk-ja');
    await frame(3);
    final speech = workers.single;
    expect(current().localStartMs, 200);
    speech.event({'text': 'こん'});
    expect(current().interim, 'こん');
    speech.event({'text': 'こんにちは', 'start': 10, 'end': 90});
    expect(current().segments.single.translation, isNull);
    expect(current().interim, isEmpty);
    expect(workers, hasLength(1));

    packs.install('moz-ja-en');
    packs.install('moz-en-zh');
    await frame(4);
    speech.event({'text': 'おはよう', 'start': 105, 'end': 190});
    final id = (await controller.stop())!;
    expect(controller.lastIncomplete && controller.lastHasText, isTrue);
    expect(controller.lastTranslationIncomplete, isTrue);
    expect(speech.frames, [3, 4]);
    expect(workers.map((w) => w.pack.id), ['vosk-ja', 'moz-ja-en', 'moz-en-zh']);
    expect(workers[1].requests, ['おはよう']);
    expect(workers[2].requests, ['Good morning']);
    expect(workers.every((w) => w.closed), isTrue);

    var prompted = false;
    final saved = await container.read(jobsProvider).saveRecording(
      id,
      projectId: project,
      title: 'Synthetic',
      incomplete: controller.lastIncomplete,
      keepAudioIfEmpty: () async { prompted = true; return true; },
    );
    expect(saved, SaveResult.saved);
    expect(prompted, isTrue);
    final rec = (await repo.recording(id))!;
    expect(rec.durationMs, 400);
    expect(rec.languages, 'ja');
    final audio = await container.read(audioStoreProvider).readPcm(rec.audioPath!);
    expect([for (int i = 0; i < audio.length; i += Mic.frameBytes) audio[i]], [1, 2, 3, 4]);
    final transcript = (await repo.bestTranscript(id))!;
    expect(transcript.model, 'vosk-ja');
    expect(transcript.plainText, 'こんにちは\nおはよう');
    final segments = Segment.decodeList(transcript.segments);
    expect(segments.map((s) => (s.startMs, s.endMs, s.translation)), [(210, 290, null), (305, 390, '早上好')]);

    await controller.start();
    await frame(5);
    speech.event({'text': 'late'});
    speech.event({'text': 'stale', 'start': 200, 'end': 300});
    expect(current().interim, isEmpty);
    expect(current().segments, isEmpty);
    expect(current().localStartMs, isNull);
    expect(controller.lastTranslationIncomplete, isFalse);
    await controller.stop();
  });

  test('installing after stop leaves the audio-only recording untouched and starts the next one at zero', () async {
    await controller.start();
    await frame(1);
    final first = (await controller.stop())!;
    expect(controller.lastIncomplete, isTrue);
    expect(controller.lastHasText, isFalse);
    expect(await container.read(jobsProvider).saveRecording(
      first,
      projectId: null,
      title: 'Synthetic audio only',
      keepAudioIfEmpty: () async => true,
    ), SaveResult.saved);
    packs.install('vosk-en');
    packs.install('moz-en-zh');
    await Future<void>.delayed(Duration.zero);
    expect(current().active, isFalse);
    expect(workers, isEmpty);
    await controller.start();
    await frame(2);
    expect(current().localStartMs, 0);
    workers.single.event({'text': 'Good morning', 'start': 0, 'end': 80});
    final second = (await controller.stop())!;
    expect(first, isNot(second));
    expect(controller.lastIncomplete || controller.lastTranslationIncomplete, isFalse);
    final repo = container.read(repoProvider);
    expect((await repo.recording(first))!.audioPath, isNotNull);
    expect((await repo.bestTranscript(first))?.plainText ?? '', isEmpty);
    final segment = Segment.decodeList((await repo.bestTranscript(second))!.segments).single;
    expect((segment.startMs, segment.endMs, segment.translation), (0, 80, '早上好'));
  });

  test('matching speech and target languages keep one original without loading translation', () async {
    await controller.start();
    controller.setTranslate(true, target: 'en|English');
    packs.install('vosk-en');
    await frame(1);
    workers.single.event({'text': 'Good morning', 'start': 10, 'end': 85});
    final id = (await controller.stop())!;
    expect(workers, hasLength(1));
    expect(controller.lastTranslationIncomplete, isFalse);
    final transcript = (await container.read(repoProvider).bestTranscript(id))!;
    expect(transcript.plainText, 'Good morning');
    expect(Segment.decodeList(transcript.segments).single.translation, isNull);
  });
}

import 'dart:math';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_summary/audio/audio_store.dart';
import 'package:meeting_summary/audio/audio_store_web.dart';
import 'package:meeting_summary/audio/voice_encoder.dart';
import 'package:meeting_summary/audio/wav.dart';
import 'package:meeting_summary/core/models.dart';
import 'package:meeting_summary/core/voice.dart';
import 'package:meeting_summary/data/database.dart';
import 'package:meeting_summary/data/repo.dart';
import 'package:meeting_summary/data/voice_assignments.dart';
import 'package:meeting_summary/data/voice_store.dart';
import 'package:meeting_summary/settings/settings.dart';
import 'package:meeting_summary/state/services.dart';
import 'package:meeting_summary/state/voices.dart';
import 'package:meeting_summary/ui/pages/recording_detail.dart';
import 'package:meeting_summary/ui/theme.dart';

void main() {
  late Repo repo;
  late VoiceService service;
  late List<List<double>> vectors;
  late String project;
  const on = VoiceOptions(enabled: true, autoLearn: true);
  const first = [1.0, 0.0];
  const second = [0.0, 1.0];
  const close = [0.92, -0.39];
  const none = (people: 0, samples: 0);

  setUpAll(initializeDateFormatting);
  setUp(() async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    repo = Repo(db, createAudioStore(db));
    project = await repo.createProject('Synthetic');
    vectors = [];
    service = VoiceService(repo, (_) async => vectors.removeAt(0));
  });

  Future<Recording> meeting(String id, List<int?> groups, {bool unfiled = false}) async {
    final pcm = Int16List(groups.length * 7 * sampleRate);
    for (var i = 0; i < pcm.length; i++) {
      pcm[i] = (sin(i * 0.1) * 4000).round();
    }
    final sink = await repo.audio.create(id);
    await sink.add(pcm.buffer.asUint8List());
    await sink.close();
    await repo.insertRecording(
      RecordingsCompanion.insert(
        id: id,
        title: 'Synthetic',
        startedAt: 1,
        updatedAt: 1,
        createdAt: 1,
        audioPath: Value(sink.ref),
        projectId: Value(unfiled ? null : project),
        durationMs: Value(groups.length * 7000),
      ),
    );
    await repo.finishRefinement(
      recordingId: id,
      audioPath: sink.ref,
      model: 'test',
      segments: [
        for (final (i, group) in groups.indexed)
          Segment(
            startMs: i * 7000,
            endMs: i * 7000 + 6000,
            text: 'Example',
            speaker: 'spk:${group ?? i}',
            speakerGroup: group,
          ),
      ],
    );
    return (await repo.recording(id))!;
  }

  Future<Transcript> transcript(Recording r) async => (await repo.bestTranscript(r.id))!;
  Future<List<Segment>> turns(Recording r) async => Segment.decodeList((await transcript(r)).segments);
  Future<VoiceLearningResult> learn(Recording r) async =>
      service.learnRecording(r, await transcript(r), stopped: () => false);

  test('one pass on a legacy transcript links repeated voices and naming carries over to a new meeting', () async {
    final r = await meeting('old', [null, null, null]);
    vectors = [first, second, close];
    expect(await learn(r), (people: 2, samples: 3));
    expect((await service.options()).enabled, isFalse);
    expect((await service.options()).autoLearn, isFalse);
    final people = await repo.voices();
    expect(people.people.every((p) => p.provisional && !p.global && p.projects.single == project), isTrue);
    expect(people.samples.every((s) => s.learned && s.recordingId == r.id), isTrue);
    final saved = await turns(r);
    expect(saved[0].personId, saved[2].personId);
    expect(saved[0].personId, isNot(saved[1].personId));
    final p = people.person(saved[0].personId)!;
    await repo.savePerson(p.copyWith(name: 'Sam'));
    expect((await repo.voices()).person(p.id)!.provisional, isFalse);
    vectors = [first, second, close];
    expect(await learn(r), none);
    final newer = await meeting('new', [0]);
    vectors = [
      const [0.96, 0.28],
    ];
    expect(await learn(newer), (people: 0, samples: 1));
    expect((await turns(newer)).single.personId, p.id);
    expect((await repo.voiceNames())[p.id], 'Sam');
    expect((await repo.voices()).samples, hasLength(4));
  });

  testWidgets('old recording can learn once from an empty library without enabling background learning', (
    tester,
  ) async {
    final r = await meeting('existing', [null]);
    vectors = [first];
    final messenger = tester.binding.defaultBinaryMessenger;
    for (final channel in ['xyz.luan/audioplayers.global', 'xyz.luan/audioplayers.global/events']) {
      messenger.setMockMethodCallHandler(MethodChannel(channel), (_) async => null);
    }
    messenger.setMockMethodCallHandler(const MethodChannel('xyz.luan/audioplayers'), (call) async {
      if (call.method == 'create') {
        final id = call.arguments['playerId'];
        messenger.setMockMethodCallHandler(MethodChannel('xyz.luan/audioplayers/events/$id'), (_) async => null);
      }
      return null;
    });
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 800);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          dbProvider.overrideWithValue(repo.db),
          repoProvider.overrideWithValue(repo),
          audioStoreProvider.overrideWithValue(repo.audio),
          initialSettingsProvider.overrideWithValue(const AppSettings()),
          voiceServiceProvider.overrideWithValue(service),
        ],
        child: MaterialApp(
          theme: buildTheme(Brightness.light),
          home: RecordingDetailPage(recordingId: r.id),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final learnButton = find.text('Extract and learn voiceprints');
    expect(find.text('Match unnamed speakers'), findsNothing);
    await tester.ensureVisible(learnButton);
    await tester.tap(learnButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect((await repo.voices()).samples, isEmpty);
    await tester.tap(learnButton);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Learn once'));
    await tester.pumpAndSettle();
    expect((await repo.voices()).samples.single.learned, isTrue);
    expect(find.text('Unnamed person 1 · automatic'), findsOneWidget);
    expect((await service.options()).autoLearn, isFalse);
    await tester.tap(find.text('Manage voiceprints'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Play sample'), findsOneWidget);
    expect(find.text('Unnamed person 1 · automatic'), findsOneWidget);
    await tester.tap(find.text('Review'));
    await tester.pumpAndSettle();
    expect(find.text('Name or merge this person'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  test('mixed voices, close ties and weak matches cannot train the library', () async {
    final mixed = await meeting('mixed', [0, 0]);
    vectors = [first, second];
    expect(await learn(mixed), none);
    expect((await repo.voices()).people, isEmpty);
    final two = await meeting('two', [0, 1]);
    vectors = [first, second];
    expect(await learn(two), (people: 2, samples: 2));
    final others = await meeting('others', [0, 1, 2]);
    vectors = [
      const [1.0, 1.0],
      const [0.60, -0.80],
      const [0.76, -0.65],
    ];
    expect(await learn(others), none);
    final saved = await turns(others);
    expect(saved.first.personId, isNull);
    expect(saved[1].personId, isNull);
    expect(saved[2].automatic, isTrue);
    expect(VoiceHints.decode(await repo.kv('voice:hints:others')).samples.keys, [1]);
    expect((await repo.voices()).samples, hasLength(2));
  });

  test('marking a learned turn unknown retires its sample and blocks future learning from that turn', () async {
    final r = await meeting('edit', [0, 1]);
    vectors = [first, close];
    expect(await learn(r), (people: 1, samples: 2));
    final id = (await repo.voices()).people.single.id;
    await repo.addVoiceSample(
      VoiceSample(
        id: 'confirmed',
        personId: id,
        model: voiceModelId,
        createdAt: 1,
        vector: first,
        recordingId: r.id,
        startMs: 100,
        endMs: 5900,
      ),
    );
    await repo.assignVoice(
      transcript: await transcript(r),
      segments: await turns(r),
      group: 0,
      projectId: project,
      person: null,
      newPerson: false,
      join: false,
    );
    final saved = (await repo.voices()).samples;
    expect(saved.singleWhere((s) => s.learned).startMs, greaterThan(6000));
    expect(saved.singleWhere((s) => !s.learned).id, 'confirmed');
    vectors = [close];
    expect(await learn(r), none);
    expect((await turns(r)).first.rejected, isTrue);
  });

  test('unfiled groups reuse a placeholder locally without sharing it across projects', () async {
    final r = await meeting('unfiled', [0, 1], unfiled: true);
    vectors = [first, close];
    expect(await learn(r), (people: 1, samples: 2));
    final p = (await repo.voices()).people.single;
    expect(p.projects, isEmpty);
    expect(p.global, isFalse);
    final other = await meeting('other', [0]);
    vectors = [first];
    expect(await learn(other), (people: 1, samples: 1));
    expect((await turns(other)).single.personId, isNot(p.id));
  });

  test('the cap applies across speaker groups, recordings and near duplicates', () async {
    final person = VoicePerson(id: 'p', name: 'Example', projects: {project});
    await repo.savePerson(person);
    final base = [1.0, ...List.filled(15, 0.0)];
    await repo.addVoiceSample(
      VoiceSample(id: 'manual', personId: 'p', model: voiceModelId, createdAt: 1, vector: base),
    );
    for (var i = 0; i < 4; i++) {
      final r = await meeting('r$i', [0, 1, 2, 3, 4]);
      vectors = [
        [...base]..[1] = 0.01,
        for (var j = 1; j <= 4; j++) [...base]..[1 + (i * 4 + j) % 15] = 0.35,
      ];
      expect((await learn(r)).samples, i < 3 ? 3 : 0);
    }
    final lib = await repo.voices();
    expect(lib.samples, hasLength(10));
    expect(lib.samples.singleWhere((s) => !s.learned).id, 'manual');
  });

  test('cancellation, changed transcript, disabling the switch and storage errors leave no partial profiles', () async {
    final r = await meeting('old', [0]);
    final t = await transcript(r);
    var stop = false;
    final interrupted = VoiceService(repo, (_) async {
      stop = true;
      return first;
    });
    expect(await interrupted.learnRecording(r, t, stopped: () => stop), none);
    await repo.updateTranscript(t.id, const TranscriptsCompanion(segments: Value('[]')));
    vectors = [first];
    await expectLater(service.learnRecording(r, t, stopped: () => false), throwsStateError);
    expect((await repo.voices()).people, isEmpty);
    final next = await meeting('next', [0]);
    await service.saveOptions(on);
    final data = await repo.audio.readPcm(next.audioPath!);
    final segs = await turns(next);
    vectors = [first];
    final publish = await service.prepareRefinement(next.id, segs, data, stopped: () => false);
    await service.saveOptions(on.copyWith(autoLearn: false));
    await repo.finishRefinement(
      recordingId: next.id,
      audioPath: next.audioPath!,
      model: 'test',
      segments: segs,
      identify: publish,
    );
    expect((await repo.voices()).people, isEmpty);
    await repo.db.customStatement("""
      CREATE TRIGGER fail_voice BEFORE INSERT ON local_kv WHEN NEW.key LIKE 'voice:sample:%'
      BEGIN SELECT RAISE(ABORT, 'synthetic failure'); END;
    """);
    vectors = [first];
    await service.saveOptions(on);
    final fail = await service.prepareRefinement(next.id, segs, data, stopped: () => false);
    await repo.finishRefinement(
      recordingId: next.id,
      audioPath: next.audioPath!,
      model: 'test',
      segments: segs,
      identify: fail,
    );
    expect((await turns(next)).single.personId, isNull);
    expect(VoiceHints.decode(await repo.kv('voice:hints:next')).failed, isTrue);
    expect((await repo.voices()).people, isEmpty);
  });

  test(
    'encrypted enrollment does not write local plaintext and locked learning never creates a second identity',
    () async {
      final r = await meeting('private', [0]);
      await repo.unlockVoices('test voice passphrase');
      vectors = [first];
      expect(await learn(r), (people: 1, samples: 1));
      final sample = (await repo.voices()).samples.single;
      expect(sample.learned, isTrue);
      expect(await repo.kv('voice:sample:${sample.id}'), isNull);
      final entries = await repo.db.select(repo.db.encryptedVoices).get();
      expect(entries.every((row) => row.dirty && !row.payload.contains('private')), isTrue);
      await repo.lockVoices();
      await expectLater(learn(r), throwsStateError);
      expect((await repo.voices()).people, hasLength(1));
      expect((await repo.voices()).samples, isEmpty);
    },
  );
}

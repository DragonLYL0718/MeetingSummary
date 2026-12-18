import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_summary/audio/audio_store_io.dart';
import 'package:meeting_summary/audio/audio_store_web.dart' as web;
import 'package:meeting_summary/audio/wav.dart';
import 'package:meeting_summary/core/models.dart';
import 'package:meeting_summary/data/database.dart';
import 'package:meeting_summary/data/refine_checkpoint.dart';
import 'package:meeting_summary/data/repo.dart';

void main() {
  late AppDatabase db;
  late Repo repo;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    repo = Repo(db, createAudioStore(db));
  });
  tearDown(() => db.close());

  Future<void> addRecording(String id, {String? audioPath, int? endedAt, bool deleted = false}) => repo.insertRecording(
    RecordingsCompanion.insert(
      id: id,
      title: id,
      audioPath: Value(audioPath),
      startedAt: 1,
      endedAt: Value(endedAt),
      deleted: Value(deleted),
      createdAt: 1,
      updatedAt: 1,
    ),
  );

  Future<void> save(String recording, String kind, String text) => repo.saveTranscript(
    id: '$recording-$kind',
    recordingId: recording,
    kind: kind,
    model: 'test',
    segments: '[{"text":"$text"}]',
    plainText: text,
  );

  Future<void> markSynced() => db.update(db.transcripts).write(const TranscriptsCompanion(dirty: Value(false)));

  final draft = RefineCheckpoint(
    audioPath: 'db:a',
    pcmBytes: 2001 * bytesPerMs,
    chunkMs: 1000,
    model: 'test',
    languageCodes: const ['en'],
    vocabulary: const ['Gemini'],
    completed: 2,
    segments: [Segment(startMs: 1100, endMs: 1500, text: 'Second', speaker: 'spk:1', lang: 'en')],
  );

  Future<void> finish() => repo.finishRefinement(
    recordingId: 'a',
    audioPath: draft.audioPath,
    model: draft.model,
    segments: [...draft.segments, Segment(startMs: 2000, endMs: 2001, text: 'Third', lang: 'zh')],
  );

  test('a local draft leaves synced data and earlier text untouched until completion', () async {
    await addRecording('a', audioPath: draft.audioPath);
    await save('a', 'live', 'Live');
    await save('a', 'refined', 'Previous');
    await markSynced();
    await db.update(db.recordings).write(const RecordingsCompanion(dirty: Value(false)));
    await repo.saveRefineCheckpoint('a', draft);

    repo = Repo(db, createAudioStore(db));
    final saved = (await repo.refineCheckpoint('a'))!;
    expect(saved.total, 3);
    expect(saved.durationMs, 2001);
    expect(saved.completed, 2);
    expect(saved.segments.single.toJson(), draft.segments.single.toJson());
    expect((await repo.recording('a'))!.dirty, isFalse);
    expect((await repo.bestTranscript('a'))!.plainText, 'Previous');

    await finish();
    expect(await repo.refineCheckpoint('a'), isNull);
    final rec = (await repo.recording('a'))!;
    expect(rec.refineStatus, 'done');
    expect(rec.languages, 'en,zh');
    expect(rec.dirty, isTrue);
    expect(rec.updatedAt, greaterThan(1));
    final transcripts = await repo.watchTranscripts('a').first;
    expect(transcripts, hasLength(2));
    expect(transcripts.singleWhere((t) => t.kind == 'live').plainText, 'Live');
    final refined = transcripts.singleWhere((t) => t.kind == 'refined');
    expect(refined.id, 'a-refined');
    expect(refined.plainText, 'Second\nThird');
    expect(refined.dirty, isTrue);
    expect(Segment.decodeList(refined.segments).last.startMs, 2000);
  });

  test('drafts require the same source and transcription settings', () {
    final saved = RefineCheckpoint.decode(draft.encode())!;
    bool matches({
      String path = 'db:a',
      int ms = 2001,
      int chunk = 1000,
      String model = 'test',
      String language = 'en',
      String word = 'Gemini',
    }) => saved.matches(
      audioPath: path,
      pcmBytes: ms * bytesPerMs,
      chunkMs: chunk,
      model: model,
      languageCodes: [language],
      vocabulary: [word],
    );
    expect(matches(), isTrue);
    expect(matches(path: 'db:b'), isFalse);
    expect(matches(ms: 2002), isFalse);
    expect(matches(chunk: 500), isFalse);
    expect(matches(model: 'other'), isFalse);
    expect(matches(language: 'zh'), isFalse);
    expect(matches(word: 'Dart'), isFalse);
    expect(RefineCheckpoint.decode('{'), isNull);
    expect(RefineCheckpoint.decode('{}'), isNull);
  });

  test('failed publication keeps the previous transcript and the local draft', () async {
    await addRecording('a', audioPath: draft.audioPath);
    await save('a', 'refined', 'Previous');
    await repo.saveRefineCheckpoint('a', draft);
    await db.customStatement('''
      CREATE TRIGGER fail_save BEFORE UPDATE ON recordings
      BEGIN SELECT RAISE(ABORT, 'simulated write failure'); END
    ''');
    await expectLater(finish(), throwsA(predicate((e) => e.toString().contains('simulated write failure'))));
    expect((await repo.bestTranscript('a'))!.plainText, 'Previous');
    expect((await repo.refineCheckpoint('a'))!.completed, 2);
  });

  for (final action in ['delete audio', 'delete recording', 'replace audio']) {
    test('$action prevents a late refinement from publishing or overwriting the checkpoint', () async {
      repo = Repo(db, web.createAudioStore(db));
      await addRecording('a', audioPath: draft.audioPath);
      await repo.saveRefineCheckpoint('a', draft);
      switch (action) {
        case 'delete audio':
          await repo.deleteAudio(await repo.recording('a'));
        case 'delete recording':
          await repo.deleteRecording('a');
        case 'replace audio':
          await repo.updateRecording('a', const RecordingsCompanion(audioPath: Value('db:new')));
          await repo.clearRefineCheckpoint('a');
      }
      await repo.saveRefineCheckpoint('a', draft);
      await finish();
      expect(await repo.refineCheckpoint('a'), isNull);
      expect(await repo.bestTranscript('a'), isNull);
      expect((await repo.recording('a'))!.refineStatus, 'none');
    });
  }

  test('saving a synced transcript again queues its latest text for upload', () async {
    await addRecording('a');
    await save('a', 'live', 'First');
    await markSynced();
    await save('a', 'live', 'First and second');

    final transcript = await db.select(db.transcripts).getSingle();
    expect(transcript.plainText, 'First and second');
    expect(transcript.dirty, isTrue);
  });

  test('crash recovery only considers unfinished recordings from this device', () async {
    await addRecording('local', audioPath: 'local.wav');
    await addRecording('remote');
    await addRecording('finished', audioPath: 'finished.wav', endedAt: 2);
    await addRecording('deleted', audioPath: 'deleted.wav', deleted: true);

    final unfinished = await repo.unfinishedRecordings();
    expect(unfinished.map((r) => r.id), ['local']);
  });

  test('deletion clears both transcripts and queues only their tombstones', () async {
    await addRecording('a');
    await addRecording('b');
    await save('a', 'live', 'First');
    await save('a', 'refined', 'Second');
    await save('b', 'live', 'Keep');
    await markSynced();

    await repo.deleteRecording('a');

    expect(await repo.bestTranscript('a'), isNull);
    final deleted = await (db.select(db.transcripts)..where((t) => t.recordingId.equals('a'))).get();
    expect(deleted, hasLength(2));
    for (final t in deleted) {
      expect(t.deleted, isTrue);
      expect(t.dirty, isTrue);
      expect(t.plainText, isEmpty);
      expect(t.segments, '[]');
    }
    final kept = await repo.bestTranscript('b');
    expect(kept?.plainText, 'Keep');
    expect(kept?.dirty, isFalse);
  });

  test('late transcript writes cannot restore a discarded recording', () async {
    await addRecording('a');
    await save('a', 'live', 'First');
    await repo.deleteRecording('a');
    await save('a', 'live', 'Late translation');
    await save('a', 'refined', 'Late refinement');

    final remaining = await db.select(db.transcripts).getSingle();
    expect(remaining.plainText, isEmpty);
    expect(remaining.segments, '[]');
  });
}

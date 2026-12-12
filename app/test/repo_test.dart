import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_summary/audio/audio_store_io.dart';
import 'package:meeting_summary/data/database.dart';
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

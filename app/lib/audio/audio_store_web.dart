import 'dart:typed_data';

import 'package:drift/drift.dart';

import '../data/database.dart';
import 'audio_store.dart';
import 'wav.dart';

AudioStore createAudioStore(AppDatabase db) => _DbAudioStore(db);

const _prefix = 'db:';

class _DbAudioStore implements AudioStore {
  _DbAudioStore(this.db);
  final AppDatabase db;

  String _id(String ref) => ref.substring(_prefix.length);

  SimpleSelectStatement<$AudioChunksTable, AudioChunk> _chunks(String ref) =>
      db.select(db.audioChunks)..where((c) => c.recordingId.equals(_id(ref)));

  @override
  Future<AudioSink> create(String recordingId) async => _DbSink(db, recordingId);

  @override
  Future<bool> exists(String? ref) async =>
      ref != null && ref.startsWith(_prefix) && (await (_chunks(ref)..limit(1)).get()).isNotEmpty;

  @override
  Future<Uint8List> readPcm(String ref) async {
    final rows = await (_chunks(ref)..orderBy([(c) => OrderingTerm(expression: c.seq)])).get();
    final b = BytesBuilder(copy: false);
    for (final r in rows) {
      b.add(r.data);
    }
    return b.takeBytes();
  }

  @override
  Future<int> repair(String ref) async => (await readPcm(ref)).length ~/ bytesPerMs;

  @override
  Future<void> delete(String ref) async {
    if (ref.startsWith(_prefix)) await (db.delete(db.audioChunks)..where((c) => c.recordingId.equals(_id(ref)))).go();
  }

  @override
  String? filePath(String ref) => null;
}

/// Buffers about a second of audio per row.
class _DbSink implements AudioSink {
  _DbSink(this.db, this.recordingId);
  final AppDatabase db;
  final String recordingId;
  final _buf = BytesBuilder(copy: true);
  int _seq = 0;

  @override
  String get ref => '$_prefix$recordingId';

  @override
  Future<void> add(Uint8List pcm) async {
    _buf.add(pcm);
    if (_buf.length >= bytesPerMs * 1000) await _flush();
  }

  Future<void> _flush() async {
    if (_buf.isEmpty) return;
    await db.into(db.audioChunks).insert(AudioChunksCompanion.insert(recordingId: recordingId, seq: _seq++, data: _buf.takeBytes()));
  }

  @override
  Future<void> close() => _flush();
}

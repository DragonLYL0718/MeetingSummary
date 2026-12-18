import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/testing.dart';
import 'package:meeting_summary/data/database.dart';
import 'package:meeting_summary/sync/firebase_auth.dart';
import 'package:meeting_summary/sync/firestore_sync.dart';

void main() {
  late AppDatabase db;
  late FirestoreSync sync;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final client = MockClient((_) async => fail('Estimating storage must not make network requests'));
    final auth = FirebaseAuthRest('fake-key', projectId: 'demo', client: client)
      ..user = FirebaseUser(uid: 'alice', email: 'alice@example.org', refreshToken: 'fake-refresh');
    addTearDown(auth.close);
    sync = FirestoreSync(db: db, auth: auth, projectId: auth.projectId, client: client);
    addTearDown(sync.close);
  });

  test('device metadata and audio chunks leave an empty account at zero', () async {
    await db.into(db.localKv).insert(LocalKvCompanion.insert(key: 'draft', value: 'local only'));
    await db.into(db.audioChunks).insert(AudioChunksCompanion.insert(recordingId: 'r', seq: 0, data: Uint8List(4096)));
    expect(await sync.estimateStorage(), (documentBytes: 0, indexBytes: 0));
  });

  test('portable settings include UTF-8 values, document paths and the server timestamp', () async {
    await db.into(db.syncedSettings).insert(
      SyncedSettingsCompanion.insert(id: 'lang', value: '中文🎙', updatedAt: 1, dirty: const Value(false)),
    );
    // users/alice is 28 bytes. Its synced_settings/lang document name is 49.
    // id, value, updated_at and synced_at use 30 bytes for names and 5 + 11 + 8 + 8 for values.
    const fields = 30 + 5 + 11 + 8 + 8;
    expect(await sync.estimateStorage(), (
      documentBytes: 49 + fields + 32,
      indexBytes: 2 * (4 * (49 + 28 + 32) + fields),
    ));
  });

  test('soft-deleted recordings still count, excluding local paths and errors', () async {
    await db.into(db.recordings).insert(
      RecordingsCompanion.insert(
        id: 'r',
        title: 'Test',
        startedAt: 1,
        createdAt: 1,
        updatedAt: 1,
        audioPath: const Value('/local/test.wav'),
        refineError: const Value('local error'),
        deleted: const Value(true),
        dirty: const Value(false),
      ),
    );
    // 15 synced fields including two nulls (project_id, ended_at) and a boolean.
    const fields = 142 + 66;
    expect(await sync.estimateStorage(), (
      documentBytes: 41 + fields + 32,
      indexBytes: 2 * (15 * (41 + 28 + 32) + fields),
    ));
  });

  test('each index caps long transcript values at 1500 bytes while the document keeps all text', () async {
    await db.into(db.transcripts).insert(
      TranscriptsCompanion.insert(
        id: 't',
        recordingId: 'r',
        kind: 'live',
        createdAt: 1,
        updatedAt: 1,
        dirty: const Value(false),
      ),
    );
    final empty = (await sync.estimateStorage())!;
    await db.update(db.transcripts).write(TranscriptsCompanion(plainText: Value('文' * 600)));
    // The original empty string already used one byte in each index.
    expect(await sync.estimateStorage(), (
      documentBytes: empty.documentBytes + 1800,
      indexBytes: empty.indexBytes + 2 * (1500 - 1),
    ));
  });

  test('a pending edit in another collection prevents showing a partial total', () async {
    await db.into(db.projects).insert(
      ProjectsCompanion.insert(id: 'p', name: 'Test', createdAt: 1, updatedAt: 1, dirty: const Value(false)),
    );
    final before = (await sync.estimateStorage())!;
    await db.into(db.syncedSettings).insert(
      SyncedSettingsCompanion.insert(id: 'theme_mode', value: 'dark', updatedAt: 2),
    );
    expect(await sync.estimateStorage(), isNull);
    await db.update(db.syncedSettings).write(const SyncedSettingsCompanion(dirty: Value(false)));
    final after = (await sync.estimateStorage())!;
    expect(after.documentBytes, greaterThan(before.documentBytes));
    expect(after.indexBytes, greaterThan(before.indexBytes));
    await db.update(db.projects).write(const ProjectsCompanion(name: Value('Edited'), dirty: Value(true)));
    expect(await sync.estimateStorage(), isNull);
  });
}

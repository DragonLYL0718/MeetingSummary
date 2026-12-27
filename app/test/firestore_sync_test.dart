import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:meeting_summary/audio/audio_store_web.dart';
import 'package:meeting_summary/core/lang.dart';
import 'package:meeting_summary/core/models.dart';
import 'package:meeting_summary/data/database.dart';
import 'package:meeting_summary/data/recording_notes.dart';
import 'package:meeting_summary/data/refine_checkpoint.dart';
import 'package:meeting_summary/data/repo.dart';
import 'package:meeting_summary/data/summary_editor.dart';
import 'package:meeting_summary/data/summary_shares.dart';
import 'package:meeting_summary/data/summary_translations.dart';
import 'package:meeting_summary/sync/firebase_auth.dart';
import 'package:meeting_summary/sync/firestore_rules.dart';
import 'package:meeting_summary/sync/firestore_sync.dart';
import 'package:meeting_summary/ui/summary_updates.dart';

typedef Json = Map<String, dynamic>;

class _Auth extends FirebaseAuthRest {
  _Auth() : super('fake-key') {
    user = FirebaseUser(uid: 'alice', email: 'alice@example.com', refreshToken: 'fake-refresh');
  }

  @override
  Future<String> idToken() async => 'fake-token';
}

const _collection = 'projects/test/databases/(default)/documents/users/alice/recordings';
const _time = '2026-12-12T11:00:00.000Z';

Json _doc(String id, int edited, {String stamp = _time}) => {
  'name': '$_collection/$id',
  'updateTime': stamp,
  'fields': {
    'id': {'stringValue': id},
    'title': {'stringValue': 'remote'},
    'started_at': {'integerValue': '1'},
    'duration_ms': {'integerValue': '0'},
    'device': {'stringValue': 'test'},
    'audio_status': {'stringValue': 'local'},
    'languages': {'stringValue': ''},
    'marks': {'stringValue': '[]'},
    'refine_status': {'stringValue': 'none'},
    'created_at': {'integerValue': '1'},
    'updated_at': {'integerValue': '$edited'},
    'deleted': {'booleanValue': false},
    'synced_at': {'timestampValue': stamp},
  },
};

http.Response _reply(Object body, [int code = 200]) => http.Response.bytes(utf8.encode(jsonEncode(body)), code);

http.Response _page(List<Json> docs) => _reply([
  for (final doc in docs) {'document': doc, 'readTime': _time},
  if (docs.isEmpty) {'readTime': _time},
]);

void main() {
  late AppDatabase db;
  setUp(() => db = AppDatabase(NativeDatabase.memory()));
  tearDown(() => db.close());

  FirestoreSync sync(FutureOr<http.Response> Function(String, Json) respond) => FirestoreSync(
    db: db,
    auth: _Auth(),
    projectId: 'test',
    client: MockClient((request) async {
      final body = jsonDecode(request.body) as Json;
      final action = request.url.path.split(':').last;
      if (action == 'runQuery' && body['structuredQuery']['from'].single['collectionId'] != 'recordings') {
        return _page([]);
      }
      return respond(action, body);
    }),
  );

  Future<void> addLocal(String id) => db
      .into(db.recordings)
      .insert(
        RecordingsCompanion.insert(
          id: id,
          title: 'local',
          startedAt: 1,
          createdAt: 1,
          updatedAt: 5,
          audioPath: const Value('/test.wav'),
          refineError: const Value('local-only'),
        ),
      );

  test('HTTP and streamed permission failures link to rule setup without echoing the server payload', () async {
    final denied = throwsA(isA<FirestoreRulesException>().having((e) => e.message, 'message', isNot(contains('raw'))));
    final error = {'error': {'status': 'PERMISSION_DENIED', 'message': 'raw'}};
    await expectLater(sync((_, _) => _reply([error])).syncOnce(), denied);
    await addLocal('blocked');
    await expectLater(sync((_, _) => _reply(error, 403)).syncOnce(), denied);
    expect((await db.select(db.recordings).getSingle()).dirty, isTrue);
  });

  test('newer cloud edits win and guarded creates never send device-only fields', () async {
    await addLocal('a');
    await addLocal('b');
    final result = await sync((action, body) {
      switch (action) {
        case 'batchGet':
          expect(body['documents'], unorderedEquals(['$_collection/a', '$_collection/b']));
          return _reply([
            {'missing': '$_collection/b'},
            {'found': _doc('a', 9)},
          ]);
        case 'commit':
          final write = body['writes'].single;
          expect(write['update']['name'], '$_collection/b');
          expect(write['currentDocument'], {'exists': false});
          expect(write['updateTransforms'].single, {'fieldPath': 'synced_at', 'setToServerValue': 'REQUEST_TIME'});
          expect(
            (write['update']['fields'] as Map).keys,
            isNot(anyElement(isIn(['dirty', 'audio_path', 'refine_error']))),
          );
          return _reply({});
        default:
          return _page([]);
      }
    }).syncOnce();
    expect(result.pushed, 1);
    final all = await db.select(db.recordings).get();
    expect(all.every((r) => !r.dirty), isTrue);
    final a = all.singleWhere((r) => r.id == 'a');
    expect(a.title, 'remote');
    expect(a.audioPath, '/test.wav');
    expect(a.refineError, 'local-only');
  });

  test('a write race triggers a fresh read and stops when the other device wins', () async {
    await addLocal('a');
    var reads = 0;
    final result = await sync((action, body) {
      if (action == 'batchGet') {
        return _reply([
          {'found': _doc('a', ++reads == 1 ? 3 : 8)},
        ]);
      }
      if (action == 'commit') {
        expect(body['writes'].single['currentDocument'], {'updateTime': _time});
        return _reply({
          'error': {'status': 'FAILED_PRECONDITION'},
        }, 400);
      }
      return _page([]);
    }).syncOnce();
    expect(reads, 2);
    expect(result.pushed, 0);
    expect((await db.select(db.recordings).getSingle()).title, 'remote');
  });

  test('an existing cloud version breaks a timestamp tie', () async {
    await addLocal('a');
    final result = await sync((action, body) {
      if (action == 'batchGet') {
        return _reply([
          {'found': _doc('a', 5)},
        ]);
      }
      expect(action, 'runQuery');
      return _page([]);
    }).syncOnce();
    expect(result.pushed, 0);
    final row = await db.select(db.recordings).getSingle();
    expect(row.title, 'remote');
    expect(row.dirty, isFalse);
  });

  test('a pull resolves a timestamp tie on a clean row and keeps local audio', () async {
    await addLocal('a');
    await db.update(db.recordings).write(const RecordingsCompanion(dirty: Value(false)));
    await sync((action, body) {
      expect(action, 'runQuery');
      return _page([_doc('a', 5)]);
    }).syncOnce();
    final row = await db.select(db.recordings).getSingle();
    expect(row.title, 'remote');
    expect(row.audioPath, '/test.wav');
    expect(row.dirty, isFalse);
  });

  ({FirestoreSync sender, FirestoreSync receiver, Repo repo, Repo remote, Map<String, Json> cloud}) devices() {
    // Each simulated device has its own SQLite connection.
    final previous = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    addTearDown(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = previous);
    final other = AppDatabase(NativeDatabase.memory());
    addTearDown(other.close);
    final cloud = <String, Json>{};
    final client = MockClient((request) async {
      final body = jsonDecode(request.body) as Json;
      switch (request.url.path.split(':').last) {
        case 'batchGet':
          return _reply([
            for (final String name in body['documents'])
              if (cloud[name] case final doc?) {'found': doc} else {'missing': name},
          ]);
        case 'commit':
          for (final write in body['writes']) {
            final doc = write['update'] as Json;
            cloud[doc['name'] as String] = {...doc, 'updateTime': _time};
          }
          return _reply({});
        case 'runQuery':
          final collection = body['structuredQuery']['from'].single['collectionId'];
          return _page([for (final e in cloud.entries) if (e.key.contains('/$collection/')) e.value]);
        default:
          fail('Unexpected request ${request.url.path}');
      }
    });
    addTearDown(client.close);
    final auth = _Auth();
    addTearDown(auth.close);
    final repo = Repo(db, createAudioStore(db));
    final remote = Repo(other, createAudioStore(other));
    final sender = FirestoreSync(db: db, auth: auth, projectId: 'test', client: client,
        reconcileTasks: repo.reconcileSyncedTasks);
    final receiver = FirestoreSync(db: other, auth: auth, projectId: 'test', client: client,
        reconcileTasks: remote.reconcileSyncedTasks);
    return (sender: sender, receiver: receiver, repo: repo, remote: remote, cloud: cloud);
  }

  test('only confirmed notes sync, concurrent additions survive and deleted notes stay deleted', () async {
    final d = devices();
    await addLocal('r');
    await d.repo.writeRecordingNoteDraft(const RecordingNote(
      id: 'n1', recordingId: 'r', ms: 3000, body: 'Local draft', createdAt: 2,
      updatedAt: 2, deleted: false, dirty: false,
    ));
    await d.repo.updateRecording('r', const RecordingsCompanion(endedAt: Value(5001), durationMs: Value(5000)));
    await d.sender.syncOnce();
    expect(jsonEncode(d.cloud), isNot(contains('Local draft')));
    await d.repo.saveRecordingNoteDrafts('r');
    await d.sender.syncOnce();
    await d.receiver.syncOnce();
    expect((await d.remote.recordingNotes('r')).single.ms, 3000);
    await d.remote.addRecordingNote('r', ms: 4000, body: 'Second device');
    await d.repo.addRecordingNote('r', ms: 4000, body: 'First device');
    await d.repo.updateRecording('r', const RecordingsCompanion(title: Value('New title')));
    await d.sender.syncOnce();
    await d.receiver.syncOnce();
    await d.sender.syncOnce();
    expect((await d.remote.recording('r'))!.title, 'New title');
    expect((await d.repo.recordingNotes('r')).map((n) => n.body),
        unorderedEquals(['Local draft', 'First device', 'Second device']));
    await d.repo.deleteRecording('r');
    await d.sender.syncOnce();
    await d.remote.editRecordingNote((await d.remote.recordingNotes('r')).first, 'Late offline change');
    await d.receiver.syncOnce();
    expect(await d.remote.recordingNotes('r'), isEmpty);
    expect(jsonEncode(d.cloud), isNot(contains('Late offline change')));
    expect(jsonEncode(d.cloud), isNot(contains('Local draft')));
  });

  test('a task edit from an older client repairs just its Markdown line after sync', () async {
    final d = devices();
    await d.repo.insertSummary(SummariesCompanion.insert(id: 's', title: 'Example', createdAt: 1, updatedAt: 1));
    await d.repo.saveSummaryEdit(MarkdownEdit(await d.repo.originalSummary('s'), '# Custom\n\n- [ ] Call\n\nKeep me.'));
    await d.sender.syncOnce();
    await d.receiver.syncOnce();
    final task = (await d.remote.originalSummary('s')).todos.single;
    // A pre-editor client only writes the task row.
    await d.remote.db.update(d.remote.db.actionItems).replace(task.copyWith(
      body: 'Call again', done: true, updatedAt: task.updatedAt + 100, dirty: true,
    ));
    await d.receiver.syncOnce();
    await d.sender.syncOnce();
    final result = await d.repo.originalSummary('s');
    expect(result.complete, isTrue);
    expect(result.content.markdown, '# Custom\n\n- [x] Call again\n\nKeep me.');
    await d.sender.syncOnce();
    await d.receiver.syncOnce();
    expect((await d.remote.originalSummary('s')).complete, isTrue);
  });

  test('offline edits retain both versions and resolving the conflict syncs once', () async {
    final d = devices();
    await d.repo.insertSummary(SummariesCompanion.insert(id: 's', title: 'Example', createdAt: 1, updatedAt: 1));
    await d.sender.syncOnce();
    await d.receiver.syncOnce();
    await d.repo.saveSummaryEdit(MarkdownEdit(await d.repo.originalSummary('s'), '# Example\nA'));
    await d.remote.saveSummaryEdit(MarkdownEdit(await d.remote.originalSummary('s'), '# Example\nB'));
    await d.sender.syncOnce();
    await d.receiver.syncOnce();
    await d.sender.syncOnce();
    final edits = await d.repo.watchSummaryEdits('s').first;
    expect(edits.map((e) => e.markdown), unorderedEquals(['# Example\nA', '# Example\nB']));
    final current = await d.repo.originalSummary('s');
    final other = conflictingEdits(current.summary, edits).single;
    expect(other.markdown, isNot(current.content.markdown));
    await d.repo.saveSummaryEdit(MarkdownEdit(current, '# Example\nMerged'), extra: {
      'resolvedEdits': [other.id],
    });
    await d.sender.syncOnce();
    await d.receiver.syncOnce();
    final active = (await d.remote.summary('s'))!;
    expect(conflictingEdits(active, await d.remote.watchSummaryEdits('s').first), isEmpty);
    await d.repo.updateSummary('s', const SummariesCompanion(deleted: Value(true)));
    await d.sender.syncOnce();
    await d.receiver.syncOnce();
    expect(await d.remote.watchSummaryEdits('s').first, isEmpty);
  });

  test('edited memory, removed and manual to-dos reach a second device with the original summary', () async {
    final (:sender, :receiver, :repo, :remote, cloud: _) = devices();
    final project = await repo.createProject('Test project');
    await repo.insertSummary(SummariesCompanion.insert(
      id: 's',
      projectId: Value(project),
      title: 'Test summary',
      suggestions: Value(MemorySuggestion.encodeList([
        MemorySuggestion(kind: 'add', section: 'People', text: 'Sam leads design'),
      ])),
      createdAt: 1,
      updatedAt: 1,
    ));
    for (final id in ['remove', 'keep']) {
      await repo.insertActionItem(ActionItemsCompanion.insert(
        id: id,
        projectId: Value(project),
        summaryId: const Value('s'),
        body: id,
        createdAt: 1,
        updatedAt: 1,
      ));
    }
    await sender.syncOnce();
    await receiver.syncOnce();
    final original = (await remote.watchSummary('s').first)!;
    expect(MemorySuggestion.decodeList(original.suggestions).single.status, 'pending');
    expect(await remote.watchActionItems(summaryId: 's').first, hasLength(2));

    await repo.acceptSuggestions('s', [0], editedText: 'Sam leads research');
    await repo.deleteActionItem('remove');
    final manual = (await repo.createActionItem('Review draft', projectId: project, owner: 'Sam', due: 'Friday'))!;
    await sender.syncOnce();
    await receiver.syncOnce();
    final summary = (await remote.watchSummary('s').first)!;
    final suggestion = MemorySuggestion.decodeList(summary.suggestions).single;
    expect(suggestion.status, 'accepted');
    expect(suggestion.text, 'Sam leads research');
    final memory = await remote.currentMemory(project);
    expect(memory, contains('Sam leads research'));
    expect(memory, isNot(contains('Sam leads design')));
    final remaining = await remote.watchActionItems(summaryId: 's').first;
    expect(remaining.single.id, 'keep');
    expect(remaining.single.done, isFalse);
    final projectTodos = await remote.watchActionItems(projectId: project).first;
    expect(projectTodos.map((t) => t.id), unorderedEquals(['keep', manual]));
    final added = projectTodos.singleWhere((t) => t.id == manual);
    expect(added.summaryId, isNull);
    expect(added.body, 'Review draft');
    expect(added.owner, 'Sam');
    expect(added.due, 'Friday');
    expect(added.dirty, isFalse);
    expect((await remote.watchActionItems(openOnly: true).first).map((t) => t.id), unorderedEquals(['keep', manual]));
  });

  test('legacy summaries gain independent translations and a revoked share stays retired across devices', () async {
    final (:sender, :receiver, :repo, :remote, :cloud) = devices();
    await repo.insertSummary(SummariesCompanion.insert(id: 's', title: '原文', createdAt: 1, updatedAt: 1));
    await sender.syncOnce();
    // Simulate a summary uploaded by a client before schema version 6.
    final fields = cloud.values.single['fields'] as Json;
    fields.remove('language');
    fields.remove('pending_actions');
    await receiver.syncOnce();
    final original = await remote.originalSummary('s');
    expect(original.summary.language, '');
    expect(original.summary.pendingActions, '[]');
    expect(original.summary.title, '原文');

    // Both devices work offline on the same summary before either uploads.
    const en = Lang('en', 'English');
    const ko = Lang('ko', '한국어');
    final source = await repo.originalSummary('s');
    await repo.saveTranslation(source, en, source.encodeTranslation(SummaryContent(title: 'Notes'), const {}));
    await remote.saveTranslation(original, ko, original.encodeTranslation(SummaryContent(title: '회의록'), const {}));
    await repo.saveShare(
      SummaryShare(
        id: 'link',
        summaryId: 's',
        language: en.encode(),
        payload: 'synthetic-ciphertext',
        revision: 1,
        expiresAt: 0,
        protected: true,
        revoking: false,
        updatedAt: 2,
        deleted: false,
        dirty: true,
      ),
    );
    await sender.syncOnce();
    await receiver.syncOnce();
    await sender.syncOnce();
    for (final device in [repo, remote]) {
      final copies = await device.watchSummaryTranslations('s').first;
      expect(copies.every((t) => !t.dirty), isTrue);
      expect(
        {for (final t in copies) t.language: SummaryVersion.saved(source.summary, const [], t)?.content.title},
        {en.encode(): 'Notes', ko.encode(): '회의록'},
      );
      final share = (await device.activeShares()).single;
      expect(share.payload, 'synthetic-ciphertext');
      expect(share.language, en.encode());
      expect(share.protected, isTrue);
      expect(share.dirty, isFalse);
    }

    await repo.changeShare('link', const SummarySharesCompanion(revoking: Value(true)));
    await sender.syncOnce();
    await remote.changeShare('link', const SummarySharesCompanion(expiresAt: Value(9999999999999)));
    await receiver.syncOnce();
    expect((await remote.activeShares()).single.revoking, isTrue);
    await repo.retireShare('link');
    await sender.syncOnce();
    final tombstone = await db.select(db.summaryShares).getSingle();
    expect(tombstone.deleted, isTrue);
    expect(tombstone.payload, isEmpty);
    // Simulate a disconnected device with a fast clock and an outstanding edit.
    await remote.db
        .update(remote.db.summaryShares)
        .write(
          SummarySharesCompanion(
            revision: const Value(2),
            updatedAt: Value(tombstone.updatedAt + 10000),
            dirty: const Value(true),
          ),
        );
    expect((await receiver.syncOnce()).pushed, 0);
    expect(await remote.db.select(remote.db.summaryShares).getSingle(), tombstone);
    expect(await remote.activeShares(), isEmpty);
    expect(cloud.values.singleWhere((doc) => doc['name'].endsWith('/summary_shares/link'))['fields']['payload'], {
      'stringValue': '',
    });
  });

  test('sync never uploads partial text and only an accepted deletion clears it', () async {
    final repo = Repo(db, createAudioStore(db));
    for (final id in ['a', 'b']) {
      await addLocal(id);
      await repo.saveRefineCheckpoint(id, RefineCheckpoint(
        audioPath: '/test.wav',
        pcmBytes: 64000,
        chunkMs: 1000,
        model: 'test',
        languageCodes: const [],
        vocabulary: const [],
        completed: 1,
        segments: [Segment(startMs: 0, endMs: 1000, text: 'private draft')],
      ));
    }
    final a = _doc('a', 6)..['fields']['deleted']['booleanValue'] = true;
    final b = _doc('b', 4)..['fields']['deleted']['booleanValue'] = true;
    await sync((action, body) {
      expect(jsonEncode(body), isNot(contains('private draft')));
      return switch (action) {
        'batchGet' => _reply([{'missing': '$_collection/a'}, {'missing': '$_collection/b'}]),
        'commit' => _reply({}),
        _ => _page([a, b]),
      };
    }).syncOnce();
    expect((await repo.recording('a'))!.deleted, isTrue);
    expect(await repo.refineCheckpoint('a'), isNull);
    expect((await repo.recording('b'))!.deleted, isFalse);
    expect((await repo.refineCheckpoint('b'))!.segments.single.text, 'private draft');
  });

  test('closing a session rejects a late download before applying it', () async {
    late FirestoreSync engine;
    engine = sync((action, body) {
      engine.close();
      return _page([_doc('a', 5)]);
    });
    await expectLater(engine.syncOnce(), throwsA(isA<AuthException>()));
    expect(await db.select(db.recordings).get(), isEmpty);
  });

  test('persistent conflicts stop retrying and keep the edit queued', () async {
    await addLocal('a');
    var commits = 0;
    final engine = sync((action, body) {
      if (action == 'batchGet') {
        return _reply([
          {'missing': '$_collection/a'},
        ]);
      }
      if (action == 'commit') {
        if (++commits > 5) fail('unbounded retries');
        return _reply({
          'error': {'status': 'ALREADY_EXISTS'},
        }, 409);
      }
      return _page([]);
    });
    await expectLater(engine.syncOnce(), throwsException);
    expect(commits, inInclusiveRange(2, 5));
    expect((await db.select(db.recordings).getSingle()).dirty, isTrue);
  });

  test('a local edit while uploading survives acknowledgement and pull', () async {
    await addLocal('a');
    await sync((action, body) async {
      if (action == 'batchGet') {
        return _reply([
          {'missing': '$_collection/a'},
        ]);
      }
      if (action == 'commit') {
        await db.update(db.recordings).write(const RecordingsCompanion(title: Value('edited in the same millisecond')));
        return _reply({});
      }
      return _page([_doc('a', 9)]);
    }).syncOnce();
    final local = await db.select(db.recordings).getSingle();
    expect(local.title, 'edited in the same millisecond');
    expect(local.dirty, isTrue);
    expect(local.updatedAt, greaterThan(5));
  });

  test('upgrade rescans missing rows, pages by document name, then finds late offline uploads', () async {
    await db.into(db.localKv).insert(LocalKvCompanion.insert(key: 'cursor:alice:recordings', value: '9999999'));
    final docs = [for (var i = 100; i < 701; i++) _doc('$i', 500000)];
    var page = 0;
    var secondSync = false;
    var serverQuery = false;
    final engine = sync((action, body) {
      expect(action, 'runQuery');
      final q = body['structuredQuery'];
      final fields = [for (final order in q['orderBy']) order['field']['fieldPath']];
      expect(fields.last, '__name__');
      final lowerBound = q['where']['fieldFilter']['value'];
      if (fields.first == 'synced_at') {
        serverQuery = true;
        expect(DateTime.parse(lowerBound['timestampValue']).isAfter(DateTime.utc(2026)), isTrue);
        return _page([_doc('late', 100, stamp: '2026-12-12T11:00:01.000Z')]);
      }
      expect(fields.first, 'updated_at');
      expect(lowerBound['integerValue'], secondSync ? '380000' : '0');
      if (page > 0) {
        expect(body['readTime'], _time);
        final cursor = q['startAt'];
        expect(cursor['before'], isFalse);
        expect(cursor['values'], [
          {'integerValue': '500000'},
          {'referenceValue': docs[page * 300 - 1]['name']},
        ]);
      }
      return _page(docs.skip(page++ * 300).take(300).toList());
    });
    await engine.syncOnce();
    expect(page, 3);
    expect(await db.select(db.recordings).get(), hasLength(601));
    secondSync = true;
    page = 0;
    await engine.syncOnce();
    expect(page, 3);
    expect(serverQuery, isTrue);
    expect(await db.select(db.recordings).get(), hasLength(602));
  });
}

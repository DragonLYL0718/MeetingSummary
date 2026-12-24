import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show StringExpressionOperators, Value, driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:meeting_summary/audio/audio_store_web.dart';
import 'package:meeting_summary/core/voice.dart';
import 'package:meeting_summary/data/database.dart';
import 'package:meeting_summary/data/repo.dart';
import 'package:meeting_summary/data/voice_store.dart';
import 'package:meeting_summary/sync/firebase_auth.dart';
import 'package:meeting_summary/sync/firestore_sync.dart';

const _alice = VoicePerson(id: 'p1', name: 'Example', projects: {'work'});
const _other = VoicePerson(id: 'p2', name: 'Example', projects: {'home'}, global: true);
const _passphrase = 'synthetic passphrase only';

class _Storage extends Fake implements FlutterSecureStorage {
  final values = <String, String>{};
  bool unavailable = false;

  @override
  dynamic noSuchMethod(Invocation call) {
    if (unavailable) throw StateError('Device storage unavailable');
    final key = call.namedArguments[#key] as String;
    switch (call.memberName) {
      case #read:
        return Future<String?>.value(values[key]);
      case #write:
        values[key] = call.namedArguments[#value] as String;
        return Future<void>.value();
      case #delete:
        values.remove(key);
        return Future<void>.value();
      default:
        return super.noSuchMethod(call);
    }
  }
}

Future<String> _installation() async => 'installation-one';

VoiceSample _sample(String id, [String person = 'p1']) => VoiceSample(
  id: id,
  personId: person,
  model: 'synthetic-model',
  vector: [0.123456789, 0.7],
  createdAt: 1,
  recordingId: 'source-recording',
  startMs: 1000,
  endMs: 2000,
);

class _Auth extends FirebaseAuthRest {
  _Auth() : super('synthetic-key') {
    user = FirebaseUser(uid: 'a', email: 'a@example.org', refreshToken: 'synthetic-refresh');
  }

  @override
  Future<String> idToken() async => 'fake-token';
}

// This fake server retains the wire format so accidental data leaks are visible.
class _Cloud {
  final docs = <String, Map<String, dynamic>>{};

  FirestoreSync connect(Repo repo) {
    final auth = _Auth();
    addTearDown(auth.close);
    final engine = FirestoreSync(
      db: repo.db,
      reconcileVoices: repo.removeRetiredEncryptedSamples,
      auth: auth,
      projectId: 'test',
      client: MockClient((request) async {
        final body = jsonDecode(request.body);
        http.Response reply(Object data) => http.Response(jsonEncode(data), 200);
        switch (request.url.path.split(':').last) {
          case 'batchGet':
            return reply([
              for (final String id in body['documents'])
                if (docs[id] case final doc?) {'found': doc} else {'missing': id},
            ]);
          case 'commit':
            for (final write in body['writes']) {
              final doc = write['update'] as Map<String, dynamic>;
              docs[doc['name']] = {...doc, 'updateTime': '2026-01-01T00:00:00.000Z'};
            }
            return reply({});
          case 'runQuery':
            final collection = body['structuredQuery']['from'].single['collectionId'];
            return reply([
              for (final entry in docs.entries)
                if (entry.key.contains('/$collection/')) {'document': entry.value},
            ]);
          default:
            fail('Unexpected request');
        }
      }),
    );
    addTearDown(engine.close);
    return engine;
  }
}

void main() {
  Repo create({NativeDatabase? connection}) {
    final db = AppDatabase(connection ?? NativeDatabase.memory());
    addTearDown(db.close);
    return Repo(db, createAudioStore(db));
  }

  setUp(() {
    final previous = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    addTearDown(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = previous);
  });

  test('v4 upgrade preserves local data and adds empty profile and ciphertext tables', () async {
    final repo = create(
      connection: NativeDatabase.memory(
        setup: (sqlite) {
          sqlite.execute('CREATE TABLE local_kv (key TEXT PRIMARY KEY, value TEXT NOT NULL)');
          sqlite.execute("INSERT INTO local_kv VALUES ('library_owner', 'local')");
          sqlite.execute('PRAGMA user_version = 4');
        },
      ),
    );
    expect((await repo.voices()).people, isEmpty);
    expect(await repo.kv('library_owner'), 'local');
    expect((await repo.voices()).hasVault, isFalse);
  });

  test('deleting selected samples preserves names, remaining samples and unrelated local data', () async {
    final repo = create();
    await repo.setKv('unrelated', 'keep');
    await repo.savePerson(_alice);
    await repo.savePerson(_other);
    await repo.addVoiceSample(_sample('a'));
    await repo.addVoiceSample(_sample('b'));
    await repo.addVoiceSample(_sample('c'));
    await repo.addVoiceSample(_sample('d', 'p2'));
    final library = await repo.voices();
    expect(library.samples, hasLength(4));
    expect(library.people, hasLength(2));
    expect(library.unlocked, isFalse);
    final changed = repo.watchVoices().firstWhere((value) => value.samples.length == 2);
    await repo.deleteVoiceSamples({'a', 'c'});
    expect((await changed).samples.map((s) => s.id), unorderedEquals(['b', 'd']));
    await repo.deleteVoiceSamples({'b', 'a'});
    expect((await repo.voices()).samples.single.id, 'd');
    expect((await repo.voices()).names, {'p1': 'Example', 'p2': 'Example'});
    expect(await repo.kv('unrelated'), 'keep');
  });

  test('merges preserve references and project restrictions, deletion keeps the transcript', () async {
    final repo = create();
    final db = repo.db;
    await repo.savePerson(_alice);
    await repo.savePerson(_other.copyWith(name: 'Target'));
    await repo.addVoiceSample(_sample('a'));
    await repo.addVoiceSample(_sample('b', 'p2'));
    await repo.insertRecording(
      RecordingsCompanion.insert(id: 'r', title: 'Test', startedAt: 1, createdAt: 1, updatedAt: 1),
    );
    await repo.saveTranscript(
      id: 't',
      recordingId: 'r',
      kind: 'refined',
      model: 'test',
      segments: '[{"pid":"p1","auto":true,"t":"Hello","extra":5}]',
      plainText: 'Hello',
    );
    await db.update(db.transcripts).write(const TranscriptsCompanion(dirty: Value(false)));
    await repo.mergePeople('p1', 'p2');
    final merged = await repo.voices();
    expect(merged.people.single.projects, {'work', 'home'});
    expect(merged.people.single.global, isFalse);
    expect(merged.names['p1'], 'Target');
    expect(merged.samples.map((s) => s.personId), ['p2', 'p2']);
    final transcript = (await repo.bestTranscript('r'))!;
    expect(transcript.dirty, isTrue);
    expect(jsonDecode(transcript.segments).single['pid'], 'p2');
    await expectLater(repo.savePerson(_alice), throwsStateError);
    await repo.deletePerson('p2');
    expect((await repo.voices()).samples, isEmpty);
    expect((await repo.voices()).people, isEmpty);
    expect(jsonDecode((await repo.bestTranscript('r'))!.segments).single, {'t': 'Hello', 'extra': 5});
    expect(await db.select(db.localKv).get(), isEmpty);
  });

  test('remote merges redirect local samples and removing a person erases only their samples', () async {
    final a = create(), b = create();
    final cloud = _Cloud();
    final sender = cloud.connect(a), receiver = cloud.connect(b);
    await a.savePerson(_alice);
    await a.savePerson(_other);
    await sender.syncOnce();
    await receiver.syncOnce();
    await b.addVoiceSample(_sample('local-only'));
    await b.setKv('unrelated', 'keep');
    await a.mergePeople('p1', 'p2');
    await sender.syncOnce();
    await receiver.syncOnce();
    expect((await b.voices()).samples.single.personId, 'p2');
    await a.deletePerson('p2');
    await sender.syncOnce();
    await receiver.syncOnce();
    expect((await b.voices()).samples, isEmpty);
    expect(await b.kv('voice:sample:local-only'), isNull);
    expect(await b.kv('unrelated'), 'keep');
  });

  test('late transcript uploads lose only assignments to known deleted people on both devices', () async {
    final a = create(), b = create();
    final cloud = _Cloud();
    final sender = cloud.connect(a), receiver = cloud.connect(b);
    await a.savePerson(_alice);
    await sender.syncOnce();
    await receiver.syncOnce();
    await a.deletePerson(_alice.id);
    await sender.syncOnce();

    // B still knows Alice, but the other profile may simply not have arrived yet.
    final person = (await b.voices()).people.single;
    const first = {'sg': 0, 't': 'Hello', 'tr': 'Bonjour', 'extra': 5};
    const pending = {'sg': 1, 't': 'Hi', 'pid': 'pending', 'auto': true};
    await b.insertRecording(
      RecordingsCompanion.insert(id: 'r', title: 'Test', startedAt: 1, createdAt: 1, updatedAt: 1),
    );
    await b.saveTranscript(
      id: 't',
      recordingId: 'r',
      kind: 'refined',
      model: 'test',
      segments: jsonEncode([{...first, 'pid': person.id, 'auto': true}, pending]),
      plainText: 'Hello\nHi',
    );
    await receiver.syncOnce();
    expect(jsonDecode((await b.bestTranscript('r'))!.segments), [first, pending]);
    await sender.syncOnce();
    expect(jsonDecode((await a.bestTranscript('r'))!.segments), [first, pending]);
  });

  test(
    'sync carries names by default and encrypted samples only after setup, deletes win over stale uploads',
    () async {
      final a = create(), b = create();
      final cloud = _Cloud();
      final sender = cloud.connect(a), receiver = cloud.connect(b);
      await a.savePerson(_alice);
      await a.addVoiceSample(_sample('remove'));
      await sender.syncOnce();
      await receiver.syncOnce();
      expect((await b.voices()).people.single.name, 'Example');
      expect((await b.voices()).samples, isEmpty);
      expect(cloud.docs.keys.single, endsWith('/voice_profiles/p1'));

      await a.unlockVoices(_passphrase);
      await a.addVoiceSample(_sample('keep'));
      expect((await a.voices()).samples, hasLength(2));
      expect(await a.kv('voice:sample:remove'), isNull);
      await sender.syncOnce();
      final payload = jsonEncode(cloud.docs);
      for (final privateText in [_passphrase, '0.123456789', 'synthetic-model', 'source-recording', 'vector']) {
        expect(payload, isNot(contains(privateText)));
      }
      await receiver.syncOnce();
      final locked = await b.voices();
      expect(locked.hasLockedVault, isTrue);
      expect(locked.hasVault, isTrue);
      expect(locked.samples, isEmpty);
      await expectLater(b.deletePerson('p1'), throwsStateError);
      await expectLater(b.deleteVoiceSamples({'keep'}), throwsStateError);
      await expectLater(b.unlockVoices('other passphrase'), throwsStateError);
      expect((await b.voices()).unlocked, isFalse);
      expect(jsonEncode(cloud.docs), payload);
      await b.unlockVoices(_passphrase);
      final unsealed = await b.voices();
      expect(unsealed.hasLockedVault, isFalse);
      expect(unsealed.samples.map((s) => s.id), unorderedEquals(['keep', 'remove']));
      expect(unsealed.samples.first.vector, _sample('keep').vector);
      expect(unsealed.samples.first.recordingId, 'source-recording');
      // A database alone cannot unlock samples without this device's credentials.
      final reopened = Repo(b.db, createAudioStore(b.db));
      expect((await reopened.voices()).samples, isEmpty);
      expect((await reopened.voices()).hasLockedVault, isTrue);

      await a.deleteVoiceSamples({'remove'});
      await sender.syncOnce();
      final removed = cloud.docs.entries.singleWhere((e) => e.key.endsWith('/encrypted_voices/sample:remove'));
      expect(removed.value['fields']['deleted']['booleanValue'], isTrue);
      expect(removed.value['fields']['payload']['stringValue'], isEmpty);

      // Simulate an old device with a clock ahead and a stale upload queued.
      await (b.db.update(b.db.encryptedVoices)..where((r) => r.id.equals('sample:remove'))).write(
        EncryptedVoicesCompanion(dirty: const Value(true), updatedAt: Value(nowMs() + 100000)),
      );
      await receiver.syncOnce();
      expect((await b.voices()).samples.single.id, 'keep');
      await b.addVoiceSample(_sample('remove'));
      expect((await b.voices()).samples.single.id, 'keep');
      await b.deleteVoiceSamples({'keep'});
      await receiver.syncOnce();
      await sender.syncOnce();
      expect((await a.voices()).samples, isEmpty);

      final relocked = b.watchVoices().firstWhere((library) => library.hasLockedVault);
      await b.lockVoices();
      expect((await relocked).unlocked, isFalse);
      await b.addVoiceSample(_sample('offline'));
      await receiver.syncOnce();
      expect(jsonEncode(cloud.docs), isNot(contains('offline')));
      expect((await b.voices()).samples.single.id, 'offline');
    },
    timeout: const Timeout(Duration(minutes: 3)),
  );

  test('late encrypted samples of deleted people are erased on sync or unlock', () async {
    final a = create(), b = create();
    final cloud = _Cloud();
    final sender = cloud.connect(a), receiver = cloud.connect(b);
    await a.savePerson(_alice);
    await a.savePerson(_other);
    await a.savePerson(const VoicePerson(id: 'p3', name: 'Keep'));
    await a.unlockVoices(_passphrase);
    await a.addVoiceSample(_sample('keep', 'p3'));
    await sender.syncOnce();
    await receiver.syncOnce();
    await b.unlockVoices(_passphrase);

    Map<String, dynamic> fields(String id) =>
        cloud.docs.entries.singleWhere((e) => e.key.endsWith('/encrypted_voices/sample:$id')).value['fields'];
    await a.deletePerson('p1');
    await sender.syncOnce();
    await b.addVoiceSample(_sample('late'));
    await receiver.syncOnce();
    expect(fields('late')['deleted']['booleanValue'], isTrue);
    expect(fields('late')['payload']['stringValue'], isEmpty);

    await a.deletePerson('p2');
    await sender.syncOnce();
    await b.addVoiceSample(_sample('locked', 'p2'));
    await b.lockVoices();
    await receiver.syncOnce();
    expect(fields('locked')['deleted']['booleanValue'], isFalse);
    await b.unlockVoices(_passphrase);
    await receiver.syncOnce();
    expect(fields('locked')['deleted']['booleanValue'], isTrue);
    expect(fields('locked')['payload']['stringValue'], isEmpty);
    expect(fields('keep')['deleted']['booleanValue'], isFalse);
    expect((await b.voices()).samples.single.id, 'keep');

    // A damaged copy must not suppress the valid sample or authorize erasure.
    await b.db
        .into(b.db.encryptedVoices)
        .insert(
          EncryptedVoicesCompanion.insert(
            id: 'sample:damaged',
            payload: fields('keep')['payload']['stringValue'],
            updatedAt: 1,
            dirty: const Value(false),
          ),
        );
    expect((await b.voices()).samples.single.id, 'keep');
    expect(await b.removeRetiredEncryptedSamples(), isFalse);
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('only the same account and installation can reopen a saved unlock offline', () async {
    final storage = _Storage();
    final a = create();
    Future<Repo> reopen({String owner = 'account-a', String installation = 'installation-one'}) async {
      final repo = Repo(a.db, a.audio);
      await repo.restoreVoiceUnlock(owner, storage: storage, installationId: () async => installation);
      return repo;
    }

    await a.restoreVoiceUnlock('account-a', storage: storage, installationId: _installation);
    expect((await a.voices()).hasVault, isFalse);
    expect(storage.values, isEmpty);
    await a.savePerson(_alice);
    await a.addVoiceSample(_sample('saved'));
    await a.unlockVoices(_passphrase);
    expect((await a.voices()).remembered, isTrue);
    final box = (await a.kv('voice:unlock:v1'))!;
    final wrappingKey = storage.values.values.single;
    expect('$box$wrappingKey', isNot(contains(_passphrase)));
    final cloud = _Cloud();
    await cloud.connect(a).syncOnce();
    for (final secret in [box, wrappingKey, 'voice:unlock', _passphrase]) {
      expect(jsonEncode(cloud.docs), isNot(contains(secret)));
    }

    // Keychain survives a clean install, but the local bundle does not.
    final fresh = create();
    await cloud.connect(fresh).syncOnce();
    await fresh.restoreVoiceUnlock('account-a', storage: storage, installationId: _installation);
    expect((await fresh.voices()).hasLockedVault, isTrue);
    // A desktop replacement may keep both the database and secure storage.
    expect((await (await reopen(installation: 'new-install')).voices()).unlocked, isFalse);
    expect((await (await reopen(owner: 'account-b')).voices()).unlocked, isFalse);
    await a.setKv('voice:unlock:v1', 'damaged');
    expect((await (await reopen()).voices()).unlocked, isFalse);
    await a.setKv('voice:unlock:v1', box);

    final table = a.db.encryptedVoices;
    final header = await (a.db.select(table)..where((v) => v.id.like('key:%'))).getSingle();
    await (a.db.update(table)..where((v) => v.id.equals(header.id))).write(
      const EncryptedVoicesCompanion(payload: Value('damaged')),
    );
    expect((await (await reopen()).voices()).unlocked, isFalse);
    await a.db.update(table).replace(header);

    storage.unavailable = true;
    final fallback = await reopen();
    expect((await fallback.voices()).hasLockedVault, isTrue);
    await fallback.addVoiceSample(_sample('pending'));
    storage.unavailable = false;
    final restored = await reopen();
    final library = await restored.voices();
    expect(library.remembered, isTrue);
    expect(library.samples.map((s) => s.id), unorderedEquals(['saved', 'pending']));
    expect(await restored.kv('voice:sample:pending'), isNull);
    await restored.addVoiceSample(_sample('after'));
    expect(await restored.kv('voice:sample:after'), isNull);
    expect((await (await reopen()).voices()).samples, hasLength(3));

    // A lock must win over a restore still waiting for the OS, even if
    // Keychain refuses deletion after returning the wrapping key.
    final delayed = Repo(a.db, a.audio);
    final reading = Completer<void>();
    final release = Completer<String>();
    final restoring = delayed.restoreVoiceUnlock('account-a', storage: storage, installationId: () {
      reading.complete();
      return release.future;
    });
    await reading.future;
    storage.unavailable = true;
    await delayed.lockVoices();
    release.complete(await _installation());
    await restoring;
    expect((await delayed.voices()).unlocked, isFalse);
    storage.unavailable = false;
    expect(storage.values.values.single, wrappingKey);
    expect(await delayed.kv('voice:unlock:v1'), isNull);
    expect((await (await reopen()).voices()).hasLockedVault, isTrue);
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('storage failures allow session access without persisting a passphrase', () async {
    final storage = _Storage()..unavailable = true;
    final repo = create();
    await repo.restoreVoiceUnlock('account-a', storage: storage, installationId: _installation);
    await repo.unlockVoices(_passphrase);
    final library = await repo.voices();
    expect(library.unlocked, isTrue);
    expect(library.remembered, isFalse);
    expect(await repo.kv('voice:unlock:v1'), isNull);
    expect(storage.values, isEmpty);
    await repo.lockVoices();
    expect((await repo.voices()).hasLockedVault, isTrue);
  }, timeout: const Timeout(Duration(minutes: 3)));

  test('concurrent initial setup retains both sets of encrypted voiceprints', () async {
    final a = create(), b = create();
    final storage = _Storage();
    Future<void> restore(Repo repo) =>
        repo.restoreVoiceUnlock('account-a', storage: storage, installationId: _installation);
    await restore(a);
    final cloud = _Cloud();
    final sender = cloud.connect(a), receiver = cloud.connect(b);
    await a.savePerson(_alice);
    await b.savePerson(_alice);
    await a.addVoiceSample(_sample('one'));
    await b.addVoiceSample(_sample('two'));
    await Future.wait([a.unlockVoices(_passphrase), b.unlockVoices('different test phrase')]);

    await sender.syncOnce();
    await receiver.syncOnce();
    await sender.syncOnce();
    expect((await a.voices()).samples.single.id, 'one');
    expect((await a.voices()).hasLockedVault, isTrue);
    expect((await b.voices()).samples.single.id, 'two');
    final partial = Repo(a.db, a.audio);
    await restore(partial);
    expect((await partial.voices()).hasLockedVault, isTrue);
    expect((await partial.voices()).samples.single.id, 'one');
    await expectLater(a.deletePerson('p1'), throwsStateError);
    await a.unlockVoices('different test phrase');
    expect((await a.voices()).hasLockedVault, isFalse);
    expect((await a.voices()).samples.map((s) => s.id), unorderedEquals(['one', 'two']));
    final both = Repo(a.db, a.audio);
    await restore(both);
    expect((await both.voices()).hasLockedVault, isFalse);
    expect((await both.voices()).samples.map((s) => s.id), unorderedEquals(['one', 'two']));
    await a.deletePerson('p1');
    await sender.syncOnce();
    await receiver.syncOnce();
    expect((await b.voices()).samples, isEmpty);
    expect((await b.voices()).people, isEmpty);
    final lockedInOtherTab = a.watchVoices().firstWhere((library) => !library.unlocked);
    await both.lockVoices();
    expect((await lockedInOtherTab).hasLockedVault, isTrue);
    expect(storage.values, isEmpty);
    expect(await both.kv('voice:unlock:v1'), isNull);
  }, timeout: const Timeout(Duration(minutes: 3)));
}

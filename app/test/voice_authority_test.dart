import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:meeting_summary/audio/audio_store_web.dart';
import 'package:meeting_summary/core/voice.dart';
import 'package:meeting_summary/data/database.dart';
import 'package:meeting_summary/data/libraries.dart';
import 'package:meeting_summary/data/repo.dart';
import 'package:meeting_summary/data/voice_store.dart';
import 'package:meeting_summary/state/voice_authority.dart';
import 'package:meeting_summary/sync/device_login.dart';
import 'package:meeting_summary/sync/firebase_auth.dart';
import 'package:meeting_summary/sync/firestore_rules.dart';
import 'package:meeting_summary/sync/firestore_sync.dart';
import 'package:meeting_summary/sync/voice_transfer.dart';

class _Auth extends FirebaseAuthRest {
  _Auth(String uid, String project) : super('test', projectId: project) {
    user = FirebaseUser(uid: uid, email: '$uid@example.org', refreshToken: 'test-refresh');
  }

  @override
  Future<String> idToken() async => 'test-token';
}

class _Store extends Fake implements FlutterSecureStorage {
  final values = <String, String>{};
  bool unavailable = false;

  @override
  dynamic noSuchMethod(Invocation call) {
    if (unavailable) throw StateError('unavailable');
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

typedef _Json = Map<String, dynamic>;
typedef _Device = ({Repo repo, VoiceAuthority service, _Store store, _Auth auth, FirestoreSync sync});

const _person = VoicePerson(id: 'test-p', name: 'Demo');
VoiceSample _sample(String id) => VoiceSample(
  id: id,
  personId: _person.id,
  model: 'synthetic-voice-model',
  vector: const [0.123456, 0.9],
  createdAt: 123,
);

class _Cloud {
  final docs = <String, _Json>{};
  int now = 1700000000000;
  int version = 0;
  bool loseReply = false;
  Future<void> Function()? beforeCommit;
  late final passkey = List.generate(32, (i) => i + 1);

  Future<http.Response> respond(http.Request request) async {
    expect(request.headers['Authorization'], 'Bearer test-token');
    final path = request.url.path;
    final body = request.body.isEmpty ? <String, dynamic>{} : jsonDecode(request.body) as _Json;
    final params = request.url.queryParameters;
    http.Response reply(Object value, [int status = 200]) =>
        http.Response.bytes(utf8.encode(jsonEncode(value)), status);
    if (path.contains('/voiceVaults/')) {
      switch (request.method) {
        case 'GET':
          return docs.containsKey(path) ? reply(docs[path]!) : reply({}, 404);
        case 'POST':
          final id = '$path/${params['documentId']}';
          if (docs.containsKey(id)) return reply({}, 409);
          docs[id] = body;
          return reply({});
        case 'DELETE':
          docs.remove(path);
          return reply({});
      }
    }
    switch (path.split(':').last) {
      case 'batchGet':
        return reply([
          for (final String id in body['documents'])
            if (docs[id] ?? docs['/v1/$id'] case final doc?) {'found': doc} else {'missing': id},
        ]);
      case 'commit':
        for (final write in body['writes']) {
          final doc = write['update'] as _Json;
          if (doc['name'].contains('/voiceVaults/')) {
            final key = "/v1/${doc['name']}";
            await beforeCommit?.call();
            final guard = write['currentDocument'] as _Json;
            if (docs[key] == null ? guard['exists'] != false : guard['updateTime'] != docs[key]!['updateTime']) {
              return reply({}, 409);
            }
            docs[key] = {...doc, 'updateTime': '${++version}'};
            if (loseReply) {
              loseReply = false;
              throw http.ClientException('Lost reply');
            }
            continue;
          }
          docs[doc['name']] = {...doc, 'updateTime': '2026-01-01T00:00:00.000Z'};
        }
        return reply({});
      case 'runQuery':
        final collection = body['structuredQuery']['from'].single['collectionId'];
        return reply([
          for (final e in docs.entries)
            if (e.key.split('/').reversed.elementAt(1) == collection) {'document': e.value},
        ]);
      default:
        fail('Unexpected request');
    }
  }

  Future<_Device> device({String uid = 'owner', String project = 'demo', _Device? reopen}) async {
    final auth = _Auth(uid, project);
    final db = reopen?.repo.db ?? AppDatabase(NativeDatabase.memory());
    if (reopen == null) addTearDown(db.close);
    final repo = Repo(db, createAudioStore(db));
    final store = reopen?.store ?? _Store();
    await repo.restoreVoiceUnlock(Libraries.account(project, uid), storage: store, installationId: () async => 'test');
    final service = VoiceAuthority(
      auth,
      repo,
      client: MockClient(respond),
      now: () => now,
      createPasskey: (scope) async => (credential: 'synthetic', secret: passkey),
      openPasskey: (scope, id) async {
        expect(id, 'synthetic');
        return passkey;
      },
    );
    final sync = FirestoreSync(
      db: db,
      auth: auth,
      projectId: project,
      client: MockClient(respond),
      activeVoiceKey: () => repo.voiceAccess?.active,
      reconcileVoices: repo.reconcileAccountVoices,
    );
    addTearDown(auth.close);
    addTearDown(sync.close);
    addTearDown(service.close);
    return (repo: repo, service: service, store: store, auth: auth, sync: sync);
  }
}

// Opt in with a local Firestore emulator loaded with firebase/firestore.rules.
// Never forward production credentials or allow a remote destination.
class _Emulator extends _Cloud {
  static const project = 'demo-voice-recovery';
  final uid = 'test-${DateTime.now().microsecondsSinceEpoch}';
  final client = http.Client();
  final int port;

  _Emulator(this.port) {
    now = DateTime.now().millisecondsSinceEpoch;
    addTearDown(client.close);
  }

  String _token() {
    String encode(Object data) => base64Url.encode(utf8.encode(jsonEncode(data))).replaceAll('=', '');
    final seconds = now ~/ 1000;
    final claims = encode({
      'iss': 'https://securetoken.google.com/$project',
      'aud': project,
      'iat': seconds,
      'exp': seconds + 3600,
      'auth_time': seconds,
      'user_id': uid,
      'sub': uid,
      'firebase': {'identities': {}, 'sign_in_provider': 'custom'},
    });
    return "${encode({'alg': 'none', 'typ': 'JWT'})}.$claims.";
  }

  @override
  Future<http.Response> respond(http.Request request) async {
    expect(request.url.path, startsWith('/v1/projects/$project/'));
    final local = request.url.replace(scheme: 'http', host: '127.0.0.1', port: port);
    final copy = http.Request(request.method, local)
      ..followRedirects = false
      ..headers['Content-Type'] = 'application/json'
      ..bodyBytes = request.bodyBytes;
    if (request.headers.containsKey('Authorization')) copy.headers['Authorization'] = 'Bearer ${_token()}';
    return http.Response.fromStream(await client.send(copy));
  }
}

void main() {
  final denied = throwsA(isA<AuthException>());
  setUp(() {
    final previous = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    addTearDown(() => driftRuntimeOptions.dontWarnAboutMultipleDatabases = previous);
  });

  const port = int.fromEnvironment('VOICE_FIRESTORE_EMULATOR_PORT');
  if (port != 0) {
    test('Firestore emulator: read-only access check matches the deployed capabilities', () async {
      final cloud = _Emulator(port);
      final auth = _Auth(cloud.uid, _Emulator.project);
      addTearDown(auth.close);
      final client = MockClient(cloud.respond);
      addTearDown(client.close);
      expect(await checkFirestoreRules(auth, client), FirestoreRulesStatus.compatible);
    });
    test('Firestore emulator: create, replicate, authorize, rotate, revoke and recover', () async {
      final cloud = _Emulator(port);
      Future<_Device> device() => cloud.device(uid: cloud.uid, project: _Emulator.project);
      final a = await device(), b = await device(), c = await device();
      await a.repo.savePerson(_person);
      await a.repo.addVoiceSample(_sample('local'));
      await a.service.setup(a.service.newRecoveryCode());
      await a.sync.syncOnce();
      await b.sync.syncOnce();
      expect((await b.repo.voices()).hasLockedVault, isTrue);
      final sender = VoiceTransfer(a.auth, client: MockClient(cloud.respond));
      final receiver = VoiceTransfer(b.auth, client: MockClient(cloud.respond));
      addTearDown(sender.close);
      addTearDown(receiver.close);
      final request = await receiver.request();
      expect(await receiver.receive(request), isNull);
      await sender.approve(sender.parse(request.code.text), a.service.exportGrant);
      final grant = (await receiver.receive(request))!;
      await b.service.acceptGrant(grant);
      expect((await b.repo.voices()).samples.single.id, 'local');
      await expectLater(c.service.acceptGrant(grant), denied);
      await http.runWithClient(() async {
        final offer = await LoginOffer.start(a.auth, _Emulator.project);
        final login = await LoginRequest.claim(LoginCode.parse(offer.code.encode()));
        final claim = (await offer.claim())!;
        expect(claim.confirm, login.confirm);
        expect(claim.voiceCapable, isTrue);
        await offer.approve(
          claim.pub,
          LoginGrant(user: a.auth.user!, voiceGrant: await a.service.exportGrant(claim.device)),
        );
        final approved = (await login.poll())!;
        await c.service.acceptGrant(approved.voiceGrant!);
        await login.finish(c.auth);
      }, () => MockClient(cloud.respond));
      expect(await a.service.devices(), hasLength(3));
      final id = (await b.service.devices()).singleWhere((v) => v.current).id;
      final code = a.service.newRecoveryCode();
      await a.service.rotate(code, revokeId: id);
      await a.sync.syncOnce();
      await expectLater(b.service.refresh(), denied);
      await c.service.refresh();
      await c.sync.syncOnce();
      expect((await c.repo.voices()).samples.single.id, 'local');
      await b.service.recover(code);
      await b.sync.syncOnce();
      expect((await b.repo.voices()).samples.single.id, 'local');
    });
  }

  test(
    'new vault survives a lost setup reply, offline restart and explicit recovery without exposing secrets',
    () async {
      final cloud = _Cloud()..loseReply = true;
      final a = await cloud.device();
      await a.repo.savePerson(_person);
      await a.repo.addVoiceSample(_sample('one'));
      final code = a.service.newRecoveryCode();
      expect(code, isNot(a.service.newRecoveryCode()));
      await a.service.setup(code);
      expect(a.service.authorized, isTrue);
      expect((await a.repo.voices()).remembered, isTrue);
      expect((await a.repo.voices()).managed, isTrue);
      expect(await a.repo.kv('voice:sample:one'), isNull);
      final restarted = await cloud.device(reopen: a);
      expect(restarted.service.authorized, isTrue);
      expect((await restarted.repo.voices()).samples.single.id, 'one');
      await restarted.sync.syncOnce();
      final payload = jsonEncode(cloud.docs);
      for (final secret in [
        code,
        'synthetic-voice-model',
        '0.123456',
        a.repo.voiceAccess!.seed,
        a.store.values.values.single,
        (await a.repo.kv('voice:unlock:v1'))!,
        for (final key in a.repo.openVoiceKeys.values) base64Url.encode(await key.extractBytes()).replaceAll('=', ''),
      ]) {
        expect(payload, isNot(contains(secret)));
      }
      await restarted.repo.lockVoices();
      final locked = await cloud.device(reopen: restarted);
      expect(locked.service.authorized, isFalse);
      await expectLater(locked.service.recover(locked.service.newRecoveryCode()), denied);
      await expectLater(locked.repo.unlockVoices('a synthetic old passphrase'), throwsStateError);
      await locked.service.recover(code.toLowerCase().replaceAll('-', ' '));
      expect((await locked.service.devices()).single.current, isTrue);
      expect((await locked.repo.voices()).samples.single.id, 'one');
    },
  );

  test('two simultaneous setups cannot replace each other, failed secure storage preserves the only copy', () async {
    final cloud = _Cloud();
    final a = await cloud.device(), b = await cloud.device();
    await a.repo.savePerson(_person);
    await a.repo.addVoiceSample(_sample('local'));
    a.store.unavailable = true;
    await expectLater(a.service.setup(a.service.newRecoveryCode()), throwsStateError);
    expect(cloud.docs, isEmpty);
    expect(await a.repo.kv('voice:sample:local'), isNotNull);
    a.store.unavailable = false;
    final ready = Completer<void>();
    var count = 0;
    cloud.beforeCommit = () {
      if (++count == 2) ready.complete();
      return ready.future;
    };
    Future<bool> setup(_Device d) async {
      try {
        await d.service.setup(d.service.newRecoveryCode());
        return true;
      } on AuthException {
        return false;
      }
    }

    expect(await Future.wait([setup(a), setup(b)]), unorderedEquals([true, false]));
    expect(a.service.authorized, !b.service.authorized);
    expect((await a.repo.voices()).samples.single.id, 'local');
    expect(cloud.version, 1);
  });

  test('a real QR transfer delivers a scoped single-use ticket, never a permanent key', () async {
    final cloud = _Cloud();
    final a = await cloud.device(), b = await cloud.device(), c = await cloud.device();
    await a.service.setup(a.service.newRecoveryCode());
    final sender = VoiceTransfer(a.auth, client: MockClient(cloud.respond));
    final receiver = VoiceTransfer(b.auth, client: MockClient(cloud.respond));
    addTearDown(sender.close);
    addTearDown(receiver.close);
    final request = await receiver.request();
    await sender.approve(sender.parse(request.code.text), a.service.exportGrant);
    final grant = (await receiver.receive(request))!;
    expect(jsonEncode(cloud.docs), isNot(contains(jsonDecode(grant)['key'])));
    expect((await a.service.devices()).length, 1);
    await expectLater((await cloud.device(uid: 'other')).service.acceptGrant(grant), denied);
    await expectLater((await cloud.device(project: 'other')).service.acceptGrant(grant), denied);
    await b.service.acceptGrant(grant);
    expect((await a.service.devices()).length, 2);
    await expectLater(c.service.acceptGrant(grant), denied);
    final expired = await a.service.exportGrant('Example');
    cloud.now += 181000;
    await expectLater(c.service.acceptGrant(expired), denied);
    expect(c.service.authorized, isFalse);
  });

  test(
    'revocation rotates keys, keeps other devices, reseals offline samples and rejects retired credentials',
    () async {
      final cloud = _Cloud();
      final a = await cloud.device(), b = await cloud.device(), c = await cloud.device();
      final old = a.service.newRecoveryCode();
      await a.repo.savePerson(_person);
      await a.repo.addVoiceSample(_sample('original'));
      await a.service.setup(old);
      await a.service.addPasskey();
      await a.sync.syncOnce();
      await b.service.recoverWithPasskey();
      await b.sync.syncOnce();
      await c.service.recover(old);
      await c.sync.syncOnce();
      final devices = await a.service.devices();
      final bId = (await b.service.devices()).singleWhere((v) => v.current).id;
      expect(devices, hasLength(3));
      final oldActive = a.repo.voiceAccess!.active;
      final grant = await a.service.exportGrant('pending');
      await c.repo.addVoiceSample(_sample('offline'));
      await b.repo.addVoiceSample(_sample('revoked-offline'));
      final code = a.service.newRecoveryCode();
      await expectLater(a.service.rotate(code, revokeId: devices.singleWhere((v) => v.current).id), denied);
      await a.service.rotate(code, revokeId: bId);
      final active = a.repo.voiceAccess!.active;
      expect(active, isNot(oldActive));
      expect((await a.service.devices()).map((v) => v.id), isNot(contains(bId)));
      await expectLater(b.service.refresh(), denied);
      expect(b.service.authorized, isFalse);
      expect((await b.repo.voices()).samples, isEmpty);
      await b.sync.syncOnce();
      expect(jsonEncode(cloud.docs), isNot(contains('revoked-offline')));
      await expectLater(b.service.recover(old), denied);
      await expectLater(b.service.recoverWithPasskey(), denied);
      await expectLater(b.service.acceptGrant(grant), denied);
      await a.sync.syncOnce();
      await c.service.refresh();
      expect(c.repo.voiceAccess!.active, active);
      await c.sync.syncOnce();
      await a.sync.syncOnce();
      expect((await a.repo.voices()).samples.map((s) => s.id), unorderedEquals(['original', 'offline']));
      for (final id in ['original', 'offline']) {
        final row = cloud.docs.entries.singleWhere((e) => e.key.endsWith('/sample:$id')).value;
        expect(row['fields']['payload']['stringValue'], startsWith('$active.'));
      }
      await b.service.recover(code);
      expect(b.service.authorized, isTrue);
    },
  );

  test('passkey registration, code replacement and passkey removal are independent', () async {
    final cloud = _Cloud();
    final a = await cloud.device(), b = await cloud.device();
    final code = a.service.newRecoveryCode();
    await a.service.setup(code);
    await a.service.addPasskey();
    expect(a.service.hasPasskey, isTrue);
    final replacement = a.service.newRecoveryCode();
    await a.service.setRecoveryCode(replacement);
    await expectLater(b.service.recover(code), denied);
    expect(a.service.hasPasskey, isTrue);
    await b.service.recoverWithPasskey();
    expect(b.service.authorized, isTrue);
    await b.service.removePasskey();
    await b.repo.lockVoices();
    await expectLater(b.service.recoverWithPasskey(), denied);
    await b.service.recover(replacement);
    expect(b.service.authorized, isTrue);
  });

  test('a stale tab cannot clear a newer enrollment in the same installation', () async {
    final cloud = _Cloud();
    final owner = await cloud.device(), first = await cloud.device();
    final old = owner.service.newRecoveryCode();
    await owner.service.setup(old);
    await first.service.recover(old);
    final id = (await first.service.devices()).singleWhere((v) => v.current).id;
    final second = await cloud.device(reopen: first);
    await second.service.acceptGrant(await owner.service.exportGrant('Same device'));
    expect((await second.service.devices()).singleWhere((v) => v.current).id, id);
    final code = owner.service.newRecoveryCode();
    await owner.service.rotate(code, revokeId: id);
    await second.service.recover(code);
    await expectLater(first.service.refresh(), denied);
    expect(first.service.authorized, isFalse);
    final restarted = await cloud.device(reopen: second);
    expect(restarted.service.authorized, isTrue);
    expect((await restarted.service.devices()).singleWhere((v) => v.current).id, isNot(id));
  });

  test('an explicit lock takes priority over an in-flight key update', () async {
    final cloud = _Cloud();
    final a = await cloud.device();
    await a.service.setup(a.service.newRecoveryCode());
    final started = Completer<void>(), release = Completer<void>();
    cloud.beforeCommit = () {
      started.complete();
      return release.future;
    };
    final updating = expectLater(a.service.exportGrant('Example'), throwsStateError);
    await started.future;
    final lock = a.repo.lockVoices();
    release.complete();
    await Future.wait([lock, updating]);
    expect(a.service.authorized, isFalse);
    expect((await cloud.device(reopen: a)).service.authorized, isFalse);
  });

  test('tampered device metadata fails authentication and local storage can be repaired with recovery', () async {
    final cloud = _Cloud();
    final a = await cloud.device();
    final code = a.service.newRecoveryCode();
    await a.service.setup(code);
    final fields = cloud.docs.values.single['fields'] as _Json;
    final saved = fields['payload']['stringValue'] as String;
    final packet = jsonDecode(saved) as List;
    packet.first['tickets']['injected'] = {'expires': cloud.now + 30000};
    fields['payload']['stringValue'] = jsonEncode(packet);
    await expectLater(a.service.refresh(), denied);
    expect(a.service.authorized, isTrue);
    fields['payload']['stringValue'] = saved;
    a.store.values.updateAll((_, _) => 'invalid!');
    final restarted = await cloud.device(reopen: a);
    expect(restarted.service.authorized, isFalse);
    await restarted.service.recover(code);
    expect((await cloud.device(reopen: restarted)).service.authorized, isTrue);
  });

  Future<void> offlineLegacy(_Cloud cloud, String project, String uid) async {
    final a = await cloud.device(project: project, uid: uid), b = await cloud.device(project: project, uid: uid);
    await b.repo.savePerson(_person);
    await b.repo.unlockVoices('synthetic old password');
    await b.repo.addVoiceSample(_sample('past'));
    await b.sync.syncOnce();
    await a.sync.syncOnce();
    await a.repo.unlockVoices('synthetic old password');
    await a.service.setup(a.service.newRecoveryCode());
    final code = a.service.newRecoveryCode();
    await a.service.rotate(code);
    await a.sync.syncOnce();
    await b.repo.addVoiceSample(_sample('offline'));
    await b.sync.syncOnce();
    await a.sync.syncOnce();
    expect((await a.repo.voices()).samples.single.id, 'past');
    await b.service.recover(code);
    await b.sync.syncOnce();
    await a.sync.syncOnce();
    expect((await a.repo.voices()).samples.map((s) => s.id), unorderedEquals(['past', 'offline']));
  }

  test('a passphrase-only device never uploads its offline sample under a retired key', () async {
    if (port == 0) return offlineLegacy(_Cloud(), 'demo', 'owner');
    final cloud = _Emulator(port);
    await offlineLegacy(cloud, _Emulator.project, cloud.uid);
  }, timeout: const Timeout(Duration(minutes: 2)));

  test('existing passphrase samples migrate intact and remain recoverable with the original passphrase', () async {
    final cloud = _Cloud();
    final a = await cloud.device(), b = await cloud.device();
    await a.repo.savePerson(_person);
    await a.repo.addVoiceSample(_sample('legacy'));
    await a.repo.unlockVoices('synthetic legacy passphrase');
    final oldId = a.repo.openVoiceKeys.keys.single;
    await a.sync.syncOnce();
    final code = a.service.newRecoveryCode();
    await a.service.setup(code);
    expect(a.repo.openVoiceKeys.keys, contains(oldId));
    await a.repo.addVoiceSample(_sample('managed'));
    await a.sync.syncOnce();
    await b.sync.syncOnce();
    await b.repo.unlockVoices('synthetic legacy passphrase');
    expect((await b.repo.voices()).samples.single.id, 'legacy');
    expect(b.service.authorized, isFalse);
    await b.repo.addVoiceSample(_sample('local'));
    expect(await b.repo.kv('voice:sample:local'), isNotNull);
    await b.service.recover(code);
    expect((await b.repo.voices()).samples.map((v) => v.id), unorderedEquals(['legacy', 'managed', 'local']));
    expect((await b.repo.voices()).hasLockedVault, isFalse);
  }, timeout: const Timeout(Duration(minutes: 2)));
}

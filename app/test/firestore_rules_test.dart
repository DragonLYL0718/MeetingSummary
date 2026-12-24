import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:meeting_summary/state/firestore_rules.dart';
import 'package:meeting_summary/state/sync.dart';
import 'package:meeting_summary/sync/firebase_auth.dart';
import 'package:meeting_summary/sync/firestore_rules.dart';

class _Auth extends FirebaseAuthRest {
  _Auth([String project = 'demo-checks']) : super('fake-config', projectId: project) {
    user = FirebaseUser(uid: 'alice', email: 'synthetic@example.org', refreshToken: 'fake-refresh');
    addTearDown(close);
  }

  @override
  Future<String> idToken() async => 'synthetic';
}

http.Response _denied() => http.Response('{"error":{"status":"PERMISSION_DENIED","code":403}}', 403);
http.Response _allowed(String path) => http.Response(
  jsonEncode([
    {'missing': path},
  ]),
  200,
);
String _path(http.Request r) => jsonDecode(r.body)['documents'].single;

void main() {
  test('the offline template is identical to the deployable rules', () async {
    expect(await File('assets/firestore.rules').readAsBytes(), await File('../firebase/firestore.rules').readAsBytes());
    expect(firestoreRulesVersion, '2');
  });

  test('the link uses a fixed console host and never includes an invalid project or credential', () {
    expect(
      firestoreRulesUri(' demo-checks ').toString(),
      'https://console.firebase.google.com/project/demo-checks/firestore/databases/-default-/security/rules',
    );
    for (final malformed in [
      '',
      '12345678',
      'email@example.org',
      '../project',
      'fake?key=abc',
      'https://other.host',
      'a' * 31,
    ]) {
      expect(firestoreRulesUri(malformed).toString(), 'https://console.firebase.google.com/');
    }
  });

  test('checks masked random paths, distinguishes legacy, denied and permissive rules', () async {
    final auth = _Auth();
    final paths = <String>{};
    for (final status in [
      FirestoreRulesStatus.compatible,
      FirestoreRulesStatus.voiceDenied,
      FirestoreRulesStatus.denied,
      FirestoreRulesStatus.unsafe,
    ]) {
      final client = MockClient((r) async {
        expect(r.method, 'POST');
        expect(
          r.url.toString(),
          'https://firestore.googleapis.com/v1/projects/demo-checks/databases/(default)/documents:batchGet',
        );
        expect(r.headers['Authorization'], 'Bearer synthetic');
        expect(jsonDecode(r.body)['mask'], {
          'fieldPaths': ['probe'],
        });
        final path = _path(r);
        expect(paths.add(path), isTrue);
        expect(path, matches(RegExp(r'/(users/[^/]+/synced_settings|voiceVaults/[^/]+/transfers)/[a-zA-Z0-9_-]{24}$')));
        expect(r.body, isNot(contains('fake-')));
        if (status == FirestoreRulesStatus.unsafe && path.contains('/synced_settings/')) return _allowed(path);
        if (!path.contains('/alice/') || status == FirestoreRulesStatus.denied) return _denied();
        if (status == FirestoreRulesStatus.voiceDenied && path.contains('voiceVaults')) return _denied();
        return _allowed(path);
      });
      addTearDown(client.close);
      expect(await checkFirestoreRules(auth, client), status);
    }
    expect(paths, hasLength(16));
  });

  test('missing databases, unauthenticated requests, offline and malformed responses cannot pass as rules', () async {
    final auth = _Auth();
    for (final entry in {
      http.Response('{}', 404): FirestoreRulesStatus.missingDatabase,
      http.Response('{}', 401): FirestoreRulesStatus.unauthenticated,
      http.Response('{"error":{"status":"PERMISSION_DENIED","details":[{"reason":"SERVICE_DISABLED"}]}}', 403):
          FirestoreRulesStatus.missingDatabase,
      http.Response('[{"missing":"wrong"}]', 200): FirestoreRulesStatus.unavailable,
      http.Response('[{"found":{"name":"unexpected"}}]', 200): FirestoreRulesStatus.unavailable,
      http.Response('untrusted body', 403): FirestoreRulesStatus.unavailable,
      http.Response('{}', 500): FirestoreRulesStatus.unavailable,
    }.entries) {
      final client = MockClient((r) async => entry.key);
      addTearDown(client.close);
      expect(await checkFirestoreRules(auth, client), entry.value);
    }
    final offline = MockClient((_) async => throw http.ClientException('offline'));
    addTearDown(offline.close);
    expect(await checkFirestoreRules(auth, offline), FirestoreRulesStatus.unavailable);
    auth.user = null;
    expect(await checkFirestoreRules(auth, offline), FirestoreRulesStatus.signedOut);
  });

  test(
    'a provider checks once per session and coalesces retries, never publishing late results after sign-out',
    () async {
      final auth = _Auth();
      var count = 0;
      var gate = Completer<void>();
      await http.runWithClient(
        () async {
          final container = ProviderContainer(overrides: [sessionAuthProvider.overrideWithValue(auth)]);
          addTearDown(container.dispose);
          expect(container.read(firestoreRulesProvider), FirestoreRulesStatus.checking);
          await Future<void>.delayed(Duration.zero);
          final controller = container.read(firestoreRulesProvider.notifier);
          final first = controller.check();
          final second = controller.check();
          gate.complete();
          await Future.wait([first, second]);
          expect(count, 4);
          expect(container.read(firestoreRulesProvider), FirestoreRulesStatus.compatible);
          gate = Completer<void>();
          final retry = controller.check();
          await Future<void>.delayed(Duration.zero);
          auth.user = null;
          gate.complete();
          await retry;
          expect(count, 8);
          expect(container.read(firestoreRulesProvider), FirestoreRulesStatus.signedOut);
          await controller.check();
          expect(count, 8);
        },
        () => MockClient((r) async {
          count++;
          await gate.future;
          final path = _path(r);
          return path.contains('/alice/') ? _allowed(path) : _denied();
        }),
      );
    },
  );
}

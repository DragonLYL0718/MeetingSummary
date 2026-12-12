import 'dart:async';
import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:meeting_summary/settings/settings.dart';
import 'package:meeting_summary/sync/firebase_auth.dart';

const _key = 'firebase_session';
const _email = 'alice@example.org';

Future<Map<String, dynamic>?> _stored() async {
  final raw = await SettingsStore.secure.read(key: _key);
  return raw == null ? null : jsonDecode(raw) as Map<String, dynamic>;
}

FirebaseUser _qrUser() => FirebaseUser(uid: 'alice', email: 'qr@example.org', refreshToken: 'initial');

FirebaseAuthRest _auth({
  String project = 'sample',
  String uid = 'alice',
  String audience = 'sample',
  String refresh = 'initial',
  Future<void> Function()? beforeRefresh,
}) {
  final client = MockClient((request) async {
    final claims = jsonEncode({'sub': uid, 'aud': audience, 'email': _email});
    final token = 'mock.${base64Url.encode(utf8.encode(claims)).replaceAll('=', '')}.mock';
    if (request.url.host == 'securetoken.googleapis.com') {
      await beforeRefresh?.call();
      return http.Response(jsonEncode({'id_token': token, 'refresh_token': refresh, 'expires_in': '3600'}), 200);
    }
    return http.Response(
      jsonEncode({'localId': 'alice', 'email': _email, 'idToken': token, 'refreshToken': refresh, 'expiresIn': '3600'}),
      200,
    );
  });
  final auth = FirebaseAuthRest('fake', projectId: project, client: client);
  addTearDown(auth.close);
  return auth;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  test('password login persists only at activation and restores only in that project', () async {
    final login = _auth();
    await login.signIn(_email, 'test-password');
    expect(await _stored(), isNull);
    await login.activate();
    final stored = await _stored();
    expect(stored!['projectId'], 'sample');
    expect(stored['sessionId'], isNotEmpty);
    expect(await _auth(project: 'other').restore(), isNull);
    expect((await _auth().restore())?.uid, 'alice');
    await login.signOut();
    expect(await _stored(), isNull);
  });

  test('adopt uses the verified email and waits to persist until activation', () async {
    final login = _auth(refresh: 'rotated');
    final user = await login.adopt(_qrUser());
    expect(user.email, _email);
    expect(user.refreshToken, 'rotated');
    expect(await _stored(), isNull);
    await login.activate();
    expect((await _stored())!['email'], _email);
  });

  test('tokens from the wrong project or uid are rejected before activation', () async {
    final wrongProject = _auth(audience: 'other');
    final wrongUser = _auth(uid: 'other');
    await expectLater(wrongProject.signIn(_email, 'test-password'), throwsA(isA<AuthException>()));
    await expectLater(wrongUser.adopt(_qrUser()), throwsA(isA<AuthException>()));
    expect(wrongProject.user, isNull);
    expect(wrongUser.user, isNull);
    expect(await _stored(), isNull);
  });

  test('restored legacy sessions gain project ownership after verification even without token rotation', () async {
    final legacy = {'uid': 'alice', 'email': _email, 'refreshToken': 'initial'};
    FlutterSecureStorage.setMockInitialValues({_key: jsonEncode(legacy)});
    final other = _auth(audience: 'other');
    await other.restore();
    await expectLater(other.idToken(), throwsA(isA<AuthException>()));
    expect(await _stored(), legacy);
    final auth = _auth();
    await auth.restore();
    await auth.idToken();
    final stored = await _stored();
    expect(stored!['projectId'], 'sample');
    expect(stored['sessionId'], isNotEmpty);
    expect(await _auth(project: 'other').restore(), isNull);
  });

  test('an old tab cannot overwrite or remove a new login even with the same uid', () async {
    final first = _auth();
    await first.signIn(_email, 'test-password');
    await first.activate();
    final started = Completer<void>();
    final finish = Completer<void>();
    final old = _auth(
      refresh: 'stale',
      beforeRefresh: () {
        started.complete();
        return finish.future;
      },
    );
    await old.restore();
    final pending = expectLater(old.idToken(), throwsA(isA<AuthException>()));
    await started.future;
    final second = _auth();
    await second.signIn(_email, 'test-password');
    await second.activate();
    final latest = await _stored();
    finish.complete();
    await pending;
    await old.signOut();
    expect(await _stored(), latest);
  });

  test('a refresh updates the stored token while retaining the same login', () async {
    final first = _auth();
    await first.signIn(_email, 'test-password');
    await first.activate();
    final id = (await _stored())!['sessionId'];
    final restored = _auth(refresh: 'rotated');
    final sibling = _auth(refresh: 'stale');
    await restored.restore();
    await sibling.restore();
    await restored.idToken();
    final stored = await _stored();
    expect(stored!['refreshToken'], 'rotated');
    expect(stored['sessionId'], id);
    await sibling.idToken();
    expect(sibling.user!.refreshToken, 'rotated');
    expect(await _stored(), stored);
    await first.signOut();
    expect(await _stored(), isNull);
  });

  test('signing out invalidates a shared pending refresh without restoring it later', () async {
    final login = _auth();
    await login.signIn(_email, 'test-password');
    await login.activate();
    final started = Completer<void>();
    final finish = Completer<void>();
    final restored = _auth(
      refresh: 'rotated',
      beforeRefresh: () {
        started.complete();
        return finish.future;
      },
    );
    await restored.restore();
    final first = expectLater(restored.idToken(), throwsA(isA<AuthException>()));
    final second = expectLater(restored.idToken(), throwsA(isA<AuthException>()));
    await started.future;
    await restored.signOut();
    finish.complete();
    await Future.wait([first, second]);
    expect(restored.user, isNull);
    expect(await _stored(), isNull);
  });
}

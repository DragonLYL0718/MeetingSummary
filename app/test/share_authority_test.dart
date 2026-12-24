import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_summary/l10n/l10n.dart';
import 'package:meeting_summary/l10n/zh.dart';
import 'package:meeting_summary/state/share_authority.dart';
import 'package:meeting_summary/sync/firebase_auth.dart';
import 'package:meeting_summary/ui/device_login_dialogs.dart';
import 'package:meeting_summary/ui/share_authorization.dart';
import 'package:meeting_summary/ui/theme.dart';

class _Auth extends FirebaseAuthRest {
  _Auth({String id = 'alice', String project = 'sample'}) : super('test-key', projectId: project) {
    user = FirebaseUser(uid: id, email: '$id@example.org', refreshToken: 'test-only');
  }

  @override
  Future<String> idToken() async => 'mock-$projectId-${user!.uid}';
}

// A separate secure store per simulated device, including when both are online.
class _Store extends Fake implements FlutterSecureStorage {
  final values = <String, String>{};

  @override
  dynamic noSuchMethod(Invocation call) {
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

class _Cloud {
  final docs = <String, String>{};
  bool loseReply = false;
  DateTime now = DateTime.now();

  ShareAuthority device({bool local = false, _Auth? account, _Store? store}) {
    final auth = local ? null : account ?? _Auth();
    if (auth != null) addTearDown(auth.close);
    final device = ShareAuthority(auth, storage: store ?? _Store(), client: MockClient(_respond), now: () => now);
    addTearDown(device.close);
    return device;
  }

  Future<http.Response> _respond(http.Request request) async {
    expect(request.url.host, 'firestore.googleapis.com');
    final parts = request.url.pathSegments;
    final uid = parts[parts.indexOf('users') + 1];
    expect(request.headers['Authorization'], 'Bearer mock-${parts[2]}-$uid');
    expect(request.url.path, contains('/documents/users/$uid/shareAuthority'));
    final path = request.url.path;
    switch (request.method) {
      case 'GET':
        return docs.containsKey(path) ? http.Response(docs[path]!, 200) : http.Response('{}', 404);
      case 'POST':
        final name = '$path/${request.url.queryParameters['documentId']!}';
        if (docs.containsKey(name)) return http.Response('{}', 409);
        docs[name] = request.body;
        if (loseReply) throw http.ClientException('Lost response');
        return http.Response(request.body, 200);
      case 'DELETE':
        docs.remove(path);
        return http.Response('{}', 200);
      default:
        throw StateError(request.method);
    }
  }
}

void main() {
  test('local key is stable, isolated by library and never registered with Firebase', () async {
    final cloud = _Cloud();
    final store = _Store();
    final local = cloud.device(local: true, store: store);
    expect(await local.key(), isNull);
    final key = (await local.key(create: true))!;
    expect(await key.extractBytes(), hasLength(32));
    final next = cloud.device(local: true, store: store);
    expect(await (await next.key())!.extractBytes(), await key.extractBytes());
    expect(await cloud.device(store: store).key(), isNull);
    await expectLater(local.request(), throwsA(isA<AuthException>()));
    expect(cloud.docs, isEmpty);
  });

  test('concurrent first shares register one authority and never upload the key', () async {
    final cloud = _Cloud();
    final a = cloud.device();
    final b = cloud.device();
    expect(await a.request(), isNull);
    final attempts = await Future.wait([a.key(create: true), a.key(create: true), b.key(create: true)]);
    final aKey = await a.key();
    final bKey = await b.key();
    expect(aKey == null, bKey != null);
    expect(attempts.first == null, attempts[1] == null);
    final registered = cloud.docs.values.single;
    expect(jsonDecode(registered)['fields'].keys, ['fingerprint']);
    final encoded = base64Url.encode(await (aKey ?? bKey!).extractBytes()).replaceAll('=', '');
    expect(registered, isNot(contains(encoded)));
    expect(await cloud.device().key(create: true), isNull);
  });

  test('an interrupted first registration is recoverable after reopening the same device', () async {
    final cloud = _Cloud()..loseReply = true;
    final store = _Store();
    await expectLater(cloud.device(store: store).key(create: true), throwsA(isA<http.ClientException>()));
    cloud.loseReply = false;
    final before = cloud.docs.values.single;
    expect(await cloud.device().key(create: true), isNull);
    final restored = await cloud.device(store: store).key(create: true);
    expect(restored, isNotNull);
    expect(cloud.docs.values.single, before);
    expect(store.values, hasLength(1));
  });

  test('only the requesting device can import an approved key for this account', () async {
    final cloud = _Cloud();
    final owner = cloud.device();
    final recipientStore = _Store();
    final device = cloud.device(store: recipientStore);
    final bytes = await (await owner.key(create: true))!.extractBytes();
    final request = (await device.request())!;
    final code = owner.parse(request.code.text);
    expect(code.digits, request.code.digits);
    expect(await device.receive(request), isFalse);
    await expectLater(cloud.device().approve(code), throwsA(isA<AuthException>()));
    await owner.approve(code);
    final grant = cloud.docs.values.last;
    expect(jsonDecode(grant)['fields'].keys, unorderedEquals(['pub', 'box']));
    expect(grant, isNot(contains(base64Url.encode(bytes).replaceAll('=', ''))));
    expect(grant, isNot(contains('test-only')));
    expect(await device.key(), isNull);
    expect(await device.receive(request), isTrue);
    expect(await device.receive(request), isFalse);
    expect(cloud.docs, hasLength(1));
    expect(await (await cloud.device(store: recipientStore).key())!.extractBytes(), bytes);
    expect(await cloud.device(store: recipientStore, account: _Auth(id: 'bob')).key(), isNull);
    expect(await cloud.device(store: recipientStore, account: _Auth(project: 'other')).key(), isNull);
    expect(await cloud.device(store: recipientStore, local: true).key(), isNull);
  });

  test('rejects other accounts, other projects, login codes, expired requests and changed sessions', () async {
    final cloud = _Cloud();
    final auth = _Auth();
    final owner = cloud.device(account: auth);
    await owner.key(create: true);
    final requester = cloud.device();
    final request = (await requester.request())!;
    for (final other in [_Auth(id: 'bob'), _Auth(project: 'other')]) {
      final device = cloud.device(account: other);
      expect(() => device.parse(request.code.text), throwsA(isA<AuthException>()));
      await expectLater(device.approve(request.code), throwsA(isA<AuthException>()));
    }
    expect(() => owner.parse('MSLOGIN1.invalid'), throwsA(isA<AuthException>()));
    cloud.now = request.code.expires;
    await expectLater(owner.approve(request.code), throwsA(isA<AuthException>()));
    await expectLater(requester.receive(request), throwsA(isA<AuthException>()));
    auth.user = null;
    await expectLater(owner.key(), throwsA(isA<AuthException>()));
    expect(cloud.docs, hasLength(1));
  });

  test('cancelled and substituted approval documents do not grant access', () async {
    final cloud = _Cloud();
    final owner = cloud.device();
    final a = cloud.device();
    final b = cloud.device();
    await owner.key(create: true);
    final first = (await a.request())!;
    final second = (await b.request())!;
    await owner.approve(first.code);
    await owner.approve(second.code);
    first.cancel();
    expect(await a.receive(first), isFalse);
    cloud.docs[cloud.docs.keys.last] = cloud.docs.values.elementAt(1);
    await expectLater(b.receive(second), throwsA(isA<Exception>()));
    expect(await a.key(), isNull);
    expect(await b.key(), isNull);
  });

  Future<void> openDialog(WidgetTester tester, ShareAuthority device) async {
    L10n.use('zh-Hans', '简体中文', zh);
    addTearDown(() => L10n.use('en', 'English', const {}));
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 720);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [shareAuthorityProvider.overrideWithValue(device)],
      child: MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Scaffold(body: Builder(builder: (context) => TextButton(
          onPressed: () => showShareAuthorization(context),
          child: const Text('Open'),
        ))),
      ),
    ));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }

  testWidgets('a signed-in owner can paste a request and must explicitly approve matching digits', (tester) async {
    final cloud = _Cloud();
    final owner = cloud.device();
    final other = cloud.device();
    await owner.key(create: true);
    final request = (await other.request())!;
    await openDialog(tester, owner);
    Future<void> tap(String label) async {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }
    await tap(tr('Paste authorization code'));
    await tester.enterText(find.byType(TextField), request.code.text);
    await tap(tr('OK'));
    expect(find.text(request.code.digits), findsOneWidget);
    expect(await other.receive(request), isFalse);
    await tap(tr('Allow'));
    expect(await other.receive(request), isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the signed-in receiving device displays a QR and installs only after approval', (tester) async {
    final cloud = _Cloud();
    final owner = cloud.device();
    final device = cloud.device();
    final expected = await (await owner.key(create: true))!.extractBytes();
    await openDialog(tester, device);
    final tile = tester.widget<DeviceCodeTile>(find.byType(DeviceCodeTile));
    final code = owner.parse(tile.code);
    expect(find.text(code.digits), findsOneWidget);
    expect(find.text(tr('Copy authorization code')), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(await device.key(), isNull);
    await owner.approve(code);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.byType(DeviceCodeTile), findsNothing);
    expect(await (await device.key())!.extractBytes(), expected);
    expect(tester.takeException(), isNull);
  });
}

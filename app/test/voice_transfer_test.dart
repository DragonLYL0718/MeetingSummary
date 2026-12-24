import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_summary/l10n/l10n.dart';
import 'package:meeting_summary/l10n/zh.dart';
import 'package:meeting_summary/settings/settings.dart';
import 'package:meeting_summary/state/sync.dart';
import 'package:meeting_summary/state/voice_authority.dart';
import 'package:meeting_summary/sync/device_login.dart';
import 'package:meeting_summary/sync/firebase_auth.dart';
import 'package:meeting_summary/sync/firestore_rules.dart';
import 'package:meeting_summary/sync/voice_transfer.dart';
import 'package:meeting_summary/ui/device_login_dialogs.dart';
import 'package:meeting_summary/ui/theme.dart';
import 'package:meeting_summary/ui/voice_authorization.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _ticket = 'synthetic one-use voice authorization';

class _Auth extends FirebaseAuthRest {
  _Auth({String uid = 'user', String project = 'sample'}) : super('test-key', projectId: project) {
    user = FirebaseUser(uid: uid, email: '$uid@example.org', refreshToken: 'synthetic-refresh');
  }

  @override
  Future<String> idToken() async => 'synthetic-token';
}

class _Authority extends Fake implements VoiceAuthority {
  _Authority({this.authorized = true});

  @override
  final bool authorized;
  bool failedOnce = false;
  String? installed;
  int approvals = 0;

  @override
  Future<String> exportGrant(String deviceName) async {
    approvals++;
    return _ticket;
  }

  @override
  Future<void> acceptGrant(String grant) async {
    if (!failedOnce) {
      failedOnce = true;
      throw StateError('Simulated connection loss');
    }
    installed = grant;
  }
}

class _Sync extends SyncController {
  _Sync(this.auth);

  @override
  final FirebaseAuthRest auth;
  int syncs = 0;
  int signIns = 0;
  String? accepted;

  @override
  SyncState build() => const SyncState();

  @override
  Future<void> syncNow() async => syncs++;

  @override
  Future<FirebaseAuthRest?> adopt(FirebaseUser user, {String? receivedKey, String? voiceGrant}) async {
    signIns++;
    accepted = voiceGrant;
    return auth;
  }
}

class _Cloud {
  final docs = <String, Map<String, dynamic>>{};
  DateTime now = DateTime.fromMicrosecondsSinceEpoch(1800000000000123);
  bool refuse = false;
  bool offline = false;

  VoiceTransfer transfer([_Auth? account]) {
    final auth = account ?? _Auth();
    addTearDown(auth.close);
    final device = VoiceTransfer(auth, client: MockClient(respond), now: () => now);
    addTearDown(device.close);
    return device;
  }

  Future<http.Response> respond(http.Request request) async {
    final path = request.url.path;
    if (path.contains('/voiceVaults/')) {
      expect(request.headers['Authorization'], 'Bearer synthetic-token');
      expect(path, contains('/projects/sample/databases/(default)/documents/voiceVaults/user/transfers'));
    } else {
      expect(path, contains('/documents/qrLogin'));
    }
    if (offline) return http.Response('{"error":{"message":"sensitive request details"}}', 503);
    if (refuse) return http.Response('{"error":{"message":"sensitive request details"}}', 403);
    switch (request.method) {
      case 'GET':
        return docs.containsKey(path) ? http.Response(jsonEncode(docs[path]), 200) : http.Response('{}', 404);
      case 'POST':
        final key = '$path/${request.url.queryParameters['documentId']}';
        if (docs.containsKey(key)) return http.Response('{}', 409);
        docs[key] = jsonDecode(request.body);
        return http.Response('{}', 200);
      case 'PATCH':
        (docs[path]!['fields'] as Map).addAll(jsonDecode(request.body)['fields'] as Map);
        return http.Response('{}', 200);
      case 'DELETE':
        docs.remove(path);
        return http.Response('{}', 200);
      default:
        fail(request.method);
    }
  }
}

void main() {
  test('only the initiating signed-in device gets an encrypted one-time voice grant', () async {
    final cloud = _Cloud();
    final source = cloud.transfer();
    final target = cloud.transfer();
    final request = await target.request();
    expect(await target.receive(request), isNull);
    final code = source.parse(request.code.text);
    expect(code.digits, request.code.digits);
    expect(code.device, deviceName);
    expect(code.text, isNot(contains(_ticket)));
    await source.approve(code, (name) async {
      expect(name, deviceName);
      return _ticket;
    });
    final fields = cloud.docs.values.single['fields'];
    expect(fields.keys, unorderedEquals(['pub', 'box', 'exp']));
    expect(jsonEncode(fields), isNot(contains(_ticket)));
    expect(jsonEncode(fields), isNot(contains('synthetic-refresh')));
    expect(jsonEncode(fields), isNot(contains('synthetic-token')));
    await expectLater(source.approve(code, (_) async => _ticket), throwsA(isA<AuthException>()));
    final results = await Future.wait([target.receive(request), target.receive(request)]);
    expect(results, unorderedEquals([_ticket, null]));
    expect(await target.receive(request), isNull);
    expect(cloud.docs, isEmpty);
  });

  test('voice codes are scoped to the account, project, purpose, lifetime and open session', () async {
    final cloud = _Cloud();
    final auth = _Auth();
    final source = cloud.transfer(auth);
    final target = cloud.transfer();
    final request = await target.request();
    final code = request.code;
    for (final invalid in ['MSLOGIN1.other-code', 'MSAUTHORIZE1.other-code', '${code.text}.extra', 'MSVOICE1..']) {
      expect(() => source.parse(invalid), throwsA(isA<AuthException>()));
    }
    expect(() => LoginCode.parse(code.text), throwsA(isA<AuthException>()));
    for (final account in [_Auth(project: 'other'), _Auth(uid: 'other')]) {
      final other = cloud.transfer(account);
      expect(() => other.parse(code.text), throwsA(isA<AuthException>()));
      await expectLater(other.approve(code, (_) async => fail('Wrong account')), throwsA(isA<AuthException>()));
      await expectLater(other.receive(request), throwsA(isA<AuthException>()));
    }
    await expectLater(
      source.approve(code, (_) async {
        auth.user = null;
        return _ticket;
      }),
      throwsA(isA<AuthException>()),
    );
    final valid = cloud.transfer();
    cloud.now = code.expires;
    expect(() => valid.parse(code.text), throwsA(isA<AuthException>()));
    await expectLater(valid.approve(code, (_) async => fail('Expired')), throwsA(isA<AuthException>()));
    await expectLater(target.receive(request), throwsA(isA<AuthException>()));
    expect(cloud.docs, isEmpty);
  });

  test('cancel, tampering and rejected rules cannot install an authorization', () async {
    final cloud = _Cloud();
    final source = cloud.transfer();
    final target = cloud.transfer();
    final first = await target.request();
    final second = await target.request();
    cloud.refuse = true;
    await expectLater(target.receive(first), throwsA(isA<FirestoreRulesException>()));
    await expectLater(source.approve(first.code, (_) async => _ticket), throwsA(isA<FirestoreRulesException>()));
    cloud.refuse = false;
    await source.approve(first.code, (_) async => _ticket);
    await source.approve(second.code, (_) async => _ticket);
    first.cancel();
    expect(await target.receive(first), isNull);
    cloud.docs[cloud.docs.keys.last] = cloud.docs.values.first;
    await expectLater(target.receive(second), throwsA(isA<Exception>()));
  });

  test('voice transfers expiring during a read are not treated as missing rules', () async {
    final auth = _Auth();
    addTearDown(auth.close);
    var now = DateTime.now();
    final target = VoiceTransfer(
      auth,
      client: MockClient((_) async {
        now = now.add(const Duration(minutes: 3));
        return http.Response('{}', 403);
      }),
      now: () => now,
    );
    addTearDown(target.close);
    final request = await target.request();
    await expectLater(
      target.receive(request),
      throwsA(isA<AuthException>().having((e) => e.message, 'reason', contains('expired'))),
    );
  });

  test('a denied QR creation needs rules, while a hidden or expired QR stays unavailable', () async {
    final cloud = _Cloud();
    await http.runWithClient(() async {
      final request = await LoginRequest.start('test-key', 'sample');
      cloud.refuse = true;
      await expectLater(request.poll(), throwsA(isA<LoginUnavailable>()));
      await expectLater(LoginRequest.start('test-key', 'sample'), throwsA(isA<FirestoreRulesException>()));
    }, () => MockClient(cloud.respond));
  });

  test('QR sign-in grants carry voice authorization only on opt-in, in either direction', () async {
    final cloud = _Cloud();
    final auth = _Auth();
    addTearDown(auth.close);
    final grant = LoginGrant(user: auth.user!, geminiKey: 'test-gemini', voiceGrant: _ticket);
    await http.runWithClient(() async {
      final offer = await LoginOffer.start(auth, auth.projectId);
      final requester = await LoginRequest.claim(LoginCode.parse(offer.code.encode()));
      final claim = (await offer.claim())!;
      expect(claim.voiceCapable, isTrue);
      expect(claim.device, deviceName);
      expect(claim.confirm, requester.confirm);
      await offer.approve(claim.pub, grant);
      expect((await requester.poll())!.voiceGrant, _ticket);
      for (final secret in [_ticket, 'test-gemini', auth.user!.refreshToken]) {
        expect(jsonEncode(cloud.docs), isNot(contains(secret)));
      }
      await requester.finish(auth);
      final reverse = await LoginRequest.start(auth.apiKey, auth.projectId);
      final code = LoginCode.parse(reverse.code!.encode());
      expect(code.voiceCapable, isTrue);
      expect(confirmCode(code.sid, code.pub!), reverse.confirm);
      await approveRequest(auth, code, grant);
      expect((await reverse.poll())!.voiceGrant, _ticket);
      await reverse.finish(auth);
      // Older clients do not advertise the option. Keep their device names
      // and the original login grant format unchanged.
      final old = await LoginOffer.start(auth, auth.projectId);
      final legacy = LoginCode(offer: true, projectId: auth.projectId, apiKey: auth.apiKey, sid: old.code.sid);
      final oldRequest = await LoginRequest.claim(LoginCode.parse(legacy.encode()));
      final oldClaim = (await old.claim())!;
      expect(oldClaim.device, deviceName);
      expect(oldClaim.voiceCapable, isFalse);
      final ordinary = LoginGrant(user: auth.user!);
      expect(ordinary.toJson().keys, unorderedEquals(['uid', 'email', 'rt']));
      await old.approve(oldClaim.pub, ordinary);
      expect((await oldRequest.poll())!.voiceGrant, isNull);
      await oldRequest.finish(auth);
      expect(cloud.docs, isEmpty);
    }, () => MockClient(cloud.respond));
  });

  Future<_Sync> openDialog(
    WidgetTester tester,
    _Cloud cloud,
    _Authority authority,
    Future<void> Function(BuildContext) open,
  ) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 740);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final settings = await SettingsStore.open();
    final auth = _Auth();
    addTearDown(auth.close);
    final sync = _Sync(auth);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          settingsStoreProvider.overrideWithValue(settings),
          initialSettingsProvider.overrideWithValue(
            const AppSettings(firebaseApiKey: 'test-key', firebaseProjectId: 'sample'),
          ),
          syncProvider.overrideWith(() => sync),
          voiceAuthorityProvider.overrideWithValue(authority),
          voiceTransferProvider.overrideWithValue(cloud.transfer()),
        ],
        child: MaterialApp(
          theme: buildTheme(Brightness.light),
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(onPressed: () => open(context), child: const Text('Open')),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    return sync;
  }

  Future<void> tap(WidgetTester tester, String label) async {
    await tester.ensureVisible(find.text(label));
    await tester.pumpAndSettle();
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
  }

  Future<void> checkRulesLink(WidgetTester tester, String project) async {
    expect(find.text(FirestoreRulesException().message), findsOneWidget);
    expect(find.textContaining('sensitive request details'), findsNothing);
    final rules = find.text(tr('Firestore rules'));
    await tester.ensureVisible(rules);
    await tester.pumpAndSettle();
    await tester.tap(rules);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining(project), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  }

  testWidgets('denied voice authorization links to the configured Firebase project', (tester) async {
    final cloud = _Cloud()
      ..now = DateTime.now()
      ..refuse = true;
    await openDialog(tester, cloud, _Authority(), (context) => showVoiceAuthorization(context, approve: false));
    await tap(tester, 'Request voiceprint access');
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    await checkRulesLink(tester, 'sample');
  });

  testWidgets('a denied sign-in code links to the configured Firebase project', (tester) async {
    final cloud = _Cloud()..refuse = true;
    await http.runWithClient(() async {
      await openDialog(tester, cloud, _Authority(), showAddDevice);
      await checkRulesLink(tester, 'sample');
    }, () => MockClient(cloud.respond));
  });

  testWidgets('a denied claim opens rules for the scanned project even when settings differ', (tester) async {
    final cloud = _Cloud();
    final source = _Auth(project: 'other-project');
    addTearDown(source.close);
    await http.runWithClient(
      () async {
        final offer = await LoginOffer.start(source, source.projectId);
        await openDialog(tester, cloud, _Authority(), showDeviceSignIn);
        await tap(tester, 'Paste code');
        await tester.enterText(find.byType(TextField), offer.code.encode());
        await tap(tester, 'OK');
        await checkRulesLink(tester, source.projectId);
      },
      () => MockClient((request) async {
        if (request.method == 'PATCH') return http.Response('{}', 403);
        return cloud.respond(request);
      }),
    );
  });

  testWidgets('requester must consent to local sync and can retry after receiving a ticket', (tester) async {
    L10n.use('zh-Hans', '简体中文', zh);
    addTearDown(() => L10n.use('en', 'English', const {}));
    final cloud = _Cloud()..now = DateTime.now();
    final authority = _Authority(authorized: false);
    final source = cloud.transfer();
    final sync = await openDialog(
      tester,
      cloud,
      authority,
      (context) => showVoiceAuthorization(context, approve: false),
    );
    expect(find.textContaining('音频始终不同步'), findsOneWidget);
    expect(find.byType(DeviceCodeTile), findsNothing);
    await tap(tester, '请求声纹授权');
    final code = source.parse(tester.widget<DeviceCodeTile>(find.byType(DeviceCodeTile)).code);
    expect(find.text(code.digits), findsOneWidget);
    await source.approve(code, (_) async => _ticket);
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(find.textContaining('Simulated connection loss'), findsNothing);
    expect(find.text(tr('Firestore rules')), findsNothing);
    expect(authority.installed, isNull);
    await tap(tester, tr('Retry'));
    await tester.pump(const Duration(seconds: 2));
    await tester.pumpAndSettle();
    expect(authority.installed, _ticket);
    expect(sync.syncs, 1);
    expect(find.byType(DeviceCodeTile), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('standalone authorization waits for explicit approval after showing matching digits', (tester) async {
    final cloud = _Cloud()..now = DateTime.now();
    final authority = _Authority();
    final target = cloud.transfer();
    final request = await target.request();
    await openDialog(tester, cloud, authority, (context) => showVoiceAuthorization(context, approve: true));
    await tap(tester, 'Paste authorization code');
    await tester.enterText(find.byType(TextField), request.code.text);
    await tap(tester, 'OK');
    expect(find.text(request.code.digits), findsOneWidget);
    expect(authority.approvals, 0);
    expect(await target.receive(request), isNull);
    await tap(tester, 'Allow');
    expect(authority.approvals, 1);
    expect(await target.receive(request), _ticket);
  });

  testWidgets('QR sign-in keeps a claimed offer after a temporary error without showing server details', (
    tester,
  ) async {
    final cloud = _Cloud();
    final source = _Auth();
    addTearDown(source.close);
    await http.runWithClient(() async {
      final offer = await LoginOffer.start(source, source.projectId);
      final sync = await openDialog(tester, cloud, _Authority(authorized: false), showDeviceSignIn);
      await tap(tester, 'Paste code');
      await tester.enterText(find.byType(TextField), offer.code.encode());
      await tester.tap(find.text('OK'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      final claim = (await offer.claim())!;
      expect(find.text(claim.confirm), findsOneWidget);
      cloud.offline = true;
      await tester.pump(const Duration(seconds: 2));
      await tester.pumpAndSettle();
      expect(find.textContaining('sensitive request details'), findsNothing);
      expect(find.text(tr('Firestore rules')), findsNothing);
      expect(sync.signIns, 0);
      cloud.offline = false;
      await offer.approve(claim.pub, LoginGrant(user: source.user!, voiceGrant: _ticket));
      await tester.tap(find.text('Retry'));
      await tester.pump(const Duration(seconds: 2));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      await tester.tap(find.text('Sign in and unlock'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(sync.accepted, _ticket);
      expect(sync.signIns, 1);
      await tester.pumpWidget(const SizedBox());
    }, () => MockClient(cloud.respond));
  });

  for (final allow in [false, true]) {
    testWidgets('QR sign-in sender independently opts in to voiceprints ($allow)', (tester) async {
      final cloud = _Cloud();
      final authority = _Authority();
      await http.runWithClient(() async {
        final request = await LoginRequest.start('test-key', 'sample');
        await openDialog(tester, cloud, authority, showAddDevice);
        await tap(tester, 'Paste code');
        await tester.enterText(find.byType(TextField), request.code!.encode());
        await tap(tester, 'OK');
        expect(find.text(request.confirm), findsOneWidget);
        const label = 'Also authorize voiceprint sync';
        expect(tester.widget<CheckboxListTile>(find.widgetWithText(CheckboxListTile, label)).value, isFalse);
        if (allow) await tap(tester, label);
        await tap(tester, 'Allow');
        expect(authority.approvals, allow ? 1 : 0);
        expect((await request.poll())!.voiceGrant, allow ? _ticket : null);
      }, () => MockClient(cloud.respond));
    });

    testWidgets('QR sign-in recipient can choose whether to unlock voiceprints ($allow)', (tester) async {
      final cloud = _Cloud();
      final source = _Auth();
      addTearDown(source.close);
      await http.runWithClient(() async {
        final sync = await openDialog(tester, cloud, _Authority(authorized: false), showDeviceSignIn);
        final code = LoginCode.parse(tester.widget<DeviceCodeTile>(find.byType(DeviceCodeTile)).code);
        await approveRequest(source, code, LoginGrant(user: source.user!, voiceGrant: _ticket));
        await tester.pump(const Duration(seconds: 2));
        await tester.pumpAndSettle();
        expect(sync.signIns, 0);
        expect(find.textContaining('Audio is never synced.'), findsOneWidget);
        await tap(tester, allow ? 'Sign in and unlock' : 'Sign in only');
        expect(sync.signIns, 1);
        expect(sync.accepted, allow ? _ticket : null);
        await tester.pumpWidget(const SizedBox());
      }, () => MockClient(cloud.respond));
    });
  }
}

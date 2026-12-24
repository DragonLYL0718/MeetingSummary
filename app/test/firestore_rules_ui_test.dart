import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_summary/settings/settings.dart';
import 'package:meeting_summary/state/firestore_rules.dart';
import 'package:meeting_summary/state/sync.dart';
import 'package:meeting_summary/sync/firebase_auth.dart';
import 'package:meeting_summary/sync/firestore_rules.dart';
import 'package:meeting_summary/ui/firestore_rules.dart';
import 'package:meeting_summary/ui/theme.dart';

class _Checks extends FirestoreRulesController {
  @override
  FirestoreRulesStatus build() => FirestoreRulesStatus.voiceDenied;

  @override
  Future<void> check() async => state = FirestoreRulesStatus.compatible;
}

Future<void> _show(WidgetTester tester, {String? draft, FirebaseAuthRest? auth, bool fakeChecks = false}) async {
  addTearDown(tester.view.reset);
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(320, 520);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        initialSettingsProvider.overrideWithValue(const AppSettings(firebaseProjectId: 'test-project')),
        sessionAuthProvider.overrideWithValue(auth),
        if (fakeChecks) firestoreRulesProvider.overrideWith(_Checks.new),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showFirestoreRules(context, projectId: draft),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    ),
  );
  await _tap(tester, 'Open');
}

Future<void> _tap(WidgetTester tester, String label) async {
  final target = find.text(label);
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('a signed-in user can recheck after publishing and see the updated read result', (tester) async {
    final auth = FirebaseAuthRest('synthetic', projectId: 'test-project')
      ..user = FirebaseUser(uid: 'test', email: 'test@example.org', refreshToken: 'synthetic');
    addTearDown(auth.close);
    await _show(tester, auth: auth, fakeChecks: true);
    expect(find.text(FirestoreRulesStatus.voiceDenied.message), findsOneWidget);
    await _tap(tester, 'Check access again');
    expect(find.text(FirestoreRulesStatus.compatible.message), findsOneWidget);
    expect(find.textContaining('read access only'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('small screens keep the full rules and console link selectable if platform actions fail', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') throw PlatformException(code: 'denied');
      return null;
    });
    messenger.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/url_launcher'), (_) async => false);
    final requests = <Uri>[];
    await http.runWithClient(
      () async {
        await _show(tester);
        expect(find.textContaining('test-project'), findsOneWidget);
        expect(find.textContaining('v$firestoreRulesVersion'), findsOneWidget);
        expect(find.text('Check access again'), findsNothing);
        await _tap(tester, 'Open rules editor');
        expect(find.text('Could not open the browser'), findsOneWidget);
        expect(find.text(firestoreRulesUri('test-project').toString()), findsOneWidget);
        await _tap(tester, 'Copy all rules');
        expect(find.text('Could not copy. Select the text below to copy it manually.'), findsOneWidget);
        final rules = await loadFirestoreRules();
        expect(find.byWidgetPredicate((w) => w is SelectableText && w.data == rules), findsOneWidget);
        await _tap(tester, 'Hide rules');
        expect(find.text(rules), findsNothing);
        await _tap(tester, 'Show rules');
        expect(find.text(rules), findsOneWidget);
        await _tap(tester, 'Close');
        expect(tester.takeException(), isNull);
        expect(requests, isEmpty);
      },
      () => MockClient((request) async {
        requests.add(request.url);
        return http.Response('', 403);
      }),
    );
  });

  testWidgets('a malformed draft cannot launch a custom link or check an unrelated signed-in project', (tester) async {
    final auth = FirebaseAuthRest('synthetic', projectId: 'test-project')
      ..user = FirebaseUser(uid: 'test', email: 'test@example.org', refreshToken: 'synthetic');
    addTearDown(auth.close);
    String? url;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/url_launcher'),
      (call) async {
        url = call.arguments['url'] as String;
        return true;
      },
    );
    await _show(tester, draft: 'bad/project-id', auth: auth);
    expect(find.text('Check access again'), findsNothing);
    await _tap(tester, 'Choose a Firebase project');
    expect(url, 'https://console.firebase.google.com/');
    expect(tester.takeException(), isNull);
  });
}

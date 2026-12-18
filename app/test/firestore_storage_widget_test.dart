import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_summary/core/format.dart';
import 'package:meeting_summary/data/database.dart';
import 'package:meeting_summary/l10n/l10n.dart';
import 'package:meeting_summary/l10n/zh.dart';
import 'package:meeting_summary/settings/settings.dart';
import 'package:meeting_summary/state/services.dart';
import 'package:meeting_summary/state/sync.dart';
import 'package:meeting_summary/sync/firebase_auth.dart';
import 'package:meeting_summary/ui/pages/settings_page.dart';
import 'package:meeting_summary/ui/theme.dart';

class _Auth extends FirebaseAuthRest {
  _Auth() : super('fake-key', projectId: 'demo') {
    user = FirebaseUser(uid: 'alice', email: 'alice@example.org', refreshToken: 'fake-refresh');
  }

  @override
  Future<String> idToken() async => 'fake-token';
}

void main() {
  test('storage sizes use binary units', () {
    expect(storageSize(0), '0 B');
    expect(storageSize(1024), '1 KiB');
    expect(storageSize(1572864), '1.5 MiB');
    expect(storageSize(1 << 30), '1 GiB');
  });

  testWidgets('settings shows account storage only after sync and links to the active project', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    final auth = _Auth();
    addTearDown(db.close);
    addTearDown(auth.close);
    addTearDown(tester.view.reset);
    addTearDown(() => L10n.use('en', 'English', const {}));
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(420, 800);
    var offline = true;
    var hasSetting = false;
    Future<http.Response> respond(http.Request request) async {
      if (offline) return http.Response('offline', 503);
      final query = jsonDecode(request.body)['structuredQuery'];
      final collection = query['from'].single['collectionId'];
      return http.Response(jsonEncode([
        if (hasSetting && collection == 'synced_settings')
          {
            'document': {
              'fields': {
                'id': {'stringValue': 'theme_mode'},
                'value': {'stringValue': 'dark'},
                'updated_at': {'integerValue': '1'},
              },
            },
          },
        {'readTime': '2026-12-15T10:00:00.000Z'},
      ]), 200);
    }

    Future<void> show(FirebaseAuthRest? session) async {
      await tester.pumpWidget(ProviderScope(
        key: ObjectKey(session),
        overrides: [
          initialSettingsProvider.overrideWithValue(const AppSettings(liveModel: 'test-live', firebaseProjectId: 'demo')),
          sessionAuthProvider.overrideWithValue(session),
          dbProvider.overrideWithValue(db),
        ],
        child: MaterialApp(theme: buildTheme(Brightness.light), home: const Scaffold(body: SettingsPage())),
      ));
      await tester.pumpAndSettle();
    }

    Future<void> tap(String label) async {
      final button = find.text(label);
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      await tester.tap(button);
      await tester.pumpAndSettle();
    }

    await http.runWithClient(() async {
      await show(auth);
      expect(find.text('Storage use will appear after sync completes.'), findsOneWidget);
      expect(find.text('About 0 B'), findsNothing);
      offline = false;
      await tap('Sync now');
      expect(find.text('About 0 B'), findsOneWidget);

      hasSetting = true;
      await tester.pump(const Duration(minutes: 2));
      await tester.pumpAndSettle();
      expect(find.text('About 1.17 KiB'), findsOneWidget);
      expect(find.textContaining('Synced documents 149 B'), findsOneWidget);
      tester.view.physicalSize = const Size(1200, 800);
      await tester.pumpAndSettle();
      String? opened;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        const MethodChannel('plugins.flutter.io/url_launcher'),
        (call) async {
          opened = call.arguments['url'] as String;
          return true;
        },
      );
      await tap('View project usage in Firebase');
      expect(opened, 'https://console.firebase.google.com/project/demo/usage');
      await show(null);
      expect(find.text('Firestore storage for this account'), findsNothing);
      expect(find.text('View project usage in Firebase'), findsNothing);

      L10n.use('zh-Hans', '简体中文', zh);
      await show(auth);
      expect(find.text('约 1.17 KiB'), findsOneWidget);
      expect(find.text('已同步文档 149 B · 默认索引 1.02 KiB · 不含音频'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    }, () => MockClient(respond));
  });
}

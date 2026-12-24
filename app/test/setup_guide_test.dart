import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_summary/core/lang.dart';
import 'package:meeting_summary/l10n/l10n.dart';
import 'package:meeting_summary/settings/settings.dart';
import 'package:meeting_summary/state/ui_language.dart';
import 'package:meeting_summary/sync/firestore_rules.dart';
import 'package:meeting_summary/ui/pages/settings_page.dart';
import 'package:meeting_summary/ui/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _english = Lang('en', 'English');
const _chinese = Lang('zh-Hans', '简体中文');
const _french = Lang('fr', 'Français');

Future<ProviderContainer> _show(WidgetTester tester, Lang lang, {double width = 420}) async {
  addTearDown(tester.view.reset);
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 760);
  final store = await SettingsStore.open();
  applyLang(store, lang);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        initialSettingsProvider.overrideWithValue(AppSettings(uiLanguage: lang.encode())),
        settingsStoreProvider.overrideWithValue(store),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.light),
        home: const Scaffold(body: SettingsPage()),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return ProviderScope.containerOf(tester.element(find.byType(SettingsPage)));
}

Future<void> _tap(WidgetTester tester, String label) async {
  final target = find.text(label);
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

Future<void> _saveKey(WidgetTester tester, String key) async {
  final field = find.byType(TextField).first;
  await tester.ensureVisible(field);
  await tester.enterText(field, key);
  await _tap(tester, tr('Save and verify'));
}

http.Response _translation(List<String> strings) => http.Response(
  jsonEncode({
    'candidates': [
      {
        'content': {
          'parts': [
            {'text': jsonEncode(strings)},
          ],
        },
      },
    ],
  }),
  200,
  headers: {'content-type': 'application/json; charset=utf-8'},
);

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });
  tearDown(() => L10n.use('en', 'English', const {}));

  testWidgets('the two guides work offline, switch locally and link to the correct setup pages', (tester) async {
    final opened = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/url_launcher'), (call) async {
      opened.add(call.arguments['url'] as String);
      return opened.length != 1;
    });
    final container = await _show(tester, _english);
    await tester.enterText(find.byType(TextField).first, 'unsaved-test-key');
    await _tap(tester, 'How to get an API key');
    await _tap(tester, 'Open Google AI Studio');
    expect(find.text('Could not open the browser'), findsOneWidget);
    expect(find.text('https://aistudio.google.com/apikey'), findsOneWidget);
    await _tap(tester, 'View rate limits');
    await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('English')));
    await tester.pumpAndSettle();
    await _tap(tester, '简体中文');
    expect(find.text('复制并验证密钥'), findsOneWidget);
    expect(find.text('用所选语言阅读指引'), findsOneWidget);
    expect(container.read(uiLangProvider).lang, _english);
    await _tap(tester, '关闭');
    expect(find.text('unsaved-test-key'), findsOneWidget);
    expect(container.read(settingsProvider).hasGemini, isFalse);

    tester.view.physicalSize = const Size(1150, 780);
    await tester.pumpAndSettle();
    await _tap(tester, 'How to set up sync');
    expect(find.textContaining('localhost'), findsOneWidget);
    expect(find.textContaining('(default)'), findsOneWidget);
    expect(find.textContaining('apiKey for Web API Key and projectId for Project ID'), findsOneWidget);
    await _tap(tester, 'Open Firebase console');
    await _tap(tester, 'Choose a Firebase project');
    expect(opened, [
      'https://aistudio.google.com/apikey',
      'https://aistudio.google.com/rate-limit',
      'https://console.firebase.google.com/',
      'https://console.firebase.google.com/',
    ]);
    await _tap(tester, 'Close');
  });

  testWidgets('the guide uses the draft project, copies the full rules and respects its own language', (tester) async {
    String? copied, opened;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = call.arguments['text'] as String;
      return null;
    });
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('plugins.flutter.io/url_launcher'), (call) async {
      opened = call.arguments['url'] as String;
      return true;
    });
    final container = await _show(tester, _english);
    await tester.enterText(find.byWidgetPredicate((w) => w is TextField && w.decoration?.hintText == 'my-meetings-1234'), 'test-project');
    await _tap(tester, 'How to set up sync');
    await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('English')));
    await tester.pumpAndSettle();
    await _tap(tester, '简体中文');
    expect(find.descendant(of: find.byType(AlertDialog), matching: find.textContaining('test-project')), findsOneWidget);
    await _tap(tester, '复制完整规则');
    expect(copied, await loadFirestoreRules());
    expect(copied, contains('match /voiceVaults/'));
    expect(find.text('已复制'), findsOneWidget);
    await _tap(tester, '打开规则编辑器');
    expect(opened, firestoreRulesUri('test-project').toString());
    await _tap(tester, '关闭');
    expect(container.read(settingsProvider).firebaseProjectId, isEmpty);
    expect(container.read(uiLangProvider).lang, _english);
  });

  testWidgets('Chinese is built in and key verification never translates Chinese or English', (tester) async {
    final calls = <String>[];
    await http.runWithClient(
      () async {
        final container = await _show(tester, _chinese);
        await _tap(tester, '如何设置同步');
        expect(find.text('发布访问规则'), findsOneWidget);
        expect(find.text('复制完整规则'), findsOneWidget);
        expect(find.text('连接另一台设备'), findsOneWidget);
        expect(find.textContaining('apiKey 对应 Web API Key，projectId 对应项目 ID'), findsOneWidget);
        await _tap(tester, '关闭');
        await _tap(tester, '如何获取 API Key');
        expect(find.text('登录 Google AI Studio'), findsOneWidget);
        await _tap(tester, '关闭');
        expect(calls, isEmpty);
        await _saveKey(tester, 'test-key');
        expect(find.text('已验证'), findsOneWidget);
        await container.read(uiLangProvider.notifier).select(_english);
        await tester.pumpAndSettle();
        await _saveKey(tester, 'another-test-key');
        expect(calls, ['GET', 'GET']);
      },
      () => MockClient((request) async {
        calls.add(request.method);
        return http.Response('{"models":[]}', 200);
      }),
    );
  });

  testWidgets('verifying a key resumes translation, both guides use the cache and removing the key restores English', (tester) async {
    var posts = 0;
    final sources = <String>[];
    Future<http.Response> respond(http.Request request) async {
      if (request.method == 'GET') {
        if (request.headers['x-goog-api-key'] == 'invalid') return http.Response('invalid key', 403);
        return http.Response('{"models":[]}', 200);
      }
      posts++;
      final body = jsonDecode(request.body);
      final batch = (jsonDecode(body['contents'][0]['parts'][0]['text']) as List).cast<String>();
      sources.addAll(batch);
      return _translation([for (final source in batch) 'FR $source']);
    }

    await http.runWithClient(() async {
      final container = await _show(tester, _english, width: 1200);
      await container.read(uiLangProvider.notifier).select(_french);
      await tester.pumpAndSettle();
      expect(container.read(uiLangProvider).error, isNotNull);
      await _tap(tester, 'How to get an API key');
      expect(find.text('Sign in to Google AI Studio'), findsOneWidget);
      await _tap(tester, 'Close');
      await _saveKey(tester, 'invalid');
      expect(posts, 0);
      await _saveKey(tester, 'test-gemini-key');
      expect(container.read(uiLangProvider).error, isNull);
      expect(sources, containsAll(['Sign in to Google AI Studio', 'Publish the access rules']));
      expect(sources.join(), isNot(contains('test-gemini-key')));
      final translated = posts;
      await _tap(tester, 'FR How to set up sync');
      expect(find.text('FR Publish the access rules'), findsOneWidget);
      expect(find.text('FR Copy all rules'), findsOneWidget);
      await _tap(tester, 'FR Close');
      await _saveKey(tester, '');
      await _tap(tester, 'How to get an API key');
      expect(find.text('Copy and verify the key'), findsOneWidget);
      await _tap(tester, 'Close');
      await _saveKey(tester, 'test-gemini-key');
      await _tap(tester, 'FR How to get an API key');
      expect(find.text('FR Copy and verify the key'), findsOneWidget);
      expect(posts, translated);
    }, () => MockClient(respond));
  });

  testWidgets('switching back to English stops further translation batches', (tester) async {
    final first = Completer<http.Response>();
    var posts = 0;
    await http.runWithClient(() async {
      final container = await _show(tester, _english);
      await _saveKey(tester, 'test-key');
      final language = container.read(uiLangProvider.notifier);
      await language.select(_french);
      await tester.pump();
      expect(posts, 1);
      await language.select(_english);
      first.complete(_translation([]));
      await tester.pumpAndSettle();
      expect(container.read(uiLangProvider).lang, _english);
      expect(posts, 1);
    }, () => MockClient((request) async {
      if (request.method == 'GET') return http.Response('{"models":[]}', 200);
      posts++;
      return first.future;
    }));
  });

  testWidgets('a partial translation falls back as a whole and retry updates an open guide', (tester) async {
    const title = 'How to get an API key';
    const step = 'Copy and verify the key';
    final cache = {for (final key in L10n.sources) key: key};
    cache[title] = 'Obtenir une clé API';
    cache[step] = '   ';
    SharedPreferences.setMockInitialValues({'ui_strings_fr': jsonEncode(cache)});
    final retry = Completer<http.Response>();
    final prompts = <String>[];
    await http.runWithClient(
      () async {
        final container = await _show(tester, _french);
        await _saveKey(tester, 'test-key');
        expect(container.read(uiLangProvider).error, isNotNull);
        expect(find.text(title), findsOneWidget);
        await _tap(tester, title);
        expect(find.text(step), findsOneWidget);
        await _tap(tester, 'Close');
        await _tap(tester, 'Retry');
        await _tap(tester, title);
        expect(find.text(step), findsOneWidget);
        retry.complete(_translation(['Copier et vérifier la clé']));
        await tester.pumpAndSettle();
        expect(container.read(uiLangProvider).error, isNull);
        expect(find.text('Copier et vérifier la clé'), findsOneWidget);
        expect(prompts, [
          jsonEncode([step]),
          jsonEncode([step]),
        ]);
      },
      () => MockClient((request) async {
        if (request.method == 'GET') return http.Response('{"models":[]}', 200);
        prompts.add(jsonDecode(request.body)['contents'][0]['parts'][0]['text'] as String);
        if (prompts.length == 1) return _translation(['']);
        return retry.future;
      }),
    );
  });
}

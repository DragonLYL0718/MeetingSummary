import 'dart:convert';
import 'dart:io';

import 'package:cryptography/cryptography.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_summary/ai/gemini_client.dart';
import 'package:meeting_summary/audio/audio_store_io.dart';
import 'package:meeting_summary/core/lang.dart';
import 'package:meeting_summary/core/models.dart';
import 'package:meeting_summary/core/summary_labels.dart';
import 'package:meeting_summary/data/database.dart';
import 'package:meeting_summary/data/repo.dart';
import 'package:meeting_summary/data/summary_shares.dart';
import 'package:meeting_summary/data/summary_translations.dart';
import 'package:meeting_summary/l10n/l10n.dart';
import 'package:meeting_summary/l10n/zh.dart';
import 'package:meeting_summary/settings/settings.dart';
import 'package:meeting_summary/state/services.dart';
import 'package:meeting_summary/state/summary_sharing.dart';
import 'package:meeting_summary/sync/share_api.dart';
import 'package:meeting_summary/ui/share_summary.dart';
import 'package:meeting_summary/ui/theme.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(initializeDateFormatting);
  late Repo repo;
  late ProviderContainer scope;
  late List<http.Request> calls;
  late bool offline;
  late int? failure;
  late SummaryVersion original;
  late int translationRequests;

  setUp(() async {
    FlutterSecureStorage.setMockInitialValues({});
    final db = AppDatabase(NativeDatabase.memory());
    repo = Repo(db, createAudioStore(db));
    calls = [];
    offline = false;
    failure = null;
    translationRequests = 0;
    final gemini = GeminiClient('test', client: MockClient((request) async {
      translationRequests++;
      return http.Response('unexpected request', 400);
    }));
    addTearDown(gemini.close);
    final client = MockClient((request) async {
      calls.add(request);
      if (failure != null) return http.Response('<html>Request rejected</html>', failure!);
      if (offline) return http.Response('{"error":"service_unavailable"}', 503);
      return http.Response('{"ok":true}', request.method == 'POST' ? 201 : 200);
    });
    scope = ProviderContainer(overrides: [
      dbProvider.overrideWithValue(db),
      repoProvider.overrideWithValue(repo),
      geminiProvider.overrideWithValue(gemini),
      initialSettingsProvider.overrideWithValue(const AppSettings()),
      shareApiProvider.overrideWithValue(ShareApi(client)),
    ]);
    await repo.insertSummary(SummariesCompanion.insert(
      id: 'one', title: 'Planning', createdAt: 1, updatedAt: 1,
      language: const Value('en|English'),
      content: const Value('{"tldr":"First","actions":[{"text":"removed item"}]}'),
      prompt: const Value('PRIVATE SOURCE'),
      pendingActions: const Value('[{"text":"pending task"}]'),
    ));
    await repo.insertActionItem(ActionItemsCompanion.insert(
      id: 't1', summaryId: const Value('one'), body: 'Review', createdAt: 1, updatedAt: 2,
    ));
    original = await repo.originalSummary('one');
  });
  tearDown(() async {
    scope.dispose();
    await repo.db.close();
    L10n.use('en', 'English', const {});
  });

  test('preview and envelope exclude source materials and unconfirmed or removed tasks', () async {
    final clear = shareDocument(original);
    expect(clear, isNot(contains('PRIVATE SOURCE')));
    expect(clear, isNot(contains('removed item')));
    expect(clear, isNot(contains('pending task')));
    expect(clear, contains('Review'));
    final sharing = scope.read(sharingProvider);
    final keys = await sharing.create(original, password: '', expiresAt: 0);
    final stored = (await repo.activeShares()).single;
    final post = calls.first;
    expect(post.method, 'POST');
    expect(post.url.fragment, isEmpty);
    expect(post.url.toString(), isNot(contains(keys.reader)));
    expect(post.body, isNot(contains('Review')));
    expect(post.body, isNot(contains(keys.token)));
    expect(stored.payload, isNot(contains(keys.reader)));
    expect(stored.payload, isNot(contains(keys.token)));
    expect((await sharing.keys(stored)).reader, keys.reader);
    await expectLater(sharing.keys(stored.copyWith(summaryId: 'other')), throwsA(isA<SecretBoxAuthenticationError>()));
    await sharing.refresh();
    expect(calls, hasLength(1));
    await repo.updateActionItem('t1', const ActionItemsCompanion(done: Value(true)));
    await sharing.refresh();
    expect(calls.last.method, 'PUT');
    expect(calls.last.url, post.url);
    expect(calls.last.headers['Authorization'], 'Bearer ${keys.token}');
    await sharing.changeExpiry(stored, 9999999999999);
    expect(calls.last.method, 'PATCH');
    expect((await repo.activeShares()).single.expiresAt, 9999999999999);
    await sharing.revoke(stored);
    expect(calls.last.method, 'DELETE');
    expect(await repo.activeShares(), isEmpty);
    expect((await repo.db.select(repo.db.summaryShares).getSingle()).payload, isEmpty);
    await sharing.refresh();
    expect(calls, hasLength(4));
  });

  test('failed updates keep last version, retry, and deletion always wins over delayed publication', () async {
    final sharing = scope.read(sharingProvider);
    await sharing.create(original, password: '', expiresAt: 0);
    final old = (await repo.activeShares()).single;
    await repo.updateSummary('one', const SummariesCompanion(title: Value('New title')));
    await expectLater(sharing.create(original, password: '', expiresAt: 0), throwsStateError);
    offline = true;
    await sharing.refresh();
    expect((await repo.activeShares()).single.revision, old.revision);
    expect(calls.last.method, 'PUT');
    offline = false;
    await sharing.refresh();
    expect((await repo.activeShares()).single.revision, greaterThan(old.revision));
    await repo.updateSummary('one', const SummariesCompanion(deleted: Value(true)));
    offline = true;
    await sharing.refresh();
    expect((await repo.activeShares()).single.revoking, isTrue);
    offline = false;
    await sharing.refresh();
    expect(calls.map((r) => r.method), ['POST', 'PUT', 'PUT', 'DELETE', 'DELETE']);
    expect(await repo.activeShares(), isEmpty);
  });

  test('a translated link follows only its own summary and waits for an up-to-date translation', () async {
    const chinese = Lang('zh-Hans', '简体中文');
    Future<SummaryVersion> translated(String title) async {
      final source = await repo.originalSummary('one');
      final copy = SummaryContent(title: title, actions: [SummaryAction('复核')]);
      return repo.saveTranslation(source, chinese, source.encodeTranslation(copy, summaryLabels(chinese)));
    }

    final sharing = scope.read(sharingProvider);
    final initial = await translated('初稿');
    final secret = await sharing.create(initial, password: '', expiresAt: 0);
    final id = secret.id;
    await repo.insertSummary(SummariesCompanion.insert(
      id: 'two', title: 'Private notes', createdAt: 3, updatedAt: 3,
    ));
    await repo.updateSummary('two', const SummariesCompanion(title: Value('Confidential')));
    await sharing.refresh();
    expect(calls, hasLength(1));
    await repo.updateSummary('one', const SummariesCompanion(title: Value('Revised')));
    // Even on a device with a configured client, link refresh cannot translate.
    await sharing.refresh();
    await sharing.refresh();
    expect(translationRequests, 0);
    expect(calls, hasLength(1));
    expect(await sharing.issues.first, contains(id));
    final updated = await translated('修订版');
    await sharing.refresh();
    expect(calls, hasLength(2));
    expect(calls.last.url, calls.first.url);
    expect(calls.last.method, 'PUT');
    expect(await sharing.issues.first, isEmpty);
    final encoded = jsonDecode(calls.last.body)['box'] as String;
    final box = SecretBox.fromConcatenation(base64Url.decode(base64Url.normalize(encoded)),
        nonceLength: 12, macLength: 16);
    final data = await AesGcm.with256bits().decrypt(box, secretKey: secret.contentKey, aad: utf8.encode(id));
    expect(utf8.decode(data), shareDocument(updated));
    expect(utf8.decode(data), isNot(contains('Revised')));
    await repo.updateActionItem('t1', const ActionItemsCompanion(done: Value(true)));
    await sharing.refresh();
    expect(calls, hasLength(3));
    expect(await sharing.issues.first, isEmpty);
    await repo.updateSummary('one', const SummariesCompanion(title: Value('Third revision')));
    await sharing.refresh();
    expect(calls, hasLength(3));
    await repo.updateSummary('one', const SummariesCompanion(deleted: Value(true)));
    await sharing.refresh();
    expect(calls.last.method, 'DELETE');
    expect(await repo.activeShares(), isEmpty);
    expect(translationRequests, 0);
  });

  test('a missing proxy or quota rejection never offers a link or schedules a publication', () async {
    final sharing = scope.read(sharingProvider);
    for (final code in [404, 405, 429]) {
      failure = code;
      await expectLater(sharing.create(original, password: '', expiresAt: 0),
          throwsA(isA<ShareFailure>().having((e) => e.status, 'status', code)));
      expect(await repo.activeShares(), isEmpty);
    }
    failure = null;
    await sharing.refresh();
    expect(calls.map((r) => r.method), ['POST', 'POST', 'POST']);
  });

  test('Dart and the web reader agree on protected and unprotected invitations', () async {
    try {
      final node = await Process.run('node', ['-e', "require('node:sqlite')"]);
      if (node.exitCode != 0) throw const ProcessException('node', []);
    } on ProcessException {
      if (Platform.environment['CI'] == 'true') rethrow;
      markTestSkipped('Requires Node 22.13+ for the local D1 fixture');
      return;
    }
    for (final password in ['', newSharePassword()]) {
      final keys = await scope.read(sharingProvider).create(original, password: password, expiresAt: 0);
      final url = keys.url(shareOrigin);
      final invitation = shareInvitation(original, url, password, 0);
      expect(invitation, contains('Link: $url'));
      expect(invitation, contains('Expires: Never'));
      expect(invitation.contains('Password:'), password.isNotEmpty);
      if (password.isNotEmpty) expect(url, isNot(contains(password)));
      final post = calls.last;
      // Use the actual reader code. Pass synthetic credentials through stdin,
      // not command arguments or log files.
      final process = await Process.start('node', ['--input-type=module', '-e', r"""
        import {readFileSync} from 'node:fs';
        import {fixture} from '../sharing/dev.mjs';
        import worker from '../sharing/worker.mjs';
        import {decryptSummary, parseFragment} from './web/share/crypto.mjs';
        const data = JSON.parse(readFileSync(0, 'utf8'));
        const {env, sqlite} = fixture();
        const post = await worker.fetch(new Request(data.api, data.request), env);
        if (post.status !== 201) process.exit(1);
        const link = parseFragment(new URL(data.url).hash);
        const envelope = await (await worker.fetch(new Request(data.api), env)).json();
        if (data.password && await decryptSummary(link, envelope, 'invalid').then(()=>true,()=>false)) process.exit(2);
        const summary = await decryptSummary(link, envelope, data.password);
        if (summary.title !== 'Planning' || summary.actions.length !== 1) process.exit(3);
        sqlite.close();
      """]);
      process.stdin.write(jsonEncode({
        'api': post.url.toString(),
        'request': {'method': post.method, 'headers': post.headers, 'body': post.body},
        'password': password, 'url': url,
      }));
      await process.stdin.close();
      final stderr = await utf8.decodeStream(process.stderr);
      expect(await process.exitCode, 0, reason: stderr);
    }
  }, timeout: const Timeout(Duration(minutes: 2)));

  testWidgets('Chinese sharing UI, English invitation, optional password and separate copy', (tester) async {
    tester.view.physicalSize = const Size(390, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    L10n.use('zh-Hans', '简体中文', zh);
    String copied = '';
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = call.arguments['text'] as String;
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await tester.pumpWidget(UncontrolledProviderScope(
      container: scope, child: MaterialApp(theme: buildTheme(Brightness.light), home: Scaffold(
        body: Builder(builder: (context) => TextButton(onPressed: () => showSummarySharing(context, 'one'), child: const Text('open'))),
      )),
    ));
    Future<void> tap(String text) async {
      await tester.ensureVisible(find.text(text).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text(text).first);
      await tester.pumpAndSettle();
    }
    await tap('open');
    await tap('密码保护');
    final pass = tester.widget<TextField>(find.byType(TextField)).controller!.text;
    expect(pass.length, greaterThanOrEqualTo(12));
    expect(tester.widget<CheckboxListTile>(find.byType(CheckboxListTile)).value, isTrue);
    await tap('复制时包含访问密码');
    await tap('预览分享内容');
    expect(find.text('Planning'), findsOneWidget);
    expect(find.text('Review'), findsOneWidget);
    expect(find.text('pending task'), findsNothing);
    expect(find.text('removed item'), findsNothing);
    expect(find.text('创建并复制链接'), findsOneWidget);
    await tap('复制时包含访问密码');
    expect(find.text('创建并复制分享信息'), findsOneWidget);
    await tester.ensureVisible(find.byTooltip('复制密码'));
    await tester.tap(find.byTooltip('复制密码'));
    await tester.pumpAndSettle();
    expect(copied, pass);
    Future<void> publish(String button) async {
      copied = '';
      await tester.ensureVisible(find.text(button));
      await tester.tap(find.text(button));
      await tester.pump();
      // PBKDF2 runs on a separate isolate, outside the widget's fake clock.
      for (var i = 0; i < 300 && copied.isEmpty; i++) {
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pump();
      }
      await tester.pumpAndSettle();
    }
    await publish('创建并复制分享信息');
    expect(copied, startsWith('Planning\nLink: $shareOrigin/share/#'));
    expect(copied, contains('\nPassword: $pass\nExpires: '));
    expect(copied.split('\n')[1], isNot(contains(pass)));
    await tap(tr('Create another link'));
    await tap('密码保护');
    await tap('复制时包含访问密码');
    await tap('预览分享内容');
    await publish('创建并复制链接');
    expect(copied, startsWith('$shareOrigin/share/#'));
    expect(copied, isNot(contains('\n')));
    expect((jsonDecode(calls.last.body) as Map)['salt'], isNotEmpty);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    scope.dispose();
    // Drift defers disposal of watched queries to a zero-duration timer.
    await tester.pump(const Duration(milliseconds: 1));
  });
}

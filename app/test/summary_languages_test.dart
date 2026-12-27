import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_summary/ai/gemini_client.dart';
import 'package:meeting_summary/core/lang.dart';
import 'package:meeting_summary/core/models.dart';
import 'package:meeting_summary/data/database.dart';
import 'package:meeting_summary/data/repo.dart';
import 'package:meeting_summary/data/summary_editor.dart';
import 'package:meeting_summary/data/summary_shares.dart';
import 'package:meeting_summary/data/summary_translations.dart';
import 'package:meeting_summary/l10n/l10n.dart';
import 'package:meeting_summary/l10n/zh.dart';
import 'package:meeting_summary/settings/settings.dart';
import 'package:meeting_summary/state/services.dart';
import 'package:meeting_summary/state/summary_languages.dart';
import 'package:meeting_summary/state/summary_sharing.dart';
import 'package:meeting_summary/ui/pages/recording_detail.dart';
import 'package:meeting_summary/ui/pages/summary.dart';
import 'package:meeting_summary/ui/theme.dart';
import 'package:meeting_summary/ui/translation_sync.dart';
import 'package:meeting_summary/ui/widgets.dart';

void main() {
  const fr = Lang('fr', 'Français');
  const en = Lang('en', 'English');
  late ProviderContainer container;
  late Repo repo;
  late AppDatabase db;
  late String id;
  late SummaryLanguages languages;
  late List<String> requests;
  late bool incomplete;
  late bool limited;

  Future<String?> save({Summary? replacing, String title = 'Meeting', List<String> ids = const ['r'],
      required List<SummaryAction> actions}) =>
      repo.saveGeneratedSummary(
        projectId: null, recordingIds: ids, title: title,
        content: SummaryContent(
          tldr: 'A brief meeting', points: [SummaryPoint('Agenda', ref: '00:04')],
          decisions: [SummaryPoint('Approved', ref: '00:24')], actions: actions, openQuestions: ['When?'],
        ),
        model: 'test', prompt: 'Private transcript', suggestions: [], language: en.encode(), replacing: replacing,
      );

  setUpAll(initializeDateFormatting);
  setUp(() async {
    requests = [];
    incomplete = false;
    limited = false;
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final client = GeminiClient('test', client: MockClient((request) async {
      final body = jsonDecode(utf8.decode(request.bodyBytes));
      final String text = body['contents'][0]['parts'][0]['text'];
      requests.add(text);
      if (body['generationConfig']['responseSchema']['type'] == 'OBJECT') {
        final summary = {
          'languageCode': 'en', 'languageName': 'English', 'title': 'Updated',
          'tldr': 'Updated notes', 'actions': [{'text': 'New task'}],
        };
        return http.Response(jsonEncode({
          'candidates': [
            {'content': {'parts': [{'text': jsonEncode(summary)}]}},
          ],
        }), 200);
      }
      if (limited && request.url.path.endsWith('/primary:generateContent')) return http.Response('limited', 429);
      final fields = jsonDecode(text) as List;
      final translated = [
        for (final field in fields.reversed) {'id': field['id'], 'text': 'FR ${field['text']}'},
      ];
      if (incomplete) translated.removeLast();
      return http.Response(jsonEncode({
        'candidates': [
          {'content': {'parts': [{'text': jsonEncode(translated)}]}},
        ],
      }), 200);
    }));
    addTearDown(client.close);
    container = ProviderContainer(overrides: [
      dbProvider.overrideWithValue(db),
      initialSettingsProvider.overrideWithValue(const AppSettings(
        geminiKey: 'test', translateModel: 'primary', translateFallbackModel: 'backup',
      )),
      geminiProvider.overrideWithValue(client),
    ]);
    addTearDown(container.dispose);
    repo = container.read(repoProvider);
    languages = container.read(summaryLanguagesProvider);
    for (final rec in ['r', 'r2']) {
      await repo.insertRecording(RecordingsCompanion.insert(
        id: rec, title: 'Test meeting', startedAt: 1, createdAt: 1, updatedAt: 1,
      ));
    }
    id = (await save(actions: [SummaryAction('Review', owner: 'Sam', due: '05/11')]))!;
  });

  test('regeneration matches project and exact recording set, leaving other copies alone', () async {
    final combinedId = (await save(ids: ['r', 'r2'], actions: []))!;
    final combined = (await repo.summary(combinedId))!;
    expect(matchesSummary(combined, null, ['r2', 'r']), isTrue);
    expect(matchesSummary(combined, null, ['r']), isFalse);
    expect(matchesSummary(combined, 'other', ['r2', 'r']), isFalse);
    expect(matchesSummary(combined.copyWith(deleted: true), null, ['r', 'r2']), isFalse);
    await expectLater(save(replacing: combined, actions: []), throwsStateError);
    expect(await save(replacing: combined, ids: ['r2', 'r'], title: 'Revised', actions: []), combinedId);
    expect((await repo.summary(id))!.title, 'Meeting');
    expect((await repo.summary(combinedId))!.title, 'Revised');
    await expectLater(save(replacing: combined, ids: ['r', 'r2'], actions: []), throwsStateError);
    expect(await db.select(db.summaries).get(), hasLength(2));
  });

  test('existing tasks and tombstones survive; only accepted suggestions are published', () async {
    final initial = (await repo.summary(id))!;
    final task = (await repo.originalSummary(id)).todos.single;
    await repo.updateActionItem(task.id, const ActionItemsCompanion(done: Value(true)));
    await repo.insertActionItem(ActionItemsCompanion.insert(
      id: 'removed', summaryId: Value(id), body: 'Archived', createdAt: 1, updatedAt: 1,
    ));
    await repo.deleteActionItem('removed');
    expect(await save(replacing: initial, title: 'Updated', actions: [
      SummaryAction(' review ', owner: 'Sam', due: '05/11'), SummaryAction('Archived'),
      SummaryAction('Check in'), SummaryAction('Check   in'), SummaryAction('Optional'),
    ]), id);
    final version = await repo.originalSummary(id);
    expect(version.summary.dirty, isTrue);
    expect(version.todos.single.id, task.id);
    expect(version.todos.single.done, isTrue);
    expect(version.toMarkdown(), isNot(contains('Check in')));
    final pending = pendingSummaryActions(version.summary);
    expect(pending.map((a) => a.text), ['Check in', 'Optional']);
    expect(await repo.reviewSummaryAction(version.summary, pending.first, accept: true), isTrue);
    expect(await repo.reviewSummaryAction(version.summary, pending.first, accept: true), isFalse);
    expect(await repo.reviewSummaryAction(version.summary, pending.last, accept: false), isTrue);
    final reviewed = await repo.originalSummary(id);
    expect(reviewed.todos.map((a) => a.body), ['Check in', 'Review']);
    expect(pendingSummaryActions(reviewed.summary), isEmpty);
    expect((await languages.load(id, fr)).toMarkdown(), contains('FR Check in'));
    expect(requests.single, isNot(contains('Archived')));
    expect(requests.single, isNot(contains('Optional')));
  });

  test('translation coalesces, retries on fallback and keeps time codes and task metadata local', () async {
    expect((await languages.load(id, en)).labels['link'], 'Link');
    expect(requests, isEmpty);
    limited = true;
    final copies = await Future.wait([languages.load(id, fr), languages.load(id, fr)]);
    expect(requests, hasLength(2));
    for (final value in ['Private transcript', 'Sam', '05/11', '00:04']) {
      expect(requests.first, isNot(contains(value)));
    }
    final copy = copies.first;
    expect(copy.labels['password'], 'FR Password');
    expect(copy.labels['expires'], 'FR Expires');
    expect(copy.labels['never'], 'FR Never');
    expect(copy.content.title, 'FR Meeting');
    expect(copy.content.points.single.ref, '00:04');
    expect(copy.content.decisions.single.ref, '00:24');
    expect(copy.content.openQuestions, ['FR When?']);
    expect(copy.toMarkdown(), contains('FR Review @Sam 05/11'));
    expect(copy.toMarkdown(), contains('FR Key points'));
    final task = copy.todos.single;
    await repo.updateActionItem(task.id, const ActionItemsCompanion(done: Value(true)));
    expect((await languages.load(id, fr)).todos.single.done, isTrue);
    await repo.deleteActionItem(task.id);
    expect((await languages.load(id, fr)).todos, isEmpty);
    expect(requests, hasLength(2));
    expect(await db.select(db.summaryTranslations).get(), hasLength(1));
  });

  test('a local task edit and regeneration advance beyond a newer device clock', () async {
    final future = nowMs() + 60000;
    await repo.insertActionItem(ActionItemsCompanion.insert(
      id: 'remote', summaryId: Value(id), body: 'Remote', createdAt: 1, updatedAt: future,
    ));
    final initial = await repo.originalSummary(id);
    final existing = initial.todos.firstWhere((task) => task.id != 'remote');
    await repo.updateActionItem(existing.id, const ActionItemsCompanion(done: Value(true)));
    final edited = (await repo.originalSummary(id)).todos.firstWhere((task) => task.id == existing.id);
    expect(edited.updatedAt, greaterThan(future));
    await save(replacing: initial.summary, title: 'Edited', actions: []);
    expect((await repo.summary(id))!.updatedAt, greaterThan(edited.updatedAt));
  });

  test('Markdown translation keeps references and ordering and shares only the visible blocks', () async {
    const markdown = '# Meeting\n> Personal note (#2 12:35) · **Verify**\n'
        '- [x] Second @Pat 📅 Monday\n- [ ] Review @Sam 📅 05/11\n'
        '```\n- [ ] code only\n```\n- Decision (00:24)\n';
    await repo.saveSummaryEdit(MarkdownEdit(await repo.originalSummary(id), markdown));
    final copy = await languages.load(id, fr);
    expect(copy.toMarkdown(), contains('# FR Meeting\n> FR Personal note (#2 12:35)'));
    expect(copy.toMarkdown(), contains('**FR Verify**'));
    expect(copy.toMarkdown(), contains('- [x] FR Second @Pat 📅 Monday\n- [ ] FR Review @Sam 📅 05/11'));
    expect(copy.toMarkdown(), contains('- FR Decision (00:24)'));
    expect(copy.toMarkdown(), contains('```\n- [ ] code only\n```'));
    final shared = jsonDecode(shareDocument(copy));
    expect(shared['actions'], isNull);
    expect(shared['blocks'].where((b) => b['kind'] == 'task'), hasLength(2));
    expect(shared['blocks'][1]['text'], contains('FR Personal note (#2 12:35)'));
    for (final private in ['Sam', '05/11', 'Pat', 'Monday', '12:35', '00:24', 'code only', ...copy.taskIds]) {
      expect(requests.single, isNot(contains(private)));
    }
    for (final private in ['taskIds', 'Private transcript', ...copy.taskIds]) {
      expect(shareDocument(copy), isNot(contains(private)));
    }
    await repo.updateActionItem(copy.taskIds[1], const ActionItemsCompanion(done: Value(true)));
    final checked = await languages.load(id, fr, refresh: false, create: false);
    expect(checked.toMarkdown(), contains('- [x] FR Review @Sam'));
    expect(requests, hasLength(1));

    final stale = (await repo.translation(id, fr))!;
    await repo.saveSummaryEdit(MarkdownEdit(await repo.originalSummary(id), '# New\nOnly this.'));
    final source = await repo.originalSummary(id);
    expect(SummaryVersion.saved(source.summary, source.todos, stale), isNull);
    final previous = SummaryVersion.snapshot(source.summary, stale)!;
    expect(previous.taskIds, copy.taskIds);
    expect(previous.toMarkdown(), copy.toMarkdown());
    expect(await repo.shareRevision(id, preview: previous), isNull);
    await expectLater(languages.load(id, fr, refresh: false), throwsA(isA<TranslationPending>()));
    expect((await languages.load(id, fr, refresh: false, create: false, allowSnapshot: true)).isSnapshot, isTrue);
    expect(requests, hasLength(1));
    final synced = await languages.load(id, fr);
    expect(synced.toMarkdown(), '# FR New\nFR Only this.');
    expect(requests.last, isNot(contains('Review')));
    expect(requests.last, isNot(contains('Verify')));
  });

  test('an incomplete remote task batch is not translated or shared', () async {
    await repo.saveSummaryEdit(MarkdownEdit(await repo.originalSummary(id), '# Summary\n- [ ] Review'));
    final source = await repo.originalSummary(id);
    await (db.update(db.actionItems)..where((t) => t.id.equals(source.taskIds.single)))
        .write(const ActionItemsCompanion(body: Value('Other device')));
    expect(await repo.shareRevision(id), isNull);
    await expectLater(languages.load(id, fr), throwsStateError);
    expect(requests, isEmpty);
  });

  test('a stale or incomplete translation cannot overwrite a copy; deletion tombstones it', () async {
    final source = await repo.originalSummary(id);
    await languages.load(id, fr);
    final prior = (await repo.translation(id, fr))!;
    await save(replacing: source.summary, title: 'Revised', actions: []);
    await expectLater(repo.saveTranslation(source, fr, prior.content), throwsStateError);
    incomplete = true;
    await expectLater(languages.load(id, fr), throwsStateError);
    expect(await repo.translation(id, fr), prior);
    expect((await languages.load(id, null)).content.title, 'Revised');
    incomplete = false;
    expect((await languages.load(id, fr)).content.title, 'FR Revised');
    expect(await db.select(db.summaryTranslations).get(), hasLength(1));
    await repo.updateSummary(id, const SummariesCompanion(deleted: Value(true)));
    expect((await repo.translation(id, fr))!.deleted, isTrue);
    await expectLater(languages.load(id, fr), throwsStateError);
  });

  Future<void> showPage(WidgetTester tester, Widget page) async {
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 800);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Scaffold(body: page),
      ),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String label) async {
    final target = find.text(label).last;
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  testWidgets('deferred languages stay frozen and selected languages can retry independently', (tester) async {
    const de = Lang('de', 'Deutsch');
    await languages.load(id, fr);
    await languages.load(id, de);
    await repo.saveSummaryEdit(MarkdownEdit(await repo.originalSummary(id), '# Edited'));
    final summary = (await repo.summary(id))!;
    await showPage(tester, Consumer(builder: (context, ref, child) => Column(children: [
      TextButton(onPressed: () => promptTranslationSync(context, ref, id), child: const Text('Open')),
      TranslationSyncNotice(summary: summary),
    ])));
    await tap(tester, 'Open');
    await tap(tester, 'Sync later');
    expect(requests, hasLength(2));
    await tap(tester, 'Sync translations');
    await tap(tester, de.name);
    incomplete = true;
    await tap(tester, 'Sync now');
    expect(requests, hasLength(3));
    expect(find.text('The translation was incomplete. Please try again.'), findsOneWidget);
    incomplete = false;
    await tap(tester, 'Retry');
    expect(requests, hasLength(4));
    await tap(tester, 'Close');
    expect(find.textContaining('Pending sync · Deutsch'), findsOneWidget);
    await tap(tester, 'Sync translations');
    await tap(tester, 'Sync now');
    await tap(tester, 'Close');
    expect(find.text('Sync translations'), findsNothing);
    expect(requests, hasLength(5));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('Chinese recording detail requires an explicit update and confirmation for a new task', (tester) async {
    L10n.use('zh-Hans', '简体中文', zh);
    addTearDown(() => L10n.use('en', 'English', const {}));
    await showPage(tester, const RecordingDetailPage(recordingId: 'r'));
    expect(find.text('查看总结 · Meeting'), findsOneWidget);
    await tap(tester, '再次生成总结');
    expect(tester.widget<Btn>(find.widgetWithText(Btn, tr('Generate'))).onPressed, isNull);
    await tap(tester, 'Meeting');
    await tap(tester, '更新总结');
    expect(find.text('Updated'), findsOneWidget);
    expect(find.text('新增待办建议'), findsOneWidget);
    expect(find.byType(Checkbox), findsOneWidget);
    await tap(tester, tr('Add'));
    expect(find.byType(Checkbox), findsNWidgets(2));
    expect(find.text('新增待办建议'), findsNothing);
    expect((await db.select(db.summaries).getSingle()).id, id);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('phone can switch between original and saved copy, then choose update or separate summary', (tester) async {
    await showPage(tester, SummaryDetailPage(summaryId: id));
    await tap(tester, 'Add language');
    await tap(tester, 'Français');
    expect(find.text('FR Meeting'), findsOneWidget);
    expect(find.text('FR Review'), findsOneWidget);
    await tap(tester, 'Français');
    await tap(tester, 'English · Original');
    expect(find.text('Meeting'), findsOneWidget);
    await tap(tester, 'English');
    await tap(tester, 'Français');
    expect(find.text('FR Meeting'), findsOneWidget);
    expect(requests, hasLength(1));
    await tap(tester, 'Regenerate');
    expect(find.text('Update summary'), findsOneWidget);
    await tap(tester, 'Save as a new summary');
    expect(find.text('Generate'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });
}

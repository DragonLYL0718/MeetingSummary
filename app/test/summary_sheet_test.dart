import 'dart:async';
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
import 'package:meeting_summary/data/database.dart';
import 'package:meeting_summary/l10n/l10n.dart';
import 'package:meeting_summary/l10n/zh.dart';
import 'package:meeting_summary/settings/settings.dart';
import 'package:meeting_summary/state/services.dart';
import 'package:meeting_summary/state/summary_jobs.dart';
import 'package:meeting_summary/ui/pages/summary.dart';
import 'package:meeting_summary/ui/theme.dart';

void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late Future<http.Response> Function() respond;
  late int attempts;
  final results = <String?>[];

  final success = http.Response(jsonEncode({
    'candidates': [
      {'content': {'parts': [{'text': '{"title":"Notes","actions":[{"text":"Send notes"}]}'}]}},
    ],
  }), 200);

  setUpAll(initializeDateFormatting);
  setUp(() async {
    attempts = 0;
    results.clear();
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final client = GeminiClient('test', client: MockClient((request) async {
      attempts++;
      return respond();
    }));
    addTearDown(client.close);
    container = ProviderContainer(overrides: [
      dbProvider.overrideWithValue(db),
      initialSettingsProvider.overrideWithValue(const AppSettings(geminiKey: 'test', summaryFallbackModel: 'backup')),
      geminiProvider.overrideWithValue(client),
    ]);
    addTearDown(container.dispose);
    await container.read(repoProvider).insertRecording(RecordingsCompanion.insert(
      id: 'r', title: 'Test meeting', startedAt: 1, createdAt: 1, updatedAt: 1,
    ));
  });

  Future<void> openSheet(WidgetTester tester, Size size) async {
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Scaffold(body: Builder(builder: (context) => Column(children: [
          TextButton(
            onPressed: () async => results.add(await showSummarySheet(context, projectId: null, recordingIds: ['r'])),
            child: const Text('Open'),
          ),
          const SummaryJobsPanel(),
        ]))),
      ),
    ));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }

  test('reversed selections share a job and stopping another selection keeps this one running', () async {
    await container.read(repoProvider).insertRecording(RecordingsCompanion.insert(
      id: 'r2', title: 'Test follow-up', startedAt: 2, createdAt: 2, updatedAt: 2,
    ));
    final pending = Completer<http.Response>();
    final bothStarted = Completer<void>();
    respond = () {
      if (attempts == 2) bothStarted.complete();
      return pending.future;
    };
    final jobs = container.read(summaryJobsProvider.notifier);
    Future<void> start(List<String> ids) => jobs.start(
      projectId: null, recordingIds: ids, firstTitle: 'Test meeting', templateId: 'meeting', extra: '',
    );
    final first = start(['r', 'r2']);
    await start(['r2', 'r']);
    final second = start(['r']);
    await bothStarted.future;
    expect(container.read(summaryJobsProvider), hasLength(2));
    jobs.stop(summaryJobKey(null, ['r']));
    await second;
    expect(container.read(jobsProvider).busy, isTrue);
    pending.complete(success);
    await first;
    expect(attempts, 2);
    final saved = await db.select(db.summaries).getSingle();
    expect(jsonDecode(saved.recordingIds), ['r', 'r2']);
    expect(container.read(summaryJobsProvider).values.single.summaryId, saved.id);
    expect(container.read(jobsProvider).busy, isFalse);
  });

  test('disposing the library stops pending work without a late write', () async {
    final pending = Completer<http.Response>();
    final started = Completer<void>();
    respond = () {
      started.complete();
      return pending.future;
    };
    final done = container.read(summaryJobsProvider.notifier).start(
      projectId: null, recordingIds: ['r'], firstTitle: 'Test meeting', templateId: 'meeting', extra: '',
    );
    await started.future;
    container.dispose();
    await done;
    pending.complete(success);
    await Future<void>.delayed(Duration.zero);
    expect(await db.select(db.summaries).get(), isEmpty);
  });

  testWidgets('both models limited stops a background summary and keeps the draft for another attempt', (tester) async {
    final backup = Completer<http.Response>();
    respond = () async => attempts == 1 ? http.Response('limited', 429) : backup.future;
    await openSheet(tester, const Size(1100, 900));
    await tester.enterText(find.byType(TextField), 'Focus on decisions');
    await tester.tap(find.text('Generate'));
    await tester.pump();
    expect(attempts, 2);
    expect(find.textContaining('Using fallback model · backup'), findsWidgets);
    await tester.tap(find.text('Run in background'));
    await tester.pumpAndSettle();
    backup.complete(http.Response('limited', 429));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(minutes: 5));
    expect(attempts, 2);
    expect(container.read(jobsProvider).busy, isFalse);
    await tester.tap(find.text('Summary failed · Review'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Both ${Models.summary} and backup'), findsOneWidget);
    expect(find.text('Focus on decisions'), findsOneWidget);
    expect(find.text('Stop generation'), findsNothing);
    respond = () async => success;
    await tester.tap(find.text('Generate'));
    await tester.pumpAndSettle();
    expect(attempts, 3);
    expect((await db.select(db.summaries).getSingle()).model, Models.summary);
  });

  testWidgets('stopping summary retries keeps the draft for a fresh generation', (tester) async {
    respond = () async => http.Response('busy', 503);
    await openSheet(tester, const Size(1000, 900));
    await tester.enterText(find.byType(TextField), 'Focus on decisions');
    await tester.tap(find.text('Generate'));
    await tester.pump();
    expect(find.text('Gemini is busy (503).'), findsOneWidget);
    expect(find.textContaining('Retry 1 in'), findsOneWidget);
    await tester.pump(const Duration(seconds: 2));
    expect(find.textContaining('Retry 2 in'), findsOneWidget);
    await tester.tap(find.text('Stop generation'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(minutes: 1));
    expect(attempts, 2);
    expect(container.read(jobsProvider).busy, isFalse);
    expect(find.text('Gemini is busy (503).'), findsNothing);
    expect(find.text('Focus on decisions'), findsOneWidget);
    expect(await db.select(db.summaries).get(), isEmpty);

    respond = () async => success;
    await tester.tap(find.text('Generate'));
    await tester.pumpAndSettle();
    expect(attempts, 3);
    expect(find.text('Generate'), findsNothing);
    final saved = await db.select(db.summaries).getSingle();
    expect(saved.prompt, contains('Focus on decisions'));
    expect(results, [saved.id]);
    expect(container.read(summaryJobsProvider), isEmpty);
  });

  testWidgets('a result during phone dismissal is saved without popping the underlying page', (tester) async {
    final pending = Completer<http.Response>();
    respond = () => pending.future;
    await openSheet(tester, const Size(360, 800));
    await tester.tap(find.text('Generate'));
    await tester.pump();
    expect(attempts, 1);
    expect(find.text('Stop generation').hitTestable(), findsOneWidget);
    await tester.binding.handlePopRoute();
    // Simulate a result arriving before the exit animation disposes the sheet.
    pending.complete(success);
    await tester.pumpAndSettle();
    expect(container.read(jobsProvider).busy, isFalse);
    expect(find.text('Open'), findsOneWidget);
    expect(results, [null]);
    final saved = await db.select(db.summaries).getSingle();
    expect((await db.select(db.actionItems).getSingle()).summaryId, saved.id);
    await tester.tap(find.text('Summary ready · View summary'));
    await tester.pumpAndSettle();
    expect(find.text('Notes'), findsOneWidget);
    expect(container.read(summaryJobsProvider), isEmpty);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('desktop summary retries after the sheet and original page are gone', (tester) async {
    respond = () async => attempts == 1 ? http.Response('busy', 503) : success;
    await openSheet(tester, const Size(1100, 900));
    await tester.enterText(find.byType(TextField), 'Include decisions');
    await tester.tap(find.text('Generate'));
    await tester.pump();
    await tester.tap(find.text('Run in background'));
    await tester.pumpAndSettle();
    expect(results, [null]);
    expect(find.text('Summary paused · Retry 1 pending'), findsOneWidget);
    expect(container.read(jobsProvider).busy, isTrue);
    await tester.pumpWidget(const MaterialApp(home: Text('Another project')));
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    expect(find.text('Another project'), findsOneWidget);
    expect(attempts, 2);
    expect(container.read(jobsProvider).busy, isFalse);
    final saved = await db.select(db.summaries).getSingle();
    expect(saved.prompt, contains('Include decisions'));
    expect(container.read(summaryJobsProvider).values.single.summaryId, saved.id);
    expect((await db.select(db.actionItems).getSingle()).summaryId, saved.id);
  });

  testWidgets('deleting a completed summary elsewhere removes the background link', (tester) async {
    final pending = Completer<http.Response>();
    respond = () => pending.future;
    await openSheet(tester, const Size(1100, 900));
    await tester.tap(find.text('Generate'));
    await tester.pump();
    await tester.tap(find.text('Run in background'));
    await tester.pumpAndSettle();
    pending.complete(success);
    await tester.pumpAndSettle();
    expect(find.text('Summary ready · View summary'), findsOneWidget);
    final saved = await db.select(db.summaries).getSingle();
    await container.read(repoProvider).updateSummary(saved.id, const SummariesCompanion(deleted: Value(true)));
    await tester.pumpAndSettle();
    expect(find.text('Summary ready · View summary'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('reopening an active job restores the draft and stops only on explicit request', (tester) async {
    final pending = Completer<http.Response>();
    respond = () => pending.future;
    await openSheet(tester, const Size(1100, 900));
    await tester.tap(find.text('Interview'));
    await tester.enterText(find.byType(TextField), 'Include quotes');
    await tester.tap(find.text('Generate'));
    await tester.pump();
    await tester.tapAt(const Offset(10, 400));
    await tester.pumpAndSettle();
    expect(container.read(jobsProvider).busy, isTrue);
    await tester.tap(find.text('Generating summary…'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Interview')).selected, isTrue);
    expect(find.text('Include quotes'), findsOneWidget);
    expect(find.text('Generate'), findsNothing);
    await tester.tap(find.text('Stop generation'));
    await tester.pumpAndSettle();
    pending.complete(success);
    await tester.pump();
    expect(attempts, 1);
    expect(container.read(summaryJobsProvider), isEmpty);
    expect(container.read(jobsProvider).busy, isFalse);
    expect(await db.select(db.summaries).get(), isEmpty);
    expect(find.text('Generate'), findsOneWidget);
  });

  testWidgets('background failures remain visible and a retry opens the result once', (tester) async {
    final pending = Completer<http.Response>();
    respond = () async => attempts == 1 ? pending.future : success;
    await openSheet(tester, const Size(360, 800));
    await tester.drag(find.byType(ListView), const Offset(0, -350));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'List deadlines');
    await tester.tap(find.text('Generate'));
    await tester.pump();
    await tester.tap(find.text('Run in background'));
    await tester.pumpAndSettle();
    pending.complete(http.Response('Invalid key', 403));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Summary failed · Review'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Invalid key'), findsOneWidget);
    await tester.drag(find.byType(ListView), const Offset(0, -350));
    await tester.pumpAndSettle();
    expect(find.text('List deadlines'), findsOneWidget);
    await tester.tap(find.text('Generate'));
    await tester.pumpAndSettle();
    expect(find.byType(SummaryDetailPage), findsOneWidget);
    expect(container.read(summaryJobsProvider), isEmpty);
    expect(attempts, 2);
    expect(await db.select(db.summaries).get(), hasLength(1));
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('Chinese summary shows both rate-limited models without a retry timer', (tester) async {
    L10n.use('zh-Hans', '简体中文', zh);
    addTearDown(() => L10n.use('en', 'English', const {}));
    respond = () async => http.Response('limited', 429);
    await openSheet(tester, const Size(375, 800));
    await tester.tap(find.text('生成'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(minutes: 5));
    expect(find.text('主模型 ${Models.summary} 和备用模型 backup 均已限流（429），已停止重试。'), findsOneWidget);
    expect(find.text('生成').hitTestable(), findsOneWidget);
    expect(find.text('后台运行'), findsNothing);
    expect(attempts, 2);
  });

  testWidgets('the Chinese stop button remains available during a retry after resizing', (tester) async {
    L10n.use('zh-Hans', '简体中文', zh);
    addTearDown(() => L10n.use('en', 'English', const {}));
    final pending = Completer<http.Response>();
    respond = () async => attempts == 1 ? http.Response('busy', 503) : pending.future;
    await openSheet(tester, const Size(1100, 900));
    await tester.tap(find.text('生成'));
    await tester.pump();
    expect(find.text('Gemini 服务繁忙（503）。'), findsOneWidget);
    expect(find.textContaining('秒后进行第 1 次重试'), findsOneWidget);
    tester.view.physicalSize = const Size(390, 760);
    await tester.pump(const Duration(seconds: 2));
    expect(find.text('生成中… · 第 1 次重试'), findsOneWidget);
    expect(find.text('后台运行').hitTestable(), findsOneWidget);
    await tester.tap(find.text('停止生成'));
    await tester.pumpAndSettle();
    pending.complete(success);
    await tester.pump();
    expect(find.text('生成'), findsOneWidget);
    expect(attempts, 2);
    expect(await db.select(db.summaries).get(), isEmpty);
  });
}

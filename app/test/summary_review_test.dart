import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_summary/audio/audio_store_io.dart';
import 'package:meeting_summary/core/models.dart';
import 'package:meeting_summary/data/database.dart';
import 'package:meeting_summary/data/repo.dart';
import 'package:meeting_summary/l10n/l10n.dart';
import 'package:meeting_summary/l10n/zh.dart';
import 'package:meeting_summary/settings/settings.dart';
import 'package:meeting_summary/state/services.dart';
import 'package:meeting_summary/ui/pages/home.dart';
import 'package:meeting_summary/ui/pages/lists.dart';
import 'package:meeting_summary/ui/pages/project.dart';
import 'package:meeting_summary/ui/pages/summary.dart';
import 'package:meeting_summary/ui/theme.dart';
import 'package:meeting_summary/ui/widgets.dart';

void main() {
  late AppDatabase db;
  late Repo repo;
  late String project;

  setUpAll(initializeDateFormatting);
  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    repo = Repo(db, createAudioStore(db));
    project = await repo.createProject('Test project');
    final actions = [SummaryAction('Send draft'), SummaryAction('Review notes', owner: 'Sam', due: '05/11')];
    await repo.insertSummary(SummariesCompanion.insert(
      id: 's',
      projectId: Value(project),
      title: 'Test summary',
      content: Value(jsonEncode(SummaryContent(title: 'Test summary', actions: actions).toJson())),
      suggestions: Value(MemorySuggestion.encodeList([
        MemorySuggestion(kind: 'add', section: 'People', text: 'Sam leads design'),
      ])),
      createdAt: 1,
      updatedAt: 1,
    ));
    for (final (index, action) in actions.indexed) {
      await repo.insertActionItem(ActionItemsCompanion.insert(
        id: 't$index',
        projectId: Value(project),
        summaryId: const Value('s'),
        body: action.text,
        owner: Value(action.owner),
        due: Value(action.due),
        createdAt: index,
        updatedAt: 1,
        dirty: const Value(false),
      ));
    }
  });
  tearDown(() async {
    L10n.use('en', 'English', const {});
    await db.close();
  });

  Future<void> showPage(WidgetTester tester, Size size, {Widget page = const SummaryDetailPage(summaryId: 's')}) async {
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = size;
    await tester.pumpWidget(ProviderScope(
      overrides: [dbProvider.overrideWithValue(db), initialSettingsProvider.overrideWithValue(const AppSettings())],
      child: MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Scaffold(body: page),
      ),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  testWidgets('editing a suggestion on a phone requires an explicit nonempty acceptance', (tester) async {
    L10n.use('zh-Hans', '简体中文', zh);
    await showPage(tester, const Size(360, 800));
    await tap(tester, find.text('编辑'));
    final field = find.byType(TextField);
    expect(tester.widget<TextField>(field).controller!.text, 'Sam leads design');
    await tester.enterText(field, '   ');
    await tester.pump();
    expect(tester.widget<Btn>(find.widgetWithText(Btn, '保存并接受')).onPressed, isNull);
    await tester.enterText(field, 'Discard this');
    await tap(tester, find.text('取消'));
    expect(find.text('Sam leads design'), findsOneWidget);
    expect(await db.select(db.memoryRevisions).get(), hasLength(1));

    await tap(tester, find.text('编辑'));
    await tester.enterText(field, ' Sam leads research ');
    // The dialog stays open when the page switches to two columns.
    tester.view.physicalSize = const Size(1200, 900);
    await tester.pumpAndSettle();
    expect(tester.widget<TextField>(field).controller!.text, ' Sam leads research ');
    await tap(tester, find.text('保存并接受'));
    expect(find.text('Sam leads research'), findsOneWidget);
    expect(find.text('已接受'), findsOneWidget);
    expect(find.text('编辑'), findsNothing);
    expect(find.text('全部接受'), findsNothing);
    expect(await repo.currentMemory(project), contains('- Sam leads research'));
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('select all shows the project recording count even with a partial selection', (tester) async {
    L10n.use('zh-Hans', '简体中文', zh);
    await showPage(tester, const Size(360, 800), page: ProjectPage(projectId: project));
    expect(find.textContaining('全选'), findsNothing);
    for (var i = 0; i < 15; i++) {
      await repo.insertRecording(RecordingsCompanion.insert(
        id: 'r$i',
        projectId: Value(i == 0 ? null : project),
        title: 'Recording $i',
        startedAt: i,
        endedAt: Value(i + 1000),
        createdAt: i,
        updatedAt: i,
      ));
    }
    await tester.pumpAndSettle();
    await tap(tester, find.text('全选 14 段'));
    expect(find.text('已选 14 段'), findsOneWidget);
    await tap(tester, find.byType(Checkbox).first);
    expect(find.text('已选 13 段'), findsOneWidget);
    await tap(tester, find.text('全选 14 段'));
    expect(find.text('已选 14 段'), findsOneWidget);
    await tap(tester, find.byTooltip('取消选择'));
    expect(find.text('已选 14 段'), findsNothing);
    tester.view.physicalSize = const Size(1200, 900);
    await repo.moveRecordings(['r1'], null);
    await tester.pumpAndSettle();
    expect(find.text('全选 13 段'), findsOneWidget);
    await tap(tester, find.text('总结 1'));
    expect(find.textContaining('全选'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('removing the last project to-do updates its count and clears the card', (tester) async {
    L10n.use('zh-Hans', '简体中文', zh);
    await showPage(tester, const Size(420, 800), page: ProjectPage(projectId: project));
    await tap(tester, find.text('待办 2'));
    for (final count in [1, 0]) {
      await tap(tester, find.byTooltip('移除待办').first);
      await tap(tester, find.text('移除'));
      expect(find.text('待办 $count'), findsOneWidget);
    }
    expect(find.text('可以手动添加待办，也可以从会议总结中提取。'), findsOneWidget);
    expect(find.byType(AppCard), findsNothing);
    expect(find.byTooltip('添加待办'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('project to-dos can be added without a summary and survive a layout change', (tester) async {
    L10n.use('zh-Hans', '简体中文', zh);
    final empty = (await tester.runAsync(() => repo.createProject('New project')))!;
    await showPage(tester, const Size(360, 720), page: ProjectPage(projectId: empty));
    await tap(tester, find.text('待办 0'));
    await tap(tester, find.byTooltip('添加待办'));
    final fields = find.byType(TextField);
    expect(find.text('保存到'), findsNothing);
    await tester.enterText(fields.first, '  ');
    await tester.pump();
    expect(tester.widget<Btn>(find.widgetWithText(Btn, '添加')).onPressed, isNull);
    await tester.enterText(fields.first, 'Discard this');
    await tap(tester, find.text('取消'));
    expect(find.text('待办 0'), findsOneWidget);

    await tap(tester, find.byTooltip('添加待办'));
    await tester.enterText(fields.first, '  Review draft  ');
    await tester.enterText(fields.at(1), '  Sam ');
    await tester.enterText(fields.last, ' 01/07 ');
    tester.view.physicalSize = const Size(1200, 900);
    await tester.pumpAndSettle();
    await tap(tester, find.text('添加'));
    expect(find.text('待办 1'), findsOneWidget);
    expect(find.text('添加待办'), findsOneWidget);
    expect(find.text('Review draft'), findsOneWidget);
    expect(find.text('Sam · 01/07'), findsOneWidget);
    final added = await (db.select(db.actionItems)..where((a) => a.projectId.equals(empty))).getSingle();
    expect(added.summaryId, isNull);
    await tap(tester, find.byType(Checkbox));
    expect(find.text('待办 0'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('all to-dos can add to a project alongside its summary items', (tester) async {
    await showPage(tester, const Size(375, 720), page: const TodosPage());
    await tap(tester, find.text('Add to-do'));
    await tester.enterText(find.byType(TextField).first, 'Book a room');
    await tap(tester, find.text('Unfiled'));
    await tap(tester, find.text('Test project').last);
    await tap(tester, find.text('Add'));
    expect(find.text('3 open'), findsOneWidget);
    expect(find.text('Book a room'), findsOneWidget);
    final added = await (db.select(db.actionItems)..where((a) => a.body.equals('Book a room'))).getSingle();
    expect(added.projectId, project);
    expect(added.summaryId, isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('Home accepts a text-only unfiled to-do from the keyboard', (tester) async {
    await showPage(tester, const Size(1440, 900), page: const HomePage());
    await tap(tester, find.byTooltip('Add to-do'));
    await tester.enterText(find.byType(TextField).first, 'Send invite');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(find.text('Send invite'), findsOneWidget);
    final added = await (db.select(db.actionItems)..where((a) => a.body.equals('Send invite'))).getSingle();
    expect(added.projectId, isNull);
    expect(added.summaryId, isNull);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('removal is distinct from completion and copied Markdown uses the remaining to-dos', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = call.arguments['text'] as String;
      return null;
    });
    await showPage(tester, const Size(1200, 900));
    final remove = find.byTooltip('Remove to-do');
    await tap(tester, remove.first);
    await tap(tester, find.text('Cancel'));
    expect(remove, findsNWidgets(2));
    await tap(tester, find.byType(Checkbox).last);
    expect(tester.widget<Checkbox>(find.byType(Checkbox).last).value, isTrue);
    await tap(tester, remove.first);
    tester.view.physicalSize = const Size(720, 900);
    await tester.pumpAndSettle();
    await tap(tester, find.text('Remove'));
    expect(find.text('Send draft'), findsNothing);
    final removed = await (db.select(db.actionItems)..where((a) => a.id.equals('t0'))).getSingle();
    expect(removed.deleted, isTrue);
    expect(removed.done, isFalse);
    expect(removed.dirty, isTrue);
    expect(removed.updatedAt, greaterThan(1));
    await tap(tester, find.text('Copy Markdown'));
    expect(copied, contains('- Review notes @Sam 05/11'));
    expect(copied, isNot(contains('Send draft')));
    await tap(tester, remove);
    await tap(tester, find.text('Remove'));
    expect(remove, findsNothing);
    await tap(tester, find.text('Copy Markdown'));
    expect(copied, '# Test summary\n\n');
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });
}

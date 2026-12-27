import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_summary/audio/audio_store_io.dart';
import 'package:meeting_summary/core/summary_markdown.dart';
import 'package:meeting_summary/data/database.dart';
import 'package:meeting_summary/data/repo.dart';
import 'package:meeting_summary/data/summary_editor.dart';
import 'package:meeting_summary/data/summary_translations.dart';
import 'package:meeting_summary/settings/settings.dart';
import 'package:meeting_summary/state/services.dart';
import 'package:meeting_summary/ui/common.dart';
import 'package:meeting_summary/ui/summary_editor.dart';
import 'package:meeting_summary/ui/theme.dart';

void main() {
  late AppDatabase db;
  late Repo repo;
  late String project;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    repo = Repo(db, createAudioStore(db));
    project = await repo.createProject('Design review');
    await repo.insertSummary(SummariesCompanion.insert(
      id: 's', projectId: Value(project), title: 'Week 2', createdAt: 1, updatedAt: 1,
      content: const Value('{"title":"Week 2","tldr":"Workshop","noteVersions":{"r":"v1"}}'),
    ));
    for (final name in ['Draft', 'Review']) {
      await repo.insertActionItem(ActionItemsCompanion.insert(
        id: name, projectId: Value(project), summaryId: const Value('s'), body: name,
        owner: const Value('Sam'), due: const Value('Friday'), createdAt: name == 'Draft' ? 1 : 2,
        updatedAt: 1, dirty: const Value(false),
      ));
    }
  });
  tearDown(() => db.close());

  Future<ActionItem> read(String id) =>
      (db.select(db.actionItems)..where((t) => t.id.equals(id))).getSingle();
  Future<SummaryVersion> version() => repo.originalSummary('s');

  test('only genuine tasks are linked and literal markers survive export', () {
    const raw = '> - [ ] example\n    - [ ] indented\n```md\n- [ ] code\n```\n'
        '~~~\n- [x] more code\n~~~\n- [X] Real @Sam Lee 📅 Fri 31\n- [ ]   ';
    final task = markdownTasks(raw).single;
    expect(task.line, 8);
    expect((task.body, task.owner, task.due, task.done), ('Real', 'Sam Lee', 'Fri 31', true));
    final escaped = MarkdownTask.format('Contact @team 📅 notes', 'Sam Lee', '', false);
    expect(markdownTasks(escaped).single.body, 'Contact @team 📅 notes');
  });

  test('editing and reordering maintain IDs, source metadata and a single task per line', () async {
    final old = await version();
    expect(editableMarkdown(old), contains('- [ ] Draft @Sam 📅 Friday'));
    const raw = '# New heading\n\n> A custom paragraph\n\n**Data**\n\n'
        '- [x] Review @Sam 📅 Friday\n- [ ] Rewrite @Sam 📅 Friday\n';
    final edit = MarkdownEdit(old, raw);
    expect(edit.needsReview, isTrue);
    await repo.saveSummaryEdit(edit);
    final changed = await version();
    expect(changed.complete, isTrue);
    expect(changed.summary.title, 'New heading');
    expect(changed.content.tldr, 'A custom paragraph');
    expect(changed.toMarkdown(), raw);
    expect(changed.taskIds, ['Review', 'Draft']);
    expect(jsonDecode(changed.summary.content)['noteVersions'], {'r': 'v1'});
    expect((await read('Draft')).body, 'Rewrite');
    expect((await read('Review')).done, isTrue);
    expect((await read('Review')).dirty, isTrue);
    final added = MarkdownEdit(changed, '$raw- [ ] Follow up');
    await repo.saveSummaryEdit(added);
    final updated = await version();
    await repo.saveSummaryEdit(MarkdownEdit(updated, updated.toMarkdown()));
    expect((await version()).todos, hasLength(3));
    expect((await version()).taskIds, updated.taskIds);
  });

  test('remove can detach or delete, advancing the summary even for its last task', () async {
    final source = await version();
    final edit = MarkdownEdit(source, '# Week 2\n\nCustom content')..deleteGlobally.add('Review');
    await repo.saveSummaryEdit(edit);
    final updated = await version();
    expect(updated.todos, isEmpty);
    expect(updated.summary.updatedAt, greaterThan(source.summary.updatedAt));
    final detached = await read('Draft');
    expect(detached.summaryId, isNull);
    expect(detached.projectId, project);
    expect(detached.deleted, isFalse);
    expect(detached.dirty, isTrue);
    expect((await read('Review')).deleted, isTrue);
  });

  test('removing the heading never republishes the deleted title', () async {
    final source = await version();
    final text = editableMarkdown(source).replaceFirst('# Week 2\n\n', '');
    await repo.saveSummaryEdit(MarkdownEdit(source, text));
    final updated = await version();
    expect(updated.summary.title, isNot('Week 2'));
    expect(updated.toMarkdown(), text);
  });

  test('a global edit, toggle or deletion only affects the associated line', () async {
    const raw = '# Week 2\r\n\r\n- [ ] Draft @Sam 📅 Friday\r\n'
        '**Do not change**\r\n+ [ ] Review @Sam 📅 Friday\r\n';
    await repo.saveSummaryEdit(MarkdownEdit(await version(), raw));
    final item = await read('Review');
    await repo.editActionDetails(item, 'Revise', 'Lee', 'May 3');
    final updated = raw.replaceFirst('Review @Sam 📅 Friday', 'Revise @Lee 📅 May 3');
    expect((await version()).toMarkdown(), updated);
    await repo.updateActionItem('Draft', const ActionItemsCompanion(done: Value(true)));
    final checked = updated.replaceFirst('[ ]', '[x]');
    expect((await version()).toMarkdown(), checked);
    await repo.deleteActionItem('Review');
    expect((await version()).toMarkdown(), checked.replaceFirst('+ [ ] Revise @Lee 📅 May 3\r\n', ''));
    expect((await version()).taskIds, ['Draft']);
    await expectLater(repo.editActionDetails(item, 'Stale', '', ''), throwsStateError);
  });

  test('ambiguous matches require explicit resolution and stale saves are atomic', () async {
    final source = await version();
    final edit = MarkdownEdit(source, '# Title\n- [ ] First\n- [ ] Second');
    expect(edit.resolved, isFalse);
    await expectLater(repo.saveSummaryEdit(edit), throwsStateError);
    for (final (i, change) in edit.tasks.indexed) {
      change.previous = source.todos[1 - i];
      change.resolved = true;
    }
    await repo.saveSummaryEdit(edit);
    final current = await version();
    expect(current.taskIds, ['Review', 'Draft']);
    final stale = MarkdownEdit(current, '# Stale');
    await repo.updateActionItem('Draft', const ActionItemsCompanion(done: Value(true)));
    await expectLater(repo.saveSummaryEdit(stale), throwsStateError);
    expect((await version()).todos, hasLength(2));
    final conflict = MarkdownEdit(await version(), '# Stale');
    await expectLater(repo.saveSummaryEdit(conflict, validate: () async {
      throw StateError('Notes changed');
    }), throwsStateError);
    expect((await version()).summary.title, 'Title');
    expect((await version()).todos, hasLength(2));
  });

  test('same text with distinct owners survives reordering and ambiguous renames require a choice', () async {
    await repo.editActionDetails(await read('Review'), 'Draft', 'Lee', 'Monday');
    final edit = MarkdownEdit(await version(), '# Week 2\n- [x] Draft @Lee 📅 Monday\n- [ ] Draft @Sam 📅 Friday');
    await repo.saveSummaryEdit(edit);
    final current = await version();
    expect(current.taskIds, ['Review', 'Draft']);
    expect(current.complete, isTrue);
    final changed = MarkdownEdit(current, '# Week 2\n- [ ] Draft @A\n- [ ] Draft @B');
    expect(changed.resolved, isFalse);
    await expectLater(repo.saveSummaryEdit(changed), throwsStateError);
  });

  Future<void> open(WidgetTester tester, {String? proposal}) async {
    final original = (await tester.runAsync(version))!;
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 740);
    await tester.pumpWidget(ProviderScope(
      overrides: [dbProvider.overrideWithValue(db), initialSettingsProvider.overrideWithValue(const AppSettings())],
      child: MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Scaffold(body: Consumer(builder: (context, ref, _) => Column(children: [
          TextButton(
            onPressed: () => editSummary(context, ref, original,
                proposedMarkdown: proposal, extra: proposal == null ? null : {'noteVersions': {'r': 'v2'}}),
            child: const Text('Open'),
          ),
          TodoTile(original.todos.first),
        ]))),
      ),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String text) async {
    await tester.tap(find.text(text).last);
    await tester.pumpAndSettle();
  }

  testWidgets('Markdown preview and cancelled task removal do not write anything', (tester) async {
    await open(tester);
    await tap(tester, 'Open');
    await tester.enterText(find.byType(TextField), '# New\n**Notes**\n- [ ] Draft @Sam 📅 Friday');
    await tap(tester, 'Preview');
    expect(find.text('New'), findsOneWidget);
    await tap(tester, 'Save');
    expect(find.text('Also delete from all to-dos'), findsOneWidget);
    await tap(tester, 'Cancel');
    await tap(tester, 'Cancel');
    expect((await version()).summary.title, 'Week 2');
    expect((await version()).todos, hasLength(2));
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('reviewing unchanged text can still advance the note baseline', (tester) async {
    final original = (await tester.runAsync(version))!;
    await open(tester, proposal: editableMarkdown(original));
    await tap(tester, 'Open');
    expect(find.text('The notes were reviewed. No text changes are needed.'), findsOneWidget);
    await tap(tester, 'Apply update');
    expect(jsonDecode((await version()).summary.content)['noteVersions'], {'r': 'v2'});
    expect((await version()).content.markdown, isEmpty);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('global to-do dialog edits details without changing task identity', (tester) async {
    await open(tester);
    await tester.tap(find.byTooltip('Edit to-do'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'Send draft');
    await tap(tester, 'Save');
    expect((await read('Draft')).body, 'Send draft');
    expect((await read('Draft')).owner, 'Sam');
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });
}

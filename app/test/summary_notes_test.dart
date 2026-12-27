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
import 'package:meeting_summary/ai/gemini_retry.dart';
import 'package:meeting_summary/ai/summary_update.dart';
import 'package:meeting_summary/data/database.dart';
import 'package:meeting_summary/data/recording_notes.dart';
import 'package:meeting_summary/data/repo.dart';
import 'package:meeting_summary/data/summary_editor.dart';
import 'package:meeting_summary/data/summary_translations.dart';
import 'package:meeting_summary/settings/settings.dart';
import 'package:meeting_summary/state/services.dart';
import 'package:meeting_summary/ui/pages/summary.dart';
import 'package:meeting_summary/ui/theme.dart';

void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late Repo repo;
  late Jobs jobs;
  late List<String> requests;
  late Map<String, dynamic> response;
  setUpAll(initializeDateFormatting);
  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    requests = [];
    final client = GeminiClient('test', client: MockClient((request) async {
      final body = jsonDecode(utf8.decode(request.bodyBytes));
      requests.add(body['contents'][0]['parts'][0]['text'] as String);
      return http.Response.bytes(utf8.encode(jsonEncode({
        'candidates': [
          {'content': {'parts': [{'text': jsonEncode(response)}]}},
        ],
      })), 200);
    }));
    addTearDown(client.close);
    container = ProviderContainer(overrides: [
      dbProvider.overrideWithValue(db),
      initialSettingsProvider.overrideWithValue(const AppSettings(geminiKey: 'test', summaryModel: 'test')),
      geminiProvider.overrideWithValue(client),
    ]);
    addTearDown(container.dispose);
    jobs = container.read(jobsProvider);
    repo = container.read(repoProvider);
    for (final (index, id) in ['r1', 'r2'].indexed) {
      await repo.insertRecording(RecordingsCompanion.insert(
        id: id, title: 'Meeting $id', startedAt: index * 1000000, createdAt: 1, updatedAt: 1,
        endedAt: Value(index * 1000000 + 900000), durationMs: const Value(900000),
      ));
      await repo.addRecordingNote(id, ms: 755000, body: 'Personal $id');
    }
    response = {
      'title': 'Review', 'languageCode': 'en',
      'noteQuestions': [
        {'key': 'N1.1', 'question': 'Friday afternoon?'},
        {'key': 'N2.1', 'question': 'Room available?'},
        {'key': 'N6.4', 'question': 'Unknown source'},
      ],
    };
  });

  Future<String> generate(List<String> ids) =>
      jobs.createSummary(projectId: null, recordingIds: ids, templateId: 'meeting', control: GeminiControl());

  test('preview and saved prompt agree; source times are grounded in selected recordings', () async {
    final preview = await jobs.buildSummaryPrompt(projectId: null, recordingIds: ['r1'], templateId: 'meeting');
    final single = await repo.originalSummary(await generate(['r1']));
    expect(preview, requests.single);
    expect(single.summary.prompt, preview);
    expect(preview, contains('Personal r1'));
    expect(preview, isNot(contains('Personal r2')));
    expect(single.content.openQuestions, ['Personal note (12:35) · Friday afternoon?']);
    expect(single.todos, isEmpty);
    expect(single.summary.suggestions, '[]');
    final combined = await repo.originalSummary(await generate(['r2', 'r1']));
    expect(combined.content.openQuestions, [
      'Personal note (#1 12:35) · Friday afternoon?', 'Personal note (#2 12:35) · Room available?',
    ]);
    await repo.updateRecording('r1', const RecordingsCompanion(title: Value('Rename')));
    await repo.deleteRecordingNote((await repo.recordingNotes('r2')).single);
    final current = await repo.recordingNotes('r1');
    expect(notesChanged(single.summary, current), isFalse);
    expect(notesChanged(combined.summary, current), isTrue);
  });

  test('note refresh uses saved Markdown, keeps previews private and refuses stale edits', () async {
    final id = await generate(['r1']);
    const markdown = '# Custom\n\nUnrelated **manual** wording\n\n## Room\nPending';
    await repo.saveSummaryEdit(MarkdownEdit(await repo.originalSummary(id), markdown));
    final original = await repo.originalSummary(id);
    await repo.editRecordingNote((await repo.recordingNotes('r1')).single, 'New room');
    expect(notesChanged(original.summary, await repo.recordingNotes('r1')), isTrue);
    response = {
      'noteLabel': 'Personal note',
      'edits': [
        {'line': 6, 'before': 'Pending', 'after': 'Pending · {{N1.1}} Room 5?'},
      ],
    };
    final preview = await jobs.previewNoteUpdate(original.summary, markdown, GeminiControl());
    expect(requests.last, contains('Unrelated **manual** wording'));
    expect(requests.last, contains('New room'));
    expect(requests.last, isNot(contains('Personal r1')));
    expect(preview.markdown, '$markdown · Personal note (12:35) Room 5?');
    expect(await repo.summary(id), original.summary);
    Future<void> apply() => repo.saveSummaryEdit(MarkdownEdit(original, preview.markdown),
        validate: () => jobs.validateNoteUpdate(original.summary, preview.input),
        extra: {'noteVersions': preview.input.versions});
    await repo.deleteRecordingNote((await repo.recordingNotes('r1')).single);
    await expectLater(apply(), throwsStateError);
    expect(await repo.summary(id), original.summary);
    response = {'edits': []};
    final fresh = await jobs.previewNoteUpdate(original.summary, markdown, GeminiControl());
    expect(requests.last, contains('Removed note at #1 12:35'));
    expect(requests.last, isNot(contains('New room')));
    await repo.saveSummaryEdit(MarkdownEdit(original, fresh.markdown),
        validate: () => jobs.validateNoteUpdate(original.summary, fresh.input),
        extra: {'noteVersions': fresh.input.versions});
    final updated = (await repo.summary(id))!;
    expect(notesChanged(updated, const []), isFalse);
    expect((await repo.originalSummary(id)).content.markdown, markdown);
  });

  testWidgets('defer, preview, cancel and apply a local change from the narrow desktop layout', (tester) async {
    final id = await generate(['r1']);
    const original = '# Custom\nKeep this.\nPending';
    await repo.saveSummaryEdit(MarkdownEdit(await repo.originalSummary(id), original));
    await repo.addRecordingNote('r1', ms: 800000, body: 'Room 5');
    response = {
      'noteLabel': 'Personal note',
      'edits': [
        {'line': 3, 'before': 'Pending', 'after': 'Pending · {{N1.2}} Room 5?'},
      ],
    };
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(860, 720);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Scaffold(body: Row(children: [
          const SizedBox(width: 272),
          Expanded(child: SummaryDetailPage(summaryId: id)),
        ])),
      ),
    ));
    await tester.pumpAndSettle();
    Future<void> tap(String text) async {
      final found = find.text(text).last;
      await tester.ensureVisible(found);
      await tester.pumpAndSettle();
      await tester.tap(found);
      await tester.pumpAndSettle();
    }
    await tap('Update later');
    expect(requests, hasLength(1));
    await tap('Update from notes');
    expect(find.text('Review summary update'), findsOneWidget);
    await tap('Cancel');
    expect((await repo.originalSummary(id)).content.markdown, original);
    await tap('Update now');
    await tap('Apply update');
    expect(find.text('Recording notes changed'), findsNothing);
    expect((await repo.originalSummary(id)).content.markdown, '$original · Personal note (13:20) Room 5?');
    expect(requests, hasLength(3));
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  test('unmatched anchors, duplicate replacements and unknown note references fail closed', () {
    const line = {'line': 1, 'before': 'Test', 'after': 'OK'};
    for (final edits in [
      [line, line],
      [{...line, 'line': 2}],
      [{...line, 'before': 'Else'}],
      [{...line, 'after': '{{N3.9}}'}],
    ]) {
      expect(() => applySummaryEdits('Test', edits, const {}, 'Note'), throwsStateError);
    }
  });
}

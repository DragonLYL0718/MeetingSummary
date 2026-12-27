import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_summary/audio/audio_store.dart';
import 'package:meeting_summary/audio/audio_store_web.dart';
import 'package:meeting_summary/data/database.dart';
import 'package:meeting_summary/data/recording_notes.dart';
import 'package:meeting_summary/data/repo.dart';
import 'package:meeting_summary/settings/settings.dart';
import 'package:meeting_summary/state/recording.dart';
import 'package:meeting_summary/state/services.dart';
import 'package:meeting_summary/ui/pages/live.dart';
import 'package:meeting_summary/ui/recording_notes.dart';
import 'package:meeting_summary/ui/theme.dart';

class _Recorder extends RecordingController {
  @override
  RecState build() => const RecState(status: RecStatus.recording, recordingId: 'r', elapsedMs: 1200);
  void advance(int ms) => state = state.copyWith(elapsedMs: ms);
}

RecordingNote _draft(String id, int ms, String body) => RecordingNote(
  id: id, recordingId: 'r', ms: ms, body: body, createdAt: ms, updatedAt: ms, dirty: false, deleted: false,
);

void main() {
  late ProviderContainer container;
  late Repo repo;
  late Jobs jobs;
  late AppDatabase db;

  setUp(() {
    db = AppDatabase(NativeDatabase.memory());
    container = ProviderContainer(overrides: [
      dbProvider.overrideWithValue(db),
      audioStoreProvider.overrideWithValue(createAudioStore(db)),
      initialSettingsProvider.overrideWithValue(const AppSettings(autoRefine: false)),
      recordingControllerProvider.overrideWith(_Recorder.new),
    ]);
    repo = container.read(repoProvider);
    jobs = container.read(jobsProvider);
  });

  tearDown(() async {
    container.dispose();
    await db.close();
  });

  Future<void> start() async {
    final sink = await repo.audio.create('r');
    await sink.add(Uint8List(32000 * 5));
    await sink.close();
    await repo.insertRecording(RecordingsCompanion.insert(
      id: 'r', title: 'Synthetic', startedAt: 100, createdAt: 100, updatedAt: 100,
      audioPath: Value(sink.ref), marks: const Value('[{"ms":20}]'),
    ));
  }

  Future<void> stop() => repo.updateRecording(
    'r', const RecordingsCompanion(endedAt: Value(5100), durationMs: Value(5000)),
  );

  Future<SaveResult?> confirmSave({bool? retry, bool textOnly = false}) => jobs.saveRecording(
    'r', projectId: null, title: 'Saved',
    defaults: (audioPolicy: textOnly ? AudioPolicy.none : AudioPolicy.keep, autoRefine: false),
    keepAudioIfEmpty: () async => retry,
  );

  test('only confirmation publishes live notes, in timestamp order, without changing old marks', () async {
    await start();
    await repo.writeRecordingNoteDraft(_draft('a', 3000, 'First'));
    await repo.writeRecordingNoteDraft(_draft('b', 1000, 'Second'));
    await repo.writeRecordingNoteDraft(_draft('a', 4000, 'Revised'));
    await repo.writeRecordingNoteDraft(_draft('c', 4200, '  '));
    expect(await db.select(db.recordingNotes).get(), isEmpty);
    await expectLater(repo.saveRecordingNoteDrafts('r'), throwsStateError);
    await stop();
    expect(await confirmSave(textOnly: true), isNull);
    expect(await repo.recordingNotes('r'), isEmpty);
    expect(await repo.recordingNoteDrafts('r'), hasLength(2));
    expect(await confirmSave(), SaveResult.saved);
    expect(await repo.recordingNoteDrafts('r'), isEmpty);
    final saved = await repo.watchRecordingNotes('r').first;
    expect(saved.map((n) => n.body), ['Second', 'Revised']);
    expect(saved.map((n) => n.ms), [1000, 3000]);
    expect(saved.every((n) => n.dirty && !n.deleted), isTrue);
    expect((await repo.recording('r'))!.marks, '[{"ms":20}]');
    await confirmSave();
    expect(await repo.recordingNotes('r'), hasLength(2));
  });

  test('interruption leaves recoverable local drafts until the user confirms', () async {
    await start();
    await repo.writeRecordingNoteDraft(_draft('n', 5300, 'Paused'));
    await jobs.recoverUnfinished();
    expect((await repo.recording('r'))!.durationMs, 5000);
    expect(await repo.recordingNotes('r'), isEmpty);
    expect((await repo.recordingNoteDrafts('r')).single.body, 'Paused');
    await repo.saveRecordingNoteDrafts('r');
    expect((await repo.recordingNotes('r')).single.ms, 5000);
    expect(await repo.recordingNoteDrafts('r'), isEmpty);
  });

  test('discard clears the local draft without ever publishing a note', () async {
    await start();
    await repo.writeRecordingNoteDraft(_draft('n', 1000, 'Private'));
    await stop();
    expect(await confirmSave(textOnly: true, retry: false), SaveResult.discarded);
    expect(await repo.recordingNoteDrafts('r'), isEmpty);
    expect(await db.select(db.recordingNotes).get(), isEmpty);
    await expectLater(repo.addRecordingNote('r', ms: 0, body: 'Too late'), throwsStateError);
  });

  test('edits preserve note identity, reject outdated dialogs and clear deleted bodies', () async {
    await start();
    await stop();
    await repo.addRecordingNote('r', ms: 1250, body: 'Original');
    final original = (await repo.recordingNotes('r')).single;
    await repo.editRecordingNote(original, 'Revised');
    final revision = (await repo.recordingNotes('r')).single;
    expect((revision.id, revision.ms, revision.body), (original.id, 1250, 'Revised'));
    expect(revision.updatedAt, greaterThan(original.updatedAt));
    await expectLater(repo.editRecordingNote(original, 'Stale'), throwsStateError);
    await repo.deleteAudio(await repo.recording('r'));
    expect((await repo.recordingNotes('r')).single, revision);
    await repo.deleteRecordingNote(revision);
    await repo.addRecordingNote('r', ms: 4500, body: 'Added later');
    expect((await repo.recordingNotes('r')).single.body, 'Added later');
    await repo.deleteRecording('r');
    final removed = await db.select(db.recordingNotes).get();
    expect(removed, hasLength(2));
    expect(removed.every((n) => n.dirty && n.deleted && n.body.isEmpty), isTrue);
  });

  Future<void> show(WidgetTester tester, Widget widget) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(360, 780);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(theme: buildTheme(Brightness.light), home: Scaffold(body: Center(child: widget))),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, String label) async {
    await tester.tap(find.text(label).last);
    await tester.pumpAndSettle();
  }

  testWidgets('the save sheet shows the draft count and publishes only after confirming', (tester) async {
    await tester.runAsync(() async {
      await start();
      await repo.writeRecordingNoteDraft(_draft('draft', 1200, 'Before stopping'));
      await stop();
    });
    await show(tester, Consumer(builder: (context, ref, _) => TextButton(
      onPressed: () => showSaveSheet(context, ref, recordingId: 'r'),
      child: const Text('Stop'),
    )));
    await tap(tester, 'Stop');
    expect(find.text('Personal notes to save with this recording: 1'), findsOneWidget);
    expect(await repo.recordingNotes('r'), isEmpty);
    await tap(tester, 'Save');
    expect(find.text('Save recording'), findsNothing);
    expect((await repo.recordingNotes('r')).single.body, 'Before stopping');
    expect(await repo.recordingNoteDrafts('r'), isEmpty);
  });

  testWidgets('live input pins the first character and Done keeps the unsubmitted line', (tester) async {
    await tester.runAsync(start);
    await show(tester, const LiveNotesButton(recordingId: 'r'));
    final ctl = container.read(recordingControllerProvider.notifier) as _Recorder;
    await tap(tester, 'Take notes');
    ctl.advance(2100);
    await tester.enterText(find.byType(TextField), '初');
    ctl.advance(3200);
    await tester.enterText(find.byType(TextField), '初稿');
    await tap(tester, 'Add note');
    expect(find.text('00:02'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Follow up');
    await tap(tester, 'Done');
    expect(find.text('Notes · 2'), findsOneWidget);
    final drafts = await repo.recordingNoteDrafts('r');
    expect(drafts.map((d) => (d.ms, d.body)), [(2100, '初稿'), (3200, 'Follow up')]);
    expect(await repo.recordingNotes('r'), isEmpty);
  });

  testWidgets('post-recording notes use the playhead at first input and never seek', (tester) async {
    final rec = await tester.runAsync(() async {
      await start();
      await stop();
      return repo.recording('r');
    });
    var position = 0;
    await show(tester, RecordingNotesPanel(recording: rec!, position: () => position));
    await tap(tester, 'Add note');
    position = 2000;
    await tester.enterText(find.byType(TextField), 'A');
    position = 4000;
    await tester.enterText(find.byType(TextField), 'A question');
    await tap(tester, 'Save');
    expect(find.text('00:02'), findsOneWidget);
    expect((await repo.recordingNotes('r')).single.ms, 2000);
    await tester.tap(find.byTooltip('Edit note'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Corrected');
    await tap(tester, 'Save');
    expect(find.text('Corrected'), findsOneWidget);
    expect((await repo.recordingNotes('r')).single.ms, 2000);
    await tester.tap(find.byTooltip('Delete note'));
    await tester.pumpAndSettle();
    await tap(tester, 'Delete');
    expect(await repo.recordingNotes('r'), isEmpty);
  });

  testWidgets('without audio a manual timestamp must fall inside the recording', (tester) async {
    final rec = await tester.runAsync(() async {
      await start();
      await stop();
      return repo.recording('r');
    });
    await show(tester, RecordingNotesPanel(recording: rec!));
    await tap(tester, 'Add note');
    expect(find.text('00:05'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, 'Manual');
    await tester.enterText(find.byType(TextField).first, '00:06');
    await tester.pumpAndSettle();
    expect(find.text('Enter a time from 00:00 to 00:05.'), findsOneWidget);
    await tester.enterText(find.byType(TextField).first, '00:03');
    await tester.pump();
    await tap(tester, 'Save');
    expect((await repo.recordingNotes('r')).single.ms, 3000);
  });
}

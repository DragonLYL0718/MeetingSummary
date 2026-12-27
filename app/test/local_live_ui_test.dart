import 'dart:async';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_summary/ai/system_live.dart';
import 'package:meeting_summary/audio/audio_store.dart';
import 'package:meeting_summary/audio/audio_store_web.dart';
import 'package:meeting_summary/core/lang.dart';
import 'package:meeting_summary/core/models.dart';
import 'package:meeting_summary/data/database.dart';
import 'package:meeting_summary/l10n/l10n.dart';
import 'package:meeting_summary/l10n/zh.dart';
import 'package:meeting_summary/local/packs.dart';
import 'package:meeting_summary/settings/settings.dart';
import 'package:meeting_summary/state/recording.dart';
import 'package:meeting_summary/state/services.dart';
import 'package:meeting_summary/ui/pages/home.dart';
import 'package:meeting_summary/ui/pages/live.dart';
import 'package:meeting_summary/ui/pages/project_settings.dart';
import 'package:meeting_summary/ui/pages/settings_page.dart';
import 'package:meeting_summary/ui/theme.dart';
import 'package:meeting_summary/ui/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

ModelPack _pack(String id, String name, String source, [String? target]) =>
    ModelPack({
      'id': id, 'name': name, 'source': source, 'target': target,
      'sourceName': Lang.decode(source)?.name, 'targetName': Lang.decode(target)?.name,
      'version': '1.0', 'license': 'Test',
      'files': [
        {'name': 'model', 'url': 'https://example.org/$id', 'bytes': 1024, 'sha256': 'a' * 64},
      ],
    }, []);

class _Packs extends LocalPacks {
  final requests = <String>[];

  @override
  PackState build() => PackState(packs: [
    _pack('ja', '日本語', 'ja'),
    _pack('en', 'English', 'en'),
    _pack('ja-en', 'Japanese → English', 'ja', 'en'),
    _pack('en-zh', 'English → Chinese', 'en', 'zh'),
  ], statuses: const {'en-zh': PackStatus(installed: true)});

  void change(String id, PackStatus status) {
    state = PackState(packs: state.packs, statuses: {...state.statuses, id: status});
  }

  @override
  Future<void> download(ModelPack pack) async {
    requests.add(pack.id);
    change(pack.id, const PackStatus(downloading: true, progress: .5));
  }

  @override
  void cancel(String id) => change(id, const PackStatus());

  @override
  Future<void> remove(ModelPack pack) async => change(pack.id, const PackStatus());
}

class _Recording extends RecordingController {
  final stopped = Completer<String?>();

  @override
  Future<String?> stop() => stopped.future;

  @override
  RecState build() => RecState(
    status: RecStatus.recording,
    recordingId: 'local',
    localTranscription: true,
    localTranslation: true,
    localSource: const Lang('ja', '日本語'),
    translate: true,
    translateTo: 'zh-Hans|简体中文',
    localStartMs: 30000,
    elapsedMs: 33000,
    segments: [Segment(startMs: 30000, endMs: 32000, text: 'こんにちは')],
  );
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  late _Packs packs;
  late ProviderContainer container;

  Future<void> show(WidgetTester tester, Widget page, AppSettings settings, {double width = 375}) async {
    await initializeDateFormatting();
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 850);
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final store = await SettingsStore.open();
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    container = ProviderContainer(overrides: [
      initialSettingsProvider.overrideWithValue(settings),
      settingsStoreProvider.overrideWithValue(store),
      dbProvider.overrideWithValue(db),
      audioStoreProvider.overrideWithValue(createAudioStore(db)),
      recordingControllerProvider.overrideWith(_Recording.new),
      localPacksProvider.overrideWith(_Packs.new),
      systemLiveCapabilitiesProvider.overrideWith((_) async => (transcription: false, translation: false)),
      geminiProvider.overrideWith((_) => fail('Unexpected Gemini request')),
    ]);
    addTearDown(container.dispose);
    packs = container.read(localPacksProvider.notifier) as _Packs;
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(theme: buildTheme(Brightness.light), home: Scaffold(body: page)),
    ));
    await tester.pumpAndSettle();
  }

  const local = AppSettings(
    transcriptionEngine: LiveEngine.local,
    translationEngine: LiveEngine.local,
    languageCodes: 'ja-JP|日本語,en-US|English',
    translateTo: 'zh-Hans|简体中文',
    liveTranslate: true,
    bilingual: false,
  );

  testWidgets('local engines work without Apple services or a key and preserve Gemini languages', (tester) async {
    await show(tester, const SettingsPage(), const AppSettings(languageCodes: 'en-US|English,fr|Français'));
    expect(find.text('Local'), findsNWidgets(2));
    await _tap(tester, find.text('Local').first);
    expect(container.read(settingsProvider).localTranscription, isTrue);
    expect(container.read(settingsProvider).translationEngine, LiveEngine.gemini);
    await _tap(tester, find.text('Local').last);
    await _tap(tester, find.text('Local · English'));
    await tester.tap(find.text('日本語').last);
    await tester.pumpAndSettle();
    final saved = await container.read(settingsStoreProvider).load();
    expect(saved.localTranscription && saved.localTranslation, isTrue);
    expect(saved.localLanguage, 'ja|日本語');
    expect(saved.languageCodes, 'en-US|English,fr|Français');
    expect(packs.requests, isEmpty);
  }, variant: const TargetPlatformVariant({
    TargetPlatform.windows, TargetPlatform.android, TargetPlatform.macOS, TargetPlatform.iOS,
  }));

  testWidgets('the language manager supports search, cancel, retry and confirmed removal', (tester) async {
    await show(tester, const SettingsPage(), const AppSettings());
    await _tap(tester, find.text('Manage language packs'));
    expect(find.textContaining('Vosk · 1.0 · Test'), findsNWidgets(2));
    await _tap(tester, find.text('Translation'));
    await tester.enterText(find.descendant(of: find.byType(Dialog), matching: find.byType(TextField)), '日本語');
    await tester.pumpAndSettle();
    expect(find.text('Japanese → English'), findsOneWidget);
    expect(find.text('English → Chinese'), findsNothing);
    expect(packs.requests, isEmpty);
    await _tap(tester, find.text('Download'));
    expect(find.textContaining('50%'), findsOneWidget);
    await _tap(tester, find.text('Cancel'));
    packs.change('ja-en', const PackStatus(error: 'Interrupted'));
    await tester.pumpAndSettle();
    await _tap(tester, find.text('Retry'));
    expect(packs.requests, ['ja-en', 'ja-en']);
    packs.change('ja-en', const PackStatus(installed: true));
    await tester.pumpAndSettle();
    await _tap(tester, find.text('Installed'));
    await _tap(tester, find.byTooltip('Delete'));
    expect(find.textContaining('This also affects translations from 日本語 through English.'), findsOneWidget);
    await _tap(tester, find.text('Delete'));
    expect(find.text('No matching packs'), findsOneWidget);
    expect(container.read(localPacksProvider).status('en-zh').installed, isTrue);
  });

  testWidgets('home shows the pivot, skips installed packs and changes language locally', (tester) async {
    L10n.use('zh-Hans', '简体中文', zh);
    addTearDown(() => L10n.use('en', 'English', const {}));
    await show(tester, const SingleChildScrollView(child: NewRecordingCard()), local);
    expect(find.text('日本語 → 英语 → 简体中文'), findsOneWidget);
    expect(find.text('下载'), findsNWidgets(2));
    expect(find.text('English → Chinese'), findsNothing);
    await _tap(tester, find.text('本地 · 日本語'));
    await _tap(tester, find.text('English').last);
    expect(find.text('English → 简体中文'), findsOneWidget);
    expect(container.read(settingsProvider).languageCodes, local.languageCodes);
    expect(packs.requests, isEmpty);
  });

  testWidgets('a project override stays separate from global and synced languages', (tester) async {
    await show(tester, const SizedBox(), local.copyWith(localLanguage: 'en|English'), width: 1100);
    final repo = container.read(repoProvider);
    final project = await tester.runAsync(() async {
      final id = await repo.createProject('Synthetic project');
      await repo.updateProject(id, const ProjectsCompanion(languageCodes: Value('ja|日本語,en|English')));
      return id;
    });
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(theme: buildTheme(Brightness.light), home: Scaffold(body: ProjectSettingsPage(projectId: project!))),
    ));
    await tester.pumpAndSettle();
    await _tap(tester, find.text('Language and translation'));
    await _tap(tester, find.text('Local · 日本語'));
    await _tap(tester, find.text('English').last);
    expect(container.read(settingsProvider).localProjectLanguages[project], 'en|English');
    expect(container.read(projectProvider(project)).value!.languageCodes, 'ja|日本語,en|English');
  });

  testWidgets('Gemini keeps multiple languages and local translation uses one source', (tester) async {
    await show(tester, const SingleChildScrollView(child: NewRecordingCard()), local.copyWith(
      transcriptionEngine: LiveEngine.gemini,
      localLanguage: 'en|English',
    ));
    expect(find.text('日本語 + English'), findsOneWidget);
    expect(find.text('Local translation treats every caption as English.'), findsOneWidget);
    expect(packs.requests, isEmpty);
  });

  testWidgets('system speech supplies the first language to local translation', (tester) async {
    await show(tester, const SingleChildScrollView(child: NewRecordingCard()), local.copyWith(
      transcriptionEngine: LiveEngine.system,
      localLanguage: 'en|English',
    ));
    expect(find.text('Local · English'), findsNothing);
    expect(find.text('Local translation treats every caption as 日本語.'), findsOneWidget);
    expect(find.text('日本語 → English → 简体中文'), findsOneWidget);
    await container.read(settingsProvider.notifier).update((s) => s.copyWith(languageCodes: ''));
    await tester.pumpAndSettle();
    expect(find.text('Choose a source language to see available packs.'), findsOneWidget);
    expect(packs.requests, isEmpty);
  });

  testWidgets('recording shows untranslated speech, the missing interval and only required packs', (tester) async {
    await show(tester, const LivePage(), local);
    packs.change('ja', const PackStatus(installed: true, inUse: true));
    await tester.pumpAndSettle();
    expect(find.text('こんにちは'), findsOneWidget);
    expect(find.text('No live transcript from 00:00 to 00:30.'), findsOneWidget);
    expect(find.text('Download'), findsOneWidget);
    await _tap(tester, find.text('Download'));
    expect(packs.requests, ['ja-en']);
    expect(find.textContaining('50%'), findsOneWidget);
    await _tap(tester, find.text('Local → 简体中文'));
    expect(find.textContaining('50%'), findsNothing);
    expect(find.text('こんにちは'), findsOneWidget);
  });

  testWidgets('same language in translation-only mode keeps the original at full contrast', (tester) async {
    await show(tester, const LivePage(), local);
    packs.change('ja', const PackStatus(installed: true, inUse: true));
    container.read(recordingControllerProvider.notifier).setTranslate(true, target: 'ja|日本語');
    await tester.pumpAndSettle();
    expect(find.text('Source and target match. The original text is shown.'), findsOneWidget);
    expect(tester.widget<Text>(find.text('こんにちは')).style?.color, AppColors.light.text1);
    expect(find.text('Download'), findsNothing);
  });

  testWidgets('back cannot bypass saving while final local subtitles are pending', (tester) async {
    await show(tester, const LivePage(), local);
    final rec = container.read(recordingControllerProvider.notifier) as _Recording;
    await tester.tap(find.byType(RecordButton));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    await tester.binding.handlePopRoute();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(AlertDialog), findsOneWidget);
    rec.lastTranslationIncomplete = true;
    rec.stopped.complete('local');
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('Save recording'), findsOneWidget);
    expect(find.text('Some translations could not be completed. The original text was kept.'), findsOneWidget);
  });

  testWidgets('a stalled write releases the progress dialog without cancelling the recording', (tester) async {
    await show(tester, const LivePage(), local, width: 1100);
    final rec = container.read(recordingControllerProvider.notifier) as _Recording;
    await tester.tap(find.byType(RecordButton));
    await tester.pump();
    expect(find.byType(AlertDialog), findsOneWidget);
    await tester.pump(const Duration(seconds: 26));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
    expect(rec.stopped.isCompleted, isFalse);
    rec.stopped.complete('local');
    await tester.pumpAndSettle();
    expect(find.text('Save recording'), findsOneWidget);
  });

  for (final keep in [true, false]) {
    testWidgets('text only asks before removing partially transcribed audio (keep=$keep)', (tester) async {
      await show(tester, Consumer(builder: (context, ref, _) => TextButton(
        onPressed: () => showSaveSheet(context, ref, recordingId: 'a', incomplete: true, translationIncomplete: true),
        child: const Text('Stop'),
      )), local.copyWith(audioPolicy: AudioPolicy.none));
      final repo = container.read(repoProvider);
      final audio = container.read(audioStoreProvider);
      await tester.runAsync(() async {
        final sink = await audio.create('a');
        await sink.add(Uint8List(32000));
        await sink.close();
        await repo.insertRecording(RecordingsCompanion.insert(
          id: 'a', title: 'Synthetic', startedAt: 1, endedAt: const Value(1001),
          audioPath: Value(sink.ref), createdAt: 1, updatedAt: 1,
        ));
        await repo.saveTranscript(id: 't', recordingId: 'a', kind: 'live', model: 'local', segments: '[]', plainText: 'Partial');
      });
      await _tap(tester, find.text('Stop'));
      expect(find.text('Some translations could not be completed. The original text was kept.'), findsOneWidget);
      // The save button keeps spinning until the user chooses a retention policy.
      await tester.tap(find.text('Save'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Incomplete live transcript'), findsOneWidget);
      expect(find.text('Discard').hitTestable(), findsNothing);
      await tester.tap(find.text(keep ? 'Keep audio for retry' : 'Save text only'));
      await tester.pumpAndSettle();
      expect(await audio.exists('db:a'), keep);
      expect((await repo.bestTranscript('a'))!.plainText, 'Partial');
    });
  }
}

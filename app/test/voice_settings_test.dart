import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey, MethodChannel;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_summary/audio/audio_store_io.dart';
import 'package:meeting_summary/core/models.dart';
import 'package:meeting_summary/core/voice.dart';
import 'package:meeting_summary/data/database.dart';
import 'package:meeting_summary/data/repo.dart';
import 'package:meeting_summary/data/voice_assignments.dart';
import 'package:meeting_summary/data/voice_store.dart';
import 'package:meeting_summary/l10n/l10n.dart';
import 'package:meeting_summary/l10n/zh.dart';
import 'package:meeting_summary/settings/settings.dart';
import 'package:meeting_summary/state/firestore_rules.dart';
import 'package:meeting_summary/state/recording.dart';
import 'package:meeting_summary/state/services.dart';
import 'package:meeting_summary/state/sync.dart';
import 'package:meeting_summary/state/voice_authority.dart';
import 'package:meeting_summary/state/voices.dart';
import 'package:meeting_summary/sync/firestore_rules.dart';
import 'package:meeting_summary/ui/pages/recording_detail.dart';
import 'package:meeting_summary/ui/theme.dart';
import 'package:meeting_summary/ui/voice_settings.dart';
import 'package:meeting_summary/ui/widgets.dart';

class _ActiveMeeting extends RecordingController {
  @override
  RecState build() => const RecState(status: RecStatus.recording);
}

class _Authority extends Fake implements VoiceAuthority {
  _Authority({this.authorized = false});

  @override
  final bool authorized;
  @override
  bool get needsLegacyImport => false;
  @override
  bool get hasPasskey => true;
  @override
  Future<bool> get biometricsSaved async => savedBiometric;
  bool savedBiometric = false;
  @override
  Future<void> saveBiometrics(String code) async {
    changes.add('protect $code');
    savedBiometric = true;
  }
  @override
  Future<void> recoverWithBiometrics() async => changes.add('biometric recovery');

  static const code = 'TEST-CODE-ONLY-KEEP-THIS-CODE-PRIVATE';
  final changes = <String>[];

  @override
  String newRecoveryCode() => code;
  @override
  Future<void> setup(String code) async => changes.add('setup $code');
  @override
  Future<void> recover(String code) async => changes.add('recover $code');
  @override
  Future<void> rotate(String code, {String? revokeId}) async => changes.add('rotate $revokeId $code');
  @override
  Future<void> setRecoveryCode(String code) async => changes.add('replace $code');
  @override
  Future<List<VoiceDevice>> devices() async => const [
    VoiceDevice(id: 'thismac', name: 'Mac', createdAt: 10, current: true),
    VoiceDevice(id: 'oldmac', name: 'Mac', createdAt: 11, current: false),
  ];
}

void main() {
  late AppDatabase db;
  late Repo repo;
  late String project;

  setUpAll(initializeDateFormatting);
  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    repo = Repo(db, createAudioStore(db));
    project = await repo.createProject('Design');
    await repo.savePerson(VoicePerson(id: 'a', name: 'Alex', projects: {project}));
    await repo.savePerson(const VoicePerson(id: 'b', name: 'Lee'));
    for (final id in ['first', 'second', 'third', 'other']) {
      await repo.addVoiceSample(VoiceSample(
        id: id, personId: id == 'other' ? 'b' : 'a', model: 'test', vector: const [0, 1],
        recordingId: id == 'second' ? 'unavailable' : null,
        createdAt: 1000000, startMs: 1000, endMs: 11000,
      ));
    }
  });
  tearDown(() async {
    L10n.use('en', 'English', const {});
    await db.close();
  });

  Future<void> show(WidgetTester tester, {
    Widget page = const VoiceSettingsPage(),
    VoiceLibrary? snapshot,
    double width = 390,
    bool active = false,
    bool signedIn = false,
    FirestoreRulesStatus? rules,
    _Authority? authority,
  }) async {
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(width, 810);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        dbProvider.overrideWithValue(db),
        repoProvider.overrideWithValue(repo),
        initialSettingsProvider.overrideWithValue(const AppSettings()),
        voiceServiceProvider.overrideWithValue(VoiceService(repo, (_) async => [0, 1])),
        if (active) recordingControllerProvider.overrideWith(_ActiveMeeting.new),
        if (signedIn) syncProvider.overrideWithBuild((_, _) => SyncState(email: 'test@example.com', lastSync: DateTime(2026))),
        if (signedIn) voiceAuthorityProvider.overrideWithValue(authority ?? _Authority()),
        if (rules != null) firestoreRulesProvider.overrideWithBuild((_, _) => rules),
        if (snapshot != null) voiceLibraryProvider.overrideWith((ref) => Stream.value(snapshot)),
      ],
      child: MaterialApp(theme: buildTheme(Brightness.light), home: Scaffold(body: page)),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.ensureVisible(target);
    await tester.pumpAndSettle();
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  Future<void> close(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  }

  testWidgets('the Chinese sync card explains persistent unlock and how to lock again', (tester) async {
    L10n.use('zh-Hans', '简体中文', zh);
    await show(tester, signedIn: true, snapshot: const VoiceLibrary(hasVault: true, unlocked: true, remembered: true));
    expect(find.textContaining('主动锁定或重装应用后需重新解锁'), findsOneWidget);
    expect(find.textContaining('新增声纹会随当前账号同步'), findsOneWidget);
    expect(find.text('在本机锁定'), findsOneWidget);
    await close(tester);
    await show(tester, signedIn: true, snapshot: const VoiceLibrary(hasVault: true, unlocked: true));
    expect(find.textContaining('本机未能保存解锁状态'), findsOneWidget);
    expect(find.text('在本机锁定'), findsOneWidget);
    await close(tester);
  });

  testWidgets('an old ruleset prompts for an upgrade without blocking manual unlock', (tester) async {
    await show(tester, signedIn: true, rules: FirestoreRulesStatus.voiceDenied, width: 320,
      snapshot: const VoiceLibrary(hasLegacy: true, hasLockedLegacy: true, hasVault: true, hasLockedVault: true));
    expect(find.text(FirestoreRulesStatus.voiceDenied.message), findsOneWidget);
    await tap(tester, find.text('Firestore rules'));
    expect(find.text('Copy all rules'), findsOneWidget);
    await tap(tester, find.text('Close'));
    await tap(tester, find.text('Unlock voiceprints'));
    expect(find.text('Voiceprint passphrase'), findsOneWidget);
    await tap(tester, find.text('Cancel'));
    await close(tester);
  });

  testWidgets('setup generates a code and requires explicit backup without a passphrase', (tester) async {
    final authority = _Authority();
    await show(tester, signedIn: true, authority: authority, width: 320);
    await tap(tester, find.text('Set up encrypted sync'));
    expect(find.byType(TextField), findsNothing);
    expect(find.text(_Authority.code), findsOneWidget);
    expect(find.textContaining('test@example.com'), findsOneWidget);
    final enable = find.widgetWithText(Btn, 'Enable encrypted sync');
    expect(tester.widget<Btn>(enable).onPressed, isNull);
    await tap(tester, find.text('Cancel'));
    expect(authority.changes, isEmpty);

    await tap(tester, find.text('Set up encrypted sync'));
    await tap(tester, find.text('I saved this recovery code somewhere safe.'));
    await tap(tester, enable);
    expect(authority.changes, ['setup ${_Authority.code}']);
    await close(tester);
  });

  testWidgets('recovery and QR are available when locked without a legacy passphrase', (tester) async {
    final authority = _Authority();
    await show(tester, signedIn: true, authority: authority, snapshot: const VoiceLibrary(
      hasVault: true, managed: true, hasLockedVault: true,
    ));
    expect(find.text('Use another device'), findsOneWidget);
    expect(find.text('Set up encrypted sync'), findsNothing);
    expect(find.text('Unlock voiceprints'), findsNothing);
    await tap(tester, find.text('Recover voiceprints'));
    expect(find.textContaining('encrypt and sync all voiceprints'), findsOneWidget);
    await tap(tester, find.text('Use recovery code'));
    expect(find.text('Enter your recovery code.'), findsOneWidget);
    expect(authority.changes, isEmpty);
    await tester.enterText(find.byType(TextField), _Authority.code);
    await tap(tester, find.text('Use recovery code'));
    expect(authority.changes, ['recover ${_Authority.code}']);
    await close(tester);
  });

  testWidgets('Touch ID setup and recovery each need an explicit action', (tester) async {
    const channel = MethodChannel('meeting_summary/voice_recovery');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'biometry');
      return 'Touch ID';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final authority = _Authority();
    await show(tester, signedIn: true, authority: authority);
    await tap(tester, find.text('Set up encrypted sync'));
    final protect = find.widgetWithText(CheckboxListTile, 'Keep a copy on this device protected by Touch ID');
    expect(tester.widget<CheckboxListTile>(protect).value, isFalse);
    await tap(tester, protect);
    await tap(tester, find.text('I saved this recovery code somewhere safe.'));
    expect(authority.changes, isEmpty);
    await tap(tester, find.text('Enable encrypted sync'));
    expect(authority.changes, ['setup ${_Authority.code}', 'protect ${_Authority.code}']);
    await close(tester);

    await show(tester, signedIn: true, authority: authority, snapshot: const VoiceLibrary(
      hasVault: true, managed: true, hasLockedVault: true,
    ));
    await tap(tester, find.text('Recover voiceprints'));
    expect(authority.changes, hasLength(2));
    await tap(tester, find.text('Use Touch ID'));
    expect(authority.changes.last, 'biometric recovery');
    await close(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('older keys can migrate only after all passphrases are unlocked', (tester) async {
    await show(tester, signedIn: true, snapshot: const VoiceLibrary(
      hasVault: true, hasLegacy: true, hasLockedLegacy: true, hasLockedVault: true, unlocked: true,
    ));
    expect(find.text('Enable device authorization'), findsNothing);
    expect(find.text('Unlock with another passphrase'), findsOneWidget);
    await close(tester);
    await show(tester, signedIn: true, snapshot: const VoiceLibrary(
      hasVault: true, hasLegacy: true, unlocked: true, remembered: true,
    ));
    await tap(tester, find.text('Enable device authorization'));
    expect(find.text('Existing passphrases still unlock older voiceprints.'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    await tap(tester, find.text('Cancel'));
    await close(tester);
  });

  testWidgets('only other devices can be revoked and rotation always confirms a new code', (tester) async {
    final authority = _Authority(authorized: true);
    await show(tester, signedIn: true, authority: authority, width: 340, snapshot: const VoiceLibrary(
      hasVault: true, managed: true, unlocked: true, remembered: true,
    ));
    expect(find.text('Authorize a device'), findsOneWidget);
    await tap(tester, find.text('Devices and recovery'));
    expect(find.text('This device'), findsOneWidget);
    expect(find.byTooltip('Revoke access for Mac · thisma'), findsNothing);
    await tap(tester, find.byTooltip('Revoke access for Mac · oldmac'));
    expect(find.textContaining('cannot be erased remotely'), findsOneWidget);
    expect(tester.widget<Btn>(find.widgetWithText(Btn, 'Revoke and rotate')).onPressed, isNull);
    await tap(tester, find.text('Cancel'));
    expect(authority.changes, isEmpty);
    await tap(tester, find.byTooltip('Revoke access for Mac · oldmac'));
    await tap(tester, find.text('I saved this recovery code somewhere safe.'));
    await tap(tester, find.text('Revoke and rotate'));
    await tap(tester, find.text('Rotate voiceprint key'));
    await tap(tester, find.text('I saved this recovery code somewhere safe.'));
    await tap(tester, find.text('Rotate key'));
    await tap(tester, find.text('Replace recovery code'));
    await tap(tester, find.text('I saved this recovery code somewhere safe.'));
    await tap(tester, find.text('Replace code'));
    expect(authority.changes, [
      'rotate oldmac ${_Authority.code}', 'rotate null ${_Authority.code}', 'replace ${_Authority.code}',
    ]);
    await tap(tester, find.text('Close'));
    await close(tester);
  });

  testWidgets('macOS legacy passphrases delete committed text without waiting for an IME reply', (tester) async {
    await show(tester, signedIn: true, width: 1100, snapshot: const VoiceLibrary(
      hasVault: true, hasLegacy: true, hasLockedLegacy: true, hasLockedVault: true,
    ));
    await tap(tester, find.text('Unlock voiceprints'));
    expect(find.textContaining('until you lock them or reinstall the app'), findsOneWidget);
    final field = find.byType(TextField);
    final controller = tester.widget<TextField>(field).controller!;
    await tester.enterText(field, '甲1');
    // Simulate the physical key only, without the macOS deleteBackward: callback.
    await KeyEventSimulator.simulateKeyDownEvent(LogicalKeyboardKey.backspace);
    expect(controller.text, '甲');
    await tester.sendKeyRepeatEvent(LogicalKeyboardKey.backspace);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.backspace);
    expect(controller.text, isEmpty);
    expect(controller.selection, const TextSelection.collapsed(offset: 0));
    await tester.enterText(field, '乙');
    expect(controller.text, '乙');
    await tap(tester, find.text('Cancel'));
    await close(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('macOS voice unlock leaves Pinyin composition to the IME', (tester) async {
    await show(tester, signedIn: true, snapshot: const VoiceLibrary(hasVault: true, hasLockedVault: true));
    await tap(tester, find.text('Unlock voiceprints'));
    final field = find.byType(TextField);
    final controller = tester.widget<TextField>(field).controller!;
    await tester.showKeyboard(field);
    for (final text in ['甲ni', '甲n']) {
      final marked = TextEditingValue(
        text: text,
        selection: TextSelection.collapsed(offset: text.length),
        composing: TextRange(start: 1, end: text.length),
      );
      tester.testTextInput.updateEditingValue(marked);
      await tester.pump();
      expect(await KeyEventSimulator.simulateKeyDownEvent(LogicalKeyboardKey.backspace), isFalse);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.backspace);
      expect(controller.value, marked);
    }
    await tester.enterText(field, '甲');
    expect(await tester.sendKeyEvent(LogicalKeyboardKey.backspace), isTrue);
    expect(controller.text, isEmpty);
    await tap(tester, find.text('Cancel'));
    await close(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('sample selection, cancel, delete and select all stay scoped to one person', (tester) async {
    await show(tester);
    await tap(tester, find.text('Alex'));
    expect(find.text('Recording unavailable'), findsOneWidget);
    expect(find.byTooltip('Play sample'), findsNothing);
    await tap(tester, find.byKey(const ValueKey('first')));
    await tap(tester, find.byKey(const ValueKey('third')));
    await tap(tester, find.text('Delete selected (2)'));
    expect(find.text('Delete 2 voiceprints for Alex?'), findsOneWidget);
    await tap(tester, find.text('Cancel'));
    expect((await repo.voices()).samples.length, 4);

    await tap(tester, find.text('Delete selected (2)'));
    await tap(tester, find.text('Delete'));
    expect((await repo.voices()).samples.map((s) => s.id), unorderedEquals(['second', 'other']));
    await tap(tester, find.text('Select all'));
    await tap(tester, find.text('Delete selected (1)'));
    await tap(tester, find.text('Delete'));
    final library = await repo.voices();
    expect(library.samples.single.id, 'other');
    expect(library.people.length, 2);
    expect(find.text('0 voiceprints'), findsOneWidget);
    expect(find.text('Delete person'), findsOneWidget);
    await close(tester);
  });

  testWidgets('device recognition options are opt-in and persist independently of saved voiceprints', (tester) async {
    await show(tester);
    expect(find.text('Show live speaker names'), findsNothing);
    await tap(tester, find.text('Recognize speakers on this device'));
    await tap(tester, find.text('Show live speaker names'));
    await tap(tester, find.text('Learn from confirmations'));
    final service = ProviderScope.containerOf(tester.element(find.byType(VoiceSettingsPage))).read(voiceServiceProvider);
    final options = await service.options();
    expect(options.enabled, isTrue);
    expect(options.live, isFalse);
    expect(options.autoName, isTrue);
    expect(options.learn, isFalse);
    await tap(tester, find.text('Recognize speakers on this device'));
    expect((await service.options()).enabled, isFalse);
    expect((await repo.voices()).samples, hasLength(4));
    await close(tester);
  });

  testWidgets('automatic learning requires separate consent and disabling it keeps samples', (tester) async {
    await show(tester);
    final service = ProviderScope.containerOf(tester.element(find.byType(VoiceSettingsPage))).read(voiceServiceProvider);
    final toggle = find.text('Automatically learn voiceprints after refinement');
    expect(toggle, findsNothing);
    await tap(tester, find.text('Recognize speakers on this device'));
    expect((await service.options()).autoLearn, isFalse);
    await tap(tester, toggle);
    expect(find.textContaining('permission from everyone'), findsOneWidget);
    await tap(tester, find.text('Cancel'));
    expect((await service.options()).autoLearn, isFalse);
    await tap(tester, toggle);
    await tap(tester, find.text('Enable learning'));
    expect((await service.options()).autoLearn, isTrue);
    await tap(tester, toggle);
    final options = await service.options();
    expect(options.autoLearn, isFalse);
    expect(options.enabled, isTrue);
    expect(options.learn, isTrue);
    expect((await repo.voices()).samples, hasLength(4));
    await close(tester);
  });

  testWidgets('naming a provisional profile in the Chinese roster preserves its learned samples and project', (tester) async {
    L10n.use('zh-Hans', '简体中文', zh);
    await repo.savePerson(VoicePerson(id: 'new', name: '未命名人物 1', provisional: true, projects: {project}));
    await repo.addVoiceSample(const VoiceSample(
      id: 'sample', personId: 'new', model: 'test', vector: [1, 0], createdAt: 1000000,
      recordingId: 'example', startMs: 2000, endMs: 9000, learned: true,
    ));
    await show(tester);
    expect(find.textContaining('待命名'), findsOneWidget);
    await tap(tester, find.byTooltip('为此人命名'));
    await tester.enterText(find.byType(TextField), '小明');
    await tap(tester, find.text('保存'));
    expect(find.textContaining('待命名'), findsNothing);
    final library = await repo.voices();
    expect(library.people, hasLength(3));
    final person = library.person('new')!;
    expect(person.provisional, isFalse);
    expect(person.projects, {project});
    expect(person.name, '小明');
    expect(library.samples.singleWhere((sample) => sample.id == 'sample').personId, person.id);
    await tap(tester, find.text('小明'));
    expect(find.textContaining('自动学习'), findsOneWidget);
    await close(tester);
  });

  testWidgets('voice review groups pending turns in the selected recording and version without audio', (tester) async {
    for (final id in ['r', 'other']) {
      await repo.insertRecording(
        RecordingsCompanion.insert(id: id, title: id, startedAt: 1, createdAt: 1, updatedAt: 1),
      );
    }
    Future<void> save(String recording, String kind, List<Segment> turns) => repo.saveTranscript(
      id: '$recording-$kind', recordingId: recording, kind: kind, model: 'test',
      segments: Segment.encodeList(turns), plainText: turns.map((s) => s.text).join('\n'),
    );
    await save('other', 'refined', [Segment(startMs: 0, endMs: 3000, text: 'Other meeting', speakerGroup: 0)]);
    await save('r', 'live', [Segment(startMs: 0, endMs: 3000, text: 'Live turn', speakerGroup: 0)]);
    await save('r', 'refined', [
      Segment(startMs: 0, endMs: 3000, text: 'First turn', speakerGroup: 0),
      Segment(startMs: 3000, endMs: 5000, text: 'Automatic turn', speakerGroup: 1, personId: 'a', automatic: true),
      Segment(startMs: 5000, endMs: 9000, text: 'Later turn', speakerGroup: 0),
      Segment(startMs: 9000, endMs: 12000, text: 'Confirmed turn', speakerGroup: 2, personId: 'b'),
      Segment(startMs: 12000, endMs: 15000, text: 'Rejected turn', speakerGroup: 3, rejected: true),
    ]);

    await show(tester, page: const RecordingDetailPage(recordingId: 'r'));
    expect(find.text('Manage voiceprints'), findsOneWidget);
    await tap(tester, find.text('Review 2 groups'));
    expect(find.text('This recording'), findsOneWidget);
    expect(find.text('Assign speaker'), findsOneWidget);
    expect(find.text('Review'), findsOneWidget);
    expect(find.textContaining('Alex · automatic'), findsOneWidget);
    expect(find.byTooltip('Play sample'), findsNothing);
    expect(find.text('Later turn'), findsNothing);
    await tap(tester, find.text('Show all 2 turns'));
    expect(find.text('Later turn'), findsOneWidget);
    expect(find.text('00:05 – 00:09'), findsOneWidget);
    await tap(tester, find.text('Show less'));
    expect(find.text('Later turn'), findsNothing);
    for (final text in ['Confirmed turn', 'Rejected turn', 'Other meeting', 'Live turn']) {
      expect(find.textContaining(text), findsNothing);
    }

    await tap(tester, find.text('Review'));
    await tap(tester, find.text('Save'));
    expect(find.textContaining('Automatic turn'), findsNothing);
    await tap(tester, find.text('Assign speaker'));
    expect(find.text('Applies to 2 turns in this recording.'), findsOneWidget);
    await tap(tester, find.text('Mark unknown'));
    expect(find.text('No speakers left to review.'), findsOneWidget);
    final saved = Segment.decodeList((await repo.bestTranscript('r'))!.segments);
    expect(saved[0].rejected && saved[2].rejected, isTrue);
    expect(saved[1].personId, 'a');
    expect(saved[1].automatic, isFalse);

    await tap(tester, find.byIcon(Icons.arrow_back));
    expect(find.textContaining(RegExp(r'^Review \d+ groups?$')), findsNothing);
    expect(find.text('Manage voiceprints'), findsOneWidget);
    await tap(tester, find.text('Live version'));
    await tap(tester, find.text('Review 1 group'));
    expect(find.text('This recording'), findsOneWidget);
    expect(find.textContaining('Live turn'), findsOneWidget);
    expect(find.text('Assign speaker'), findsOneWidget);
    await close(tester);
  });

  testWidgets('voice review respects legacy names and both possible chunk boundaries', (tester) async {
    L10n.use('zh-Hans', '简体中文', zh);
    await repo.updateProject(project, const ProjectsCompanion(speakers: Value('{"spk:1":"Lee"}')));
    await repo.insertRecording(RecordingsCompanion.insert(
      id: 'old', title: 'Example', projectId: Value(project), startedAt: 1, createdAt: 1, updatedAt: 1,
    ));
    final turns = [
      Segment(startMs: 0, endMs: 2000, text: 'Existing name', speaker: 'spk:1'),
      Segment(startMs: 2000, endMs: 4000, text: 'Untagged'),
      for (final minute in [4, 5, 13, 14])
        Segment(startMs: minute * 60000, endMs: minute * 60000 + 3000, text: 'Minute $minute', speaker: 'spk:0'),
    ];
    await repo.saveTranscript(
      id: 't', recordingId: 'old', kind: 'refined', model: 'test',
      segments: Segment.encodeList(turns), plainText: turns.map((s) => s.text).join('\n'),
    );
    await show(tester, page: const RecordingDetailPage(recordingId: 'old'));
    expect(find.text('管理声纹'), findsOneWidget);
    await tap(tester, find.text('确认 4 组发言'));
    expect(find.textContaining('待分配或确认（4 组）'), findsOneWidget);
    expect(find.text('Existing name'), findsNothing);
    expect(find.text('Untagged'), findsNothing);
    await tap(tester, find.text('人物与设置'));
    expect(find.text('说话人识别'), findsOneWidget);
    await tap(tester, find.text('本次录音'));
    await tap(tester, find.text('Minute 13'));
    await tap(tester, find.text('标为未知'));
    expect(find.textContaining('待分配或确认（3 组）'), findsOneWidget);
    expect(find.text('Minute 14'), findsOneWidget);
    final saved = Segment.decodeList((await repo.bestTranscript('old'))!.segments);
    expect(saved.where((s) => s.speakerGroup != null).single.text, 'Minute 13');
    await tap(tester, find.byIcon(Icons.arrow_back));
    expect(find.text('确认 3 组发言'), findsOneWidget);
    await close(tester);
  });

  testWidgets('voice review accepts an eligible suggestion and allows naming an unmatched speaker', (tester) async {
    await repo.insertRecording(RecordingsCompanion.insert(
      id: 'r', title: 'Example', projectId: Value(project), startedAt: 1, createdAt: 1, updatedAt: 1,
    ));
    await repo.saveTranscript(
      id: 't', recordingId: 'r', kind: 'refined', model: 'test',
      segments: Segment.encodeList([
        Segment(startMs: 0, endMs: 3000, text: 'Opening', speakerGroup: 0),
        Segment(startMs: 3000, endMs: 6000, text: 'Response', speakerGroup: 1),
      ]),
      plainText: 'Opening\nResponse',
    );
    await VoiceService(repo, (_) async => [0, 1]).saveOptions(const VoiceOptions(enabled: true));
    await repo.saveHints((await repo.bestTranscript('r'))!, project, {0: 'first', 1: 'other'});
    await show(tester, page: const RecordingDetailPage(recordingId: 'r'), width: 1100);
    await tap(tester, find.text('Manage voiceprints'));
    expect(find.textContaining('Possibly Alex'), findsOneWidget);
    expect(find.textContaining('Possibly Lee'), findsNothing);
    await tap(tester, find.text('Review'));
    await tap(tester, find.text('Save'));
    expect(find.textContaining('Opening'), findsNothing);
    expect(find.textContaining('Response'), findsOneWidget);
    await tap(tester, find.text('Assign speaker'));
    await tester.enterText(find.byType(TextField), 'Casey');
    await tap(tester, find.text('Save'));
    expect(find.text('No speakers left to review.'), findsOneWidget);
    final saved = Segment.decodeList((await repo.bestTranscript('r'))!.segments);
    expect(saved.first.personId, 'a');
    expect((await repo.voices()).person(saved.last.personId)?.name, 'Casey');
    await close(tester);
  });

  testWidgets('a transcript opens its provisional profile for naming after local audio is removed', (tester) async {
    await repo.savePerson(const VoicePerson(id: 'new', name: 'Unnamed person 1', provisional: true));
    await repo.insertRecording(
      RecordingsCompanion.insert(id: 'r', title: 'Example', startedAt: 1, createdAt: 1, updatedAt: 1),
    );
    await repo.saveTranscript(
      id: 't',
      recordingId: 'r',
      kind: 'refined',
      model: 'test',
      segments: '[{"s":0,"e":6000,"sg":0,"sp":"spk:0","pid":"new","auto":true,"t":"Hello"}]',
      plainText: 'Hello',
    );
    await show(tester, page: const RecordingDetailPage(recordingId: 'r'));
    expect(find.text('Extract and learn voiceprints'), findsNothing);
    await tap(tester, find.text('Unnamed person 1 · automatic'));
    await tap(tester, find.text('Name or merge this person'));
    expect(find.text('Merge into…'), findsOneWidget);
    await tap(tester, find.text('Name this person'));
    await tester.enterText(find.byType(TextField), 'Chris');
    await tap(tester, find.text('Save'));
    await tap(tester, find.byIcon(Icons.arrow_back));
    expect(find.text('Chris · automatic'), findsOneWidget);
    expect((await repo.voices()).people, hasLength(3));
    await close(tester);
  });

  testWidgets('project roster adds a person without copying samples; editing permissions updates that same person', (tester) async {
    await show(tester, page: VoiceRoster(projectId: project), width: 1100);
    expect(find.text('Lee'), findsNothing);
    await tap(tester, find.text('Add existing person'));
    await tap(tester, find.text('Lee'));
    expect((await repo.voices()).person('b')!.projects, {project});
    await tap(tester, find.text('Lee'));
    await tap(tester, find.text('Edit person'));
    await tap(tester, find.text('Allow recognition in other projects'));
    await tester.enterText(find.byType(TextField), 'New name');
    await tap(tester, find.text('Save'));
    final library = await repo.voices();
    expect(library.person('b')!.global, isTrue);
    expect(library.person('b')!.name, 'New name');
    expect(library.samples.length, 4);
    await close(tester);
  });

  testWidgets('Chinese profile distinguishes same-name people and supports microphone cancel without capturing audio', (tester) async {
    L10n.use('zh-Hans', '简体中文', zh);
    await repo.savePerson(const VoicePerson(id: 'b', name: 'Alex'));
    await show(tester);
    expect(find.text('Alex · b'), findsOneWidget);
    await tap(tester, find.text('Alex · a'));
    await tap(tester, find.text('录入声纹'));
    await tap(tester, find.text('取消'));
    expect((await repo.voices()).samples.length, 4);
    await tap(tester, find.text('全选'));
    await tap(tester, find.text('删除选中项（3）'));
    expect(find.text('删除「Alex · a」的 3 条声纹？'), findsOneWidget);
    await tap(tester, find.text('取消'));
    await close(tester);
  });

  testWidgets('an ongoing meeting disables standalone recording but still allows voiceprint review', (tester) async {
    await show(tester, active: true);
    await tap(tester, find.text('Alex'));
    expect(tester.widget<Btn>(find.widgetWithText(Btn, 'Record a voiceprint')).onPressed, isNull);
    expect(find.text('Finish the meeting before recording a voiceprint.'), findsOneWidget);
    await tap(tester, find.text('Select all'));
    expect(find.text('Delete selected (3)'), findsOneWidget);
    await close(tester);
  });

  testWidgets('locked voiceprints prevent deleting or merging the person, local samples can still be selected', (tester) async {
    final library = await repo.voices();
    await show(tester, snapshot: VoiceLibrary(
      people: library.people, samples: library.samples, hasVault: true, hasLockedVault: true,
    ));
    await tap(tester, find.text('Alex'));
    expect(find.textContaining('Encrypted voiceprints are hidden'), findsOneWidget);
    for (final text in ['Merge into…', 'Delete person']) {
      expect(tester.widget<Btn>(find.widgetWithText(Btn, text)).onPressed, isNull);
    }
    await tap(tester, find.text('Select all'));
    expect(find.text('Delete selected (3)'), findsOneWidget);
    await close(tester);
  });
}

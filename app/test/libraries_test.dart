import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:drift/native.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_summary/audio/audio_store_web.dart' as web;
import 'package:meeting_summary/data/database.dart';
import 'package:meeting_summary/data/libraries.dart';
import 'package:meeting_summary/data/repo.dart';
import 'package:meeting_summary/data/voice_store.dart';
import 'package:meeting_summary/main.dart';
import 'package:meeting_summary/settings/settings.dart';
import 'package:meeting_summary/state/recording.dart';
import 'package:meeting_summary/state/services.dart';
import 'package:meeting_summary/state/sync.dart';
import 'package:meeting_summary/sync/firebase_auth.dart';
import 'package:meeting_summary/ui/shell.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _OfflineAuth extends FirebaseAuthRest {
  _OfflineAuth(String uid) : super('demo', projectId: 'sample') {
    user = FirebaseUser(uid: uid, email: '$uid@example.org', refreshToken: 'test');
  }

  @override
  Future<String> idToken() async => throw AuthException('Offline');
}

class _PausedRecording extends RecordingController {
  @override
  RecState build() => const RecState(status: RecStatus.paused);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  test('project and uid both participate in a path-safe library name', () {
    final name = Libraries.account('sample', 'a/../user');
    expect(name, matches(RegExp(r'^[0-9a-f]{64}$')));
    expect(name, isNot(Libraries.account('other', 'a/../user')));
    expect(name, isNot(Libraries.account('sample', 'A/../user')));
    expect(Libraries.account('p', 'ab'), isNot(Libraries.account('pa', 'b')));
  });

  test('an unambiguous restored legacy account keeps the original database and recordings', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final repo = Repo(db, web.createAudioStore(db));
    await repo.setKv('cursor:a:projects', '99');
    await repo.setKv('cursor:a:recordings', '100');
    await repo.createProject('Existing');
    final a = Libraries.account('sample', 'a');
    final first = await Libraries.resolve(db, previousUid: 'a', projectId: 'sample', confirm: () async => true);
    expect(first.nameFor(a), AppDatabase.originalName);
    expect(first.nameFor(Libraries.local), isNot(AppDatabase.originalName));
    final next = await Libraries.resolve(db, previousUid: 'b', projectId: 'sample');
    expect(next.nameFor(a), AppDatabase.originalName);
    expect(next.nameFor(Libraries.account('sample', 'b')), isNot(AppDatabase.originalName));
    expect((await repo.watchProjects().first).single.name, 'Existing');
  });

  for (final uids in [
    <String>[],
    ['b'],
    ['a', 'b'],
  ]) {
    test('missing or conflicting legacy cursors $uids keep the data local', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = Repo(db, web.createAudioStore(db));
      for (final uid in uids) {
        await repo.setKv('cursor:$uid:projects', '12');
      }
      final libraries = await Libraries.resolve(
        db,
        previousUid: 'a',
        projectId: 'sample',
        confirm: () => fail('An ambiguous library must never prompt for connection'),
      );
      expect(libraries.nameFor(Libraries.local), AppDatabase.originalName);
      expect(libraries.nameFor(Libraries.account('sample', 'a')), isNot(AppDatabase.originalName));
      expect(libraries.nameFor(Libraries.account('sample', 'b')), isNot(AppDatabase.originalName));
    });
  }

  test('declining migration keeps the original library local on later logins', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await Repo(db, web.createAudioStore(db)).setKv('cursor:a:projects', '12');
    await Libraries.resolve(db, previousUid: 'a', projectId: 'sample', confirm: () async => false);
    final later = await Libraries.resolve(db, previousUid: 'a', projectId: 'sample', confirm: () async => true);
    expect(later.nameFor(Libraries.local), AppDatabase.originalName);
  });

  test('a paused recording blocks sign-out', () async {
    final session = _OfflineAuth('a');
    final db = AppDatabase(NativeDatabase.memory());
    final container = ProviderContainer(
      overrides: [
        dbProvider.overrideWithValue(db),
        sessionAuthProvider.overrideWithValue(session),
        recordingControllerProvider.overrideWith(_PausedRecording.new),
        switchLibraryProvider.overrideWithValue((auth, {receivedKey, voiceGrant}) => fail('Switched while paused')),
      ],
    );
    addTearDown(db.close);
    addTearDown(session.close);
    addTearDown(container.dispose);
    await expectLater(container.read(syncProvider.notifier).signOut(), throwsA(isA<AuthException>()));
    expect(container.read(syncProvider).signedIn, isTrue);
  });

  test('profile keys, model settings, and retention are separate, including QR transfers', () async {
    final guest = await SettingsStore.open();
    final a = guest.forLibrary('sample_a');
    final b = guest.forLibrary('sample_b');
    await guest.save(const AppSettings(geminiKey: 'guest'));
    await a.save(const AppSettings(geminiKey: 'a', audioPolicy: AudioPolicy.none, summaryModel: 'custom'));
    expect((await b.load()).geminiKey, isEmpty);
    expect((await b.load()).audioPolicy, AudioPolicy.keep);
    expect((await b.load()).summaryModel, Models.summary);
    await b.load(receivedKey: 'paired');
    expect((await b.load()).geminiKey, 'paired');
    expect((await a.load(receivedKey: 'replacement')).geminiKey, 'a');
    expect((await guest.load()).geminiKey, 'guest');
  });

  testWidgets('an unverified upgrade cannot attach a legacy library or upload its edits', (tester) async {
    SharedPreferences.setMockInitialValues({'firebase_api_key': 'mock', 'firebase_project_id': 'sample'});
    FlutterSecureStorage.setMockInitialValues({
      'firebase_session': jsonEncode({'uid': 'a', 'email': 'a@example.org', 'refreshToken': 'test'}),
    });
    final original = AppDatabase(NativeDatabase.memory());
    final repo = Repo(original, web.createAudioStore(original));
    await repo.setKv('cursor:a:projects', '1');
    await repo.createProject('Local only');
    final store = await SettingsStore.open();
    final requests = <String>[];
    await http.runWithClient(
      () async {
        await tester.pumpWidget(
          LibraryHost(
            store: store,
            openDatabase: (name) =>
                name == AppDatabase.originalName ? original : AppDatabase(NativeDatabase.memory(), name),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(find.text('Connect this library to a@example.org?'), findsOneWidget);
        expect(requests, isEmpty);
        await tester.tap(find.text('Connect and sync'));
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(find.textContaining('Could not verify'), findsOneWidget);
        expect(await repo.kv('library_owner'), isNull);
        await tester.tap(find.text('Keep separate'));
        await tester.pumpAndSettle();
        final account = ProviderScope.containerOf(tester.element(find.byType(MeetingSummaryApp)), listen: false);
        expect(account.read(dbProvider).name, isNot(AppDatabase.originalName));
        expect(find.text('Local only'), findsNothing);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
      },
      () => MockClient((request) async {
        requests.add(request.url.host);
        return http.Response('{}', 403);
      }),
    );
    expect(requests, isNotEmpty);
    expect(requests, everyElement('securetoken.googleapis.com'));
  });

  testWidgets('signing out and back in isolates pending edits, audio, cursors, keys, and navigation', (tester) async {
    const channel = MethodChannel('meeting_summary/audio_decode');
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'installationId');
      return 'test-installation';
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final dir = Directory.systemTemp.createTempSync('meeting-library-');
    addTearDown(() => dir.deleteSync(recursive: true));
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final store = await SettingsStore.open();
    // Create the first installation's unlock on a real event loop. The next
    // library opens use fresh database connections and the mocked key store.
    await tester.runAsync(() async {
      final owner = Libraries.account('sample', 'a');
      final name = '${AppDatabase.originalName}_$owner';
      final db = AppDatabase(NativeDatabase(File('${dir.path}/$name.sqlite')), name);
      try {
        final repo = Repo(db, web.createAudioStore(db));
        await repo.restoreVoiceUnlock(owner);
        await repo.unlockVoices('synthetic voice passphrase');
      } finally {
        await db.close();
      }
    });
    await tester.pumpWidget(
      LibraryHost(
        store: store,
        openDatabase: (name) => AppDatabase(NativeDatabase(File('${dir.path}/$name.sqlite')), name),
      ),
    );
    await tester.pumpAndSettle();
    ProviderContainer current() =>
        ProviderScope.containerOf(tester.element(find.byType(MeetingSummaryApp)), listen: false);
    Future<void> switchTo(String? user, {String? key}) async {
      if (user == null) {
        await current().read(syncProvider.notifier).signOut();
      } else {
        await current().read(switchLibraryProvider)(_OfflineAuth(user), receivedKey: key);
      }
      await tester.pumpAndSettle();
    }

    Future<List<Project>> projects() {
      final db = current().read(dbProvider);
      return db.select(db.projects).get();
    }

    final guestDb = current().read(dbProvider).name;
    await current().read(repoProvider).createProject('Local only');
    await switchTo('a', key: 'key-a');
    final a = current();
    final aDb = a.read(dbProvider);
    final repo = a.read(repoProvider);
    expect(await projects(), isEmpty);
    await repo.createProject('Private A');
    expect((await repo.voices()).remembered, isTrue);
    await a.read(settingsProvider.notifier).update(
      (s) => s.copyWith(themeMode: ThemeMode.dark, uiLanguage: 'zh-Hans|简体中文'),
    );
    await repo.setKv('cursor:a:projects', '123');
    final sink = await web.createAudioStore(aDb).create('same-id');
    await sink.add(Uint8List.fromList([1, 2]));
    await sink.close();
    a.read(sectionProvider.notifier).go(const Section(SectionKind.search, 'Private A'));
    await tester.pumpAndSettle();
    expect(find.text('Private A'), findsWidgets);

    await switchTo(null);
    expect(current().read(dbProvider).name, guestDb);
    expect((await current().read(repoProvider).voices()).unlocked, isFalse);
    expect((await projects()).single.name, 'Local only');
    expect(find.text('Private A'), findsNothing);
    expect(current().read(settingsProvider).geminiKey, isEmpty);
    expect(current().read(settingsProvider).themeMode, ThemeMode.system);
    expect(current().read(settingsProvider).uiLanguage, isEmpty);
    expect(await SettingsStore.secure.read(key: 'firebase_session'), isNull);

    await switchTo('b');
    expect(await projects(), isEmpty);
    expect((await current().read(repoProvider).voices()).unlocked, isFalse);
    expect(await current().read(repoProvider).kv('cursor:a:projects'), isNull);
    expect(await web.createAudioStore(current().read(dbProvider)).exists(sink.ref), isFalse);
    expect(current().read(settingsProvider).geminiKey, isEmpty);
    expect(current().read(settingsProvider).themeMode, ThemeMode.system);
    expect(current().read(settingsProvider).uiLanguage, isEmpty);
    expect(current().read(sectionProvider).kind, SectionKind.home);
    await current().read(repoProvider).createProject('Private B');
    await switchTo(null);
    await switchTo('a');
    final restored = current().read(repoProvider);
    expect((await restored.voices()).unlocked, isTrue);
    final project = (await projects()).single;
    expect(project.name, 'Private A');
    expect(project.dirty, isTrue);
    expect(await restored.kv('cursor:a:projects'), '123');
    expect(await web.createAudioStore(current().read(dbProvider)).readPcm(sink.ref), [1, 2]);
    expect(current().read(settingsProvider).geminiKey, 'key-a');
    expect(current().read(settingsProvider).themeMode, ThemeMode.dark);
    expect(current().read(settingsProvider).uiLanguage, 'zh-Hans|简体中文');
    final session = jsonDecode((await SettingsStore.secure.read(key: 'firebase_session'))!);
    expect(session['uid'], 'a');
    await restored.lockVoices();
    await switchTo(null);
    await switchTo('a');
    final locked = await current().read(repoProvider).voices();
    expect(locked.hasLockedVault, isTrue);
    expect(locked.unlocked, isFalse);
    expect(locked.remembered, isFalse);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });
}

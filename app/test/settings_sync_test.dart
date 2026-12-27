import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_summary/audio/mic.dart';
import 'package:meeting_summary/core/lang.dart';
import 'package:meeting_summary/data/database.dart';
import 'package:meeting_summary/data/libraries.dart';
import 'package:meeting_summary/l10n/l10n.dart';
import 'package:meeting_summary/main.dart';
import 'package:meeting_summary/settings/settings.dart';
import 'package:meeting_summary/state/services.dart';
import 'package:meeting_summary/state/sync.dart';
import 'package:meeting_summary/state/ui_language.dart';
import 'package:meeting_summary/sync/firebase_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Auth extends FirebaseAuthRest {
  _Auth() : super('fake-key', projectId: 'demo') {
    user = FirebaseUser(uid: 'alice', email: 'alice@example.org', refreshToken: 'fake-refresh');
  }

  @override
  Future<String> idToken() async => 'fake-token';
}

typedef _Json = Map<String, dynamic>;

const _collection = 'projects/demo/databases/(default)/documents/users/alice/synced_settings';
const _time = '2026-12-15T10:00:00.000Z';

_Json _document(String id, String value, int edited) => {
  'name': '$_collection/$id',
  'updateTime': _time,
  'fields': {
    'id': {'stringValue': id},
    'value': {'stringValue': value},
    'updated_at': {'integerValue': '$edited'},
  },
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  test('a v3 database gains the settings table without losing local metadata', () async {
    final db = AppDatabase(
      NativeDatabase.memory(
        setup: (sqlite) {
          sqlite.execute('CREATE TABLE local_kv (key TEXT PRIMARY KEY, value TEXT NOT NULL)');
          sqlite.execute("INSERT INTO local_kv VALUES ('library_owner', 'local')");
          sqlite.execute('PRAGMA user_version = 3');
        },
      ),
    );
    addTearDown(db.close);
    expect(await db.select(db.syncedSettings).get(), isEmpty);
    expect((await db.select(db.localKv).getSingle()).value, 'local');
  });

  test('manual and starred orders stay in their own library without writing credentials', () async {
    final store = await SettingsStore.open();
    final local = ProviderContainer(overrides: [
      initialSettingsProvider.overrideWithValue(await store.load()),
      settingsStoreProvider.overrideWithValue(store),
    ]);
    addTearDown(local.dispose);
    final edit = local.read(settingsProvider.notifier);
    await edit.update((s) => s.copyWith(projectOrder: ['b', 'c', 'a']));
    await edit.update((s) => s.copyWith(starredProjectIds: ['a', 'c']));
    await edit.update((s) => s.copyWith(projectSort: ProjectSort.newest));
    final restored = await store.load();
    expect(restored.projectSort, ProjectSort.newest);
    expect(restored.projectOrder, ['b', 'c', 'a']);
    expect(restored.starredProjectIds, ['a', 'c']);
    expect(await SettingsStore.secure.read(key: 'gemini_key'), isNull);
    final other = await store.forLibrary('other').load();
    expect(other.projectSort, ProjectSort.manual);
    expect(other.projectOrder, isEmpty);
    expect(other.starredProjectIds, isEmpty);
  });

  test('invalid project preferences do not prevent opening a library', () async {
    SharedPreferences.setMockInitialValues({
      'project_sort': 'unknown',
      'project_order': 'broken',
      'starred_project_ids': 'broken',
    });
    final store = await SettingsStore.open();
    final settings = await store.load();
    expect(settings.projectSort, ProjectSort.manual);
    expect(settings.projectOrder, isEmpty);
    expect(settings.starredProjectIds, isEmpty);
    await store.prefs.setString('project_order', '["b",null,"a","b",""]');
    await store.prefs.setString('starred_project_ids', '["c",null,"a","c",""]');
    expect((await store.load()).projectOrder, ['b', 'a']);
    expect((await store.load()).starredProjectIds, ['c', 'a']);
  });

  test('local engines migrate each system flag independently and keep project language choices on this device', () async {
    SharedPreferences.setMockInitialValues({
      'system_transcription': true,
      'system_translation': false,
      'other_system_translation': true,
      'other_local_project_languages': 'invalid',
    });
    final store = await SettingsStore.open();
    final legacy = await store.load();
    expect(legacy.transcriptionEngine, LiveEngine.system);
    expect(legacy.translationEngine, LiveEngine.gemini);
    final next = legacy.copyWith(
      transcriptionEngine: LiveEngine.local,
      translationEngine: LiveEngine.local,
      languageCodes: 'en-US|English,fr-FR|Français',
    ).withLocalSource(null, 'ja|日本語').withLocalSource('project', 'es|Español');
    await store.save(next, previous: legacy);
    final saved = await store.load();
    expect(saved.localTranscription && saved.localTranslation, isTrue);
    expect(saved.localSource(null, saved.languages)?.code, 'ja');
    expect(saved.localSource('project', saved.languages, hasProjectLanguage: true)?.code, 'es');
    final system = saved.copyWith(transcriptionEngine: LiveEngine.system);
    expect(system.canChooseLocalSource, isFalse);
    expect(system.localSource('project', saved.languages, hasProjectLanguage: true)?.code, 'en-US');
    expect(system.localSource(null, const []), isNull);
    final cleared = saved.withLocalSource('project', '');
    expect(cleared.localSource('project', saved.languages, hasProjectLanguage: true)?.code, 'en-US');
    expect(cleared.localSource('project', saved.languages)?.code, 'ja');
    expect(cleared.withLocalSource(null, '').localSource(null, const []), isNull);
    expect(cleared.languageCodes, 'en-US|English,fr-FR|Français');
    final other = await store.forLibrary('other').load();
    expect(other.transcriptionEngine, LiveEngine.gemini);
    expect(other.systemTranslation, isTrue);
    expect(other.localLanguage, isEmpty);
    expect(other.localProjectLanguages, isEmpty);
  });

  test('fallback models start disabled and persist independently in the local library', () async {
    final store = await SettingsStore.open();
    final defaults = await store.load();
    expect(defaults.liveFallbackModel, isEmpty);
    expect(defaults.refineFallbackModel, isEmpty);
    expect(defaults.translateFallbackModel, isEmpty);
    expect(defaults.summaryFallbackModel, isEmpty);
    await store.save(defaults.copyWith(
      liveFallbackModel: 'live-alt',
      refineFallbackModel: 'refine-alt',
      translateFallbackModel: 'translate-alt',
      summaryFallbackModel: 'summary-alt',
    ), previous: defaults);
    final saved = await store.load();
    expect(saved.liveFallbackModel, 'live-alt');
    expect(saved.refineFallbackModel, 'refine-alt');
    expect(saved.translateFallbackModel, 'translate-alt');
    expect(saved.summaryFallbackModel, 'summary-alt');
    expect((await store.forLibrary('other').load()).summaryFallbackModel, isEmpty);
    await store.save(saved.copyWith(
      liveModel: 'live-alt',
      refineFallbackModel: Models.refine,
      translateFallbackModel: '',
    ), previous: saved);
    final restored = await store.load();
    expect(restored.liveModel, 'live-alt');
    expect(restored.liveFallbackModel, isEmpty);
    expect(restored.refineFallbackModel, isEmpty);
    expect(restored.translateFallbackModel, isEmpty);
    expect(restored.summaryFallbackModel, 'summary-alt');
  });

  test('only portable preferences enter the queue and resetting one survives an offline reopen', () async {
    final store = (await SettingsStore.open()).forLibrary('account');
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    Future<ProviderContainer> open() async {
      final container = ProviderContainer(
        overrides: [
          dbProvider.overrideWithValue(db),
          initialSettingsProvider.overrideWithValue(await store.load()),
          settingsStoreProvider.overrideWithValue(store),
        ],
      );
      await container.read(settingsProvider.notifier).openAccount(container.read(repoProvider));
      return container;
    }

    final first = await open();
    final edit = first.read(settingsProvider.notifier);
    await edit.update((s) => s.copyWith(
      transcriptionEngine: LiveEngine.local,
      translationEngine: LiveEngine.local,
      localLanguage: 'ja|日本語',
      localProjectLanguages: {'p': 'en|English'},
    ));
    expect((await store.load()).localTranscription, isTrue);
    expect(await db.select(db.syncedSettings).get(), isEmpty);
    await edit.update(
      (s) => s.copyWith(
        geminiKey: 'test-secret',
        firebaseApiKey: 'test-firebase',
        firebaseProjectId: 'demo',
        systemTranscription: true,
        systemTranslation: true,
        audioSource: AudioSource.both,
      ),
    );
    expect(await db.select(db.syncedSettings).get(), isEmpty);
    await edit.update(
      (s) => s.copyWith(
        liveModel: 'live',
        refineModel: 'refine',
        translateModel: 'translate',
        summaryModel: 'summary',
        liveFallbackModel: 'live-alt',
        refineFallbackModel: 'refine-alt',
        translateFallbackModel: 'translate-alt',
        summaryFallbackModel: 'summary-alt',
        languageCodes: 'zh-Hans|中文,en|English',
        translateTo: 'ja|日本語',
        liveTranslate: true,
        bilingual: false,
        autoRefine: false,
        audioPolicy: AudioPolicy.afterRefine,
        uiLanguage: 'zh-Hans|简体中文',
        themeMode: ThemeMode.dark,
        projectSort: ProjectSort.oldest,
        projectOrder: ['b', 'a'],
        starredProjectIds: ['a', 'b'],
      ),
    );
    final rows = await db.select(db.syncedSettings).get();
    expect(rows.every((r) => r.updatedAt > 0 && r.dirty), isTrue);
    expect(
      {for (final r in rows) r.id: r.value},
      {
        'live_model': 'live',
        'refine_model': 'refine',
        'translate_model': 'translate',
        'summary_model': 'summary',
        'live_fallback_model': 'live-alt',
        'refine_fallback_model': 'refine-alt',
        'translate_fallback_model': 'translate-alt',
        'summary_fallback_model': 'summary-alt',
        'language_codes': 'zh-Hans|中文,en|English',
        'translate_to': 'ja|日本語',
        'live_translate': 'true',
        'bilingual': 'false',
        'auto_refine': 'false',
        'audio_policy': 'afterRefine',
        'ui_language': 'zh-Hans|简体中文',
        'theme_mode': 'dark',
        'project_sort': 'oldest',
        'project_order': '["b","a"]',
        'starred_project_ids': '["a","b"]',
      },
    );
    await edit.update((s) => s.copyWith(bilingual: true, languageCodes: ''));
    first.dispose();

    final second = await open();
    addTearDown(second.dispose);
    final restored = second.read(settingsProvider);
    expect(restored.bilingual, isTrue);
    expect(restored.languageCodes, isEmpty);
    expect(restored.summaryModel, 'summary');
    expect(restored.liveFallbackModel, 'live-alt');
    expect(restored.refineFallbackModel, 'refine-alt');
    expect(restored.translateFallbackModel, 'translate-alt');
    expect(restored.summaryFallbackModel, 'summary-alt');
    expect(restored.themeMode, ThemeMode.dark);
    expect(restored.projectSort, ProjectSort.oldest);
    expect(restored.projectOrder, ['b', 'a']);
    expect(restored.starredProjectIds, ['a', 'b']);
    expect(restored.audioPolicy, AudioPolicy.afterRefine);
    expect(restored.geminiKey, 'test-secret');
    expect(restored.systemTranscription, isTrue);
    expect(restored.systemTranslation, isTrue);
    expect(restored.localLanguage, 'ja|日本語');
    expect(restored.localProjectLanguages, {'p': 'en|English'});
    expect((await second.read(repoProvider).settings())['language_codes'], '');
  });

  testWidgets('a failed pull still applies settings already merged during upload', (tester) async {
    final auth = _Auth();
    addTearDown(auth.close);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final account = ProviderContainer(overrides: [
      dbProvider.overrideWithValue(db),
      initialSettingsProvider.overrideWithValue(const AppSettings(audioPolicy: AudioPolicy.afterRefine)),
      sessionAuthProvider.overrideWithValue(auth),
    ]);
    addTearDown(account.dispose);
    final repo = account.read(repoProvider);
    await account.read(settingsProvider.notifier).openAccount(repo);
    await http.runWithClient(() async {
      account.read(syncProvider);
      await tester.pumpAndSettle();
      expect(account.read(syncProvider).error, contains('503'));
      expect(account.read(syncProvider).lastSync, isNull);
      expect((await repo.settings())['audio_policy'], 'keep');
      expect(account.read(settingsProvider).audioPolicy, AudioPolicy.keep);
    }, () => MockClient((request) async {
      if (request.url.path.endsWith(':batchGet')) {
        return http.Response(jsonEncode([{'found': _document('audio_policy', 'keep', 1)}]), 200);
      }
      expectSync(request.url.path, endsWith(':runQuery'));
      return http.Response('unavailable', 503);
    }));
  });

  testWidgets('login, debounced edits and manual sync share settings without sharing device data', (tester) async {
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    addTearDown(() => L10n.use('en', 'English', const {}));
    final library = '${AppDatabase.originalName}_${Libraries.account('demo', 'alice')}';
    SharedPreferences.setMockInitialValues({
      'ui_language': 'en|English',
      '${library}_summary_model': 'old-summary',
      '${library}_live_model': 'legacy-live',
      '${library}_system_translation': true,
      'firebase_project_id': 'demo',
      'firebase_api_key': 'fake-key',
    });
    final store = await SettingsStore.open();
    final cloud = {
      'summary_model': _document('summary_model', 'remote-summary', 1),
      'theme_mode': _document('theme_mode', 'dark', 2),
      'ui_language': _document('ui_language', 'zh-Hans|简体中文', 3),
      'system_translation': _document('system_translation', 'false', 4),
      'gemini_key': _document('gemini_key', 'unexpected', 5),
      'firebase_project_id': _document('firebase_project_id', 'unexpected', 6),
      'project_sort': _document('project_sort', 'updated', 7),
      'project_order': _document('project_order', '["a","b"]', 8),
      'starred_project_ids': _document('starred_project_ids', '["b"]', 9),
      'summary_fallback_model': _document('summary_fallback_model', 'remote-alt', 10),
    };
    final uploads = <String>[];
    Future<http.Response> respond(http.Request request) async {
      final body = jsonDecode(request.body) as _Json;
      http.Response reply(Object result) => http.Response.bytes(utf8.encode(jsonEncode(result)), 200);
      switch (request.url.path.split(':').last) {
        case 'batchGet':
          return reply([
            for (final String name in body['documents'])
              if (cloud[name.split('/').last] case final doc?) {'found': doc} else {'missing': name},
          ]);
        case 'commit':
          for (final write in body['writes']) {
            final doc = write['update'] as _Json;
            final id = doc['fields']['id']['stringValue'] as String;
            expectSync(doc['name'], '$_collection/$id');
            expectSync((doc['fields'] as Map).keys, unorderedEquals(['id', 'value', 'updated_at']));
            uploads.add(id);
            cloud[id] = {...doc, 'updateTime': _time};
          }
          return reply({});
        case 'runQuery':
          final collection = body['structuredQuery']['from'].single['collectionId'];
          return reply([
            {'readTime': _time},
            if (collection == 'synced_settings')
              for (final doc in cloud.values) {'document': doc},
          ]);
        default:
          fail('Unexpected request ${request.url.path}');
      }
    }

    await http.runWithClient(() async {
      await tester.pumpWidget(
        LibraryHost(store: store, openDatabase: (name) => AppDatabase(NativeDatabase.memory(), name)),
      );
      await tester.pumpAndSettle();
      ProviderContainer current() =>
          ProviderScope.containerOf(tester.element(find.byType(MeetingSummaryApp)), listen: false);
      await current().read(switchLibraryProvider)(_Auth(), receivedKey: 'device-secret');
      await tester.pumpAndSettle();
      final account = current();
      expect(account.read(syncProvider).error, isNull);
      expect(account.read(syncProvider).lastSync, isNotNull);
      expect(uploads, ['live_model']);
      expect(cloud['live_model']!['fields']['updated_at']['integerValue'], '0');
      final downloaded = account.read(settingsProvider);
      expect(downloaded.geminiKey, 'device-secret');
      expect(downloaded.firebaseProjectId, 'demo');
      expect(downloaded.systemTranslation, isTrue);
      expect(downloaded.summaryModel, 'remote-summary');
      expect(downloaded.summaryFallbackModel, 'remote-alt');
      expect(downloaded.projectSort, ProjectSort.updated);
      expect(downloaded.projectOrder, ['a', 'b']);
      expect(downloaded.starredProjectIds, ['b']);
      expect(account.read(uiLangProvider).lang.code, 'zh-Hans');
      expect(find.text('首页'), findsWidgets);
      expect(tester.widget<MaterialApp>(find.byType(MaterialApp)).themeMode, ThemeMode.dark);

      uploads.clear();
      await account.read(uiLangProvider.notifier).select(const Lang('en', 'English'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 9));
      await tester.pumpAndSettle();
      expect(account.read(syncProvider).error, isNull);
      expect(account.read(syncProvider).syncing, isFalse);
      expect(uploads, ['ui_language']);
      expect(cloud['ui_language']!['fields']['value']['stringValue'], 'en|English');

      uploads.clear();
      cloud['theme_mode'] = _document('theme_mode', 'light', 11);
      await account.read(settingsProvider.notifier).update(
        (s) => s.copyWith(
          liveModel: Models.live,
          summaryFallbackModel: '',
          projectSort: ProjectSort.manual,
          projectOrder: ['b', 'a'],
          starredProjectIds: [],
        ),
      );
      final syncing = account.read(syncProvider.notifier).syncNow();
      await tester.pumpAndSettle();
      await syncing;
      expect(account.read(syncProvider).error, isNull);
      expect(uploads, unorderedEquals(['live_model', 'summary_fallback_model', 'project_sort', 'project_order', 'starred_project_ids']));
      expect(cloud['live_model']!['fields']['value']['stringValue'], Models.live);
      expect(cloud['summary_fallback_model']!['fields']['value']['stringValue'], '');
      expect(cloud['project_sort']!['fields']['value']['stringValue'], 'manual');
      expect(cloud['project_order']!['fields']['value']['stringValue'], '["b","a"]');
      expect(cloud['starred_project_ids']!['fields']['value']['stringValue'], '[]');
      expect(account.read(settingsProvider).starredProjectIds, isEmpty);
      expect(account.read(settingsProvider).themeMode, ThemeMode.light);
      final db = account.read(dbProvider);
      expect((await db.select(db.syncedSettings).get()).any((r) => r.dirty), isFalse);

      await account.read(syncProvider.notifier).signOut();
      await tester.pumpAndSettle();
      expect(current().read(settingsProvider).themeMode, ThemeMode.system);
      expect(current().read(settingsProvider).geminiKey, isEmpty);
      expect(current().read(settingsProvider).summaryModel, Models.summary);
      expect(current().read(settingsProvider).projectOrder, isEmpty);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
    }, () => MockClient(respond));
  });
}

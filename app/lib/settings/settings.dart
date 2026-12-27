import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../audio/mic.dart';
import '../audio/system_audio.dart';
import '../core/lang.dart';
import '../data/database.dart';
import '../data/repo.dart';
import '../l10n/l10n.dart';

/// Defaults per pipeline stage. Users can type any model id in Settings.
class Models {
  static const live = 'gemini-transcribe-live-1';
  static const refine = 'gemini-transcribe-1';
  static const translate = 'gemini-3.5-flash-lite';
  static const summary = 'gemini-3.8-flash';
}

/// keep: keep audio on this device; afterRefine: delete once refined; none: never keep audio.
enum AudioPolicy { keep, afterRefine, none }

/// Live services are selected separately for each library on this device.
enum LiveEngine { gemini, system, local }

AudioPolicy parsePolicy(String? s) =>
    AudioPolicy.values.firstWhere((p) => p.name == s, orElse: () => AudioPolicy.keep);

Map<AudioPolicy, String> get audioPolicyLabels => {
  AudioPolicy.keep: tr('Keep on the recording device'),
  AudioPolicy.afterRefine: tr('Delete after refining'),
  AudioPolicy.none: tr('Do not keep (text only)'),
};

enum ProjectSort { manual, updated, newest, oldest }

Map<String, String> _decodeLocalLanguages(Object? encoded) {
  if (encoded is! String) return const {};
  try {
    final values = jsonDecode(encoded);
    if (values is Map<String, dynamic>) {
      return Map.unmodifiable({
        for (final entry in values.entries)
          if (entry.value case final String language when language.isNotEmpty) entry.key: language,
      });
    }
  } on FormatException {
    // A corrupt override should not prevent opening the library.
  }
  return const {};
}

List<String> _decodeProjectOrder(Object? encoded) {
  if (encoded is! String) return const [];
  try {
    final ids = jsonDecode(encoded);
    if (ids is List) {
      return List.unmodifiable(ids.whereType<String>().where((id) => id.isNotEmpty).toSet());
    }
  } on FormatException {
    // Ignore a malformed preference without blocking the rest of the library.
  }
  return const [];
}

@immutable
class AppSettings {
  const AppSettings({
    this.geminiKey = '',
    this.liveModel = Models.live,
    this.refineModel = Models.refine,
    this.translateModel = Models.translate,
    this.summaryModel = Models.summary,
    String liveFallbackModel = '',
    String refineFallbackModel = '',
    String translateFallbackModel = '',
    String summaryFallbackModel = '',
    LiveEngine? transcriptionEngine,
    LiveEngine? translationEngine,
    bool systemTranscription = false,
    bool systemTranslation = false,
    this.localLanguage = '',
    this.localProjectLanguages = const {},
    this.autoRefine = true,
    this.audioPolicy = AudioPolicy.keep,
    this.languageCodes = '',
    this.translateTo = 'en|English',
    this.liveTranslate = false,
    this.bilingual = true,
    this.audioSource = AudioSource.mic,
    this.uiLanguage = '',
    this.themeMode = ThemeMode.system,
    this.projectSort = ProjectSort.manual,
    this.projectOrder = const [],
    this.starredProjectIds = const [],
    this.firebaseApiKey = '',
    this.firebaseProjectId = '',
  }) : transcriptionEngine = transcriptionEngine ?? (systemTranscription ? LiveEngine.system : LiveEngine.gemini),
       translationEngine = translationEngine ?? (systemTranslation ? LiveEngine.system : LiveEngine.gemini),
       liveFallbackModel = liveFallbackModel == liveModel ? '' : liveFallbackModel,
       refineFallbackModel = refineFallbackModel == refineModel ? '' : refineFallbackModel,
       translateFallbackModel = translateFallbackModel == translateModel ? '' : translateFallbackModel,
       summaryFallbackModel = summaryFallbackModel == summaryModel ? '' : summaryFallbackModel;

  final String geminiKey;
  final String liveModel;
  final String refineModel;
  final String translateModel;
  final String summaryModel;
  // An empty ID disables fallback, including when a new primary matches it.
  final String liveFallbackModel;
  final String refineFallbackModel;
  final String translateFallbackModel;
  final String summaryFallbackModel;
  final LiveEngine transcriptionEngine;
  final LiveEngine translationEngine;
  bool get systemTranscription => transcriptionEngine == LiveEngine.system;
  bool get systemTranslation => translationEngine == LiveEngine.system;
  bool get localTranscription => transcriptionEngine == LiveEngine.local;
  bool get localTranslation => translationEngine == LiveEngine.local;
  bool get canChooseLocalSource => localTranscription || (localTranslation && !systemTranscription);
  final String localLanguage;
  final Map<String, String> localProjectLanguages;
  final bool autoRefine;
  final AudioPolicy audioPolicy;
  final String languageCodes; // encoded Lang list (see lang.dart); empty = auto
  final String translateTo; // encoded Lang: target for live translation
  final bool liveTranslate;
  final bool bilingual; // live view shows original and translation, or translation only
  final AudioSource audioSource;
  final String uiLanguage; // encoded Lang; empty = follow the system
  final ThemeMode themeMode;
  final ProjectSort projectSort;
  final List<String> projectOrder;
  final List<String> starredProjectIds; // Manual order, independent of projectSort.
  final String firebaseApiKey;
  final String firebaseProjectId;

  bool get hasGemini => geminiKey.trim().isNotEmpty;
  bool get hasFirebase => firebaseApiKey.trim().isNotEmpty && firebaseProjectId.trim().isNotEmpty;

  List<Lang> get languages => decodeLangs(languageCodes);
  Lang get translateLang => Lang.decode(translateTo) ?? const Lang('en', 'English');

  /// A local choice must never replace a project's multilingual Gemini hints.
  Lang? localSource(String? projectId, List<Lang> effectiveLanguages, {bool hasProjectLanguage = false}) {
    // System speech uses exactly the first configured language. An implicit
    // system locale is unknown to the translator, so never guess its language.
    if (systemTranscription) return effectiveLanguages.firstOrNull;
    return Lang.decode(localProjectLanguages[projectId]) ??
        (hasProjectLanguage ? null : Lang.decode(localLanguage)) ??
        effectiveLanguages.firstOrNull;
  }

  AppSettings withLocalSource(String? projectId, String encoded) {
    if (projectId == null) return copyWith(localLanguage: encoded);
    final overrides = {...localProjectLanguages}..remove(projectId);
    if (encoded.isNotEmpty) overrides[projectId] = encoded;
    return copyWith(localProjectLanguages: overrides);
  }

  // Explicit allowlist. Credentials, capture hardware and on-device services
  // must never be read from or written to Firestore.
  Map<String, String> get _portable => {
    'live_model': liveModel,
    'refine_model': refineModel,
    'translate_model': translateModel,
    'summary_model': summaryModel,
    'live_fallback_model': liveFallbackModel,
    'refine_fallback_model': refineFallbackModel,
    'translate_fallback_model': translateFallbackModel,
    'summary_fallback_model': summaryFallbackModel,
    'auto_refine': autoRefine.toString(),
    'audio_policy': audioPolicy.name,
    'language_codes': languageCodes,
    'translate_to': translateTo,
    'live_translate': liveTranslate.toString(),
    'bilingual': bilingual.toString(),
    'ui_language': uiLanguage,
    'theme_mode': themeMode.name,
    'project_sort': projectSort.name,
    'project_order': jsonEncode(projectOrder),
    'starred_project_ids': jsonEncode(starredProjectIds),
  };

  Map<String, String> _changesSince(AppSettings previous) {
    final old = previous._portable;
    return _portable..removeWhere((key, value) => old[key] == value);
  }

  AppSettings _withPreferences(Map<String, String> values) {
    String? nonempty(String key) {
      final value = values[key];
      return value == null || value.trim().isEmpty ? null : value;
    }

    return copyWith(
      liveModel: nonempty('live_model'),
      refineModel: nonempty('refine_model'),
      translateModel: nonempty('translate_model'),
      summaryModel: nonempty('summary_model'),
      liveFallbackModel: values['live_fallback_model']?.trim(),
      refineFallbackModel: values['refine_fallback_model']?.trim(),
      translateFallbackModel: values['translate_fallback_model']?.trim(),
      summaryFallbackModel: values['summary_fallback_model']?.trim(),
      autoRefine: bool.tryParse(values['auto_refine'] ?? ''),
      audioPolicy: AudioPolicy.values.asNameMap()[values['audio_policy']],
      languageCodes: values['language_codes'],
      translateTo: nonempty('translate_to'),
      liveTranslate: bool.tryParse(values['live_translate'] ?? ''),
      bilingual: bool.tryParse(values['bilingual'] ?? ''),
      uiLanguage: values['ui_language'],
      themeMode: ThemeMode.values.asNameMap()[values['theme_mode']],
      projectSort: ProjectSort.values.asNameMap()[values['project_sort']],
      projectOrder: values.containsKey('project_order') ? _decodeProjectOrder(values['project_order']) : null,
      starredProjectIds: values.containsKey('starred_project_ids')
          ? _decodeProjectOrder(values['starred_project_ids'])
          : null,
    );
  }

  AppSettings copyWith({
    String? geminiKey,
    String? liveModel,
    String? refineModel,
    String? translateModel,
    String? summaryModel,
    String? liveFallbackModel,
    String? refineFallbackModel,
    String? translateFallbackModel,
    String? summaryFallbackModel,
    LiveEngine? transcriptionEngine,
    LiveEngine? translationEngine,
    bool? systemTranscription,
    bool? systemTranslation,
    String? localLanguage,
    Map<String, String>? localProjectLanguages,
    bool? autoRefine,
    AudioPolicy? audioPolicy,
    String? languageCodes,
    String? translateTo,
    bool? liveTranslate,
    bool? bilingual,
    AudioSource? audioSource,
    String? uiLanguage,
    ThemeMode? themeMode,
    ProjectSort? projectSort,
    List<String>? projectOrder,
    List<String>? starredProjectIds,
    String? firebaseApiKey,
    String? firebaseProjectId,
  }) => AppSettings(
    geminiKey: geminiKey ?? this.geminiKey,
    liveModel: liveModel ?? this.liveModel,
    refineModel: refineModel ?? this.refineModel,
    translateModel: translateModel ?? this.translateModel,
    summaryModel: summaryModel ?? this.summaryModel,
    liveFallbackModel: liveFallbackModel ?? this.liveFallbackModel,
    refineFallbackModel: refineFallbackModel ?? this.refineFallbackModel,
    translateFallbackModel: translateFallbackModel ?? this.translateFallbackModel,
    summaryFallbackModel: summaryFallbackModel ?? this.summaryFallbackModel,
    transcriptionEngine: transcriptionEngine ?? (systemTranscription == null ? this.transcriptionEngine : null),
    translationEngine: translationEngine ?? (systemTranslation == null ? this.translationEngine : null),
    systemTranscription: systemTranscription ?? false,
    systemTranslation: systemTranslation ?? false,
    localLanguage: localLanguage ?? this.localLanguage,
    localProjectLanguages: localProjectLanguages == null ? this.localProjectLanguages : Map.unmodifiable(localProjectLanguages),
    autoRefine: autoRefine ?? this.autoRefine,
    audioPolicy: audioPolicy ?? this.audioPolicy,
    languageCodes: languageCodes ?? this.languageCodes,
    translateTo: translateTo ?? this.translateTo,
    liveTranslate: liveTranslate ?? this.liveTranslate,
    bilingual: bilingual ?? this.bilingual,
    audioSource: audioSource ?? this.audioSource,
    uiLanguage: uiLanguage ?? this.uiLanguage,
    themeMode: themeMode ?? this.themeMode,
    projectSort: projectSort ?? this.projectSort,
    projectOrder: projectOrder == null ? this.projectOrder : List.unmodifiable(projectOrder),
    starredProjectIds: starredProjectIds == null ? this.starredProjectIds : List.unmodifiable(starredProjectIds),
    firebaseApiKey: firebaseApiKey ?? this.firebaseApiKey,
    firebaseProjectId: firebaseProjectId ?? this.firebaseProjectId,
  );
}

/// Device settings, the signed-out library and preferences from older versions.
class SettingsStore {
  SettingsStore(this._prefs, [this._library = AppDatabase.originalName]);
  final SharedPreferences _prefs;
  final String _library;

  SettingsStore forLibrary(String name) => SettingsStore(_prefs, name);

  String _key(String field) => _library == AppDatabase.originalName ? field : '${_library}_$field';

  // Leave the old global keys unchanged for other libraries awaiting upgrade.
  // New accounts start with their own appearance, even on a shared device.
  String _appearance(String field) {
    final saved = _prefs.getString('${_library}_$field');
    if (saved != null) return saved;
    if (_library != AppDatabase.originalName && !_prefs.containsKey(_key('live_model'))) return '';
    return _prefs.getString(field) ?? '';
  }

  String get uiLanguage => _appearance('ui_language');
  String get firebaseApiKey => _prefs.getString('firebase_api_key')?.trim() ?? '';
  String get firebaseProjectId => _prefs.getString('firebase_project_id')?.trim() ?? '';

  SharedPreferences get prefs => _prefs;

  static const secure = FlutterSecureStorage(
    // The legacy macOS keychain needs no Keychain Sharing entitlement or signing team.
    mOptions: MacOsOptions(usesDataProtectionKeychain: false),
  );

  static Future<SettingsStore> open() async => SettingsStore(await SharedPreferences.getInstance());

  Future<AppSettings> load({String? receivedKey}) async {
    String s(String k, String d) => _prefs.getString(_key(k)) ?? d;
    LiveEngine engine(String service) {
      final saved = LiveEngine.values.asNameMap()[_prefs.get(_key('${service}_engine'))];
      if (saved != null) return saved;
      // Libraries created before local packs stored the Apple choice as a flag.
      return _prefs.get(_key('system_$service')) == true ? LiveEngine.system : LiveEngine.gemini;
    }

    String key = '';
    try {
      key = await secure.read(key: _key('gemini_key')) ?? '';
    } catch (_) {
      if (receivedKey != null) rethrow;
    }
    if (key.isEmpty && receivedKey != null && receivedKey.isNotEmpty) {
      key = receivedKey.trim();
      await secure.write(key: _key('gemini_key'), value: key);
    }
    return AppSettings(
      geminiKey: key,
      liveModel: s('live_model', Models.live),
      refineModel: s('refine_model', Models.refine),
      translateModel: s('translate_model', Models.translate),
      summaryModel: s('summary_model', Models.summary),
      liveFallbackModel: s('live_fallback_model', '').trim(),
      refineFallbackModel: s('refine_fallback_model', '').trim(),
      translateFallbackModel: s('translate_fallback_model', '').trim(),
      summaryFallbackModel: s('summary_fallback_model', '').trim(),
      transcriptionEngine: engine('transcription'),
      translationEngine: engine('translation'),
      localLanguage: s('local_language', ''),
      localProjectLanguages: _decodeLocalLanguages(_prefs.get(_key('local_project_languages'))),
      autoRefine: _prefs.getBool(_key('auto_refine')) ?? true,
      audioPolicy: parsePolicy(_prefs.getString(_key('audio_policy'))),
      languageCodes: s('language_codes', ''),
      translateTo: s('translate_to', 'en|English'),
      liveTranslate: _prefs.getBool(_key('live_translate')) ?? false,
      bilingual: _prefs.getBool(_key('bilingual')) ?? true,
      audioSource: SystemAudio.supported
          ? AudioSource.values.asNameMap()[_prefs.getString(_key('audio_source'))] ?? AudioSource.mic
          : AudioSource.mic,
      uiLanguage: uiLanguage,
      themeMode: ThemeMode.values.asNameMap()[_appearance('theme_mode')] ?? ThemeMode.system,
      projectSort: ProjectSort.values.asNameMap()[_prefs.get(_key('project_sort'))] ?? ProjectSort.manual,
      projectOrder: _decodeProjectOrder(_prefs.get(_key('project_order'))),
      starredProjectIds: _decodeProjectOrder(_prefs.get(_key('starred_project_ids'))),
      firebaseApiKey: firebaseApiKey,
      firebaseProjectId: firebaseProjectId,
    );
  }

  Future<void> save(AppSettings a, {AppSettings? previous}) async {
    await _saveDevice(a, previous);
    if (a.projectSort != previous?.projectSort) await _prefs.setString(_key('project_sort'), a.projectSort.name);
    if (a.projectOrder != previous?.projectOrder) {
      await _prefs.setString(_key('project_order'), jsonEncode(a.projectOrder));
    }
    if (a.starredProjectIds != previous?.starredProjectIds) {
      await _prefs.setString(_key('starred_project_ids'), jsonEncode(a.starredProjectIds));
    }
    await _prefs.setString(_key('live_model'), a.liveModel);
    await _prefs.setString(_key('refine_model'), a.refineModel);
    await _prefs.setString(_key('translate_model'), a.translateModel);
    await _prefs.setString(_key('summary_model'), a.summaryModel);
    await _prefs.setString(_key('live_fallback_model'), a.liveFallbackModel);
    await _prefs.setString(_key('refine_fallback_model'), a.refineFallbackModel);
    await _prefs.setString(_key('translate_fallback_model'), a.translateFallbackModel);
    await _prefs.setString(_key('summary_fallback_model'), a.summaryFallbackModel);
    await _prefs.setBool(_key('auto_refine'), a.autoRefine);
    await _prefs.setString(_key('audio_policy'), a.audioPolicy.name);
    await _prefs.setString(_key('language_codes'), a.languageCodes);
    await _prefs.setString(_key('translate_to'), a.translateTo);
    await _prefs.setBool(_key('live_translate'), a.liveTranslate);
    await _prefs.setBool(_key('bilingual'), a.bilingual);
    await _prefs.setString('${_library}_ui_language', a.uiLanguage);
    await _prefs.setString('${_library}_theme_mode', a.themeMode.name);
  }

  Future<void> _saveDevice(AppSettings a, [AppSettings? previous]) async {
    if (a.geminiKey != previous?.geminiKey) {
      await secure.write(key: _key('gemini_key'), value: a.geminiKey.trim());
    }
    if (a.transcriptionEngine != previous?.transcriptionEngine) {
      await _prefs.setString(_key('transcription_engine'), a.transcriptionEngine.name);
    }
    if (a.translationEngine != previous?.translationEngine) {
      await _prefs.setString(_key('translation_engine'), a.translationEngine.name);
    }
    if (a.localLanguage != previous?.localLanguage) await _prefs.setString(_key('local_language'), a.localLanguage);
    if (a.localProjectLanguages != previous?.localProjectLanguages) {
      await _prefs.setString(_key('local_project_languages'), jsonEncode(a.localProjectLanguages));
    }
    if (a.audioSource != previous?.audioSource) await _prefs.setString(_key('audio_source'), a.audioSource.name);
    if (a.firebaseApiKey != previous?.firebaseApiKey) await _prefs.setString('firebase_api_key', a.firebaseApiKey.trim());
    if (a.firebaseProjectId != previous?.firebaseProjectId) {
      await _prefs.setString('firebase_project_id', a.firebaseProjectId.trim());
    }
  }
}

final settingsStoreProvider = Provider<SettingsStore>((ref) => throw UnimplementedError());
final initialSettingsProvider = Provider<AppSettings>((ref) => throw UnimplementedError());

class SettingsNotifier extends Notifier<AppSettings> {
  Repo? _account;

  @override
  AppSettings build() => ref.read(initialSettingsProvider);

  /// Once signed in, the account database is the source of truth, even offline.
  Future<void> openAccount(Repo repo) async {
    _account = repo;
    await repo.saveSettings(state._changesSince(const AppSettings()), seed: true);
    await refreshFromAccount();
  }

  Future<void> refreshFromAccount() async {
    final repo = _account;
    if (repo == null) return;
    while (ref.mounted) {
      final before = state;
      final values = await repo.settings();
      if (!ref.mounted) return;
      // An edit while reading may have queued its write behind this query.
      if (!identical(before, state)) continue;
      final next = before._withPreferences(values);
      if (next._changesSince(before).isNotEmpty) state = next;
      return;
    }
  }

  Future<void> update(AppSettings Function(AppSettings) f) async {
    final before = state;
    final next = f(before);
    state = next;
    final store = ref.read(settingsStoreProvider);
    final repo = _account;
    if (repo == null) return store.save(next, previous: before);
    await repo.saveSettings(next._changesSince(before));
    await store._saveDevice(next, before);
  }
}

final settingsProvider = NotifierProvider<SettingsNotifier, AppSettings>(SettingsNotifier.new);

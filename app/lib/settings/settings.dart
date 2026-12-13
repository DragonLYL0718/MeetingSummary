import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../audio/mic.dart';
import '../audio/system_audio.dart';
import '../core/lang.dart';
import '../data/database.dart';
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

AudioPolicy parsePolicy(String? s) =>
    AudioPolicy.values.firstWhere((p) => p.name == s, orElse: () => AudioPolicy.keep);

Map<AudioPolicy, String> get audioPolicyLabels => {
  AudioPolicy.keep: tr('Keep on the recording device'),
  AudioPolicy.afterRefine: tr('Delete after refining'),
  AudioPolicy.none: tr('Do not keep (text only)'),
};

@immutable
class AppSettings {
  const AppSettings({
    this.geminiKey = '',
    this.liveModel = Models.live,
    this.refineModel = Models.refine,
    this.translateModel = Models.translate,
    this.summaryModel = Models.summary,
    this.systemTranscription = false,
    this.systemTranslation = false,
    this.autoRefine = true,
    this.audioPolicy = AudioPolicy.keep,
    this.languageCodes = '',
    this.translateTo = 'en|English',
    this.liveTranslate = false,
    this.bilingual = true,
    this.audioSource = AudioSource.mic,
    this.uiLanguage = '',
    this.themeMode = ThemeMode.system,
    this.firebaseApiKey = '',
    this.firebaseProjectId = '',
  });

  final String geminiKey;
  final String liveModel;
  final String refineModel;
  final String translateModel;
  final String summaryModel;
  final bool systemTranscription;
  final bool systemTranslation;
  final bool autoRefine;
  final AudioPolicy audioPolicy;
  final String languageCodes; // encoded Lang list (see lang.dart); empty = auto
  final String translateTo; // encoded Lang: target for live translation
  final bool liveTranslate;
  final bool bilingual; // live view shows original and translation, or translation only
  final AudioSource audioSource;
  final String uiLanguage; // encoded Lang; empty = follow the system
  final ThemeMode themeMode;
  final String firebaseApiKey;
  final String firebaseProjectId;

  bool get hasGemini => geminiKey.trim().isNotEmpty;
  bool get hasFirebase => firebaseApiKey.trim().isNotEmpty && firebaseProjectId.trim().isNotEmpty;

  List<Lang> get languages => decodeLangs(languageCodes);
  Lang get translateLang => Lang.decode(translateTo) ?? const Lang('en', 'English');

  AppSettings copyWith({
    String? geminiKey,
    String? liveModel,
    String? refineModel,
    String? translateModel,
    String? summaryModel,
    bool? systemTranscription,
    bool? systemTranslation,
    bool? autoRefine,
    AudioPolicy? audioPolicy,
    String? languageCodes,
    String? translateTo,
    bool? liveTranslate,
    bool? bilingual,
    AudioSource? audioSource,
    String? uiLanguage,
    ThemeMode? themeMode,
    String? firebaseApiKey,
    String? firebaseProjectId,
  }) => AppSettings(
    geminiKey: geminiKey ?? this.geminiKey,
    liveModel: liveModel ?? this.liveModel,
    refineModel: refineModel ?? this.refineModel,
    translateModel: translateModel ?? this.translateModel,
    summaryModel: summaryModel ?? this.summaryModel,
    systemTranscription: systemTranscription ?? this.systemTranscription,
    systemTranslation: systemTranslation ?? this.systemTranslation,
    autoRefine: autoRefine ?? this.autoRefine,
    audioPolicy: audioPolicy ?? this.audioPolicy,
    languageCodes: languageCodes ?? this.languageCodes,
    translateTo: translateTo ?? this.translateTo,
    liveTranslate: liveTranslate ?? this.liveTranslate,
    bilingual: bilingual ?? this.bilingual,
    audioSource: audioSource ?? this.audioSource,
    uiLanguage: uiLanguage ?? this.uiLanguage,
    themeMode: themeMode ?? this.themeMode,
    firebaseApiKey: firebaseApiKey ?? this.firebaseApiKey,
    firebaseProjectId: firebaseProjectId ?? this.firebaseProjectId,
  );
}

/// Secrets live in the OS keychain/keystore; everything else in shared preferences.
class SettingsStore {
  SettingsStore(this._prefs, [this._library = AppDatabase.originalName]);
  final SharedPreferences _prefs;
  final String _library;

  SettingsStore forLibrary(String name) => SettingsStore(_prefs, name);

  String _key(String field) => _library == AppDatabase.originalName ? field : '${_library}_$field';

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
      systemTranscription: _prefs.getBool(_key('system_transcription')) ?? false,
      systemTranslation: _prefs.getBool(_key('system_translation')) ?? false,
      autoRefine: _prefs.getBool(_key('auto_refine')) ?? true,
      audioPolicy: parsePolicy(_prefs.getString(_key('audio_policy'))),
      languageCodes: s('language_codes', ''),
      translateTo: s('translate_to', 'en|English'),
      liveTranslate: _prefs.getBool(_key('live_translate')) ?? false,
      bilingual: _prefs.getBool(_key('bilingual')) ?? true,
      audioSource: SystemAudio.supported
          ? AudioSource.values.asNameMap()[_prefs.getString(_key('audio_source'))] ?? AudioSource.mic
          : AudioSource.mic,
      uiLanguage: _prefs.getString('ui_language') ?? '',
      themeMode: ThemeMode.values.firstWhere(
        (m) => m.name == _prefs.getString('theme_mode'),
        orElse: () => ThemeMode.system,
      ),
      firebaseApiKey: firebaseApiKey,
      firebaseProjectId: firebaseProjectId,
    );
  }

  Future<void> save(AppSettings a) async {
    await secure.write(key: _key('gemini_key'), value: a.geminiKey.trim());
    await _prefs.setString(_key('live_model'), a.liveModel);
    await _prefs.setString(_key('refine_model'), a.refineModel);
    await _prefs.setString(_key('translate_model'), a.translateModel);
    await _prefs.setString(_key('summary_model'), a.summaryModel);
    await _prefs.setBool(_key('system_transcription'), a.systemTranscription);
    await _prefs.setBool(_key('system_translation'), a.systemTranslation);
    await _prefs.setBool(_key('auto_refine'), a.autoRefine);
    await _prefs.setString(_key('audio_policy'), a.audioPolicy.name);
    await _prefs.setString(_key('language_codes'), a.languageCodes);
    await _prefs.setString(_key('translate_to'), a.translateTo);
    await _prefs.setBool(_key('live_translate'), a.liveTranslate);
    await _prefs.setBool(_key('bilingual'), a.bilingual);
    await _prefs.setString(_key('audio_source'), a.audioSource.name);
    await _prefs.setString('ui_language', a.uiLanguage);
    await _prefs.setString('theme_mode', a.themeMode.name);
    await _prefs.setString('firebase_api_key', a.firebaseApiKey.trim());
    await _prefs.setString('firebase_project_id', a.firebaseProjectId.trim());
  }
}

final settingsStoreProvider = Provider<SettingsStore>((ref) => throw UnimplementedError());
final initialSettingsProvider = Provider<AppSettings>((ref) => throw UnimplementedError());

class SettingsNotifier extends Notifier<AppSettings> {
  @override
  AppSettings build() => ref.read(initialSettingsProvider);

  Future<void> update(AppSettings Function(AppSettings) f) async {
    state = f(state);
    await ref.read(settingsStoreProvider).save(state);
  }
}

final settingsProvider = NotifierProvider<SettingsNotifier, AppSettings>(SettingsNotifier.new);

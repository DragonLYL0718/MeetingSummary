import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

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

const audioPolicyLabels = {
  AudioPolicy.keep: '保留在录音的设备上',
  AudioPolicy.afterRefine: '精修完成后删除',
  AudioPolicy.none: '不保存（只留文字）',
};

@immutable
class AppSettings {
  const AppSettings({
    this.geminiKey = '',
    this.liveModel = Models.live,
    this.refineModel = Models.refine,
    this.translateModel = Models.translate,
    this.summaryModel = Models.summary,
    this.autoRefine = true,
    this.audioPolicy = AudioPolicy.keep,
    this.languageCodes = '',
    this.translateTo = 'en',
    this.liveTranslate = false,
    this.themeMode = ThemeMode.system,
    this.firebaseApiKey = '',
    this.firebaseProjectId = '',
  });

  final String geminiKey;
  final String liveModel;
  final String refineModel;
  final String translateModel;
  final String summaryModel;
  final bool autoRefine;
  final AudioPolicy audioPolicy;
  final String languageCodes; // comma separated BCP-47; empty = auto
  final String translateTo; // BCP-47 target for live translation
  final bool liveTranslate;
  final ThemeMode themeMode;
  final String firebaseApiKey;
  final String firebaseProjectId;

  bool get hasGemini => geminiKey.trim().isNotEmpty;
  bool get hasFirebase => firebaseApiKey.trim().isNotEmpty && firebaseProjectId.trim().isNotEmpty;

  List<String> get languageList =>
      languageCodes.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();

  AppSettings copyWith({
    String? geminiKey,
    String? liveModel,
    String? refineModel,
    String? translateModel,
    String? summaryModel,
    bool? autoRefine,
    AudioPolicy? audioPolicy,
    String? languageCodes,
    String? translateTo,
    bool? liveTranslate,
    ThemeMode? themeMode,
    String? firebaseApiKey,
    String? firebaseProjectId,
  }) => AppSettings(
    geminiKey: geminiKey ?? this.geminiKey,
    liveModel: liveModel ?? this.liveModel,
    refineModel: refineModel ?? this.refineModel,
    translateModel: translateModel ?? this.translateModel,
    summaryModel: summaryModel ?? this.summaryModel,
    autoRefine: autoRefine ?? this.autoRefine,
    audioPolicy: audioPolicy ?? this.audioPolicy,
    languageCodes: languageCodes ?? this.languageCodes,
    translateTo: translateTo ?? this.translateTo,
    liveTranslate: liveTranslate ?? this.liveTranslate,
    themeMode: themeMode ?? this.themeMode,
    firebaseApiKey: firebaseApiKey ?? this.firebaseApiKey,
    firebaseProjectId: firebaseProjectId ?? this.firebaseProjectId,
  );
}

/// Secrets live in the OS keychain/keystore; everything else in shared preferences.
class SettingsStore {
  SettingsStore(this._prefs);
  final SharedPreferences _prefs;

  static const secure = FlutterSecureStorage(
    // The legacy macOS keychain needs no Keychain Sharing entitlement or signing team.
    mOptions: MacOsOptions(usesDataProtectionKeychain: false),
  );

  static Future<SettingsStore> open() async => SettingsStore(await SharedPreferences.getInstance());

  Future<AppSettings> load() async {
    String s(String k, String d) => _prefs.getString(k) ?? d;
    String key = '';
    try {
      key = await secure.read(key: 'gemini_key') ?? '';
    } catch (_) {}
    return AppSettings(
      geminiKey: key,
      liveModel: s('live_model', Models.live),
      refineModel: s('refine_model', Models.refine),
      translateModel: s('translate_model', Models.translate),
      summaryModel: s('summary_model', Models.summary),
      autoRefine: _prefs.getBool('auto_refine') ?? true,
      audioPolicy: parsePolicy(_prefs.getString('audio_policy')),
      languageCodes: s('language_codes', ''),
      translateTo: s('translate_to', 'en'),
      liveTranslate: _prefs.getBool('live_translate') ?? false,
      themeMode: ThemeMode.values.firstWhere(
        (m) => m.name == _prefs.getString('theme_mode'),
        orElse: () => ThemeMode.system,
      ),
      firebaseApiKey: s('firebase_api_key', ''),
      firebaseProjectId: s('firebase_project_id', ''),
    );
  }

  Future<void> save(AppSettings a) async {
    await secure.write(key: 'gemini_key', value: a.geminiKey.trim());
    await _prefs.setString('live_model', a.liveModel);
    await _prefs.setString('refine_model', a.refineModel);
    await _prefs.setString('translate_model', a.translateModel);
    await _prefs.setString('summary_model', a.summaryModel);
    await _prefs.setBool('auto_refine', a.autoRefine);
    await _prefs.setString('audio_policy', a.audioPolicy.name);
    await _prefs.setString('language_codes', a.languageCodes);
    await _prefs.setString('translate_to', a.translateTo);
    await _prefs.setBool('live_translate', a.liveTranslate);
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

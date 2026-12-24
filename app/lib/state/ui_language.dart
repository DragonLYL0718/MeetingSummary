import 'dart:async';
import 'dart:convert';
import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../ai/languages.dart';
import '../core/lang.dart';
import '../l10n/l10n.dart';
import '../l10n/zh.dart';
import '../settings/settings.dart';
import 'services.dart';

const uiChinese = Lang('zh-Hans', '简体中文');
const uiEnglish = Lang('en', 'English');

/// The language the UI shows when the user has not picked one: Chinese for a Chinese system, else English.
Lang systemLang() => PlatformDispatcher.instance.locale.languageCode == 'zh' ? uiChinese : uiEnglish;

Lang? builtInUiLanguage(Lang lang) {
  if (lang.code == 'zh' || lang.code == 'zh-Hans' || lang.code == 'zh-CN') return uiChinese;
  if (lang.code.split('-').first == 'en') return uiEnglish;
  return null;
}

String _cacheKey(Lang l) => 'ui_strings_${l.code}';

/// Applies [lang] from the built-in tables or the local cache. Returns how many strings still need translating.
int applyLang(SettingsStore store, Lang lang) {
  final builtIn = builtInUiLanguage(lang);
  if (builtIn != null) {
    L10n.use(lang.code, lang.name, builtIn == uiChinese ? zh : const {});
    return 0;
  }
  final cached = _readCache(store, lang);
  L10n.use(lang.code, lang.name, cached);
  return L10n.sources.where((s) => !cached.containsKey(s)).length;
}

Map<String, String> _readCache(SettingsStore store, Lang lang) {
  final raw = store.prefs.getString(_cacheKey(lang));
  if (raw == null) return {};
  return (jsonDecode(raw) as Map).cast<String, String>()..removeWhere(_blank);
}

bool _blank(String key, String value) => value.trim().isEmpty;

class UiLangState {
  const UiLangState({required this.lang, this.total = 0, this.done = 0, this.busy = false, this.error});
  final Lang lang;
  final int total;
  final int done;
  final bool busy;
  final String? error;
}

class UiLangNotifier extends Notifier<UiLangState> {
  int _generation = 0;

  @override
  UiLangState build() {
    ref.listen(settingsProvider.select((s) => s.geminiKey), (_, _) {
      // A replacement key can start a fresh translation as soon as it is verified.
      _generation++;
      if (state.busy) state = UiLangState(lang: state.lang);
    });
    // Apply both local selections and downloads without echoing a remote edit.
    ref.listen(settingsProvider.select((s) => s.uiLanguage), (_, encoded) {
      _generation++;
      final target = Lang.decode(encoded) ?? systemLang();
      final missing = applyLang(ref.read(settingsStoreProvider), target);
      state = UiLangState(lang: target);
      if (missing > 0) unawaited(translateMissing());
    });
    return UiLangState(lang: Lang(L10n.code, L10n.name));
  }

  /// Switches the UI language; null follows the system. Other languages are translated with the user's key.
  Future<void> select(Lang? lang) =>
      ref.read(settingsProvider.notifier).update((a) => a.copyWith(uiLanguage: lang?.encode() ?? ''));

  /// Fills in strings missing from the cache for the current language, e.g. after an app update.
  Future<void> translateMissing() async {
    final lang = state.lang;
    if (builtInUiLanguage(lang) != null || state.busy) return;
    final generation = _generation;
    bool current() => ref.mounted && generation == _generation;
    final store = ref.read(settingsStoreProvider);
    final client = ref.read(geminiProvider);
    final cached = _readCache(store, lang);
    final todo = L10n.sources.where((s) => !cached.containsKey(s)).toList();
    if (todo.isEmpty) return;
    if (client == null) {
      state = UiLangState(lang: lang, error: tr('Add a Gemini API key to translate the interface'));
      return;
    }
    state = UiLangState(lang: lang, total: todo.length, busy: true);
    try {
      final settings = ref.read(settingsProvider);
      final got = await translateStrings(client, todo,
          model: settings.translateModel,
          fallbackModel: settings.translateFallbackModel,
          target: lang,
          isCurrent: current,
          onProgress: (n) {
            if (current()) state = UiLangState(lang: lang, total: todo.length, done: n, busy: true);
          });
      if (!current()) return;
      got.removeWhere(_blank);
      cached.addAll(got);
      await store.prefs.setString(_cacheKey(lang), jsonEncode(cached));
      if (!current()) return;
      L10n.use(lang.code, lang.name, cached);
      state = UiLangState(lang: lang, error: got.length < todo.length ? tr('Some translations are missing. Try again.') : null);
    } catch (e) {
      if (current()) state = UiLangState(lang: lang, error: tr('Translation failed: {0}', [e]));
    }
  }
}

final uiLangProvider = NotifierProvider<UiLangNotifier, UiLangState>(UiLangNotifier.new);

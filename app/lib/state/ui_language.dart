import 'dart:convert';
import 'dart:ui';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../ai/languages.dart';
import '../core/lang.dart';
import '../l10n/l10n.dart';
import '../l10n/zh.dart';
import '../settings/settings.dart';
import 'services.dart';

const _zh = Lang('zh-Hans', '简体中文');
const _en = Lang('en', 'English');

/// The language the UI shows when the user has not picked one: Chinese for a Chinese system, else English.
Lang systemLang() => PlatformDispatcher.instance.locale.languageCode == 'zh' ? _zh : _en;

bool _isZh(Lang l) => l.code == 'zh' || l.code == 'zh-Hans' || l.code == 'zh-CN';
bool _isEn(Lang l) => l.code.split('-').first == 'en';

String _cacheKey(Lang l) => 'ui_strings_${l.code}';

/// Applies [lang] from the built-in tables or the local cache. Returns how many strings still need translating.
int applyLang(SettingsStore store, Lang lang) {
  if (_isZh(lang)) {
    L10n.use(lang.code, lang.name, zh);
    return 0;
  }
  if (_isEn(lang)) {
    L10n.use(lang.code, lang.name, const {});
    return 0;
  }
  final cached = _readCache(store, lang);
  L10n.use(lang.code, lang.name, cached);
  return L10n.sources.where((s) => !cached.containsKey(s)).length;
}

Map<String, String> _readCache(SettingsStore store, Lang lang) {
  final raw = store.prefs.getString(_cacheKey(lang));
  return raw == null ? {} : (jsonDecode(raw) as Map).cast<String, String>();
}

class UiLangState {
  const UiLangState({required this.lang, this.total = 0, this.done = 0, this.busy = false, this.error});
  final Lang lang;
  final int total;
  final int done;
  final bool busy;
  final String? error;
}

class UiLangNotifier extends Notifier<UiLangState> {
  @override
  UiLangState build() => UiLangState(lang: Lang(L10n.code, L10n.name));

  /// Switches the UI language; null follows the system. Other languages are translated with the user's key.
  Future<void> select(Lang? lang) async {
    final store = ref.read(settingsStoreProvider);
    await ref.read(settingsProvider.notifier).update((a) => a.copyWith(uiLanguage: lang?.encode() ?? ''));
    final target = lang ?? systemLang();
    final missing = applyLang(store, target);
    state = UiLangState(lang: target);
    if (missing > 0) await translateMissing();
  }

  /// Fills in strings missing from the cache for the current language, e.g. after an app update.
  Future<void> translateMissing() async {
    final lang = state.lang;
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
      final got = await translateStrings(client, todo,
          model: ref.read(settingsProvider).translateModel,
          target: lang,
          onProgress: (n) => state = UiLangState(lang: lang, total: todo.length, done: n, busy: true));
      cached.addAll(got);
      await store.prefs.setString(_cacheKey(lang), jsonEncode(cached));
      if (state.lang == lang) L10n.use(lang.code, lang.name, cached);
      state = UiLangState(lang: lang);
    } catch (e) {
      state = UiLangState(lang: lang, error: tr('Translation failed: {0}', [e]));
    }
  }
}

final uiLangProvider = NotifierProvider<UiLangNotifier, UiLangState>(UiLangNotifier.new);

import 'zh.dart';

/// UI strings are written in English in the code; [tr] looks them up in the active table.
class L10n {
  L10n._();

  static Map<String, String> _table = const {};

  /// BCP-47 code of the active UI language.
  static String code = 'en';

  /// Display name of the active UI language, e.g. "简体中文".
  static String name = 'English';

  static void use(String code, String name, Map<String, String> table) {
    L10n.code = code;
    L10n.name = name;
    _table = table;
  }

  /// Every UI string in English: the source for machine translation.
  static Iterable<String> get sources => zh.keys;

  static bool hasTranslation(String en) => _table[en]?.trim().isNotEmpty ?? false;
}

/// Translates [en] and fills `{0}`, `{1}`… with [args]. A local [table] overrides
/// the active UI language for this string only.
String tr(String en, [List<Object?> args = const [], Map<String, String>? table]) {
  var s = (table ?? L10n._table)[en] ?? en;
  for (var i = 0; i < args.length; i++) {
    s = s.replaceAll('{$i}', '${args[i]}');
  }
  return s;
}

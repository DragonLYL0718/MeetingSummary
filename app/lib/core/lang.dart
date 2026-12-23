import '../l10n/l10n.dart';

/// A language the user picked: BCP-47 code plus its own name, e.g. `ja` / `日本語`.
class Lang {
  const Lang(this.code, this.name);

  final String code;
  final String name;

  String encode() => '$code|$name';

  /// Accepts `code|name` or a bare code from older settings.
  static Lang? decode(String? s) {
    if (s == null || s.trim().isEmpty) return null;
    final i = s.indexOf('|');
    if (i > 0) return Lang(s.substring(0, i), s.substring(i + 1));
    final code = s.trim();
    return commonLangs.where((l) => l.code == code || l.code.split('-').first == code).firstOrNull ?? Lang(code, code);
  }

  @override
  bool operator ==(Object other) => other is Lang && other.code == code;
  @override
  int get hashCode => code.hashCode;
}

const commonLangs = [
  Lang('zh-Hans', '简体中文'),
  Lang('zh-Hant', '繁體中文'),
  Lang('en', 'English'),
  Lang('ja', '日本語'),
  Lang('ko', '한국어'),
  Lang('fr', 'Français'),
  Lang('de', 'Deutsch'),
  Lang('es', 'Español'),
  Lang('pt', 'Português'),
  Lang('ru', 'Русский'),
  Lang('ar', 'العربية'),
];

/// Display label for speech language codes such as `cmn-Hans-CN` or `en-US`.
String speechLangLabel(String code) {
  final c = code.toLowerCase();
  if (c.startsWith('cmn') || c.startsWith('zh')) return tr('Chinese');
  if (c.startsWith('yue')) return '粵語';
  final base = c.split('-').first;
  return commonLangs.where((l) => l.code.split('-').first == base).firstOrNull?.name ?? code;
}

/// Comma-separated encoded languages, e.g. `cmn-Hans-CN|中文,en-US|English`.
List<Lang> decodeLangs(String s) => s.split(',').map(Lang.decode).whereType<Lang>().toList();

String encodeLangs(List<Lang> langs) => langs.map((l) => l.encode()).join(',');

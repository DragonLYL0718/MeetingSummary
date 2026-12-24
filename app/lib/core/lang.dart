import '../l10n/l10n.dart';
import 'models.dart';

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

final _speechBase = RegExp(r'^([a-z]{2,3})(?:[-_]|$)');

/// Region and script variants count towards the same spoken language.
String speechLanguage(String code) {
  final base = _speechBase.firstMatch(code.trim().toLowerCase())?.group(1);
  if (base == null || const {'und', 'mul', 'zxx'}.contains(base)) return '';
  if (base == 'cmn') return 'zh';
  return base;
}

/// Display label for speech language codes such as `cmn-Hans-CN` or `en-US`.
String speechLangLabel(String code) {
  final base = speechLanguage(code);
  if (base == 'zh') return tr('Chinese');
  const names = {
    'yue': '粵語', 'it': 'Italiano', 'so': 'Soomaali', 'th': 'ไทย',
    'hy': 'Հայերեն', 'km': 'ខ្មែរ', 'ms': 'Bahasa Melayu', 'lo': 'ລາວ',
  };
  return names[base] ?? commonLangs.where((l) => l.code == base).firstOrNull?.name ?? base;
}

/// Rank actual speech, excluding silences and occasional stray detections.
/// Untimed transcripts use text length when there is no duration evidence.
List<String> meetingLanguages(Iterable<Segment> segments) {
  final durations = <String, int>{};
  final lengths = <String, int>{};
  for (final segment in segments) {
    final code = speechLanguage(segment.lang);
    final text = segment.text.trim();
    if (code.isEmpty || text.isEmpty) continue;
    final ms = segment.endMs - segment.startMs;
    if (ms > 0) durations[code] = (durations[code] ?? 0) + ms;
    lengths[code] = (lengths[code] ?? 0) + text.length;
  }
  final weights = durations.isEmpty ? lengths : durations;
  if (weights.isEmpty) return const [];
  final total = weights.values.reduce((a, b) => a + b);
  final ranked = weights.keys.toList()..sort((a, b) => weights[b]!.compareTo(weights[a]!));
  // Keep the primary language and other languages with at least 15% of speech.
  return ranked.where((code) => code == ranked.first || weights[code]! >= total * 0.15).take(3).toList();
}

/// Comma-separated encoded languages, e.g. `cmn-Hans-CN|中文,en-US|English`.
List<Lang> decodeLangs(String s) => s.split(',').map(Lang.decode).whereType<Lang>().toList();

String encodeLangs(List<Lang> langs) => langs.map((l) => l.encode()).join(',');

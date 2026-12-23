import 'lang.dart';

/// Headings travel with a summary so the same language can be displayed,
/// copied or shared on a device using another interface language.
const summaryHeadings = {
  'tldr': 'In one sentence',
  'points': 'Key points',
  'decisions': 'Decisions',
  'actions': 'To-dos',
  'openQuestions': 'Open questions',
  'link': 'Link',
  'password': 'Password',
  'expires': 'Expires',
  'never': 'Never',
};

const _simplified = {
  'tldr': '一句话结论',
  'points': '讨论要点',
  'decisions': '决定',
  'actions': '待办',
  'openQuestions': '还没定的问题',
  'link': '链接',
  'password': '密码',
  'expires': '有效期',
  'never': '永久有效',
};

const _traditional = {
  'tldr': '一句話結論',
  'points': '討論要點',
  'decisions': '決定',
  'actions': '待辦',
  'openQuestions': '待確認的問題',
  'link': '連結',
  'password': '密碼',
  'expires': '有效期限',
  'never': '永久有效',
};

Map<String, String> summaryLabels(Lang? lang, [Object? labels]) {
  final code = lang?.code ?? '';
  if (code == 'zh-Hant') return _traditional;
  if (code == 'zh-Hans' || code == 'zh') return _simplified;
  if (code == 'en' || labels is! Map) return summaryHeadings;
  // Invitation labels share a line with the link, password or expiry date.
  String? label(Object? value) {
    if (value is! String || value.length > 100 || value.trim().isEmpty || value.contains(RegExp(r'[\r\n]'))) return null;
    return value.trim();
  }
  return {
    for (final e in summaryHeadings.entries) e.key: label(labels[e.key]) ?? e.value,
  };
}

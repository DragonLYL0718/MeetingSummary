const _weekdays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
const _weekdaysEn = ['MON', 'TUE', 'WED', 'THU', 'FRI', 'SAT', 'SUN'];
const _monthsEn = ['JAN', 'FEB', 'MAR', 'APR', 'MAY', 'JUN', 'JUL', 'AUG', 'SEP', 'OCT', 'NOV', 'DEC'];

String two(int n) => n.toString().padLeft(2, '0');

DateTime fromMs(int ms) => DateTime.fromMillisecondsSinceEpoch(ms);

/// 12 月 11 日 周五
String cnDate(DateTime d) => '${d.month} 月 ${d.day} 日 ${_weekdays[d.weekday - 1]}';

/// 14:05
String hm(DateTime d) => '${two(d.hour)}:${two(d.minute)}';

/// FRI · 11 DEC 2026
String kickerDate(DateTime d) =>
    '${_weekdaysEn[d.weekday - 1]} · ${d.day} ${_monthsEn[d.month - 1]} ${d.year}';

/// SEP 2025
String kickerMonth(DateTime d) => '${_monthsEn[d.month - 1]} ${d.year}';

/// 00:23:41 or 23:41
String clock(int ms, {bool forceHours = false}) {
  final s = ms ~/ 1000;
  final h = s ~/ 3600, m = (s % 3600) ~/ 60, sec = s % 60;
  return (h > 0 || forceHours) ? '${two(h)}:${two(m)}:${two(sec)}' : '${two(m)}:${two(sec)}';
}

/// 32 分钟 / 1 小时 5 分钟 / 40 秒
String duration(int ms) {
  final s = ms ~/ 1000;
  if (s < 60) return '$s 秒';
  final m = s ~/ 60;
  if (m < 60) return '$m 分钟';
  final h = m ~/ 60, rem = m % 60;
  return rem == 0 ? '$h 小时' : '$h 小时 $rem 分钟';
}

/// 今天 / 昨天 / 12 月 9 日
String relativeDay(DateTime d) {
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  final day = DateTime(d.year, d.month, d.day);
  final diff = today.difference(day).inDays;
  if (diff == 0) return '今天 ${hm(d)}';
  if (diff == 1) return '昨天';
  return '${d.month} 月 ${d.day} 日';
}

String ago(int ms) {
  final diff = DateTime.now().difference(fromMs(ms));
  if (diff.inMinutes < 1) return '刚刚';
  if (diff.inHours < 1) return '${diff.inMinutes} 分钟前';
  if (diff.inDays < 1) return '${diff.inHours} 小时前';
  return '${diff.inDays} 天前';
}

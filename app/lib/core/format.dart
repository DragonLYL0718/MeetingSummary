import 'package:intl/intl.dart';

import '../l10n/l10n.dart';

const _weekdaysEn = ['MON', 'TUE', 'WED', 'THU', 'FRI', 'SAT', 'SUN'];
const _monthsEn = ['JAN', 'FEB', 'MAR', 'APR', 'MAY', 'JUN', 'JUL', 'AUG', 'SEP', 'OCT', 'NOV', 'DEC'];

String two(int n) => n.toString().padLeft(2, '0');

String storageSize(int bytes) {
  const units = ['B', 'KiB', 'MiB', 'GiB', 'TiB'];
  var amount = bytes.toDouble();
  var unit = 0;
  while (amount >= 1024 && unit < units.length - 1) {
    amount /= 1024;
    unit++;
  }
  final locale = Intl.verifiedLocale(L10n.code.replaceAll('-', '_'), NumberFormat.localeExists, onFailure: (_) => 'en');
  return '${NumberFormat('#,##0.##', locale).format(amount)} ${units[unit]}';
}

DateTime fromMs(int ms) => DateTime.fromMillisecondsSinceEpoch(ms);

String get _locale => Intl.verifiedLocale(L10n.code.replaceAll('-', '_'), DateFormat.localeExists, onFailure: (_) => 'en')!;

/// "Fri, Dec 11" / "12月11日周五", in the UI language.
String dayDate(DateTime d) => DateFormat.MMMEd(_locale).format(d);

/// "Dec 9" / "12月9日"
String shortDate(DateTime d) => DateFormat.MMMd(_locale).format(d);

/// 14:05
String hm(DateTime d) => '${two(d.hour)}:${two(d.minute)}';

String dateAndTime(DateTime d) => '${DateFormat.yMMMd(_locale).format(d)} ${hm(d)}';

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

/// 32 min / 1 h 5 min / 40 s
String duration(int ms) {
  final s = ms ~/ 1000;
  if (s < 60) return tr('{0} s', [s]);
  final m = s ~/ 60;
  if (m < 60) return tr('{0} min', [m]);
  final h = m ~/ 60, rem = m % 60;
  return rem == 0 ? tr('{0} h', [h]) : tr('{0} h {1} min', [h, rem]);
}

/// Today 14:05 / Yesterday / Dec 9
String relativeDay(DateTime d) {
  final now = DateTime.now();
  final diff = DateTime(now.year, now.month, now.day).difference(DateTime(d.year, d.month, d.day)).inDays;
  if (diff == 0) return tr('Today {0}', [hm(d)]);
  if (diff == 1) return tr('Yesterday');
  return shortDate(d);
}

String ago(int ms) {
  final diff = DateTime.now().difference(fromMs(ms));
  if (diff.inMinutes < 1) return tr('Just now');
  if (diff.inHours < 1) return tr('{0} min ago', [diff.inMinutes]);
  if (diff.inDays < 1) return tr('{0} h ago', [diff.inHours]);
  return tr('{0} days ago', [diff.inDays]);
}

/// Only unquoted list items outside fenced and indented code become tasks.
/// Keep the source line so toggling an item need not reformat its neighbours.
class MarkdownTask {
  const MarkdownTask(this.line, this.raw, this.body, this.owner, this.due, this.done);

  final int line;
  final String raw, body, owner, due;
  final bool done;

  static final _pattern = RegExp(r'^ {0,3}[-+*][ \t]+\[([ xX])\][ \t]+(.+)$');

  static MarkdownTask? parse(int line, String raw) {
    final match = _pattern.firstMatch(raw);
    if (match == null) return null;
    var body = match[2]!.trim();
    if (body.isEmpty) return null;
    String cut(String marker) {
      final index = body.lastIndexOf(marker);
      if (index <= 0) return '';
      final value = body.substring(index + marker.length).trim();
      if (value.isNotEmpty) body = body.substring(0, index).trimRight();
      return value;
    }
    final due = cut(' 📅 ');
    final owner = cut(' @');
    return MarkdownTask(line, raw, _unescape(body), _unescape(owner), _unescape(due), match[1] != ' ');
  }

  static String _escape(String value) => value.trim().replaceAll(RegExp(r'[\r\n]+'), ' ')
      .replaceAll(r'\', r'\\').replaceAll(' @', r' \@').replaceAll(' 📅', r' \📅');
  static String _unescape(String value) => value.replaceAllMapped(RegExp(r'\\(\\|@|📅)'), (m) => m[1]!);

  static String format(String body, String owner, String due, bool done) => [
    '- [${done ? 'x' : ' '}]',
    _escape(body),
    if (owner.isNotEmpty) '@${_escape(owner)}',
    if (due.isNotEmpty) '📅 ${_escape(due)}',
  ].join(' ');

  String update(String text, String who, String when, bool checked) {
    final index = raw.indexOf('[') + 1;
    if (body == text && owner == who && due == when) {
      return checked == done ? raw : raw.replaceRange(index, index + 1, checked ? 'x' : ' ');
    }
    return raw.substring(0, index) + format(text, who, when, checked).substring(3);
  }
}

enum MarkdownKind { text, heading, list, quote, code, fence, task, rule }

class MarkdownLine {
  const MarkdownLine(this.kind, this.text, {this.level = 0, this.marker = '', this.task});
  final MarkdownKind kind;
  final String text, marker;
  final int level;
  final MarkdownTask? task;
}

final _fence = RegExp(r'^ {0,3}(`{3,}|~{3,})(.*)$');
final _heading = RegExp(r'^ {0,3}(#{1,6})\s+(.+)$');
final _list = RegExp(r'^ {0,3}([-+*]|\d+[.)])\s+(.+)$');
final _rule = RegExp(r'^ {0,3}(-{3,}|\*{3,}|_{3,})\s*$');

/// Shared by editing, previews, and task matching. No HTML or remote resources.
Iterable<MarkdownLine> markdownLines(String source) sync* {
  String? delimiter;
  for (final (i, raw) in source.split('\n').indexed) {
    final line = raw.endsWith('\r') ? raw.substring(0, raw.length - 1) : raw;
    final fence = _fence.firstMatch(line);
    if (delimiter != null) {
      if (fence != null && fence[1]!.startsWith(delimiter) && fence[2]!.trim().isEmpty) {
        delimiter = null;
        yield const MarkdownLine(MarkdownKind.fence, '');
      } else {
        yield MarkdownLine(MarkdownKind.code, line);
      }
    } else if (fence != null) {
      delimiter = fence[1]!;
      yield const MarkdownLine(MarkdownKind.fence, '');
    } else if (line.startsWith('    ') || line.startsWith('\t')) {
      yield MarkdownLine(MarkdownKind.code, line);
    } else if (line.trimLeft().startsWith('>')) {
      yield MarkdownLine(MarkdownKind.quote, line.trimLeft().substring(1).trimLeft());
    } else if (_rule.hasMatch(line)) {
      yield const MarkdownLine(MarkdownKind.rule, '');
    } else if (_heading.firstMatch(line) case final match?) {
      yield MarkdownLine(MarkdownKind.heading, match[2]!, level: match[1]!.length);
    } else if (MarkdownTask.parse(i, line) case final task?) {
      yield MarkdownLine(MarkdownKind.task, task.body, task: task);
    } else if (_list.firstMatch(line) case final match?) {
      final marker = match[1]!;
      yield MarkdownLine(MarkdownKind.list, match[2]!, marker: marker.length == 1 ? '•' : marker);
    } else {
      yield MarkdownLine(MarkdownKind.text, line);
    }
  }
}

List<MarkdownTask> markdownTasks(String markdown) =>
    markdownLines(markdown).map((line) => line.task).whereType<MarkdownTask>().toList();

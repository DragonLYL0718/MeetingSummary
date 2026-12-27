import 'dart:convert';
import 'dart:math' show max;

import 'package:cryptography/dart.dart';
import 'package:drift/drift.dart';

import '../core/lang.dart';
import '../core/models.dart';
import '../core/summary_labels.dart';
import '../core/summary_markdown.dart';
import '../l10n/l10n.dart';
import 'database.dart';
import 'repo.dart';

String _fingerprint(Object value) =>
    base64UrlEncode(const DartSha256().hashSync(utf8.encode(jsonEncode(value))).bytes);

/// Current translations use live task state. An outdated translation is a
/// read-only snapshot and must never be used to update a shared link.
class SummaryVersion {
  SummaryVersion._(this.summary, this.language, this.content, this.todos, this.labels,
      this.taskIds, {this.isSnapshot = false});

  final Summary summary;
  final Lang? language;
  final SummaryContent content;
  final List<ActionItem> todos;
  final Map<String, String> labels;
  final List<String> taskIds;
  final bool isSnapshot;

  String toMarkdown() => content.toMarkdown(labels: labels);

  static List<String> _ids(Map<String, dynamic> data) =>
      (data['taskIds'] as List?)?.whereType<String>().toList() ?? const [];

  static String sourceHash(Summary s) {
    final data = jsonDecode(s.content.isEmpty ? '{}' : s.content) as Map<String, dynamic>;
    final markdown = data['markdown'] as String?;
    // Keep existing language rows valid for unedited structured summaries.
    if (markdown == null || markdown.isEmpty) {
      final hasMetadata = data.containsKey('editId') || data.containsKey('noteVersions');
      final body = hasMetadata ? jsonEncode(data..remove('editId')..remove('noteVersions')) : s.content;
      return _fingerprint([s.title, body, s.language]);
    }
    final lines = markdown.split('\n');
    for (final task in markdownTasks(markdown)) {
      lines[task.line] = task.update(task.body, task.owner, task.due, false);
    }
    return _fingerprint([s.title, lines, _ids(data), s.language]);
  }

  /// A device may receive a summary and its tasks in separate sync batches.
  bool get complete {
    if (content.markdown.isEmpty) return true;
    final tasks = markdownTasks(content.markdown);
    if (tasks.length != taskIds.length || taskIds.length != todos.length || taskIds.toSet().length != todos.length) {
      return false;
    }
    final byId = {for (final t in todos) t.id: t};
    for (final (i, task) in tasks.indexed) {
      final item = byId[taskIds[i]];
      if (item == null || task.body != item.body || task.owner != item.owner ||
          task.due != item.due || task.done != item.done) {
        return false;
      }
    }
    return true;
  }

  static SummaryVersion original(Summary s, List<ActionItem> todos) {
    final data = jsonDecode(s.content.isEmpty ? '{}' : s.content) as Map<String, dynamic>;
    final lang = Lang.decode(s.language);
    final labels = lang == null
        ? {for (final e in summaryHeadings.entries) e.key: tr(e.value)}
        : summaryLabels(lang, data['labels']);
    return SummaryVersion._(s, lang, _withTasks(data, todos, s.title), todos, labels, _ids(data));
  }

  static SummaryContent _withTasks(Map<String, dynamic> data, List<ActionItem> todos, String title) =>
      SummaryContent.fromJson({
        ...data,
        'title': title,
        'actions': [for (final a in todos) SummaryAction(a.body, owner: a.owner, due: a.due).toJson()],
      });

  static SummaryVersion? saved(Summary s, List<ActionItem> todos, SummaryTranslation row) {
    if (row.deleted || row.summaryId != s.id || row.sourceHash != sourceHash(s)) return null;
    final lang = Lang.decode(row.language);
    if (lang == null) return null;
    // A partial row arriving from sync should never hide the original.
    try {
      final data = jsonDecode(row.content) as Map<String, dynamic>;
      final tasks = data['tasks'] as Map<String, dynamic>;
      final translated = <ActionItem>[];
      for (final a in todos) {
        final text = tasks[_fingerprint([a.id, a.body])];
        if (text is! String) return null;
        translated.add(a.copyWith(body: text));
      }
      final ids = _ids(data);
      final markdown = data['markdown'] as String? ?? '';
      if (markdown.isNotEmpty) {
        final lines = markdown.split('\n');
        final byId = {for (final t in translated) t.id: t};
        final tasks = markdownTasks(markdown);
        if (tasks.length != ids.length) return null;
        for (final (i, task) in tasks.indexed) {
          final item = byId[ids[i]];
          if (item == null) return null;
          final cr = lines[task.line].endsWith('\r') ? '\r' : '';
          lines[task.line] = task.update(item.body, item.owner, item.due, item.done) + cr;
        }
        data['markdown'] = lines.join('\n');
      }
      final version = SummaryVersion._(
        s, lang, _withTasks(data, translated, data['title'] as String), translated, summaryLabels(lang, data['labels']), ids,
      );
      return version.complete ? version : null;
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  /// Never mix the latest source tasks with the previous translation.
  static SummaryVersion? snapshot(Summary s, SummaryTranslation row) {
    final lang = Lang.decode(row.language);
    if (row.deleted || row.summaryId != s.id || lang == null) return null;
    try {
      final data = jsonDecode(row.content) as Map<String, dynamic>;
      final ids = _ids(data);
      final tasks = data['tasks'] as Map<String, dynamic>;
      final todos = <ActionItem>[];
      void add(String id, String body, String owner, String due, bool done) {
        todos.add(ActionItem(id: id, body: body, owner: owner, due: due, done: done,
            createdAt: row.createdAt, updatedAt: row.updatedAt, deleted: false, dirty: false));
      }
      final markdown = data['markdown'] as String? ?? '';
      if (markdown.isNotEmpty) {
        final items = markdownTasks(markdown);
        if (items.length != ids.length) return null;
        for (final (i, t) in items.indexed) {
          add(ids[i], t.body, t.owner, t.due, t.done);
        }
      } else {
        // Older rows have only translated text, without any stored task status.
        final details = data['taskSnapshot'] as Map? ?? const {};
        for (final e in tasks.entries) {
          final info = details[e.key] as Map? ?? const {};
          add(e.key, e.value as String, info['owner'] ?? '', info['due'] ?? '', info['done'] ?? false);
        }
      }
      return SummaryVersion._(s, lang, _withTasks(data, todos, data['title'] as String),
          todos, summaryLabels(lang, data['labels']), ids, isSnapshot: true);
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  String encodeTranslation(SummaryContent translated, Map<String, String> labels) => jsonEncode({
    ...(translated.toJson()..remove('actions')),
    'labels': labels,
    'tasks': {
      for (final (i, a) in todos.indexed) _fingerprint([a.id, a.body]): translated.actions[i].text,
    },
    if (translated.markdown.isNotEmpty) 'taskIds': taskIds
    else if (todos.isNotEmpty) 'taskSnapshot': {
      for (final a in todos) _fingerprint([a.id, a.body]): {'owner': a.owner, 'due': a.due, 'done': a.done},
    },
  });
}

extension SummaryTranslationsRepo on Repo {
  Future<List<SummaryTranslation>> savedTranslations(String id) =>
      (db.select(db.summaryTranslations)..where((r) => r.summaryId.equals(id) & r.deleted.equals(false))).get();

  Stream<List<SummaryTranslation>> watchSummaryTranslations(String id) =>
      (db.select(db.summaryTranslations)..where((r) => r.summaryId.equals(id) & r.deleted.equals(false))).watch();

  Future<SummaryVersion> originalSummary(String id) => db.transaction(() async {
    final s = await summary(id);
    if (s == null) throw StateError(tr('This summary is no longer available.'));
    final todos = await (db.select(db.actionItems)
          ..where((a) => a.summaryId.equals(id) & a.deleted.equals(false))
          ..orderBy([(a) => OrderingTerm.asc(a.done), (a) => OrderingTerm.asc(a.createdAt)]))
        .get();
    return SummaryVersion.original(s, todos);
  });

  Future<SummaryTranslation?> translation(String id, Lang target) =>
      (db.select(db.summaryTranslations)..where((r) => r.id.equals('$id:${target.code}'))).getSingleOrNull();

  /// Reject a stale response if a newer summary or new task arrived meanwhile.
  Future<SummaryVersion> saveTranslation(SummaryVersion source, Lang target, String payload) =>
      db.transaction(() async {
        final id = source.summary.id;
        final current = await originalSummary(id);
        final prior = await translation(id, target);
        final now = nowMs();
        final row = SummaryTranslation(
          id: '$id:${target.code}',
          summaryId: id,
          language: target.encode(),
          sourceHash: SummaryVersion.sourceHash(source.summary),
          content: payload,
          createdAt: prior?.createdAt ?? now,
          updatedAt: max(now, (prior?.updatedAt ?? 0) + 1),
          deleted: false,
          dirty: true,
        );
        final result = SummaryVersion.saved(current.summary, current.todos, row);
        if (result == null || !current.complete) {
          throw StateError(tr('The summary changed while translating. Please try again.'));
        }
        await db.into(db.summaryTranslations).insertOnConflictUpdate(row);
        return result;
      });
}

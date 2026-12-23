import 'dart:convert';
import 'dart:math' show max;

import 'package:cryptography/dart.dart';
import 'package:drift/drift.dart';

import '../core/lang.dart';
import '../core/models.dart';
import '../core/summary_labels.dart';
import '../l10n/l10n.dart';
import 'database.dart';
import 'repo.dart';

String _fingerprint(Object value) =>
    base64UrlEncode(const DartSha256().hashSync(utf8.encode(jsonEncode(value))).bytes);

/// Keep status, dates, owners and time codes authoritative in the source rows.
/// Deleting or checking a task never requires a round trip to a language model.
class SummaryVersion {
  SummaryVersion._(this.summary, this.language, this.content, this.todos, this.labels);

  final Summary summary;
  final Lang? language;
  final SummaryContent content;
  final List<ActionItem> todos;
  final Map<String, String> labels;

  String toMarkdown() => content.toMarkdown(labels: labels);

  static String sourceHash(Summary s) => _fingerprint([s.title, s.content, s.language]);

  static SummaryVersion original(Summary s, List<ActionItem> todos) {
    final data = jsonDecode(s.content.isEmpty ? '{}' : s.content) as Map<String, dynamic>;
    final lang = Lang.decode(s.language);
    final labels = lang == null
        ? {for (final e in summaryHeadings.entries) e.key: tr(e.value)}
        : summaryLabels(lang, data['labels']);
    return SummaryVersion._(s, lang, _withTasks(data, todos, s.title), todos, labels);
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
      return SummaryVersion._(
        s, lang, _withTasks(data, translated, data['title'] as String), translated, summaryLabels(lang, data['labels']),
      );
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }

  /// Do not persist task status or a second, independently mutable task list.
  String encodeTranslation(SummaryContent translated, Map<String, String> labels) => jsonEncode({
    ...(translated.toJson()..remove('actions')),
    'labels': labels,
    'tasks': {
      for (final (i, a) in todos.indexed) _fingerprint([a.id, a.body]): translated.actions[i].text,
    },
  });
}

extension SummaryTranslationsRepo on Repo {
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
        if (result == null) throw StateError(tr('The summary changed while translating. Please try again.'));
        await db.into(db.summaryTranslations).insertOnConflictUpdate(row);
        return result;
      });
}

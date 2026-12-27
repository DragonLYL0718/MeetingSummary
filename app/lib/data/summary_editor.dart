import 'dart:convert';
import 'dart:math' show max;

import 'package:drift/drift.dart';

import '../core/models.dart';
import '../core/summary_markdown.dart';
import '../l10n/l10n.dart';
import 'database.dart';
import 'repo.dart';
import 'summary_translations.dart';

String _taskText(ActionItem t) => MarkdownTask.format(t.body, t.owner, t.due, t.done);

/// Convert legacy structured output only when editing. Subsequent edits always
/// start with the saved source including custom sections and line endings.
String editableMarkdown(SummaryVersion version) {
  final c = version.content;
  if (c.markdown.isNotEmpty) return c.markdown;
  final sections = <String>['# ${c.title}'];
  if (c.tldr.isNotEmpty) sections.add(c.tldr.split('\n').map((line) => '> $line').join('\n'));
  String bullet(String text) {
    final escaped = text.replaceAll('\n', '\n  ').replaceFirstMapped(
      RegExp(r'^\[[ xX]\] '), (match) => '\\${match[0]}',
    );
    return '- $escaped';
  }
  String point(SummaryPoint p) => bullet(p.ref.isEmpty ? p.text : '${p.text} (${p.ref})');
  void section(String label, Iterable<String> items) {
    if (items.isNotEmpty) sections.add('## ${version.labels[label]}\n\n${items.join('\n')}');
  }
  section('points', c.points.map(point));
  section('decisions', c.decisions.map(point));
  section('actions', version.todos.map(_taskText));
  section('openQuestions', c.openQuestions.map(bullet));
  return sections.join('\n\n');
}

StateError _conflict() => StateError(tr('The summary or its to-dos changed. Reopen the editor to review the latest version.'));

List<String> _taskIds(SummaryVersion version) {
  if (version.content.markdown.isEmpty) return version.todos.map((t) => t.id).toList();
  return version.taskIds;
}

class TaskEdit {
  TaskEdit(this.task);
  final MarkdownTask task;
  ActionItem? previous;
  bool selectable = false;
  bool resolved = true;

  bool get changed {
    final old = previous;
    return old == null || task.done != old.done || task.body != old.body || task.owner != old.owner || task.due != old.due;
  }
}

/// Associate unchanged lines first, regardless of where they moved. New and
/// renamed lines can be explicitly matched to remaining rows before saving.
class MarkdownEdit {
  MarkdownEdit(this.original, this.markdown) {
    if (!original.complete) throw _conflict();
    final ids = _taskIds(original);
    final old = {for (final item in original.todos) item.id: item};
    if (markdownTasks(editableMarkdown(original)).length != ids.length) {
      throw _conflict();
    }
    final remaining = [for (final id in ids) old[id]!];
    void match(bool Function(MarkdownTask, ActionItem) same, {bool exact = false}) {
      for (final change in tasks.where((e) => e.previous == null)) {
        final matches = remaining.where((item) => same(change.task, item)).toList();
        if (matches.isEmpty || !exact && matches.length > 1) continue;
        final identical = tasks.where((t) => t.previous == null && same(t.task, matches.first));
        if (identical.length != matches.length) continue;
        change.previous = matches.first;
        remaining.remove(change.previous);
      }
    }
    bool fields(MarkdownTask a, ActionItem b) => a.body == b.body && a.owner == b.owner && a.due == b.due;
    match((a, b) => fields(a, b) && a.done == b.done, exact: true);
    match(fields);
    match((a, b) => a.body == b.body);
    candidates = remaining;
    final unmatched = tasks.where((t) => t.previous == null).toList();
    if (remaining.isNotEmpty) {
      for (final edit in unmatched) {
        edit.selectable = true;
        if (unmatched.length == 1 && remaining.length == 1) {
          edit.previous = remaining.single;
        } else {
          edit.resolved = false;
        }
      }
    }
  }

  final SummaryVersion original;
  final String markdown;
  late final tasks = markdownTasks(markdown).map(TaskEdit.new).toList();
  late final List<ActionItem> candidates;
  final deleteGlobally = <String>{};

  List<ActionItem> get removed {
    final retained = {for (final edit in tasks) edit.previous?.id};
    return original.todos.where((a) => !retained.contains(a.id)).toList();
  }

  bool get needsReview => tasks.any((e) => e.changed || e.selectable) || removed.isNotEmpty;
  bool get resolved => tasks.every((e) => e.resolved);
}

Map<String, dynamic> _document(SummaryVersion version, String markdown, List<String> ids) {
  final data = jsonDecode(version.summary.content) as Map<String, dynamic>;
  final lines = markdownLines(markdown).toList();
  final headings = lines.where((line) => line.kind == MarkdownKind.heading && line.text.trim().isNotEmpty);
  final heading = headings.where((line) => line.level == 1).firstOrNull ?? headings.firstOrNull;
  final description = lines.where((line) => line.text.trim().isNotEmpty && const {
    MarkdownKind.text, MarkdownKind.quote, MarkdownKind.list,
  }.contains(line.kind)).firstOrNull;
  return {
    ...data,
    ...SummaryContent(
      title: heading?.text.trim() ?? tr('Summary'),
      tldr: description?.text.trim() ?? '',
    ).toJson(),
    'markdown': markdown,
    'taskIds': ids,
  };
}

extension SummaryEditorRepo on Repo {
  /// The summary and action collections can have different winning writers.
  /// Wait for every referenced ID, including detached or deleted tasks.
  Future<void> reconcileSyncedTasks(Set<String> ids) async {
    for (final id in ids) {
      await db.transaction(() async {
        final s = await summary(id);
        if (s == null || !s.content.contains('"markdown"')) return;
        final version = await originalSummary(id);
        if (version.complete) return;
        final expected = version.taskIds.toSet();
        if (expected.length != version.taskIds.length ||
            expected.length != markdownTasks(version.content.markdown).length) {
          return;
        }
        if (expected.isNotEmpty) {
          final known = await (db.select(db.actionItems)..where((a) => a.id.isIn(expected))).get();
          if (known.length != expected.length) return;
        }
        await refreshTaskLines(id);
      });
    }
  }

  Future<void> saveSummaryEdit(
    MarkdownEdit edit, {
    Future<void> Function()? validate,
    Map<String, dynamic>? extra,
  }) => db.transaction(() async {
    if (!edit.resolved || edit.markdown.trim().isEmpty) throw _conflict();
    final before = edit.original;
    final source = before.summary;
    final current = await originalSummary(source.id);
    final rows = {for (final item in current.todos) item.id: item};
    if (current.summary != source.copyWith(dirty: current.summary.dirty) || rows.length != before.todos.length ||
        before.todos.any((old) => rows[old.id] != old.copyWith(dirty: rows[old.id]?.dirty))) {
      throw _conflict();
    }
    await validate?.call();
    if (!edit.needsReview && edit.markdown == editableMarkdown(before)) {
      // Acknowledging unchanged notes should not convert a legacy summary or
      // discard its structured sections just to advance the note baseline.
      if (extra != null && extra.isNotEmpty) {
        final data = jsonDecode(source.content) as Map<String, dynamic>;
        await updateSummary(source.id, SummariesCompanion(content: Value(jsonEncode({...data, ...extra}))));
      }
      return;
    }
    final stamp = rows.values.fold(max(source.updatedAt + 1, nowMs()), (time, row) => max(time, row.updatedAt + 1));
    final ids = <String>[];
    for (final change in edit.tasks) {
      final task = change.task;
      final old = change.previous;
      final id = old?.id ?? newId();
      if (ids.contains(id) || old != null && !rows.containsKey(id)) throw _conflict();
      ids.add(id);
      if (!change.changed) continue;
      await db.into(db.actionItems).insertOnConflictUpdate(ActionItem(
        id: id, summaryId: source.id, projectId: old == null ? source.projectId : old.projectId,
        createdAt: old?.createdAt ?? stamp, updatedAt: stamp, dirty: true, deleted: false,
        body: task.body, done: task.done, owner: task.owner, due: task.due,
      ));
    }
    for (final removed in edit.removed) {
      final delete = edit.deleteGlobally.contains(removed.id);
      await (db.update(db.actionItems)..where((row) => row.id.equals(removed.id))).write(ActionItemsCompanion(
        summaryId: delete ? const Value.absent() : const Value(null),
        deleted: Value(delete), updatedAt: Value(stamp), dirty: const Value(true),
      ));
    }
    final data = {..._document(current, edit.markdown, ids), ...?extra};
    await updateSummary(source.id, SummariesCompanion(
      title: Value(data['title'] as String), content: Value(jsonEncode(data)),
    ));
  });

  /// Called inside the same transaction as the authoritative task mutation.
  /// Only the mapped checkbox lines change. Copy every other line verbatim.
  Future<void> refreshTaskLines(String summaryId) async {
    final source = await summary(summaryId);
    if (source == null || !source.content.contains('"markdown"')) return;
    final current = await originalSummary(summaryId);
    final raw = current.content.markdown;
    if (raw.isEmpty) return;
    final tasks = markdownTasks(raw);
    final ids = _taskIds(current);
    if (ids.length != tasks.length || ids.toSet().length != tasks.length) throw _conflict();
    final rows = {for (final t in current.todos) t.id: t};
    final lines = raw.split('\n');
    final keep = <String>[];
    final removed = <int>[];
    for (final (i, task) in tasks.indexed) {
      final item = rows.remove(ids[i]);
      if (item == null) {
        final known = await (db.select(db.actionItems)..where((a) => a.id.equals(ids[i]))).getSingleOrNull();
        if (known == null) throw _conflict();
        removed.add(task.line);
      } else {
        keep.add(item.id);
        final cr = lines[task.line].endsWith('\r') ? '\r' : '';
        lines[task.line] = task.update(item.body, item.owner, item.due, item.done) + cr;
      }
    }
    for (final index in removed.reversed) {
      lines.removeAt(index);
    }
    var result = lines.join('\n');
    for (final item in rows.values) {
      keep.add(item.id);
      if (result.isNotEmpty && !result.endsWith('\n')) result += raw.contains('\r\n') ? '\r\n' : '\n';
      result += _taskText(item);
    }
    if (result == raw) return;
    if (result.isEmpty) result = '# ${source.title}';
    if (markdownTasks(result).length != keep.length) throw _conflict();
    final data = _document(current, result, keep);
    await updateSummary(summaryId, SummariesCompanion(content: Value(jsonEncode(data))));
  }

  Future<void> editActionDetails(ActionItem item, String body, String owner, String due) => db.transaction(() async {
    final current = await (db.select(db.actionItems)..where((a) => a.id.equals(item.id))).getSingleOrNull();
    if (current == null || current.deleted || body.trim().isEmpty || current != item.copyWith(dirty: current.dirty)) {
      throw _conflict();
    }
    await updateActionItem(item.id, ActionItemsCompanion(
      body: Value(body.trim()), owner: Value(owner.trim()), due: Value(due.trim()),
    ));
  });
}

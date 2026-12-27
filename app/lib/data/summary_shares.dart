import 'dart:math';

import 'package:drift/drift.dart';

import 'database.dart';
import 'repo.dart';
import 'summary_translations.dart';

extension SummaryShareStore on Repo {
  Stream<List<SummaryShare>> watchShares(String summaryId) =>
      (db.select(db.summaryShares)
        ..where((t) => t.summaryId.equals(summaryId) & t.deleted.equals(false))
        ..orderBy([(t) => OrderingTerm.desc(t.updatedAt)])).watch();

  Future<List<SummaryShare>> activeShares() =>
      (db.select(db.summaryShares)..where((t) => t.deleted.equals(false))).get();

  Stream<int> watchShareRevision(String id) => db.customSelect('''
    SELECT max(stamp) AS latest FROM (
      SELECT updated_at AS stamp FROM summaries WHERE id = ?1
      UNION ALL SELECT updated_at FROM action_items WHERE summary_id = ?1
    )
  ''', variables: [Variable.withString(id)], readsFrom: {db.summaries, db.actionItems})
      .watchSingle().map((row) => row.readNullable<int>('latest') ?? 0);

  Future<SummaryShare?> shareById(String id) =>
      (db.select(db.summaryShares)..where((t) => t.id.equals(id) & t.deleted.equals(false))).getSingleOrNull();

  Future<void> saveShare(SummaryShare row) => db.into(db.summaryShares).insert(row);

  Future<void> changeShare(String id, SummarySharesCompanion update, {bool allowRevoking = false}) =>
      db.transaction(() async {
        final row = await shareById(id);
        if (row == null || (row.revoking && !allowRevoking)) return;
        await (db.update(db.summaryShares)..where((s) => s.id.equals(id))).write(
          update.copyWith(updatedAt: Value(max(row.updatedAt + 1, nowMs())), dirty: const Value(true)),
        );
      });

  Future<void> retireShare(String id) => changeShare(id, const SummarySharesCompanion(
    deleted: Value(true), payload: Value(''), revoking: Value(false),
  ), allowRevoking: true);

  // Include removed tasks in the revision. Otherwise removing the last
  // visible task could leave it on the public page indefinitely.
  Future<int?> shareRevision(String id, {SummaryVersion? preview}) => db.transaction(() async {
    final source = await (db.select(db.summaries)..where((s) => s.id.equals(id))).getSingleOrNull();
    if (source == null) return null; // A sync may not have delivered this row yet.
    if (source.deleted) return -1;
    final items = await (db.select(db.actionItems)..where((t) => t.summaryId.equals(id))).get();
    final visible = {for (final item in items) if (!item.deleted) item.id: item};
    if (!SummaryVersion.original(source, visible.values.toList()).complete) return null;
    if (preview != null) {
      if (preview.isSnapshot || !preview.complete) return null;
      if (preview.summary != source.copyWith(dirty: preview.summary.dirty)) return null;
      if (visible.length != preview.todos.length ||
          preview.todos.any((t) => visible[t.id]?.updatedAt != t.updatedAt)) {
        return null;
      }
    }
    return items.fold<int>(max(1, source.updatedAt), (rev, t) => max(rev, t.updatedAt));
  });
}

import 'dart:convert';
import 'dart:math' show max;

import 'package:drift/drift.dart';

import '../l10n/l10n.dart';
import 'database.dart';
import 'repo.dart';

String _draftKey(String id) => 'recording-notes:$id';

List<RecordingNote> _drafts(String? raw) => raw == null
    ? const []
    : [for (final item in jsonDecode(raw) as List) RecordingNote.fromJson(item as Map<String, dynamic>)];

Future<void> _clearDrafts(AppDatabase db, String id) =>
    (db.delete(db.localKv)..where((k) => k.key.equals(_draftKey(id)))).go();

/// Apply the same cleanup to local deletes and incoming recording tombstones.
Future<void> clearRecordingNotes(AppDatabase db, String id) => db.transaction(() async {
  await _clearDrafts(db, id);
  await db.customUpdate(
    "UPDATE recording_notes SET body = '', deleted = 1, dirty = 1, updated_at = MAX(updated_at + 1, ?) "
    "WHERE recording_id = ? AND (deleted = 0 OR body != '')",
    variables: [Variable.withInt(nowMs()), Variable.withString(id)],
    updates: {db.recordingNotes},
  );
});

extension RecordingNoteStore on Repo {
  SimpleSelectStatement<$RecordingNotesTable, RecordingNote> _notes(String id) =>
      db.select(db.recordingNotes)
        ..where((n) => n.recordingId.equals(id) & n.deleted.equals(false))
        ..orderBy([(n) => OrderingTerm.asc(n.ms), (n) => OrderingTerm.asc(n.createdAt), (n) => OrderingTerm.asc(n.id)]);

  Stream<List<RecordingNote>> watchRecordingNotes(String id) => _notes(id).watch();
  Future<List<RecordingNote>> recordingNotes(String id) => _notes(id).get();
  Future<void> deleteRecordingNotes(String id) => clearRecordingNotes(db, id);

  Stream<List<RecordingNote>> watchRecordingNoteDrafts(String id) =>
      (db.select(db.localKv)..where((k) => k.key.equals(_draftKey(id))))
          .watchSingleOrNull().map((row) => _drafts(row?.value));

  Future<List<RecordingNote>> recordingNoteDrafts(String id) async => _drafts(await kv(_draftKey(id)));
  Future<void> discardRecordingNoteDrafts(String id) => _clearDrafts(db, id);

  Future<Recording> _requireRecording(String id, {bool live = false}) async {
    final current = await recording(id);
    if (current == null || current.deleted || (current.endedAt == null) != live) {
      throw StateError(tr('This recording is no longer available for editing.'));
    }
    return current;
  }

  /// Even the current, unfinished line stays local until the save sheet is confirmed.
  Future<void> writeRecordingNoteDraft(RecordingNote draft) => db.transaction(() async {
    final id = draft.recordingId;
    await _requireRecording(id, live: true);
    final drafts = [...await recordingNoteDrafts(id)];
    final i = drafts.indexWhere((n) => n.id == draft.id);
    final body = draft.body.trim();
    if (body.isEmpty) {
      if (i == -1) return;
      drafts.removeAt(i);
    } else if (i == -1) {
      drafts.add(draft.copyWith(body: body, dirty: false));
    } else {
      drafts[i] = drafts[i].copyWith(body: body);
    }
    if (drafts.isEmpty) return discardRecordingNoteDrafts(id);
    await setKv(_draftKey(id), jsonEncode(drafts));
  });

  /// A recovered draft is also only published after explicit confirmation.
  Future<void> saveRecordingNoteDrafts(String id, {RecordingsCompanion? changes}) => db.transaction(() async {
    final rec = await _requireRecording(id);
    if (changes != null) await updateRecording(id, changes);
    final drafts = await recordingNoteDrafts(id);
    if (drafts.isEmpty) return;
    final now = nowMs();
    for (final draft in drafts) {
      await db.into(db.recordingNotes).insert(draft.copyWith(
        recordingId: id,
        ms: draft.ms.clamp(0, rec.durationMs),
        updatedAt: now,
        deleted: false,
        dirty: true,
      ));
    }
    await discardRecordingNoteDrafts(id);
  });

  Future<void> addRecordingNote(String id, {required int ms, required String body}) => db.transaction(() async {
    if (body.trim().isEmpty) return;
    final rec = await _requireRecording(id);
    final now = nowMs();
    await db.into(db.recordingNotes).insert(RecordingNote(
      id: newId(), recordingId: id, ms: ms.clamp(0, rec.durationMs), body: body.trim(),
      createdAt: now, updatedAt: now, deleted: false, dirty: true,
    ));
  });

  Future<void> editRecordingNote(RecordingNote original, String body) =>
      body.trim().isEmpty ? Future.value() : _changeNote(original, body.trim());

  Future<void> deleteRecordingNote(RecordingNote original) => _changeNote(original, null);

  Future<void> _changeNote(RecordingNote original, String? body) => db.transaction(() async {
    await _requireRecording(original.recordingId);
    final q = db.select(db.recordingNotes)..where((n) => n.id.equals(original.id));
    final current = await q.getSingleOrNull();
    if (current == null || current.deleted || current != original.copyWith(dirty: current.dirty)) {
      throw StateError(tr('This note changed or was deleted. Reopen it before trying again.'));
    }
    if (current.body == body) return;
    await db.update(db.recordingNotes).replace(current.copyWith(
      body: body ?? '',
      updatedAt: max(nowMs(), current.updatedAt + 1),
      deleted: body == null,
      dirty: true,
    ));
  });
}

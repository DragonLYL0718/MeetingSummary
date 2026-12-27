import 'dart:convert';
import 'dart:math' show max;

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../audio/audio_store.dart';
import '../audio/voice_matching.dart';
import '../core/lang.dart';
import '../core/memory.dart';
import '../core/models.dart';
import '../l10n/l10n.dart';
import 'database.dart';
import 'recording_notes.dart';
import 'refine_checkpoint.dart';
import 'summary_editor.dart';
import 'voice_assignments.dart';

const _uuid = Uuid();
String newId() => _uuid.v4();
int nowMs() => DateTime.now().millisecondsSinceEpoch;

/// Match the exact sources, including the unfiled library. A combined summary
/// does not replace a separate summary of one of its recordings.
bool matchesSummary(Summary summary, String? projectId, Iterable<String> recordingIds) {
  if (summary.deleted || summary.projectId != projectId) return false;
  final ids = recordingIds.toSet();
  if (ids.isEmpty) return false;
  try {
    final decoded = jsonDecode(summary.recordingIds);
    if (decoded is! List) return false;
    final sources = decoded.toSet();
    return ids.length == sources.length && sources.containsAll(ids);
  } on FormatException {
    return false;
  }
}

List<SummaryAction> pendingSummaryActions(Summary summary) =>
    (jsonDecode(summary.pendingActions) as List).map((a) => SummaryAction.fromJson(a)).toList();

String _taskKey(String text, String owner, String due) =>
    jsonEncode([text, owner, due].map((s) => s.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ')).toList());

typedef ProjectActivity = ({int updatedAt, int recordings, int summaries, int openTodos, int durationMs});

/// All reads and writes go through here so every write bumps updatedAt and dirty.
class Repo {
  Repo(this.db, this.audio);
  final AppDatabase db;
  final AudioStore audio;

  // ---------- projects ----------

  Stream<List<Project>> watchProjects({bool includeArchived = false}) {
    final query = db.select(db.projects)
      ..where((p) => p.deleted.equals(false))
      ..orderBy([(p) => OrderingTerm.asc(p.createdAt)]);
    if (!includeArchived) query.where((p) => p.archived.equals(false));
    return query.watch();
  }

  /// Include archived projects. Separate activity rows prevent multiple
  /// transcripts or to-dos from multiplying recording counts and durations.
  Stream<Map<String, ProjectActivity>> watchProjectActivity() {
    final query = db.customSelect('''
      WITH existing AS (
        SELECT id, updated_at FROM projects WHERE deleted = 0
      ), saved AS (
        SELECT id, project_id, updated_at, duration_ms FROM recordings
        WHERE deleted = 0 AND ended_at IS NOT NULL AND project_id IS NOT NULL
      ), activity(project_id, updated_at, recordings, summaries, open_todos, duration_ms) AS (
        SELECT id, updated_at, 0, 0, 0, 0 FROM existing
        UNION ALL
        SELECT project_id, updated_at, 1, 0, 0, duration_ms FROM saved
        UNION ALL
        SELECT r.project_id, t.updated_at, 0, 0, 0, 0
        FROM transcripts t JOIN saved r ON t.recording_id = r.id WHERE t.deleted = 0
        UNION ALL
        SELECT project_id, updated_at, 0, 1, 0, 0 FROM summaries WHERE deleted = 0
        UNION ALL
        SELECT project_id, updated_at, 0, 0, NOT done, 0 FROM action_items WHERE deleted = 0
        UNION ALL
        SELECT project_id, updated_at, 0, 0, 0, 0 FROM memory_revisions WHERE deleted = 0
      )
      SELECT project_id AS id, MAX(updated_at) AS updated_at, SUM(recordings) AS recordings,
             SUM(summaries) AS summaries, SUM(open_todos) AS open_todos, SUM(duration_ms) AS duration_ms
      FROM activity WHERE project_id IN (SELECT id FROM existing)
      GROUP BY project_id
    ''', readsFrom: {db.projects, db.recordings, db.transcripts, db.summaries, db.actionItems, db.memoryRevisions});
    return query.watch().map((rows) => {
      for (final row in rows)
        row.read<String>('id'): (
          updatedAt: row.read<int>('updated_at'),
          recordings: row.read<int>('recordings'),
          summaries: row.read<int>('summaries'),
          openTodos: row.read<int>('open_todos'),
          durationMs: row.read<int>('duration_ms'),
        ),
    });
  }

  Stream<Project?> watchProject(String id) =>
      (db.select(db.projects)..where((p) => p.id.equals(id))).watchSingleOrNull();

  Future<Project?> project(String id) =>
      (db.select(db.projects)..where((p) => p.id.equals(id))).getSingleOrNull();

  Future<String> createProject(String name, {int color = 0, String description = ''}) async {
    final id = newId();
    final t = nowMs();
    await db.transaction(() async {
      await db.into(db.projects).insert(ProjectsCompanion.insert(
        id: id,
        name: name,
        color: Value(color),
        description: Value(description),
        createdAt: t,
        updatedAt: t,
      ));
      await addMemoryRevision(id, defaultMemory(), 'template');
    });
    return id;
  }

  Future<void> updateProject(String id, ProjectsCompanion c) =>
      (db.update(db.projects)..where((p) => p.id.equals(id)))
          .write(c.copyWith(updatedAt: Value(nowMs()), dirty: const Value(true)));

  /// Deleting a project keeps its recordings: they move to the unfiled inbox.
  Future<void> deleteProject(String id) async {
    await db.transaction(() async {
      final recs = await (db.select(db.recordings)..where((r) => r.projectId.equals(id))).get();
      await moveRecordings(recs.map((r) => r.id).toList(), null);
      await updateProject(id, const ProjectsCompanion(deleted: Value(true)));
    });
  }

  // ---------- memory ----------

  Stream<List<MemoryRevision>> watchMemory(String projectId) => (db.select(db.memoryRevisions)
        ..where((m) => m.projectId.equals(projectId) & m.deleted.equals(false))
        ..orderBy([(m) => OrderingTerm.desc(m.createdAt)]))
      .watch();

  Future<MemoryRevision?> _latestMemory(String projectId) =>
      (db.select(db.memoryRevisions)
          ..where((m) => m.projectId.equals(projectId) & m.deleted.equals(false))
          ..orderBy([(m) => OrderingTerm.desc(m.createdAt)])
          ..limit(1))
        .getSingleOrNull();

  Future<String> currentMemory(String projectId) async =>
      (await _latestMemory(projectId))?.content ?? defaultMemory();

  Future<void> addMemoryRevision(String projectId, String content, String source, {int afterCreatedAt = 0}) async {
    // Keep successive acceptances ordered even within the same millisecond.
    final now = nowMs();
    final t = now > afterCreatedAt ? now : afterCreatedAt + 1;
    await db.into(db.memoryRevisions).insert(MemoryRevisionsCompanion.insert(
      id: newId(),
      projectId: projectId,
      content: content,
      source: Value(source),
      createdAt: t,
      updatedAt: t,
    ));
  }

  // ---------- recordings ----------

  Stream<List<Recording>> watchRecordings({String? projectId, bool unfiled = false, int? limit}) {
    final q = db.select(db.recordings)
      ..where((r) {
        var cond = r.deleted.equals(false) & r.endedAt.isNotNull();
        if (projectId != null) cond = cond & r.projectId.equals(projectId);
        if (unfiled) cond = cond & r.projectId.isNull();
        return cond;
      })
      ..orderBy([(r) => OrderingTerm.desc(r.startedAt)]);
    if (limit != null) q.limit(limit);
    return q.watch();
  }

  Stream<Recording?> watchRecording(String id) =>
      (db.select(db.recordings)..where((r) => r.id.equals(id))).watchSingleOrNull();

  Future<Recording?> recording(String id) =>
      (db.select(db.recordings)..where((r) => r.id.equals(id))).getSingleOrNull();

  Future<List<Recording>> recordingsByIds(List<String> ids) =>
      (db.select(db.recordings)
            ..where((r) => r.id.isIn(ids))
            ..orderBy([(r) => OrderingTerm.asc(r.startedAt)]))
          .get();

  Future<void> insertRecording(RecordingsCompanion c) => db.into(db.recordings).insert(c);

  Future<void> updateRecording(String id, RecordingsCompanion c) =>
      (db.update(db.recordings)..where((r) => r.id.equals(id)))
          .write(c.copyWith(updatedAt: Value(nowMs()), dirty: const Value(true)));

  Future<void> moveRecordings(List<String> ids, String? projectId) async {
    for (final id in ids) {
      await updateRecording(id, RecordingsCompanion(projectId: Value(projectId)));
    }
  }

  Future<void> deleteRecording(String id) => db.transaction(() async {
    await deleteAudio(await recording(id));
    await deleteRecordingNotes(id);
    await clearVoiceHints(db, id);
    await updateRecording(id, const RecordingsCompanion(deleted: Value(true)));
    // Sync the deletion without retaining the transcript in the tombstone.
    await (db.update(db.transcripts)..where((t) => t.recordingId.equals(id))).write(TranscriptsCompanion(
      segments: const Value('[]'),
      plainText: const Value(''),
      deleted: const Value(true),
      dirty: const Value(true),
      updatedAt: Value(nowMs()),
    ));
  });

  Future<void> deleteAudio(Recording? rec) => db.transaction(() async {
    if (rec == null) return;
    if (rec.audioPath != null) {
      await audio.delete(rec.audioPath!);
      await updateRecording(rec.id, const RecordingsCompanion(
        audioPath: Value(null),
        audioStatus: Value('deleted'),
      ));
    }
    await clearRefineCheckpoint(rec.id);
  });

  /// Only this device has an audio path for a recording it started.
  Future<List<Recording>> unfinishedRecordings() =>
      (db.select(db.recordings)
            ..where((r) => r.endedAt.isNull() & r.audioPath.isNotNull() & r.deleted.equals(false)))
          .get();

  // ---------- local refinement progress ----------

  static String _checkpointKey(String id) => 'refine:$id';

  Future<RefineCheckpoint?> refineCheckpoint(String id) async =>
      RefineCheckpoint.decode(await kv(_checkpointKey(id)));

  Future<void> saveRefineCheckpoint(String id, RefineCheckpoint checkpoint) => db.transaction(() async {
    final rec = await recording(id);
    if (rec == null || rec.deleted || rec.audioPath != checkpoint.audioPath || !checkpoint.valid) return;
    await setKv(_checkpointKey(id), checkpoint.encode());
  });

  Future<void> clearRefineCheckpoint(String id) => deleteLocalCheckpoint(db, id);

  /// Also called when sync accepts a recording tombstone from another device.
  static Future<void> deleteLocalCheckpoint(AppDatabase db, String id) =>
      (db.delete(db.localKv)..where((k) => k.key.equals(_checkpointKey(id)))).go();

  static Future<void> clearVoiceHints(AppDatabase db, String id) =>
      (db.delete(db.localKv)..where((k) => k.key.equals('voice:hints:$id'))).go();

  /// Publish a complete transcript and retire its local draft atomically.
  Future<void> finishRefinement({
    required String recordingId,
    required String audioPath,
    required String model,
    required List<Segment> segments,
    String? fallbackLanguage,
    Future<Map<int, String>> Function(String? projectId)? identify,
    bool voiceFailed = false,
  }) => db.transaction(() async {
    final rec = await recording(recordingId);
    if (rec == null || rec.deleted || rec.audioPath != audioPath) return;
    // On the first pass, carry over reviewed live turns without replacing the live version.
    final previous = await bestTranscript(recordingId);
    if (previous != null) restoreReviewedSpeakers(Segment.decodeList(previous.segments), segments);
    var hints = <int, String>{};
    if (identify != null) {
      try {
        hints = await identify(rec.projectId);
      } catch (_) {
        voiceFailed = true;
      }
    }
    await saveTranscript(
      id: previous != null && previous.kind == 'refined' ? previous.id : newId(),
      recordingId: recordingId,
      kind: 'refined',
      model: model,
      segments: Segment.encodeList(segments),
      plainText: segments.map((s) => s.text).join('\n'),
    );
    await saveHints((await bestTranscript(recordingId))!, rec.projectId, hints, failed: voiceFailed);
    final langs = meetingLanguages(segments);
    await updateRecording(recordingId, RecordingsCompanion(
      refineStatus: const Value('done'),
      refineError: const Value(''),
      languages: Value(langs.isEmpty ? speechLanguage(fallbackLanguage ?? '') : langs.join(',')),
    ));
    await clearRefineCheckpoint(recordingId);
  });

  // ---------- transcripts ----------

  /// Older recordings listed every distinct detection, without speech times.
  /// Watch only the revision so unrelated live saves don't reload long texts.
  Stream<List<String>> watchRefinedLanguages(String recordingId) {
    final t = db.transcripts;
    final latest = db.selectOnly(t)
      ..addColumns([t.id, t.updatedAt])
      ..where(t.recordingId.equals(recordingId) & t.kind.equals('refined') & t.deleted.equals(false))
      ..orderBy([OrderingTerm.desc(t.createdAt)])
      ..limit(1);
    return latest.map((row) => (row.read(t.id)!, row.read(t.updatedAt)!))
        .watchSingleOrNull().distinct().asyncMap((revision) async {
      if (revision == null) return const <String>[];
      final query = db.selectOnly(t)
        ..addColumns([t.segments])
        ..where(t.id.equals(revision.$1) & t.deleted.equals(false));
      final raw = await query.map((row) => row.read(t.segments)).getSingleOrNull();
      return meetingLanguages(Segment.decodeList(raw ?? '[]'));
    });
  }

  Stream<List<Transcript>> watchTranscripts(String recordingId) => (db.select(db.transcripts)
        ..where((t) => t.recordingId.equals(recordingId) & t.deleted.equals(false))
        ..orderBy([(t) => OrderingTerm.desc(t.createdAt)]))
      .watch();

  /// The best transcript of a recording: refined if there is one.
  Future<Transcript?> bestTranscript(String recordingId) async {
    final all = await (db.select(db.transcripts)
          ..where((t) => t.recordingId.equals(recordingId) & t.deleted.equals(false))
          ..orderBy([(t) => OrderingTerm.desc(t.createdAt)]))
        .get();
    if (all.isEmpty) return null;
    return all.firstWhere((t) => t.kind == 'refined', orElse: () => all.first);
  }

  Future<void> saveTranscript({
    required String id,
    required String recordingId,
    required String kind,
    required String model,
    required String segments,
    required String plainText,
  }) => db.transaction(() async {
    // A pending transcription can finish after the user discards the recording.
    final parent = await recording(recordingId);
    if (parent == null || parent.deleted) return;
    final t = nowMs();
    await db.into(db.transcripts).insertOnConflictUpdate(TranscriptsCompanion.insert(
      id: id,
      recordingId: recordingId,
      kind: kind,
      model: Value(model),
      segments: Value(segments),
      plainText: Value(plainText),
      createdAt: t,
      updatedAt: t,
      dirty: const Value(true),
    ));
  });

  Future<void> updateTranscript(String id, TranscriptsCompanion c) =>
      (db.update(db.transcripts)..where((t) => t.id.equals(id)))
          .write(c.copyWith(updatedAt: Value(nowMs()), dirty: const Value(true)));

  // ---------- summaries ----------

  Stream<List<Summary>> watchSummaries({String? projectId, int? limit}) {
    final q = db.select(db.summaries)
      ..where((s) {
        var cond = s.deleted.equals(false);
        if (projectId != null) cond = cond & s.projectId.equals(projectId);
        return cond;
      })
      ..orderBy([(s) => OrderingTerm.desc(s.createdAt)]);
    if (limit != null) q.limit(limit);
    return q.watch();
  }

  Stream<Summary?> watchSummary(String id) =>
      (db.select(db.summaries)..where((s) => s.id.equals(id))).watchSingleOrNull();

  Future<Summary?> summary(String id) =>
      (db.select(db.summaries)..where((s) => s.id.equals(id) & s.deleted.equals(false))).getSingleOrNull();

  Future<void> insertSummary(SummariesCompanion c) => db.into(db.summaries).insert(c);

  Future<bool> summarySourcesExist(String? projectId, List<String> recordingIds) async {
    if (projectId != null && (await project(projectId))?.deleted != false) return false;
    final recs = await recordingsByIds(recordingIds);
    return recs.isNotEmpty && recs.length == recordingIds.length && !recs.any((r) => r.deleted);
  }

  /// Publish the summary and its to-dos together, unless a source was deleted
  /// while the model was working.
  Future<String?> saveGeneratedSummary({
    required String? projectId,
    required List<String> recordingIds,
    required String title,
    required SummaryContent content,
    required String model,
    required String prompt,
    required List<MemorySuggestion> suggestions,
    Summary? replacing,
    String language = '',
    Map<String, String> labels = const {},
    Map<String, dynamic>? noteVersions,
  }) => db.transaction(() async {
    if (!await summarySourcesExist(projectId, recordingIds)) return null;
    final id = replacing?.id ?? newId();
    final t = nowMs();
    final encoded = {
      ...content.toJson(),
      if (labels.isNotEmpty) 'labels': labels,
      'noteVersions': ?noteVersions,
    };
    final memory = MemorySuggestion.encodeList(projectId == null ? [] : suggestions);
    if (replacing != null) {
      final current = await summary(id);
      if (current == null || current != replacing.copyWith(dirty: current.dirty) ||
          !matchesSummary(current, projectId, recordingIds)) {
        throw StateError(tr('This summary changed or was deleted. Reopen it before trying again.'));
      }
      // Include removed tasks in the comparison so another generation cannot
      // reintroduce them. Preserve every live row, its identity and status.
      final existing = await (db.select(db.actionItems)..where((a) => a.summaryId.equals(id))).get();
      final known = {for (final a in existing) _taskKey(a.body, a.owner, a.due)};
      final pending = [
        for (final a in content.actions)
          if (a.text.trim().isNotEmpty && known.add(_taskKey(a.text, a.owner, a.due))) a.toJson(),
      ];
      encoded['actions'] = [
        for (final a in existing)
          if (!a.deleted) SummaryAction(a.body, owner: a.owner, due: a.due).toJson(),
      ];
      await updateSummary(id, SummariesCompanion(
        title: Value(title),
        content: Value(jsonEncode(encoded)),
        model: Value(model),
        prompt: Value(prompt),
        language: Value(language),
        pendingActions: Value(jsonEncode(pending)),
        suggestions: Value(memory),
      ));
      return id;
    }
    await insertSummary(SummariesCompanion.insert(
      id: id,
      projectId: Value(projectId),
      recordingIds: Value(jsonEncode(recordingIds)),
      title: title,
      content: Value(jsonEncode(encoded)),
      language: Value(language),
      model: Value(model),
      prompt: Value(prompt),
      suggestions: Value(memory),
      createdAt: t,
      updatedAt: t,
    ));
    for (final a in content.actions) {
      await insertActionItem(ActionItemsCompanion.insert(
        id: newId(),
        projectId: Value(projectId),
        summaryId: Value(id),
        body: a.text,
        owner: Value(a.owner),
        due: Value(a.due),
        createdAt: t,
        updatedAt: t,
      ));
    }
    return id;
  });

  // A shared summary and its tasks publish as one document. Advance past every
  // related edit, even if the device clock lags behind another device's clock.
  Future<int> _summaryEditTime(String id) async {
    final row = await db.customSelect('''
      SELECT max(stamp) AS latest FROM (
        SELECT updated_at AS stamp FROM summaries WHERE id = ?1
        UNION ALL SELECT updated_at FROM action_items WHERE summary_id = ?1
        UNION ALL SELECT updated_at FROM summary_translations WHERE summary_id = ?1
      )
    ''', variables: [Variable.withString(id)]).getSingle();
    return max(nowMs(), (row.readNullable<int>('latest') ?? 0) + 1);
  }

  Future<void> updateSummary(String id, SummariesCompanion c) => db.transaction(() async {
    final t = await _summaryEditTime(id);
    if (c.content.present && !(c.deleted.present && c.deleted.value)) {
      final current = await summary(id);
      if (current == null) return;
      final old = jsonDecode(current.content) as Map<String, dynamic>;
      final next = jsonDecode(c.content.value) as Map<String, dynamic>;
      final resolved = (next.remove('resolvedEdits') as List?)?.cast<String>() ?? const <String>[];
      final parent = old['editId'] as String?;
      if ((old['markdown'] != next['markdown']) || resolved.isNotEmpty ||
          (parent != null && !next.containsKey('editId'))) {
        final revision = newId();
        await db.into(db.summaryEdits).insert(SummaryEditsCompanion.insert(
          id: revision, summaryId: id,
          parents: jsonEncode({?parent, ...resolved}.toList()),
          markdown: next['markdown'] as String? ?? SummaryContent.fromJson(next).toMarkdown(),
          updatedAt: t,
        ));
        next['editId'] = revision;
        c = c.copyWith(content: Value(jsonEncode(next)));
      }
    }
    await (db.update(db.summaries)..where((s) => s.id.equals(id)))
        .write(c.copyWith(updatedAt: Value(t), dirty: const Value(true)));
    if (c.deleted.present && c.deleted.value) {
      await clearSummaryEdits(db, id);
      await (db.update(db.summaryTranslations)..where((s) => s.summaryId.equals(id))).write(SummaryTranslationsCompanion(
        deleted: const Value(true), content: const Value('{}'), updatedAt: Value(t), dirty: const Value(true),
      ));
    }
  });

  Stream<List<SummaryEdit>> watchSummaryEdits(String id) =>
      (db.select(db.summaryEdits)
        ..where((r) => r.summaryId.equals(id) & r.deleted.equals(false))
        ..orderBy([(r) => OrderingTerm.desc(r.updatedAt)])).watch();

  Stream<List<RecordingNote>> watchSourceNotes(List<String> ids) =>
      (db.select(db.recordingNotes)
        ..where((n) => n.recordingId.isIn(ids) & n.deleted.equals(false))).watch();

  static Future<void> clearSummaryEdits(AppDatabase db, String id) => db.customUpdate(
    "UPDATE summary_edits SET markdown = '', deleted = 1, dirty = 1, updated_at = MAX(updated_at + 1, ?) "
    "WHERE summary_id = ? AND (deleted = 0 OR markdown != '')",
    variables: [Variable.withInt(nowMs()), Variable.withString(id)],
    updates: {db.summaryEdits},
  );

  /// Recheck the exact suggestion before adding an active task. Independent
  /// devices accepting the same suggestion create the same task identity.
  Future<bool> reviewSummaryAction(Summary displayed, SummaryAction action, {required bool accept}) =>
      db.transaction(() async {
        final s = await summary(displayed.id);
        if (s == null || displayed.content != s.content) return false;
        final pending = pendingSummaryActions(s);
        final key = _taskKey(action.text, action.owner, action.due);
        final index = pending.indexWhere((a) => _taskKey(a.text, a.owner, a.due) == key);
        if (index < 0) return false;
        final item = pending.removeAt(index);
        if (accept) {
          final id = _uuid.v5(Namespace.url.value, jsonEncode([s.id, key]));
          final exists = await (db.select(db.actionItems)..where((a) => a.id.equals(id))).getSingleOrNull();
          if (exists == null) {
            final t = nowMs();
            await insertActionItem(ActionItemsCompanion.insert(
              id: id, summaryId: Value(s.id), projectId: Value(s.projectId),
              body: item.text, owner: Value(item.owner), due: Value(item.due),
              createdAt: t, updatedAt: t,
            ));
          }
        }
        await updateSummary(s.id, SummariesCompanion(
          pendingActions: Value(jsonEncode(pending.map((a) => a.toJson()).toList())),
        ));
        if (accept) await refreshTaskLines(s.id);
        return true;
      });

  Future<bool> acceptSuggestions(String summaryId, List<int> indexes, {String? editedText}) =>
      _reviewSuggestions(summaryId, indexes, accept: true, editedText: editedText);

  Future<bool> dismissSuggestion(String summaryId, int index) =>
      _reviewSuggestions(summaryId, [index], accept: false);

  /// Re-read the summary after editing and commit the decisions and memory together.
  Future<bool> _reviewSuggestions(String summaryId, List<int> indexes, {required bool accept, String? editedText}) =>
      db.transaction(() async {
        final edit = editedText?.trim();
        if (edit != null && (indexes.length != 1 || edit.isEmpty)) return false;
        final summary = await (db.select(db.summaries)
              ..where((s) => s.id.equals(summaryId) & s.deleted.equals(false)))
            .getSingleOrNull();
        final projectId = summary?.projectId;
        if (summary == null || projectId == null) return false;
        final list = MemorySuggestion.decodeList(summary.suggestions);
        final reviewed = <MemorySuggestion>[];
        for (final i in indexes) {
          if (i < 0 || i >= list.length || list[i].status != 'pending') continue;
          final original = list[i];
          list[i] = MemorySuggestion(
            kind: original.kind,
            section: original.section,
            replaces: original.replaces,
            text: edit ?? original.text,
            status: accept ? 'accepted' : 'dismissed',
          );
          reviewed.add(list[i]);
        }
        if (reviewed.isEmpty) return false;
        if (accept) {
          final latest = await _latestMemory(projectId);
          final memory = reviewed.fold(latest?.content ?? defaultMemory(), applySuggestion);
          await addMemoryRevision(projectId, memory, 'summary:$summaryId', afterCreatedAt: latest?.createdAt ?? 0);
        }
        await updateSummary(summaryId, SummariesCompanion(suggestions: Value(MemorySuggestion.encodeList(list))));
        return true;
      });

  // ---------- action items ----------

  Stream<List<ActionItem>> watchActionItems({String? projectId, String? summaryId, bool openOnly = false}) =>
      (db.select(db.actionItems)
            ..where((a) {
              var cond = a.deleted.equals(false);
              if (projectId != null) cond = cond & a.projectId.equals(projectId);
              if (summaryId != null) cond = cond & a.summaryId.equals(summaryId);
              if (openOnly) cond = cond & a.done.equals(false);
              return cond;
            })
            ..orderBy([(a) => OrderingTerm.asc(a.done), (a) => OrderingTerm.asc(a.createdAt)]))
          .watch();

  Future<void> insertActionItem(ActionItemsCompanion c) => db.into(db.actionItems).insert(c);

  /// Manual to-dos can be unfiled and are independent of generated summaries.
  Future<String?> createActionItem(String body, {String? projectId, String owner = '', String due = ''}) =>
      db.transaction(() async {
        final text = body.trim();
        if (text.isEmpty) return null;
        if (projectId != null && (await project(projectId))?.deleted != false) return null;
        final id = newId();
        final t = nowMs();
        await insertActionItem(ActionItemsCompanion.insert(
          id: id,
          projectId: Value(projectId),
          body: text,
          owner: Value(owner.trim()),
          due: Value(due.trim()),
          createdAt: t,
          updatedAt: t,
        ));
        return id;
      });

  Future<void> updateActionItem(String id, ActionItemsCompanion c) => db.transaction(() async {
    final item = await (db.select(db.actionItems)..where((a) => a.id.equals(id))).getSingleOrNull();
    if (item == null) return;
    final t = item.summaryId == null ? max(nowMs(), item.updatedAt + 1) : await _summaryEditTime(item.summaryId!);
    await (db.update(db.actionItems)..where((a) => a.id.equals(id)))
        .write(c.copyWith(updatedAt: Value(t), dirty: const Value(true)));
    if (item.summaryId case final summaryId?) await refreshTaskLines(summaryId);
  });

  Future<void> deleteActionItem(String id) =>
      updateActionItem(id, const ActionItemsCompanion(deleted: Value(true)));

  // ---------- account settings ----------

  Future<Map<String, String>> settings() async => {
    for (final row in await db.select(db.syncedSettings).get()) row.id: row.value,
  };

  /// Legacy preferences have no edit time. They can fill gaps but must never
  /// replace an existing value, either here or on another device.
  Future<void> saveSettings(Map<String, String> changes, {bool seed = false}) async {
    if (changes.isEmpty) return;
    final edited = seed ? 0 : nowMs();
    await db.transaction(() async {
      for (final entry in changes.entries) {
        final row = SyncedSettingsCompanion.insert(
          id: entry.key,
          value: entry.value,
          updatedAt: edited,
          dirty: const Value(true),
        );
        if (seed) {
          await db.into(db.syncedSettings).insert(row, mode: InsertMode.insertOrIgnore);
        } else {
          await db.into(db.syncedSettings).insertOnConflictUpdate(row);
        }
      }
    });
  }

  // ---------- local key/value ----------

  Future<String?> kv(String key) async =>
      (await (db.select(db.localKv)..where((k) => k.key.equals(key))).getSingleOrNull())?.value;

  Future<void> setKv(String key, String value) =>
      db.into(db.localKv).insertOnConflictUpdate(LocalKvCompanion.insert(key: key, value: value));
}

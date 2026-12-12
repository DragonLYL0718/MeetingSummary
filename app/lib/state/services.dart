import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../ai/gemini_client.dart';
import '../ai/refiner.dart';
import '../ai/summarizer.dart';
import '../audio/audio_import.dart';
import '../audio/audio_store.dart';
import '../audio/wav.dart';
import '../core/lang.dart';
import '../core/memory.dart';
import '../core/models.dart';
import '../data/database.dart';
import '../data/repo.dart';
import '../l10n/l10n.dart';
import '../settings/settings.dart';

final dbProvider = Provider<AppDatabase>((ref) => throw UnimplementedError());
final repoProvider = Provider<Repo>((ref) => Repo(ref.watch(dbProvider), ref.watch(audioStoreProvider)));

final geminiProvider = Provider<GeminiClient?>((ref) {
  final key = ref.watch(settingsProvider.select((s) => s.geminiKey)).trim();
  if (key.isEmpty) return null;
  final c = GeminiClient(key);
  ref.onDispose(c.close);
  return c;
});

Map<String, String> speakerNames(Project? project) {
  if (project == null) return const {};
  try {
    return (jsonDecode(project.speakers) as Map).map((k, v) => MapEntry('$k', '$v'));
  } catch (_) {
    return const {};
  }
}

List<String> vocabularyOf(Project? project) => (project?.vocabulary ?? '')
    .split(RegExp(r'[,，\n]'))
    .map((s) => s.trim())
    .where((s) => s.isNotEmpty)
    .toList();

/// Long-running jobs that outlive a page: refinement, audio policy, summaries, memory.
class Jobs {
  Jobs(this.ref);
  final Ref ref;

  Repo get _repo => ref.read(repoProvider);
  AppSettings get _settings => ref.read(settingsProvider);

  GeminiClient _client() {
    final c = ref.read(geminiProvider);
    if (c == null) throw StateError(tr('Add a Gemini API key under Settings → Models and API key first'));
    return c;
  }

  AudioPolicy policyFor(Project? project) =>
      project?.audioPolicy == null ? _settings.audioPolicy : parsePolicy(project!.audioPolicy);

  /// Runs after the user saves a recording: refine and apply the audio policy.
  Future<void> afterSave(String recordingId) async {
    final rec = await _repo.recording(recordingId);
    if (rec == null) return;
    final project = rec.projectId == null ? null : await _repo.project(rec.projectId!);
    final policy = policyFor(project);
    if (policy == AudioPolicy.none) {
      await _repo.deleteAudio(rec);
      return;
    }
    if (_settings.autoRefine && _settings.hasGemini) {
      try {
        await refine(recordingId);
      } catch (_) {
        return; // Keep the audio so the user can retry.
      }
    }
    if (policy == AudioPolicy.afterRefine) {
      final fresh = await _repo.recording(recordingId);
      if (fresh?.refineStatus == 'done') await _repo.deleteAudio(fresh);
    }
  }

  /// Converts an audio or video file into a recording of [projectId] (null: unfiled) and transcribes it.
  /// The user's file is left untouched; the app keeps its own 16 kHz copy for refining.
  Future<String> importAudio(XFile file, {String? projectId}) async {
    final audio = ref.read(audioStoreProvider);
    final id = newId();
    final sink = await audio.create(id);
    final int bytes;
    try {
      bytes = await decodeInto(file, sink);
    } finally {
      await sink.close();
    }
    final durationMs = bytes ~/ bytesPerMs;
    if (durationMs < 500) {
      await audio.delete(sink.ref);
      throw StateError(tr('No audio found in this file'));
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    var endedAt = now;
    try {
      endedAt = (await file.lastModified()).millisecondsSinceEpoch;
    } catch (_) {}
    final name = p.basenameWithoutExtension(file.name);
    await _repo.insertRecording(RecordingsCompanion.insert(
      id: id,
      projectId: Value(projectId),
      title: name.isEmpty ? tr('Imported recording') : name,
      startedAt: endedAt - durationMs,
      endedAt: Value(endedAt),
      durationMs: Value(durationMs),
      device: Value(kIsWeb ? 'web' : defaultTargetPlatform.name),
      audioPath: Value(sink.ref),
      createdAt: now,
      updatedAt: now,
    ));
    unawaited(_afterImport(id).catchError((_) {}));
    return id;
  }

  /// An imported file has no live transcript, so it is always transcribed before the audio policy applies.
  Future<void> _afterImport(String recordingId) async {
    if (!_settings.hasGemini) return;
    await refine(recordingId);
    final rec = await _repo.recording(recordingId);
    final project = rec?.projectId == null ? null : await _repo.project(rec!.projectId!);
    if (policyFor(project) != AudioPolicy.keep && rec?.refineStatus == 'done') await _repo.deleteAudio(rec);
  }

  Future<void> refine(String recordingId) async {
    final rec = await _repo.recording(recordingId);
    final audio = ref.read(audioStoreProvider);
    if (rec == null || !await audio.exists(rec.audioPath)) {
      throw StateError(tr('The audio for this recording is no longer on this device, so it cannot be refined'));
    }
    final project = rec.projectId == null ? null : await _repo.project(rec.projectId!);
    await _repo.updateRecording(recordingId, const RecordingsCompanion(refineStatus: Value('running'), refineError: Value('')));
    try {
      final segs = await Refiner(_client(), model: _settings.refineModel).refine(
        await audio.readPcm(rec.audioPath!),
        inline: kIsWeb,
        languageCodes: decodeLangs(project?.languageCodes ?? (_settings.languageCodes)).map((l) => l.code).toList(),
        vocabulary: vocabularyOf(project),
      );
      final existing = (await _repo.watchTranscripts(recordingId).first)
          .where((t) => t.kind == 'refined')
          .firstOrNull;
      await _repo.saveTranscript(
        id: existing?.id ?? newId(),
        recordingId: recordingId,
        kind: 'refined',
        model: _settings.refineModel,
        segments: Segment.encodeList(segs),
        plainText: segs.map((s) => s.text).join('\n'),
      );
      final langs = segs.map((s) => s.lang).where((l) => l.isNotEmpty).toSet().join(',');
      await _repo.updateRecording(recordingId, RecordingsCompanion(
        refineStatus: const Value('done'),
        languages: langs.isEmpty ? const Value.absent() : Value(langs),
      ));
    } catch (e) {
      await _repo.updateRecording(recordingId, RecordingsCompanion(refineStatus: const Value('failed'), refineError: Value('$e')));
      rethrow;
    }
  }

  Future<String> buildSummaryPrompt({
    required String? projectId,
    required List<String> recordingIds,
    required String templateId,
    String extra = '',
  }) async {
    final project = projectId == null ? null : await _repo.project(projectId);
    final memory = projectId == null ? '' : await _repo.currentMemory(projectId);
    final recs = await _repo.recordingsByIds(recordingIds);
    final sources = <SourceRecording>[];
    for (final r in recs) {
      final t = await _repo.bestTranscript(r.id);
      sources.add(SourceRecording(r, t == null ? const [] : Segment.decodeList(t.segments)));
    }
    final instructions = [
      templateById(templateId).instructions,
      if ((project?.summaryPrompt ?? '').trim().isNotEmpty) project!.summaryPrompt.trim(),
      if (extra.trim().isNotEmpty) extra.trim(),
    ].join('\n');
    return buildPrompt(
      project: project,
      memory: memory,
      instructions: instructions,
      sources: sources,
      speakerNames: speakerNames(project),
    );
  }

  Future<String> createSummary({
    required String? projectId,
    required List<String> recordingIds,
    required String templateId,
    String extra = '',
  }) async {
    final prompt = await buildSummaryPrompt(
      projectId: projectId,
      recordingIds: recordingIds,
      templateId: templateId,
      extra: extra,
    );
    final result = await summarize(_client(), model: _settings.summaryModel, prompt: prompt, language: L10n.name);
    final id = newId();
    final t = nowMs();
    final c = result.content;
    await _repo.insertSummary(SummariesCompanion.insert(
      id: id,
      projectId: Value(projectId),
      recordingIds: Value(jsonEncode(recordingIds)),
      title: c.title.isEmpty ? tr('Summary') : c.title,
      content: Value(jsonEncode(c.toJson())),
      model: Value(_settings.summaryModel),
      prompt: Value(prompt),
      suggestions: Value(MemorySuggestion.encodeList(projectId == null ? [] : result.suggestions)),
      createdAt: t,
      updatedAt: t,
    ));
    for (final a in c.actions) {
      await _repo.insertActionItem(ActionItemsCompanion.insert(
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
  }

  /// Accepts the given suggestions of a summary into a new memory revision.
  Future<void> acceptSuggestions(Summary s, List<int> indexes) async {
    if (s.projectId == null || indexes.isEmpty) return;
    final list = MemorySuggestion.decodeList(s.suggestions);
    var memory = await _repo.currentMemory(s.projectId!);
    for (final i in indexes) {
      if (list[i].status != 'pending') continue;
      memory = applySuggestion(memory, list[i]);
      list[i].status = 'accepted';
    }
    await _repo.addMemoryRevision(s.projectId!, memory, 'summary:${s.id}');
    await _repo.updateSummary(s.id, SummariesCompanion(suggestions: Value(MemorySuggestion.encodeList(list))));
  }

  Future<void> dismissSuggestion(Summary s, int index) async {
    final list = MemorySuggestion.decodeList(s.suggestions);
    list[index].status = 'dismissed';
    await _repo.updateSummary(s.id, SummariesCompanion(suggestions: Value(MemorySuggestion.encodeList(list))));
  }

  /// Closes recordings that were still open when the app last quit.
  Future<void> recoverUnfinished() async {
    for (final r in await _repo.unfinishedRecordings()) {
      final ms = r.audioPath == null ? 0 : await ref.read(audioStoreProvider).repair(r.audioPath!);
      await _repo.updateRecording(r.id, RecordingsCompanion(
        endedAt: Value(r.startedAt + ms),
        durationMs: Value(ms),
        title: Value(tr('{0} (interrupted)', [r.title])),
      ));
    }
  }
}

final jobsProvider = Provider<Jobs>((ref) => Jobs(ref));

// ---------- common streams ----------

final projectsProvider = StreamProvider<List<Project>>((ref) => ref.watch(repoProvider).watchProjects());
final allRecordingsProvider =
    StreamProvider<List<Recording>>((ref) => ref.watch(repoProvider).watchRecordings());
final unfiledProvider =
    StreamProvider<List<Recording>>((ref) => ref.watch(repoProvider).watchRecordings(unfiled: true));
final openTodosProvider =
    StreamProvider<List<ActionItem>>((ref) => ref.watch(repoProvider).watchActionItems(openOnly: true));
final recentSummariesProvider =
    StreamProvider<List<Summary>>((ref) => ref.watch(repoProvider).watchSummaries(limit: 6));

final projectProvider = StreamProvider.family<Project?, String>(
  (ref, id) => ref.watch(repoProvider).watchProject(id),
);
final projectRecordingsProvider = StreamProvider.family<List<Recording>, String>(
  (ref, id) => ref.watch(repoProvider).watchRecordings(projectId: id),
);
final projectSummariesProvider = StreamProvider.family<List<Summary>, String>(
  (ref, id) => ref.watch(repoProvider).watchSummaries(projectId: id),
);
final projectTodosProvider = StreamProvider.family<List<ActionItem>, String>(
  (ref, id) => ref.watch(repoProvider).watchActionItems(projectId: id),
);
final memoryProvider = StreamProvider.family<List<MemoryRevision>, String>(
  (ref, id) => ref.watch(repoProvider).watchMemory(id),
);
final recordingProvider = StreamProvider.family<Recording?, String>(
  (ref, id) => ref.watch(repoProvider).watchRecording(id),
);
final transcriptsProvider = StreamProvider.family<List<Transcript>, String>(
  (ref, id) => ref.watch(repoProvider).watchTranscripts(id),
);
final summaryProvider = StreamProvider.family<Summary?, String>(
  (ref, id) => ref.watch(repoProvider).watchSummary(id),
);
final summaryTodosProvider = StreamProvider.family<List<ActionItem>, String>(
  (ref, id) => ref.watch(repoProvider).watchActionItems(summaryId: id),
);

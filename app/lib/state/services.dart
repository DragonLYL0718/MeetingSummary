import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../ai/gemini_client.dart';
import '../ai/gemini_retry.dart';
import '../ai/refiner.dart';
import '../ai/summarizer.dart';
import '../ai/summary_update.dart';
import '../audio/audio_import.dart';
import '../audio/audio_store.dart';
import '../audio/wav.dart';
import '../core/lang.dart';
import '../core/models.dart';
import '../data/database.dart';
import '../data/recording_notes.dart';
import '../data/refine_checkpoint.dart';
import '../data/repo.dart';
import '../data/voice_store.dart';
import '../l10n/l10n.dart';
import '../settings/settings.dart';
import 'voices.dart';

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

List<Lang> transcriptionLanguages(Project? project, AppSettings settings) {
  final languages = decodeLangs(project?.languageCodes ?? '');
  return languages.isEmpty ? settings.languages : languages;
}

List<String> refineLanguages(Project? project, AppSettings settings) =>
    transcriptionLanguages(project, settings).map((l) => l.code).toList();

/// Live details stay in this library, independent of the currently open page.
class Refinements extends Notifier<Map<String, RefineProgress>> {
  @override
  Map<String, RefineProgress> build() => const {};

  void set(String id, RefineProgress? progress) {
    state = progress == null ? ({...state}..remove(id)) : {...state, id: progress};
  }
}

final refinementsProvider = NotifierProvider<Refinements, Map<String, RefineProgress>>(Refinements.new);
final refineCheckpointProvider = FutureProvider.autoDispose.family<RefineCheckpoint?, String>(
  (ref, id) => ref.watch(repoProvider).refineCheckpoint(id),
);

enum SaveResult { saved, refining, discarded }

/// Keep the defaults from recording start through saving and automatic refinement.
typedef RecordingDefaults = ({AudioPolicy audioPolicy, bool autoRefine});

/// Long-running jobs that outlive a page: refinement, audio policy, summaries.
class Jobs {
  Jobs(this.ref, {this.waitToRetry}) {
    ref.onDispose(() {
      for (final job in _runs.values) {
        job.control.stop();
      }
    });
  }
  final Ref ref;
  final Future<void> Function(Duration)? waitToRetry;
  int _running = 0;

  bool get busy => _running > 0;

  Future<T> _track<T>(Future<T> Function() work) async {
    _running++;
    try {
      return await work();
    } finally {
      _running--;
    }
  }

  Repo get _repo => ref.read(repoProvider);
  AppSettings get _settings => ref.read(settingsProvider);

  GeminiClient _client() {
    final c = ref.read(geminiProvider);
    if (c == null) throw StateError(tr('Add a Gemini API key under Settings → Models and API key first'));
    return c;
  }

  AudioPolicy policyFor(Project? project, {AudioPolicy? fallback}) =>
      project?.audioPolicy == null ? fallback ?? _settings.audioPolicy : parsePolicy(project!.audioPolicy);

  /// A text-only save without words needs an explicit decision about the only copy.
  Future<SaveResult?> saveRecording(
    String id, {
    required String? projectId,
    required String title,
    required Future<bool?> Function() keepAudioIfEmpty,
    bool incomplete = false,
    RecordingDefaults? defaults,
  }) => _track(() async {
    final defaultPolicy = defaults?.audioPolicy ?? _settings.audioPolicy;
    final autoRefine = defaults?.autoRefine ?? _settings.autoRefine;
    final project = projectId == null ? null : await _repo.project(projectId);
    final policy = policyFor(project, fallback: defaultPolicy);
    final rec = await _repo.recording(id);
    if (rec == null || rec.deleted) return null;
    var deleteAudio = false;
    if (policy == AudioPolicy.none) {
      deleteAudio = (await _repo.bestTranscript(id))?.plainText.trim().isNotEmpty ?? false;
      if (!deleteAudio || incomplete) {
        final keep = await keepAudioIfEmpty();
        if (keep == null) return null;
        if (!keep && !deleteAudio) {
          await _repo.deleteRecording(id);
          return SaveResult.discarded;
        }
        deleteAudio = !keep;
      }
    }
    final changes = RecordingsCompanion(projectId: Value(projectId), title: Value(title));
    // Drafts are closed for input after stop. Only a recording with drafts
    // needs to atomically publish the notes and update its metadata.
    if ((await _repo.recordingNoteDrafts(id)).isEmpty) {
      await _repo.updateRecording(id, changes);
    } else {
      await _repo.saveRecordingNoteDrafts(id, changes: changes);
    }
    if (deleteAudio) await _repo.deleteAudio(rec);
    if (policy != AudioPolicy.none && autoRefine && _settings.hasGemini) {
      unawaited(refine(id, defaultPolicy: defaultPolicy).catchError((_) {}));
      return SaveResult.refining;
    }
    return SaveResult.saved;
  });

  /// Converts an audio or video file into a recording of [projectId] (null: unfiled) and transcribes it.
  /// The user's file is left untouched; the app keeps its own 16 kHz copy for refining.
  Future<String> importAudio(XFile file, {String? projectId}) => _track(() async {
    final defaultPolicy = _settings.audioPolicy;
    final audio = ref.read(audioStoreProvider);
    final id = newId();
    final sink = await audio.create(id);
    try {
      final bytes = await decodeInto(file, sink).whenComplete(sink.close);
      final durationMs = bytes ~/ bytesPerMs;
      if (durationMs < 500) throw StateError(tr('No audio found in this file'));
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
    } catch (_) {
      // No row owns this copy. Never delete the source or a committed recording on refinement failure.
      await audio.delete(sink.ref).catchError((_) {});
      rethrow;
    }
    // Imports have no live transcript. Keep the copy until transcription succeeds.
    if (_settings.hasGemini) unawaited(refine(id, defaultPolicy: defaultPolicy).catchError((_) {}));
    return id;
  });

  final _runs = <String, ({RefineControl control, Future<void> done})>{};

  void stopRefinement(String id) {
    if (ref.read(refinementsProvider)[id]?.stage != RefineStage.saving) {
      _runs[id]?.control.stop();
    }
  }

  Future<void> refine(String recordingId, {AudioPolicy? defaultPolicy}) {
    final current = _runs[recordingId];
    if (current != null) return current.done;
    final control = RefineControl();
    final progress = ref.read(refinementsProvider.notifier);
    final done = _track(() async {
      try {
        await _refine(recordingId, defaultPolicy ?? _settings.audioPolicy, control, progress);
      } finally {
        _runs.remove(recordingId);
        if (ref.mounted) {
          ref.invalidate(refineCheckpointProvider(recordingId));
          progress.set(recordingId, null);
        }
      }
    });
    _runs[recordingId] = (control: control, done: done);
    progress.set(recordingId, const RefineProgress());
    return done;
  }

  Future<void> _refine(String recordingId, AudioPolicy fallback, RefineControl control, Refinements progress) async {
    final repo = _repo;
    final audio = ref.read(audioStoreProvider);
    final rec = await repo.recording(recordingId);
    StateError missingAudio() => StateError(tr('The audio for this recording is no longer on this device, so it cannot be refined'));
    if (rec == null || rec.deleted || !await audio.exists(rec.audioPath)) throw missingAudio();
    final path = rec.audioPath!;
    var removed = false;
    final subscription = repo.watchRecording(recordingId).listen((updated) {
      if (updated == null || updated.deleted || updated.audioPath != path) {
        removed = true;
        control.stop();
      }
    });
    try {
      await repo.updateRecording(recordingId, const RecordingsCompanion(refineStatus: Value('running'), refineError: Value('')));
      control.check();
      final project = rec.projectId == null ? null : await repo.project(rec.projectId!);
      final client = _client();
      final settings = _settings;
      final model = settings.refineModel;
      final languages = refineLanguages(project, settings);
      final vocabulary = vocabularyOf(project);
      final chunkMs = Refiner.chunkSize(kIsWeb).inMilliseconds;
      final pcm = await audio.readPcm(path);
      control.check();
      final saved = await repo.refineCheckpoint(recordingId);
      final resume = saved != null && saved.matches(
        audioPath: path,
        pcmBytes: pcm.length,
        chunkMs: chunkMs,
        model: model,
        languageCodes: languages,
        vocabulary: vocabulary,
      );
      final modelsUsed = <String>{if (resume) ...saved.modelsUsed};
      Future<void> checkpoint(int done, List<Segment> segments) => repo.saveRefineCheckpoint(
        recordingId,
        RefineCheckpoint(
          audioPath: path,
          pcmBytes: pcm.length,
          chunkMs: chunkMs,
          model: model,
          modelsUsed: modelsUsed.toList(),
          languageCodes: languages,
          vocabulary: vocabulary,
          completed: done,
          segments: segments,
        ),
      );

      control.check();
      if (!resume) await checkpoint(0, const []);
      final refiner = Refiner(client, model: model, fallbackModel: settings.refineFallbackModel, waitToRetry: waitToRetry);
      final segs = await refiner.refine(
        pcm,
        inline: kIsWeb,
        languageCodes: languages,
        vocabulary: vocabulary,
        completed: resume ? saved.completed : 0,
        previous: resume ? saved.segments : const [],
        onModelUsed: modelsUsed.add,
        onCheckpoint: checkpoint,
        onProgress: (value) => progress.set(recordingId, value),
        beforeAttempt: () async {
          // Never retry against a closed client or send deleted audio from memory.
          if (client != _client()) throw StateError(tr('The API key changed. Please resume refinement.'));
          if (!await audio.exists(path)) throw missingAudio();
        },
        control: control,
      );
      if (!segs.any((s) => s.text.trim().isNotEmpty)) {
        await repo.clearRefineCheckpoint(recordingId);
        throw GeminiException(tr('Transcription returned no text. The audio was kept so you can retry.'));
      }
      final voices = ref.read(voiceServiceProvider);
      VoiceIdentification? identify;
      var voiceFailed = false;
      try {
        identify = await voices.prepareRefinement(recordingId, segs, pcm, stopped: () => control.stopped);
      } catch (_) {
        // Voice identification is optional. A model failure must never block
        // publication or change the recording's audio retention policy.
        voiceFailed = true;
      }
      control.check();
      await repo.finishRefinement(
        recordingId: recordingId, audioPath: path, model: modelsUsed.join(' + '), segments: segs,
        fallbackLanguage: languages.length == 1 ? languages.single : null,
        identify: identify, voiceFailed: voiceFailed,
      );
    } catch (e) {
      if (!ref.mounted) rethrow;
      final stopped = control.stopped && !removed;
      final error = removed ? missingAudio() : e;
      final latest = await repo.recording(recordingId);
      if (latest != null && !latest.deleted) {
        await repo.updateRecording(recordingId, RecordingsCompanion(
          refineStatus: Value(stopped ? 'stopped' : 'failed'),
          refineError: Value(stopped ? '' : '$error'),
        ));
      }
      if (stopped) throw const RefineStopped();
      if (removed) throw error;
      rethrow;
    } finally {
      await subscription.cancel();
    }
    // A recording can move between projects while the transcription runs.
    final saved = await repo.recording(recordingId);
    if (saved == null || saved.deleted || saved.audioPath != path) return;
    final target = saved.projectId == null ? null : await repo.project(saved.projectId!);
    if (policyFor(target, fallback: fallback) != AudioPolicy.keep) await repo.deleteAudio(saved);
  }

  Future<String> buildSummaryPrompt({
    required String? projectId,
    required List<String> recordingIds,
    required String templateId,
    String extra = '',
  }) async => (await _summaryInput(
    projectId: projectId, recordingIds: recordingIds, templateId: templateId, extra: extra,
  )).prompt;

  Future<SummaryInput> _summaryInput({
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
      sources.add(SourceRecording(r, t == null ? const [] : Segment.decodeList(t.segments),
          await _repo.recordingNotes(r.id)));
    }
    final instructions = [
      templateById(templateId).instructions,
      if ((project?.summaryPrompt ?? '').trim().isNotEmpty) project!.summaryPrompt.trim(),
      if (extra.trim().isNotEmpty) extra.trim(),
    ].join('\n');
    return SummaryInput(buildPrompt(
      project: project,
      memory: memory,
      instructions: instructions,
      sources: sources,
      speakerNames: speakerNames(project),
      people: await _repo.voiceNames(),
    ), sources);
  }

  Future<String> createSummary({
    required String? projectId,
    required List<String> recordingIds,
    required String templateId,
    required GeminiControl control,
    RetryProgress? onProgress,
    void Function()? onSaving,
    String extra = '',
    Summary? replacing,
  }) => _track(() async {
    control.check();
    final repo = _repo;
    final client = _client();
    final settings = _settings;
    final models = GeminiModels(settings.summaryModel, settings.summaryFallbackModel);
    final language = Lang.decode(replacing?.language) ?? Lang(L10n.code, L10n.name);
    StateError missingSource() => StateError(tr('A recording or its project was deleted. Summary generation stopped.'));
    final input = await _summaryInput(
      projectId: projectId,
      recordingIds: recordingIds,
      templateId: templateId,
      extra: extra,
    );
    control.check();
    final unregister = ref.onDispose(control.stop);
    final result = await control.run(
      (model, abort) {
        if (client != _client()) throw StateError(tr('The API key changed. Please generate the summary again.'));
        return summarize(client, model: model, prompt: input.prompt, noteRefs: input.refs,
            language: language.name, abortTrigger: abort);
      },
      models: models,
      beforeAttempt: () async {
        if (!await repo.summarySourcesExist(projectId, recordingIds)) throw missingSource();
      },
      waitToRetry: waitToRetry,
      onProgress: onProgress,
    ).whenComplete(unregister);
    // Only the model call is retried. Publish its result and actions once.
    control.check();
    onSaving?.call();
    final c = result.content;
    final id = await repo.saveGeneratedSummary(
      projectId: projectId,
      recordingIds: recordingIds,
      title: c.title.isEmpty ? tr('Summary') : c.title,
      content: c,
      model: models.current,
      prompt: input.prompt,
      noteVersions: input.versions,
      suggestions: result.suggestions,
      replacing: replacing,
      language: (result.language ?? language).encode(),
      labels: result.labels,
    );
    if (id == null) throw missingSource();
    return id;
  });

  /// This request has no publishing side effects. The editor rechecks the
  /// sources inside its save transaction, after the user reviews the diff.
  Future<({String markdown, SummaryInput input})> previewNoteUpdate(
    Summary summary, String markdown, GeminiControl control, {RetryProgress? onProgress}
  ) => _track(() async {
    final repo = _repo;
    final client = _client();
    final ids = (jsonDecode(summary.recordingIds) as List).cast<String>();
    final input = await _summaryInput(projectId: summary.projectId, recordingIds: ids, templateId: 'general');
    final unregister = ref.onDispose(control.stop);
    try {
      final proposal = await control.run(
        (model, abort) => proposeSummaryUpdate(client, model: model, input: input, summary: summary,
            markdown: markdown, abort: abort),
        models: GeminiModels(_settings.summaryModel, _settings.summaryFallbackModel),
        waitToRetry: waitToRetry,
        onProgress: onProgress,
        beforeAttempt: () async {
          if (client != _client()) throw StateError(tr('The API key changed. Please generate the summary again.'));
          if (!await repo.summarySourcesExist(summary.projectId, ids)) {
            throw StateError(tr('A recording or its project was deleted. Summary generation stopped.'));
          }
        },
      );
      return (markdown: proposal, input: input);
    } finally {
      unregister();
    }
  });

  Future<void> validateNoteUpdate(Summary summary, SummaryInput input) async {
    final ids = (jsonDecode(summary.recordingIds) as List).cast<String>();
    final next = await _summaryInput(projectId: summary.projectId, recordingIds: ids, templateId: 'general');
    if (input.prompt != next.prompt || jsonEncode(input.versions) != jsonEncode(next.versions) ||
        !await _repo.summarySourcesExist(summary.projectId, ids)) {
      throw StateError(tr('The notes or transcript changed. Review a new preview before saving.'));
    }
  }

  /// Closes recordings that were still open when the app last quit.
  /// Note drafts remain local for explicit review on the recording page.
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

final allProjectsProvider = StreamProvider<List<Project>>(
  (ref) => ref.watch(repoProvider).watchProjects(includeArchived: true),
);
final projectActivityProvider = StreamProvider<Map<String, ProjectActivity>>(
  (ref) => ref.watch(repoProvider).watchProjectActivity(),
);

// Keep archived projects in the ordering so restoring one preserves its place.
final orderedProjectsProvider = Provider<List<Project>>((ref) {
  final projects = [...?ref.watch(allProjectsProvider).value];
  final (sort, order) = ref.watch(settingsProvider.select((s) => (s.projectSort, s.projectOrder)));
  final activity = sort == ProjectSort.updated ? ref.watch(projectActivityProvider).value : null;
  final ranks = {for (final (i, id) in order.indexed) id: i};
  int rank(Project p) => switch (sort) {
    ProjectSort.manual => ranks[p.id] ?? order.length,
    ProjectSort.updated => -(activity?[p.id]?.updatedAt ?? p.updatedAt),
    ProjectSort.newest => -p.createdAt,
    ProjectSort.oldest => p.createdAt,
  };
  projects.sort((a, b) {
    final byRank = rank(a).compareTo(rank(b));
    if (byRank != 0) return byRank;
    final byDate = a.createdAt.compareTo(b.createdAt);
    return byDate != 0 ? byDate : a.id.compareTo(b.id);
  });
  return projects;
});

// Keep the underlying sort intact so unstarred projects return to their usual place.
final projectGroupsProvider = Provider<({List<Project> starred, List<Project> others})>((ref) {
  final ordered = ref.watch(orderedProjectsProvider);
  final ids = ref.watch(settingsProvider.select((s) => s.starredProjectIds));
  final visible = {for (final p in ordered) if (!p.archived) p.id: p};
  final starred = [for (final id in ids) ?visible.remove(id)];
  return (starred: starred, others: visible.values.toList());
});

final projectsProvider = Provider<List<Project>>((ref) {
  final groups = ref.watch(projectGroupsProvider);
  return [...groups.starred, ...groups.others];
});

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
final refinedLanguagesProvider = StreamProvider.autoDispose.family<List<String>, String>(
  (ref, id) => ref.watch(repoProvider).watchRefinedLanguages(id),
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

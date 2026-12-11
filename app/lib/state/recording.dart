import 'dart:async';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../ai/live_transcriber.dart';
import '../ai/translator.dart';
import '../audio/audio_store.dart';
import '../audio/mic.dart';
import '../core/format.dart';
import '../core/lang.dart';
import '../core/models.dart';
import '../data/database.dart';
import '../data/repo.dart';
import '../l10n/l10n.dart';
import '../settings/settings.dart';
import 'services.dart';

enum RecStatus { idle, starting, recording, paused, stopping }

class RecState {
  const RecState({
    this.status = RecStatus.idle,
    this.recordingId,
    this.projectId,
    this.startedAt = 0,
    this.elapsedMs = 0,
    this.levels = const [],
    this.segments = const [],
    this.interim = '',
    this.marks = const [],
    this.translate = false,
    this.translateTo = 'en|English',
    this.problem,
  });

  final RecStatus status;
  final String? recordingId;
  final String? projectId;
  final int startedAt;
  final int elapsedMs;
  final List<double> levels;
  final List<Segment> segments;
  final String interim;
  final List<Mark> marks;
  final bool translate;
  final String translateTo;
  final String? problem;

  bool get active => status != RecStatus.idle;

  RecState copyWith({
    RecStatus? status,
    String? recordingId,
    String? projectId,
    int? startedAt,
    int? elapsedMs,
    List<double>? levels,
    List<Segment>? segments,
    String? interim,
    List<Mark>? marks,
    bool? translate,
    String? translateTo,
    String? Function()? problem,
  }) => RecState(
    status: status ?? this.status,
    recordingId: recordingId ?? this.recordingId,
    projectId: projectId ?? this.projectId,
    startedAt: startedAt ?? this.startedAt,
    elapsedMs: elapsedMs ?? this.elapsedMs,
    levels: levels ?? this.levels,
    segments: segments ?? this.segments,
    interim: interim ?? this.interim,
    marks: marks ?? this.marks,
    translate: translate ?? this.translate,
    translateTo: translateTo ?? this.translateTo,
    problem: problem == null ? this.problem : problem(),
  );
}

class RecordingController extends Notifier<RecState> {
  Mic? _mic;
  AudioSink? _wav;
  LiveTranscriber? _stt;
  LiveTranslator? _translator;
  Future<void> _writes = Future.value();
  Timer? _saveTimer;
  String _transcriptId = '';

  @override
  RecState build() => const RecState();

  Repo get _repo => ref.read(repoProvider);

  /// Starts recording. [projectId] is where the recording will be saved by default.
  Future<void> start({String? projectId}) async {
    if (state.active) return;
    final settings = ref.read(settingsProvider);
    state = RecState(
      status: RecStatus.starting,
      projectId: projectId,
      translate: settings.liveTranslate,
      translateTo: settings.translateTo,
    );
    try {
      final mic = Mic(settings.audioSource);
      if (!await mic.hasPermission()) {
        throw StateError(tr('No microphone access. Allow MeetingSummary to use the microphone in system settings.'));
      }
      final project = projectId == null ? null : await _repo.project(projectId);
      final id = newId();
      final sink = await ref.read(audioStoreProvider).create(id);
      final now = DateTime.now();
      await _repo.insertRecording(RecordingsCompanion.insert(
        id: id,
        projectId: Value(projectId),
        title: tr('Untitled recording {0}', ['${two(now.month)}-${two(now.day)} ${hm(now)}']),
        startedAt: now.millisecondsSinceEpoch,
        device: Value(kIsWeb ? 'web' : defaultTargetPlatform.name),
        audioPath: Value(sink.ref),
        createdAt: now.millisecondsSinceEpoch,
        updatedAt: now.millisecondsSinceEpoch,
      ));
      _transcriptId = newId();
      _wav = sink;
      _mic = mic;

      final client = ref.read(geminiProvider);
      if (client != null) {
        final langs = decodeLangs(project?.languageCodes ?? '').map((l) => l.code).toList();
        if (langs.isEmpty) langs.addAll(settings.languages.map((l) => l.code));
        _stt = LiveTranscriber(
          apiKey: settings.geminiKey.trim(),
          model: settings.liveModel,
          languageCodes: langs,
          vocabulary: vocabularyOf(project),
          onInterim: (t) => state = state.copyWith(interim: t),
          onFinal: _onFinal,
          onStatus: (problem) => state = state.copyWith(problem: () => problem),
        );
        _translator = LiveTranslator(
          client,
          model: settings.translateModel,
          target: project?.translateTo ?? settings.translateTo,
        );
        unawaited(_stt!.start());
      }

      state = state.copyWith(
        status: RecStatus.recording,
        recordingId: id,
        startedAt: now.millisecondsSinceEpoch,
        translateTo: _translator?.target ?? settings.translateTo,
        problem: () => client == null ? tr('No Gemini API key: recording audio only, no transcript') : null,
      );

      await mic.start(onFrame: _onFrame, onLevel: _onLevel);
    } catch (e) {
      final id = state.recordingId;
      await _teardown();
      if (id != null) await _repo.deleteRecording(id);
      state = RecState(problem: e is StateError ? e.message : tr('Could not start recording: {0}', [e]));
      rethrow;
    }
  }

  void _onFrame(Uint8List frame) {
    if (state.status != RecStatus.recording) return;
    final wav = _wav;
    if (wav != null) _writes = _writes.then((_) => wav.add(frame));
    _stt?.addAudio(frame, 100);
    state = state.copyWith(elapsedMs: state.elapsedMs + 100);
  }

  void _onLevel(double level) {
    final lv = [...state.levels, level];
    if (lv.length > 72) lv.removeRange(0, lv.length - 72);
    state = state.copyWith(levels: lv);
  }

  void _onFinal(String text, int startMs, int endMs) {
    final seg = Segment(startMs: startMs, endMs: endMs, text: text);
    state = state.copyWith(segments: [...state.segments, seg]);
    if (state.translate) {
      _translator?.translate(text, (tr) {
        seg.translation = tr;
        state = state.copyWith(segments: List.of(state.segments));
        _scheduleSave();
      });
    }
    _scheduleSave();
  }

  void _scheduleSave() {
    _saveTimer?.cancel();
    _saveTimer = Timer(const Duration(seconds: 2), _saveTranscript);
  }

  Future<void> _saveTranscript() async {
    final id = state.recordingId;
    if (id == null) return;
    final settings = ref.read(settingsProvider);
    await _repo.saveTranscript(
      id: _transcriptId,
      recordingId: id,
      kind: 'live',
      model: settings.liveModel,
      segments: Segment.encodeList(state.segments),
      plainText: state.segments.map((s) => s.text).join('\n'),
    );
  }

  void setTranslate(bool on, {String? target}) {
    if (target != null) _translator?.target = target;
    state = state.copyWith(translate: on, translateTo: target);
  }

  void mark([String note = '']) {
    if (!state.active) return;
    state = state.copyWith(marks: [...state.marks, Mark(state.elapsedMs, note)]);
  }

  Future<void> pause() async {
    if (state.status != RecStatus.recording) return;
    await _mic?.pause();
    state = state.copyWith(status: RecStatus.paused);
  }

  Future<void> resume() async {
    if (state.status != RecStatus.paused) return;
    await _mic?.resume();
    state = state.copyWith(status: RecStatus.recording);
  }

  /// Stops and finalises the recording; returns its id for the save dialog.
  Future<String?> stop() async {
    final id = state.recordingId;
    if (id == null) return null;
    state = state.copyWith(status: RecStatus.stopping);
    await _mic?.stop();
    await _writes;
    final durationMs = state.elapsedMs;
    await _wav?.close();
    _wav = null;
    await _stt?.finish();
    _saveTimer?.cancel();
    await _saveTranscript();
    await _repo.updateRecording(id, RecordingsCompanion(
      endedAt: Value(DateTime.now().millisecondsSinceEpoch),
      durationMs: Value(durationMs),
      marks: Value(Mark.encodeList(state.marks)),
    ));
    await _teardown();
    state = const RecState();
    return id;
  }

  Future<void> _teardown() async {
    _saveTimer?.cancel();
    await _stt?.finish();
    _stt = null;
    _translator = null;
    await _mic?.dispose();
    _mic = null;
    if (_wav != null) {
      await _wav!.close();
      _wav = null;
    }
  }
}

final recordingControllerProvider =
    NotifierProvider<RecordingController, RecState>(RecordingController.new);

/// Saves a stopped recording into a project (or the unfiled inbox) and starts post-processing.
Future<void> saveRecording(Repo repo, Jobs jobs, String id, {required String? projectId, required String title}) async {
  await repo.updateRecording(id, RecordingsCompanion(projectId: Value(projectId), title: Value(title)));
  unawaited(jobs.afterSave(id).catchError((_) {}));
}

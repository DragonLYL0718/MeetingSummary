import 'dart:async';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../ai/live_transcriber.dart';
import '../ai/system_live.dart';
import '../ai/translator.dart';
import '../audio/audio_store.dart';
import '../audio/mic.dart';
import '../core/format.dart';
import '../core/lang.dart';
import '../core/models.dart';
import '../data/database.dart';
import '../data/repo.dart';
import '../l10n/l10n.dart';
import '../local/live.dart';
import '../local/packs.dart';
import '../local/runtime.dart';
import '../settings/settings.dart';
import 'services.dart';
import 'voices.dart';

enum RecStatus { idle, starting, recording, paused, stopping }

class RecState {
  const RecState({
    this.status = RecStatus.idle,
    this.recordingId,
    this.projectId,
    this.defaults,
    this.startedAt = 0,
    this.elapsedMs = 0,
    this.levels = const [],
    this.segments = const [],
    this.interim = '',
    this.marks = const [],
    this.liveModel = '',
    this.usingLiveFallback = false,
    this.translationFallback,
    this.languages = const [],
    this.systemTranslation = false,
    this.localTranscription = false,
    this.localTranslation = false,
    this.localSource,
    this.localStartMs,
    this.translationProblem,
    this.translate = false,
    this.translateTo = 'en|English',
    this.problem,
    this.captureProblem,
  });

  final RecStatus status;
  final String? recordingId;
  final String? projectId;
  final RecordingDefaults? defaults;
  final int startedAt;
  final int elapsedMs;
  final List<double> levels;
  final List<Segment> segments;
  final String interim;
  final List<Mark> marks;
  final String liveModel;
  final bool usingLiveFallback;
  final String? translationFallback;
  final List<Lang> languages;
  final bool systemTranslation;
  final bool localTranscription;
  final bool localTranslation;
  final Lang? localSource;
  final int? localStartMs;
  final String? translationProblem;
  final bool translate;
  final String translateTo;
  final String? problem;
  final String? captureProblem;

  bool get active => status != RecStatus.idle;
  bool get systemTranscription => liveModel == SystemTranscriber.model;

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
    String? liveModel,
    bool? usingLiveFallback,
    String? translationFallback,
    List<Lang>? languages,
    Lang? localSource,
    int? localStartMs,
    String? Function()? translationProblem,
    bool? translate,
    String? translateTo,
    String? Function()? problem,
    String? Function()? captureProblem,
  }) => RecState(
    status: status ?? this.status,
    recordingId: recordingId ?? this.recordingId,
    projectId: projectId ?? this.projectId,
    defaults: defaults,
    startedAt: startedAt ?? this.startedAt,
    elapsedMs: elapsedMs ?? this.elapsedMs,
    levels: levels ?? this.levels,
    segments: segments ?? this.segments,
    interim: interim ?? this.interim,
    marks: marks ?? this.marks,
    liveModel: liveModel ?? this.liveModel,
    usingLiveFallback: usingLiveFallback ?? this.usingLiveFallback,
    translationFallback: translationFallback ?? this.translationFallback,
    languages: languages ?? this.languages,
    systemTranslation: systemTranslation,
    localTranscription: localTranscription,
    localTranslation: localTranslation,
    localSource: localSource ?? this.localSource,
    localStartMs: localStartMs ?? this.localStartMs,
    translationProblem: translationProblem == null ? this.translationProblem : translationProblem(),
    translate: translate ?? this.translate,
    translateTo: translateTo ?? this.translateTo,
    problem: problem == null ? this.problem : problem(),
    captureProblem: captureProblem == null ? this.captureProblem : captureProblem(),
  );
}

class RecordingController extends Notifier<RecState> {
  Mic? _mic;
  AudioSink? _wav;
  Transcriber? _stt;
  LiveTranslator? _translator;
  LocalTranslation? _local;
  bool lastIncomplete = false;
  bool lastTranslationIncomplete = false;
  bool lastHasText = false;
  Future<void> _writes = Future.value();
  Timer? _saveTimer;
  String _transcriptId = '';
  final _transcriptModels = <String>{};
  int _captureVersion = 0;

  @override
  RecState build() {
    ref.onDispose(() {
      final stt = _stt;
      if (stt is LocalTranscriber) stt.close();
      _local?.dispose();
    });
    return const RecState();
  }

  Repo get _repo => ref.read(repoProvider);

  /// Starts recording. [projectId] is where the recording will be saved by default.
  Future<void> start({String? projectId}) async {
    if (state.active) return;
    lastIncomplete = false;
    lastTranslationIncomplete = false;
    lastHasText = false;
    final settings = ref.read(settingsProvider);
    state = RecState(
      status: RecStatus.starting,
      projectId: projectId,
      defaults: (audioPolicy: settings.audioPolicy, autoRefine: settings.autoRefine),
      liveModel: settings.systemTranscription ? SystemTranscriber.model : settings.localTranscription ? 'vosk' : settings.liveModel,
      systemTranslation: settings.systemTranslation,
      localTranscription: settings.localTranscription,
      localTranslation: settings.localTranslation,
      translate: settings.liveTranslate,
      translateTo: settings.translateTo,
    );
    try {
      final mic = Mic(settings.audioSource);
      _mic = mic;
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
      _transcriptModels.clear();
      _wav = sink;

      final configured = transcriptionLanguages(project, settings);
      final localSource = settings.localSource(projectId, configured,
          hasProjectLanguage: (project?.languageCodes ?? '').isNotEmpty);
      final languages = settings.localTranscription ? <Lang>[?localSource] : configured;
      final vocabulary = vocabularyOf(project);
      void interim(String text) => state = state.copyWith(interim: text);
      void status(String? problem) => state = state.copyWith(problem: () => problem);

      PackState catalog() => ref.read(localPacksProvider);
      if (settings.localTranscription) {
        _stt = LocalTranscriber(
          source: localSource?.code ?? '',
          catalog: catalog,
          create: ref.read(localRuntimeProvider),
          onInterim: interim,
          onFinal: _onFinal,
          onStatus: status,
          onStart: (offset, model) {
            if (ref.mounted && state.recordingId == id) {
              state = state.copyWith(localStartMs: offset, liveModel: model);
            }
          },
        );
      } else if (settings.systemTranscription) {
        _stt = SystemTranscriber(
          language: languages.firstOrNull?.code,
          vocabulary: vocabulary,
          onInterim: interim,
          onFinal: _onFinal,
          onStatus: status,
        );
      } else if (settings.hasGemini) {
        _stt = LiveTranscriber(
          apiKey: settings.geminiKey.trim(),
          model: settings.liveModel,
          fallbackModel: settings.liveFallbackModel,
          onModelChanged: (model) => state = state.copyWith(liveModel: model, usingLiveFallback: true),
          languageCodes: languages.map((l) => l.code).toList(),
          vocabulary: vocabulary,
          onInterim: interim,
          onFinal: _onFinal,
          onStatus: status,
        );
      }

      if (settings.localTranslation) {
        _local = LocalTranslation(localSource?.code ?? '', catalog, ref.read(localRuntimeProvider));
        _translator = LiveTranslator(
          _local!.translate,
          reportBacklog: true,
          onStatus: (problem) => state = state.copyWith(translationProblem: () => problem),
        );
      } else if (settings.systemTranslation) {
        final source = settings.systemTranscription || languages.length == 1 ? languages.firstOrNull?.code : null;
        _translator = LiveTranslator(
          (text, target) => translateOnDevice(text, source, target.code),
          onStatus: (problem) => state = state.copyWith(translationProblem: () => problem),
        );
      } else if (settings.hasGemini) {
        final client = ref.read(geminiProvider);
        if (client != null) {
          _translator = LiveTranslator.gemini(
            client,
            model: settings.translateModel,
            fallbackModel: settings.translateFallbackModel,
            onModelChanged: (model) => state = state.copyWith(translationFallback: model),
            onStatus: (problem) => state = state.copyWith(translationProblem: () => problem),
          );
        }
      }

      state = state.copyWith(
        recordingId: id,
        startedAt: now.millisecondsSinceEpoch,
        languages: languages,
        localSource: localSource,
        translateTo: project?.translateTo ?? settings.translateTo,
        problem: () => _stt == null ? tr('No Gemini API key: recording audio only, no transcript') : null,
        translationProblem: () => _stt != null && _translator == null ? tr('Live translation with Gemini needs an API key.') : null,
      );

      unawaited(_stt?.start());
      await mic.start(onFrame: _onFrame, onLevel: _onLevel, onCaptureChange: _captureChanged);
      if (state.status == RecStatus.starting) state = state.copyWith(status: RecStatus.recording);
    } catch (e) {
      final id = state.recordingId;
      await _teardown();
      if (id != null) await _repo.deleteRecording(id);
      state = RecState(problem: e is StateError ? e.message : tr('Could not start recording: {0}', [e]));
      rethrow;
    }
  }

  void _captureChanged({required bool paused, required bool disconnected}) {
    if (!ref.mounted || !state.active || state.status == RecStatus.stopping) return;
    _captureVersion++;
    if (paused) ref.read(liveVoiceProvider.notifier).reset();
    state = state.copyWith(
      status: paused ? RecStatus.paused : RecStatus.recording,
      captureProblem: () => disconnected ? tr('Microphone disconnected. Resume recording or save what you have.') : null,
    );
  }

  void _onFrame(Uint8List frame) {
    if (state.status != RecStatus.recording) return;
    final wav = _wav;
    if (wav != null) _writes = _writes.then((_) => wav.add(frame));
    _stt?.addAudio(frame, 100);
    ref.read(liveVoiceProvider.notifier).add(frame, state.projectId);
    state = state.copyWith(elapsedMs: state.elapsedMs + 100);
  }

  void _onLevel(double level) {
    final lv = [...state.levels, level];
    if (lv.length > 72) lv.removeRange(0, lv.length - 72);
    state = state.copyWith(levels: lv);
  }

  void _onFinal(String text, int startMs, int endMs) {
    _transcriptModels.add(state.liveModel);
    final seg = Segment(startMs: startMs, endMs: endMs, text: text);
    state = state.copyWith(segments: [...state.segments, seg]);
    final target = Lang.decode(state.translateTo)?.code ?? 'en';
    final local = state.translate ? _local?.route(target) : null;
    if (local != null && (!local.translationSupported || local.missing.isNotEmpty)) {
      lastTranslationIncomplete = true;
    } else if (state.translate && (local == null || local.packs.isNotEmpty)) {
      final recordingId = state.recordingId;
      _translator?.translate(text, state.translateTo, (tr) {
        if (!ref.mounted || state.recordingId != recordingId) return;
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
    await _repo.saveTranscript(
      id: _transcriptId,
      recordingId: id,
      kind: 'live',
      model: _transcriptModels.isEmpty ? state.liveModel : _transcriptModels.join(' + '),
      segments: Segment.encodeList(state.segments),
      plainText: state.segments.map((s) => s.text).join('\n'),
    );
  }

  void setTranslate(bool on, {String? target}) {
    state = state.copyWith(translate: on, translateTo: target);
  }

  void mark([String note = '']) {
    if (!state.active) return;
    state = state.copyWith(marks: [...state.marks, Mark(state.elapsedMs, note)]);
  }

  Future<void> pause() async {
    if (state.status != RecStatus.recording) return;
    final version = _captureVersion;
    await _mic?.pause();
    if (version == _captureVersion && state.status == RecStatus.recording) {
      _captureChanged(paused: true, disconnected: false);
    }
  }

  Future<void> resume() async {
    if (state.status != RecStatus.paused) return;
    // A disconnect can arrive before the platform call completes successfully.
    final version = _captureVersion;
    try {
      await _mic?.resume();
      if (version == _captureVersion && state.status == RecStatus.paused) {
        _captureChanged(paused: false, disconnected: false);
      }
    } catch (_) {
      if (version == _captureVersion && state.status == RecStatus.paused) {
        state = state.copyWith(captureProblem: () => tr('Could not resume the microphone. Check your audio input and try again.'));
      }
    }
  }

  /// Stops and finalises the recording; returns its id for the save dialog.
  Future<String?> stop() async {
    final id = state.recordingId;
    if (id == null) return null;
    state = state.copyWith(status: RecStatus.stopping);
    ref.read(liveVoiceProvider.notifier).reset();
    await _mic?.stop();
    await _writes;
    final durationMs = state.elapsedMs;
    await _wav?.close();
    _wav = null;
    await _finishCaptions();
    lastHasText = state.segments.any((s) => s.text.trim().isNotEmpty);
    _saveTimer?.cancel();
    await _saveTranscript();
    // Live captions have no per-word language tags. Only a single source
    // language is unambiguous, and system speech uses the first one.
    final source = state.systemTranscription || state.languages.length == 1 ? state.languages.firstOrNull : null;
    await _repo.updateRecording(id, RecordingsCompanion(
      endedAt: Value(DateTime.now().millisecondsSinceEpoch),
      durationMs: Value(durationMs),
      languages: Value(state.segments.isEmpty ? '' : speechLanguage(source?.code ?? '')),
      marks: Value(Mark.encodeList(state.marks)),
    ));
    await _teardown();
    state = const RecState();
    return id;
  }

  Future<void> _finishCaptions() async {
    final stt = _stt;
    await stt?.finish();
    if (stt is LocalTranscriber) lastIncomplete = stt.incomplete;
    _stt = null;
    if (_translator != null) {
      await _translator!.finish(wait: _local == null ? const Duration(seconds: 2) : const Duration(seconds: 8));
      if (_local != null && _translator!.incomplete) lastTranslationIncomplete = true;
      if (state.systemTranslation) await endSystemTranslation();
    }
    _translator = null;
    _local?.dispose();
    _local = null;
  }

  Future<void> _teardown() async {
    ref.read(liveVoiceProvider.notifier).reset();
    await _finishCaptions();
    _saveTimer?.cancel();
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

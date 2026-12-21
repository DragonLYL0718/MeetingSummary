import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../audio/voice_candidates.dart';
import '../audio/voice_encoder.dart';
import '../audio/voice_matching.dart';
import '../audio/wav.dart';
import '../core/models.dart';
import '../core/voice.dart';
import '../data/database.dart';
import '../data/repo.dart';
import '../data/voice_assignments.dart';
import '../data/voice_store.dart';
import '../l10n/l10n.dart';
import 'services.dart';

part 'voice_learning.dart';

const _options = 'voice:options';

class VoiceOptions {
  const VoiceOptions({
    this.enabled = false,
    this.live = true,
    this.autoName = true,
    this.learn = true,
    this.autoLearn = false,
  });
  final bool enabled, live, autoName, learn, autoLearn;

  VoiceOptions copyWith({bool? enabled, bool? live, bool? autoName, bool? learn, bool? autoLearn}) => VoiceOptions(
    enabled: enabled ?? this.enabled,
    live: live ?? this.live,
    autoName: autoName ?? this.autoName,
    learn: learn ?? this.learn,
    autoLearn: autoLearn ?? this.autoLearn,
  );

  static VoiceOptions decode(String? raw) {
    if (raw == null) return const VoiceOptions();
    final data = jsonDecode(raw) as Map;
    return VoiceOptions(
      enabled: data['enabled'] == true,
      live: data['live'] == true,
      autoName: data['autoName'] == true,
      learn: data['learn'] == true,
      autoLearn: data['autoLearn'] == true,
    );
  }
}

final voiceOptionsProvider = StreamProvider<VoiceOptions>(
  (ref) => ref.watch(repoProvider).watchLocalValue(_options).map(VoiceOptions.decode),
);
final voiceLibraryProvider = StreamProvider<VoiceLibrary>((ref) => ref.watch(repoProvider).watchVoices());
final voiceHintsProvider = StreamProvider.autoDispose.family<VoiceHints, String>(
  (ref, id) => ref.watch(repoProvider).watchLocalValue('voice:hints:$id').map(VoiceHints.decode),
);
final voiceServiceProvider = Provider<VoiceService>((ref) {
  final encoder = VoiceEncoder();
  ref.onDispose(encoder.dispose);
  return VoiceService(ref.watch(repoProvider), encoder.encode);
});

typedef Probes = Map<int, List<List<double>>>;

class VoiceService {
  VoiceService(this.repo, this.encode);
  final Repo repo;
  final Future<List<double>> Function(Uint8List pcm) encode;

  Future<void> saveOptions(VoiceOptions value) => repo.setKv(
    _options,
    jsonEncode({
      'enabled': value.enabled,
      'live': value.live,
      'autoName': value.autoName,
      'learn': value.learn,
      'autoLearn': value.autoLearn,
    }),
  );

  Future<VoiceOptions> options() async => VoiceOptions.decode(await repo.kv(_options));

  Future<List<double>> _vector(Uint8List pcm) async {
    if (!usableAudio(pcm)) throw StateError(tr('Choose a longer, clearer sample of one person speaking.'));
    try {
      final v = await encode(pcm);
      if (cosine(v, v) < 0.99) throw const FormatException();
      return v;
    } catch (_) {
      throw StateError(
        tr('Could not run the voice model. You can still name the speaker without saving a voiceprint.'),
      );
    }
  }

  Future<void> enroll(String personId, Uint8List pcm) async {
    final duration = pcm.length ~/ bytesPerMs;
    if (duration < 10000) throw StateError(tr('Choose a longer, clearer sample of one person speaking.'));
    final vectors = <List<double>>[];
    for (var start = 0; start + 2000 <= duration; start += 10000) {
      final part = excerpt(pcm, (startMs: start, endMs: min(start + 10000, duration)));
      if (usableAudio(part)) vectors.add(await _vector(part));
    }
    if (vectors.isEmpty) throw StateError(tr('Choose a longer, clearer sample of one person speaking.'));
    await repo.addVoiceSample(
      VoiceSample(
        id: newId(),
        personId: personId,
        model: voiceModelId,
        createdAt: nowMs(),
        endMs: duration,
        vector: List.generate(
          vectors.first.length,
          (i) => vectors.fold<double>(0, (n, v) => n + v[i]) / vectors.length,
        ),
      ),
    );
  }

  Future<VoiceSample> sampleFromRecording(String personId, String recordingId, VoiceClip clip) async {
    final r = await repo.recording(recordingId);
    if (r == null || r.deleted || !await repo.audio.exists(r.audioPath)) throw StateError(tr('Recording unavailable'));
    final pcm = await repo.audio.readPcm(r.audioPath!);
    if (clip.endMs * bytesPerMs > pcm.length) throw StateError(tr('Recording unavailable'));
    final v = await _vector(excerpt(pcm, clip));
    return VoiceSample(
      id: newId(),
      personId: personId,
      model: voiceModelId,
      createdAt: nowMs(),
      recordingId: r.id,
      vector: v,
      startMs: clip.startMs,
      endMs: clip.endMs,
    );
  }

  /// Read-only recognition never adds samples, even when learning is enabled.
  Future<Probes> analyze(List<Segment> segments, Uint8List pcm, {required bool Function() stopped}) async {
    if (!(await options()).enabled || (await repo.voices()).samples.isEmpty) return {};
    final groups = segments.map((s) => s.speakerGroup).whereType<int>().toSet();
    groups.removeAll(segments.where((s) => s.personId != null || s.rejected).map((s) => s.speakerGroup));
    final results = <int, List<List<double>>>{};
    for (final group in groups) {
      final clips = voiceClips(segments, group, pcm.length ~/ bytesPerMs);
      for (final clip in clips) {
        if (stopped()) return {};
        final part = excerpt(pcm, clip);
        if (!usableAudio(part)) continue;
        (results[group] ??= []).add(await _vector(part));
        if (results[group]!.length >= 3) break;
      }
    }
    return results;
  }

  /// Reuse timestamps and audio already on this device. Older transcripts
  /// may have project-wide names, which take precedence over new guesses.
  Future<bool> matchRemaining(Recording recording, Transcript transcript, {required bool Function() stopped}) async {
    if (transcript.kind != 'refined' || !await repo.audio.exists(recording.audioPath)) {
      throw StateError(tr('Recording unavailable'));
    }
    final id = recording.projectId;
    final segments = Segment.decodeList(transcript.segments);
    final unnamed = await _scopeUnnamed(segments, id);
    final pcm = await repo.audio.readPcm(recording.audioPath!);
    final probes = await analyze(segments, pcm, stopped: stopped);
    if (stopped()) return false;
    var matched = false;
    await repo.matchRemaining(
      recordingSnapshot: recording,
      transcript: transcript,
      segments: segments,
      identify: () async {
        final hints = await apply(probes, segments, id);
        for (final s in unnamed) {
          if (s.personId == null && !hints.containsKey(s.speakerGroup)) s.speakerGroup = null;
        }
        matched = hints.isNotEmpty || segments.any((s) => probes.containsKey(s.speakerGroup) && s.automatic);
        return hints;
      },
    );
    return matched;
  }

  /// Resolve again against the latest project, options and available samples
  /// at publication time. A deletion or lock during inference takes effect.
  Future<Map<int, String>> apply(Probes probes, List<Segment> segments, String? projectId) async {
    if (probes.isEmpty) return {};
    final settings = await options();
    if (!settings.enabled) return {};
    final lib = await repo.voices();
    final hints = <int, String>{};
    for (final entry in probes.entries) {
      final group = segments.where((s) => s.speakerGroup == entry.key);
      if (group.any((s) => s.rejected || (s.personId != null && !s.automatic))) continue;
      final match = matchVoice(lib, voiceModelId, entry.value, projectId);
      if (match == null) continue;
      if (settings.autoName && match.strong) {
        for (final s in group) {
          s.personId = match.person.id;
          s.automatic = true;
        }
      } else {
        hints[entry.key] = match.sampleId;
      }
    }
    return hints;
  }
}

/// A bounded three-second window on the existing recording stream. Live
/// captions have approximate timing, so these names stay provisional.
class LiveVoice extends Notifier<String?> {
  final _buffer = BytesBuilder(copy: false);
  int _generation = 0;
  bool _busy = false;

  @override
  String? build() {
    ref.watch(voiceOptionsProvider);
    ref.watch(voiceLibraryProvider);
    _generation++;
    _buffer.clear();
    return null;
  }

  void reset() {
    _generation++;
    _buffer.clear();
    state = null;
  }

  void add(Uint8List frame, String? projectId) {
    final options = ref.read(voiceOptionsProvider).value;
    if (options == null || !options.enabled || !options.live) return;
    final lib = ref.read(voiceLibraryProvider).value;
    if (lib == null || lib.samples.isEmpty) return;
    _buffer.add(frame);
    if (_buffer.length < 3000 * bytesPerMs) return;
    final pcm = _buffer.takeBytes();
    if (!usableAudio(pcm) || _busy) {
      reset();
      return;
    }
    _identify(pcm, projectId, lib);
  }

  Future<void> _identify(Uint8List pcm, String? projectId, VoiceLibrary lib) async {
    final generation = ++_generation;
    _busy = true;
    try {
      final v = await ref.read(voiceServiceProvider).encode(pcm);
      if (!ref.mounted || _generation != generation) return;
      state = matchVoice(lib, voiceModelId, [v], projectId)?.person.name;
    } catch (_) {
      if (ref.mounted && _generation == generation) state = null;
    } finally {
      _busy = false;
    }
  }
}

final liveVoiceProvider = NotifierProvider<LiveVoice, String?>(LiveVoice.new);

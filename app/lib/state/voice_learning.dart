part of 'voices.dart';

typedef VoiceIdentification = Future<Map<int, String>> Function(String? projectId);
typedef _Candidate = ({VoiceClip clip, List<double> vector});
typedef VoiceLearningResult = ({int people, int samples});
const _nothingLearned = (people: 0, samples: 0);

extension VoiceLearning on VoiceService {
  Future<List<Segment>> _scopeUnnamed(List<Segment> segments, String? projectId) async {
    final legacy = speakerNames(projectId == null ? null : await repo.project(projectId));
    final unnamed = segments
        .where((s) => s.speakerGroup == null && s.speaker.isNotEmpty && (legacy[s.speaker] ?? '').isEmpty)
        .toList();
    for (final s in unnamed) {
      scopeLegacySpeaker(segments, s);
    }
    return unnamed;
  }

  /// Encode outside the write transaction. The callback runs after restoring
  /// manual speaker choices and before the audio retention policy is applied.
  Future<VoiceIdentification?> prepareRefinement(
    String recordingId,
    List<Segment> segments,
    Uint8List pcm, {
    required bool Function() stopped,
  }) async {
    final settings = await options();
    if (!settings.enabled) return null;
    if (!settings.autoLearn || (await repo.voices()).hasLockedVault) {
      final probes = await analyze(segments, pcm, stopped: stopped);
      return (id) => apply(probes, segments, id);
    }
    final scan = await _scan(segments, pcm, stopped);
    return (String? id) async {
      final current = await options();
      if (!current.enabled || stopped()) return <int, String>{};
      if (!current.autoLearn) return apply(scan.probes, segments, id);
      final plan = await _publish(scan, recordingId, id, segments, current.autoName, stopped);
      return plan.hints;
    };
  }

  /// The user explicitly requested one pass. Do not change device preferences.
  Future<VoiceLearningResult> learnRecording(
    Recording recording,
    Transcript transcript, {
    required bool Function() stopped,
  }) async {
    if (transcript.kind != 'refined' ||
        transcript.recordingId != recording.id ||
        !await repo.audio.exists(recording.audioPath)) {
      throw StateError(tr('Recording unavailable'));
    }
    final segments = Segment.decodeList(transcript.segments);
    final unnamed = await _scopeUnnamed(segments, recording.projectId);
    final pcm = await repo.audio.readPcm(recording.audioPath!);
    if (stopped()) return _nothingLearned;
    final scan = await _scan(segments, pcm, stopped);
    if (stopped()) return _nothingLearned;
    var result = _nothingLearned;
    try {
      await repo.matchRemaining(
        recordingSnapshot: recording,
        transcript: transcript,
        segments: segments,
        identify: () async {
          final plan = await _publish(
            scan,
            recording.id,
            recording.projectId,
            segments,
            (await options()).autoName,
            stopped,
          );
          for (final s in unnamed) {
            if (s.personId == null && !plan.hints.containsKey(s.speakerGroup)) s.speakerGroup = null;
          }
          result = (people: plan.people.length, samples: plan.samples.length);
          return plan.hints;
        },
      );
    } catch (_) {
      if (stopped()) return _nothingLearned;
      rethrow;
    }
    return result;
  }

  Future<_Scan> _scan(List<Segment> segments, Uint8List pcm, bool Function() stopped) async {
    final library = await repo.voices();
    if (library.hasLockedVault) throw StateError(tr('Unlock all voiceprints before learning.'));
    final scan = _Scan(library);
    final selector = LearningClipSelector(segments, pcm);
    final groups = segments.map((s) => s.speakerGroup).whereType<int>().toSet();
    groups.removeAll(segments.where((s) => s.rejected).map((s) => s.speakerGroup));
    for (final group in groups) {
      if (stopped()) break;
      final clips = selector.clipsFor(group);
      for (final clip in clips) {
        if (stopped()) return scan;
        final vector = await _vector(excerpt(pcm, clip));
        (scan.candidates[group] ??= []).add((clip: clip, vector: vector));
        (scan.probes[group] ??= []).add(vector);
      }
      // Short speech may support recognition, but never enrollment.
      if (clips.isEmpty && library.samples.isNotEmpty) {
        for (final clip in voiceClips(segments, group, pcm.length ~/ bytesPerMs)) {
          if (stopped()) return scan;
          final part = excerpt(pcm, clip);
          if (!usableAudio(part)) continue;
          (scan.probes[group] ??= []).add(await _vector(part));
          if (scan.probes[group]!.length == 3) break;
        }
      }
    }
    return scan;
  }

  Future<_LearningPlan> _publish(
    _Scan scan,
    String recordingId,
    String? projectId,
    List<Segment> segments,
    bool autoName,
    bool Function() stopped,
  ) async {
    final library = await repo.voices();
    if (library.hasLockedVault) throw StateError(tr('Unlock all voiceprints before learning.'));
    // Do not recreate a sample or person that disappeared during inference.
    final ids = library.samples.map((s) => s.id).toSet();
    if (scan.before.samples.any((s) => !ids.contains(s.id)) ||
        scan.before.people.any((p) => library.person(p.id)?.id != p.id)) {
      throw StateError(tr('The voice library changed. Please try again.'));
    }
    final plan = _LearningPlan(library, recordingId, projectId, autoName);
    for (final entry in scan.probes.entries) {
      final turns = segments.where((s) => s.speakerGroup == entry.key).toList();
      plan.consider(entry.key, turns, entry.value, scan.candidates[entry.key] ?? const []);
    }
    await repo.saveLearnedVoices(plan.people, plan.samples, stopped: stopped);
    // Only expose assignments once all their references have been saved.
    for (final s in segments) {
      final id = plan.assignments[s.speakerGroup];
      if (id != null) {
        s.personId = id;
        s.automatic = true;
      }
    }
    return plan;
  }
}

class _Scan {
  _Scan(this.before);
  final VoiceLibrary before;
  final probes = <int, List<List<double>>>{};
  final candidates = <int, List<_Candidate>>{};
}

/// Resolve by voice, never by the diarizer's chunk-local number. New profiles
/// can be reused by later groups within the same recording.
class _LearningPlan {
  _LearningPlan(this.library, this.recordingId, this.projectId, this.autoName);

  final VoiceLibrary library;
  final String recordingId;
  final String? projectId;
  final bool autoName;
  final people = <VoicePerson>[];
  final samples = <VoiceSample>[];
  final hints = <int, String>{};
  final assignments = <int, String>{};
  int _number = 0;

  VoicePerson _newPerson() {
    String name;
    do {
      name = tr('Unnamed person {0}', [++_number]);
    } while (library.people.any((p) => p.name == name));
    return VoicePerson(id: newId(), name: name, provisional: true, projects: {?projectId});
  }

  void consider(int group, List<Segment> turns, List<List<double>> probes, List<_Candidate> candidates) {
    if (turns.isEmpty || turns.any((s) => s.rejected)) return;
    final assigned = turns.map((s) => s.personId).whereType<String>().toSet();
    if (assigned.length > 1) return;
    final all = [...library.samples, ...samples];
    final profiles = [...library.people, ...people];
    // Unfiled placeholders can be reused within their source recording only.
    // Never turn on cross-project recognition on behalf of the user.
    final local = {
      if (projectId == null)
        for (final sample in all)
          if (sample.recordingId == recordingId) sample.personId,
    };
    final scope = VoiceLibrary(
      people: [
        for (final p in profiles)
          if (p.global || p.projects.contains(projectId))
            p
          else if (local.contains(p.id) && p.projects.isEmpty)
            p.copyWith(global: true),
      ],
      samples: all,
    );
    final eligible = scope.people.map((p) => p.id).toSet();
    final references = all.where((s) => s.model == voiceModelId && eligible.contains(s.personId)).toList();
    final match = matchVoice(scope, voiceModelId, probes, projectId);
    final existing = assigned.isEmpty ? null : library.person(assigned.first);
    if (assigned.isNotEmpty && (existing == null || !eligible.contains(existing.id))) return;

    // A mixed group is unsafe as a reference even when its average looks good.
    final consistent = candidates.every((a) => candidates.every((b) => cosine(a.vector, b.vector) >= 0.65));
    if (!consistent) return;
    VoicePerson person;
    if (existing != null) {
      person = existing;
      if (match != null && match.person.id != person.id) return;
    } else if (match != null) {
      if (!match.strong || !autoName) {
        hints[group] = match.sampleId;
        return;
      }
      person = match.person;
      assignments[group] = person.id;
    } else {
      if (candidates.isEmpty) return;
      // A tie between known speakers must not generate a third identity.
      if (references.any((s) => probes.any((v) => cosine(s.vector, v) >= 0.50))) return;
      person = _newPerson();
    }

    if (candidates.isEmpty) return;
    final own = references.where((s) => s.personId == person.id).toList();
    final reviewed = existing != null && turns.any((s) => !s.automatic);
    if (existing != null && !reviewed && match?.strong != true) return;
    final saved = samples.length;
    // Require agreement with a manual sample or the first enrollment. Do not
    // allow a chain of similar automatic guesses to drift to another person.
    var anchors = own.where((s) => !s.learned).toList();
    if (anchors.isEmpty && own.isNotEmpty) {
      final first = own.reduce((a, b) => a.createdAt <= b.createdAt ? a : b);
      anchors = own.where((s) => s.recordingId == first.recordingId).toList();
    }
    for (final candidate in candidates) {
      if (own.length >= 10 || own.where((s) => s.learned && s.recordingId == recordingId).length >= 3) break;
      final clip = candidate.clip;
      final vector = candidate.vector;
      final duplicate = own.any(
        (s) =>
            cosine(s.vector, vector) >= 0.98 ||
            (s.recordingId == recordingId && s.startMs < clip.endMs && s.endMs > clip.startMs),
      );
      if (duplicate) continue;
      final score = anchors.isEmpty ? 1.0 : anchors.map((s) => cosine(s.vector, vector)).reduce(max);
      final limit = person.projects.contains(projectId) ? 0.82 : 0.87;
      if (score < limit || references.any((s) => s.personId != person.id && cosine(s.vector, vector) > score - 0.18)) {
        continue;
      }
      final sample = VoiceSample(
        id: newId(),
        personId: person.id,
        recordingId: recordingId,
        model: voiceModelId,
        vector: vector,
        startMs: clip.startMs,
        endMs: clip.endMs,
        learned: true,
        createdAt: nowMs(),
      );
      samples.add(sample);
      own.add(sample);
    }
    if (existing == null && match == null && samples.length > saved) {
      people.add(person);
      assignments[group] = person.id;
    }
  }
}

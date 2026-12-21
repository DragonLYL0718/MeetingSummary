import 'dart:math';
import 'dart:typed_data';

import '../core/models.dart';
import '../core/voice.dart';
import 'wav.dart';

typedef VoiceClip = ({int startMs, int endMs});
typedef VoiceMatch = ({VoicePerson person, String sampleId, bool strong});

/// A learned clip can span several short turns by one speaker.
Iterable<VoiceSample> learnedFromTurns(VoiceLibrary library, String recordingId, List<Segment> turns) =>
    library.samples.where(
      (sample) =>
          sample.learned &&
          sample.recordingId == recordingId &&
          turns.any(
            (s) =>
                s.startMs < sample.endMs &&
                s.endMs > sample.startMs &&
                library.person(s.personId)?.id == sample.personId,
          ),
    );

double cosine(List<double> a, List<double> b) {
  if (a.length != b.length || a.isEmpty) return -1;
  double ab = 0, aa = 0, bb = 0;
  for (var i = 0; i < a.length; i++) {
    ab += a[i] * b[i];
    aa += a[i] * a[i];
    bb += b[i] * b[i];
  }
  final score = ab / sqrt(aa * bb);
  return score.isFinite ? score : -1;
}

/// Compare distinct people, never two samples of the same person. These are
/// conservative cosine cutoffs, not calibrated probabilities.
VoiceMatch? matchVoice(VoiceLibrary library, String model, List<List<double>> probes, String? projectId) {
  if (probes.isEmpty) return null;
  final profiles = {for (final p in library.people) p.id: p};
  final scores = <String, ({double score, double worst, String id})>{};
  for (final sample in library.samples) {
    if (sample.model != model) continue;
    final p = profiles[sample.personId];
    if (p == null || !(p.global || p.projects.contains(projectId))) continue;
    final values = [for (final v in probes) cosine(sample.vector, v)];
    final mean = values.reduce((a, b) => a + b) / values.length;
    if (mean > (scores[p.id]?.score ?? -1)) {
      scores[p.id] = (score: mean, worst: values.reduce(min), id: sample.id);
    }
  }
  final ranked = scores.keys.toList()..sort((a, b) => scores[b]!.score.compareTo(scores[a]!.score));
  final local = ranked.where((id) => profiles[id]!.projects.contains(projectId)).toList();
  final others = ranked.where((id) => !profiles[id]!.projects.contains(projectId)).toList();

  VoiceMatch? pick(List<String> ids, {required bool global}) {
    if (ids.isEmpty) return null;
    final first = scores[ids.first]!;
    final threshold = global ? 0.60 : 0.50;
    if (first.score < threshold || first.worst < threshold - 0.12) return null;
    final margin = first.score - (ids.length < 2 ? -1 : scores[ids[1]]!.score);
    if (margin < 0.07) return null;
    final strong = first.score >= (global ? 0.78 : 0.70) && first.worst >= threshold && margin >= 0.14;
    return (person: profiles[ids.first]!, sampleId: first.id, strong: strong);
  }

  final member = pick(local, global: false);
  if (member != null) return member;
  final other = pick(others, global: true);
  if (other == null || local.isEmpty) return other;
  // Never promote a global guess over two hard-to-distinguish members.
  final gap = scores[other.person.id]!.score - scores[local.first]!.score;
  if (gap < 0.07) return null;
  return (person: other.person, sampleId: other.sampleId, strong: other.strong && gap >= 0.14);
}

/// Trim speaker changes and ignore segments with competing timed speakers.
List<VoiceClip> voiceClips(List<Segment> segments, int group, int durationMs) {
  final clips = <VoiceClip>[];
  for (final s in segments) {
    if (s.speakerGroup != group || s.startMs < 0 || s.text.trim().isEmpty) continue;
    final start = s.startMs + 100;
    final end = min(s.endMs - 100, min(start + 10000, durationMs));
    if (end - start < 2000) continue;
    if (segments.any((other) => other.speakerGroup != group && other.startMs < end && other.endMs > start)) continue;
    clips.add((startMs: start, endMs: end));
  }
  clips.sort((a, b) => (b.endMs - b.startMs).compareTo(a.endMs - a.startMs));
  return clips;
}

Uint8List excerpt(Uint8List pcm, VoiceClip clip) =>
    Uint8List.sublistView(pcm, clip.startMs * bytesPerMs, clip.endMs * bytesPerMs);

/// Skip quiet and severely clipped input. This check is separate from
/// diarization and is also used for a microphone enrollment.
bool usableAudio(Uint8List pcm) {
  if (pcm.length < 2000 * bytesPerMs) return false;
  final data = ByteData.sublistView(pcm);
  var active = 0, clipped = 0;
  const step = 20 * bytesPerMs;
  for (var frame = 0; frame + step <= pcm.length; frame += step) {
    double sum = 0;
    for (var j = frame; j < frame + step; j += 2) {
      final v = data.getInt16(j, Endian.little);
      if (v.abs() >= 32760) clipped++;
      sum += v * v;
    }
    if (sum / (step ~/ 2) >= 90 * 90) active++;
  }
  return active >= 55 && active >= pcm.length / step * 0.25 && clipped < pcm.length * 0.025;
}

/// Old recordings do not store the source chunk size. Split at all possible
/// boundaries rather than carrying an old name into a different speaker's turn.
void scopeLegacySpeaker(List<Segment> segments, Segment selected) {
  if (selected.speakerGroup != null) return;
  final next = segments.fold<int>(0, (n, s) => max(n, (s.speakerGroup ?? -1) + 1));
  bool sameChunk(int minutes, Segment s) => s.startMs ~/ (minutes * 60000) == selected.startMs ~/ (minutes * 60000);
  for (final s in segments) {
    if (s.speakerGroup != null || s.speaker != selected.speaker) continue;
    if (identical(s, selected) || (s.speaker.isNotEmpty && sameChunk(5, s) && sameChunk(14, s))) {
      s.speakerGroup = next;
    }
  }
}

/// Keep explicit decisions when the same speech is re-transcribed, even if
/// diarization renumbers it. Conflicting identities are never propagated.
void restoreReviewedSpeakers(List<Segment> previous, List<Segment> next) {
  final reviewed = previous.where((s) => !s.automatic && (s.personId != null || s.rejected)).toList();
  if (reviewed.isEmpty) return;
  final groups = <int, List<Segment>>{};
  for (final s in next) {
    if (s.speakerGroup != null) (groups[s.speakerGroup!] ??= []).add(s);
  }
  for (final group in groups.values) {
    final ids = <String?>{};
    var covered = 0, total = 0;
    for (final s in group) {
      total += max(0, s.endMs - s.startMs);
      for (final old in reviewed) {
        final overlap = min<int>(s.endMs, old.endMs) - max<int>(s.startMs, old.startMs);
        if (overlap <= 0) continue;
        covered += overlap;
        ids.add(old.personId);
      }
    }
    if (ids.length != 1 || total == 0 || covered < total * 0.8) continue;
    for (final s in group) {
      s.personId = ids.single;
      s.rejected = ids.single == null;
      s.automatic = false;
    }
  }
}

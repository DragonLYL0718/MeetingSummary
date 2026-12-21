import 'dart:math';
import 'dart:typed_data';

import '../core/models.dart';
import 'voice_matching.dart';
import 'wav.dart';

List<VoiceClip> learningClips(List<Segment> segments, int group, Uint8List pcm) =>
    LearningClipSelector(segments, pcm).clipsFor(group);

/// Index all speaker boundaries once, then score only the requested groups.
class LearningClipSelector {
  LearningClipSelector(List<Segment> segments, this._pcm) {
    if (_pcm.length.isOdd) return;
    final duration = _pcm.length ~/ bytesPerMs;
    final events = <({int ms, int? group, int delta})>[];
    for (final s in segments) {
      final start = max(0, s.startMs);
      final end = min(duration, s.endMs);
      if (end <= start) continue;
      // Untimed identities, rejected speech and out-of-bounds turns can
      // exclude a region from learning but cannot supply a reference.
      final valid = start == s.startMs && end == s.endMs && !s.rejected && s.text.trim().isNotEmpty;
      final group = valid && (s.speakerGroup ?? -1) >= 0 ? s.speakerGroup : null;
      events.add((ms: start, group: group, delta: 1));
      events.add((ms: end, group: group, delta: -1));
    }
    events.sort((a, b) => a.ms.compareTo(b.ms));

    final active = <int?, int>{};
    var previous = 0;
    int? lastSpeaker;
    for (final event in events) {
      if (event.ms > previous && active.isNotEmpty) {
        final solo = active.length == 1 ? active.keys.single : null;
        if (solo != null) {
          final spans = _spans[solo] ??= [];
          var start = previous;
          // Join short pauses, never a different or overlapping speaker.
          if (lastSpeaker == solo && previous - spans.last.endMs <= 500) {
            start = spans.removeLast().startMs;
          }
          spans.add((startMs: start, endMs: event.ms));
        }
        lastSpeaker = solo;
      }
      final count = (active[event.group] ?? 0) + event.delta;
      if (count == 0) {
        active.remove(event.group);
      } else {
        active[event.group] = count;
      }
      previous = event.ms;
    }
  }

  final Uint8List _pcm;
  final _spans = <int, List<VoiceClip>>{};

  List<VoiceClip> clipsFor(int group) {
    final candidates = <({VoiceClip clip, double score})>[];
    for (final span in _spans[group] ?? const <VoiceClip>[]) {
      final length = span.endMs - span.startMs;
      if (length < 5000) continue;
      final trim = min(100, (length - 5000) ~/ 2);
      final start = span.startMs + trim;
      final duration = length - 2 * trim;
      // Divide long utterances evenly so a short tail isn't discarded.
      final count = (duration + 9999) ~/ 10000;
      for (var i = 0; i < count; i++) {
        final clip = (startMs: start + i * duration ~/ count, endMs: start + (i + 1) * duration ~/ count);
        final score = _quality(excerpt(_pcm, clip));
        if (score > 0) candidates.add((clip: clip, score: score));
      }
    }
    candidates.sort((a, b) {
      final quality = b.score.compareTo(a.score);
      return quality != 0 ? quality : a.clip.startMs.compareTo(b.clip.startMs);
    });
    return candidates.map((c) => c.clip).where((clip) => usableAudio(excerpt(_pcm, clip))).take(5).toList();
  }
}

/// Sample 20 ms every 100 ms for ranking. An energetic frame with little
/// correlation between adjacent samples may be broadband noise. This is a
/// heuristic, not a replacement for speaker diarization or source separation.
double _quality(Uint8List pcm) {
  const frame = 20 * bytesPerMs;
  const samples = frame ~/ 2;
  final data = ByteData.sublistView(pcm);
  var total = 0, active = 0, correlated = 0, clipped = 0;
  for (var i = 0; i + frame <= pcm.length; i += 100 * bytesPerMs) {
    double sum = 0, energy = 0, differences = 0;
    var previous = data.getInt16(i, Endian.little);
    for (var j = i; j < i + frame; j += 2) {
      final value = data.getInt16(j, Endian.little);
      if (value.abs() >= 32760) clipped++;
      sum += value;
      energy += value * value;
      final delta = value - previous;
      differences += delta * delta;
      previous = value;
    }
    total++;
    energy -= sum * sum / samples;
    if (energy < samples * 120 * 120) continue;
    active++;
    if (differences < 1.2 * energy) correlated++;
  }
  if (clipped >= total * samples * 0.005 || active < total * 0.6 || correlated < active * 0.6) return 0;
  return correlated / total * (0.75 + 0.25 * pcm.length / (10000 * bytesPerMs));
}

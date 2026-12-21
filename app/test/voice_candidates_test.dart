import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_summary/audio/voice_candidates.dart';
import 'package:meeting_summary/audio/wav.dart';
import 'package:meeting_summary/core/models.dart';

Segment _turn(int start, int end, {int? group = 0, String text = 'Speech'}) =>
    Segment(startMs: start, endMs: end, text: text, speakerGroup: group);

Uint8List _signal(int ms, [int Function(int)? sample]) {
  final data = ByteData(ms * bytesPerMs);
  for (var i = 0; i < data.lengthInBytes ~/ 2; i++) {
    data.setInt16(i * 2, sample?.call(i) ?? (5000 * sin(i * 0.1)).round(), Endian.little);
  }
  return data.buffer.asUint8List();
}

void main() {
  test('short turns can bridge a pause but never another voice or an unknown turn', () {
    final pcm = _signal(6000);
    final turns = [_turn(3200, 6000), _turn(0, 2800)];
    expect(learningClips(turns, 0, pcm), [(startMs: 100, endMs: 5900)]);
    for (final group in [null, 1]) {
      expect(learningClips([...turns, _turn(2900, 3000, group: group)], 0, pcm), isEmpty);
    }
    expect(learningClips([_turn(0, 2400), _turn(3200, 6000)], 0, pcm), isEmpty);
  });

  test('overlaps exclude only the contested region even with nested identical labels', () {
    final selector = LearningClipSelector([
      _turn(6000, 12000, group: 1),
      _turn(0, 18000),
      _turn(4000, 8000),
      _turn(12000, 18000),
    ], _signal(18000));
    expect(selector.clipsFor(0), [(startMs: 100, endMs: 5900), (startMs: 12100, endMs: 17900)]);
    expect(selector.clipsFor(1), isEmpty);
  });

  test('exactly five seconds is eligible but malformed, rejected or empty turns never are', () {
    final pcm = _signal(6000);
    expect(learningClips([_turn(0, 5000)], 0, pcm), [(startMs: 0, endMs: 5000)]);
    for (final turn in [
      _turn(0, 4999),
      _turn(-1, 6000),
      _turn(3000, 2999),
      _turn(0, 6001),
      _turn(0, 6000, text: '  '),
      _turn(0, 6000)..rejected = true,
    ]) {
      expect(learningClips([turn], 0, pcm), isEmpty);
    }
    expect(learningClips([_turn(0, 5000)], 0, Uint8List.sublistView(pcm, 1)), isEmpty);
  });

  test('long speech yields up to five reproducible, disjoint 5–10 second excerpts', () {
    final selector = LearningClipSelector([_turn(0, 68000)], _signal(68000));
    final clips = selector.clipsFor(0);
    expect(clips, hasLength(5));
    expect(selector.clipsFor(0), orderedEquals(clips));
    clips.sort((a, b) => a.startMs.compareTo(b.startMs));
    var end = 0;
    for (final clip in clips) {
      expect(clip.startMs, greaterThanOrEqualTo(end));
      expect(clip.endMs - clip.startMs, inInclusiveRange(5000, 10000));
      end = clip.endMs;
    }
    expect(end, lessThanOrEqualTo(68000));
  });

  test('prefers sustained clear speech then duration over noisy or quiet frames', () {
    final pcm = _signal(26000);
    pcm.fillRange(7000 * bytesPerMs, 10000 * bytesPerMs, 0);
    final turns = [_turn(0, 6000), _turn(7000, 17000), _turn(18000, 26000)];
    expect(learningClips(turns, 0, pcm).map((c) => c.startMs), [18100, 100, 7100]);
  });

  test('silence, sparse activity, DC, clipping and white noise are rejected', () {
    final random = Random(7);
    for (final pcm in [
      Uint8List(6000 * bytesPerMs),
      _signal(6000)..fillRange(0, 4000 * bytesPerMs, 0),
      _signal(6000, (_) => 3500),
      _signal(6000, (i) => i % 50 == 0 ? 32767 : (5000 * sin(i * 0.1)).round()),
      _signal(6000, (_) => random.nextInt(10001) - 5000),
    ]) {
      expect(learningClips([_turn(0, 6000)], 0, pcm), isEmpty);
    }
  });
}

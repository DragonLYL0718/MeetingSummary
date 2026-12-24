import 'dart:convert';

import 'package:flutter/foundation.dart' show listEquals;

import '../audio/wav.dart';
import '../core/models.dart';

/// A device-local prefix of the recording. A silent chunk can add no segments.
class RefineCheckpoint {
  const RefineCheckpoint({
    required this.audioPath,
    required this.pcmBytes,
    required this.chunkMs,
    required this.model,
    this.modelsUsed = const [],
    required this.languageCodes,
    required this.vocabulary,
    required this.completed,
    required this.segments,
  });

  final String audioPath;
  final int pcmBytes;
  final int chunkMs;
  final String model;
  // Keep the primary as the resume key even if a fallback produced some text.
  final List<String> modelsUsed;
  final List<String> languageCodes;
  final List<String> vocabulary;
  final int completed;
  final List<Segment> segments;

  int get durationMs => pcmBytes ~/ bytesPerMs;
  int get total => (pcmBytes / (chunkMs * bytesPerMs)).ceil();
  bool get valid =>
      pcmBytes > 0 && chunkMs > 0 && completed >= 0 && completed < total && (completed > 0 || segments.isEmpty);

  bool matches({
    required String audioPath,
    required int pcmBytes,
    required int chunkMs,
    required String model,
    required List<String> languageCodes,
    required List<String> vocabulary,
  }) =>
      this.audioPath == audioPath &&
      this.pcmBytes == pcmBytes &&
      this.chunkMs == chunkMs &&
      this.model == model &&
      listEquals(this.languageCodes, languageCodes) &&
      listEquals(this.vocabulary, vocabulary);

  String encode() => jsonEncode({
    'audioPath': audioPath,
    'pcmBytes': pcmBytes,
    'chunkMs': chunkMs,
    'model': model,
    if (modelsUsed.isNotEmpty) 'modelsUsed': modelsUsed,
    'languageCodes': languageCodes,
    'vocabulary': vocabulary,
    'completed': completed,
    'segments': segments,
  });

  /// An unreadable checkpoint must never prevent restarting from the audio.
  static RefineCheckpoint? decode(String? raw) {
    if (raw == null) return null;
    try {
      final data = jsonDecode(raw) as Map<String, dynamic>;
      final checkpoint = RefineCheckpoint(
        audioPath: data['audioPath'] as String,
        pcmBytes: data['pcmBytes'] as int,
        chunkMs: data['chunkMs'] as int,
        model: data['model'] as String,
        modelsUsed: data['modelsUsed'] == null
            ? [if ((data['segments'] as List).isNotEmpty) data['model'] as String]
            : List<String>.from(data['modelsUsed'] as List),
        languageCodes: List<String>.from(data['languageCodes'] as List),
        vocabulary: List<String>.from(data['vocabulary'] as List),
        completed: data['completed'] as int,
        segments: (data['segments'] as List).cast<Map<String, dynamic>>().map(Segment.fromJson).toList(),
      );
      return checkpoint.valid ? checkpoint : null;
    } on FormatException {
      return null;
    } on TypeError {
      return null;
    }
  }
}

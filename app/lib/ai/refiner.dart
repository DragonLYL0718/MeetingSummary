import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../audio/wav.dart';
import '../core/models.dart';
import '../l10n/l10n.dart';
import 'gemini_client.dart';

enum RefineStage { preparing, uploading, transcribing, saving }

/// Counts retries that have actually started, excluding the first attempt.
class RefineProgress {
  const RefineProgress({
    this.stage = RefineStage.preparing,
    this.completed = 0,
    this.total = 0,
    this.startMs = 0,
    this.endMs = 0,
    this.retries = 0,
    this.totalRetries = 0,
    this.retryAt,
    this.reason,
  });

  final RefineStage stage;
  final int completed, total, startMs, endMs, retries, totalRetries;
  final DateTime? retryAt;
  final String? reason;
}

class RefineStopped implements Exception {
  const RefineStopped();
}

/// Each recording owns a separate stop signal. Rotate it on every attempt so
/// long outages do not keep old HTTP requests and their audio buffers alive.
class RefineControl {
  var _abort = Completer<void>();

  bool get stopped => _abort.isCompleted;

  void stop() {
    if (!stopped) _abort.complete();
  }

  void check() {
    if (stopped) throw const RefineStopped();
  }

  Future<void> _beginAttempt() {
    check();
    _abort = Completer<void>();
    return _abort.future;
  }

  Future<void> _wait(Duration delay, Future<void> Function(Duration)? waitToRetry) async {
    check();
    final elapsed = Completer<void>();
    final timer = waitToRetry == null ? Timer(delay, elapsed.complete) : null;
    try {
      await Future.any([waitToRetry?.call(delay) ?? elapsed.future, _abort.future]);
      check();
    } finally {
      timer?.cancel();
    }
  }
}

/// Second pass over the saved audio with Gemini Transcribe 1: speakers and word timestamps.
///
/// Diarization works on at most 15 minutes, so longer audio is sent in 14-minute
/// chunks. Every chunk starts a fresh set of speaker labels.
class Refiner {
  Refiner(this.client, {required this.model, this.waitToRetry});
  final GeminiClient client;
  final String model;
  final Future<void> Function(Duration)? waitToRetry;

  // Inline requests are capped at 20 MB, so they carry 5 minutes (about 13 MB as base64).
  static Duration chunkSize(bool inline) => Duration(minutes: inline ? 5 : 14);
  static const _delays = [2, 5, 10, 20, 40, 60];

  /// [inline] sends audio inside the request instead of through the Files API, which browsers cannot use.
  Future<List<Segment>> refine(
    Uint8List pcm, {
    bool inline = false,
    List<String> languageCodes = const [],
    List<String> vocabulary = const [],
    RefineControl? control,
    int completed = 0,
    List<Segment> previous = const [],
    Future<void> Function()? beforeAttempt,
    Future<void> Function(int done, List<Segment> segments)? onCheckpoint,
    void Function(RefineProgress progress)? onProgress,
  }) async {
    final job = control ?? RefineControl();
    job.check();
    final chunks = splitPcm(pcm, chunkSize(inline));
    final out = [...previous];
    // Old checkpoints only have raw labels. Recover their chunk boundaries
    // before assigning any new groups on resume.
    final oldGroups = <(int, String), int>{};
    var nextGroup = 0;
    for (final s in out) {
      if (s.speaker.isEmpty) continue;
      s.speakerGroup ??= oldGroups.putIfAbsent((s.startMs ~/ chunkSize(inline).inMilliseconds, s.speaker), () => nextGroup++);
      if (s.speakerGroup! >= nextGroup) nextGroup = s.speakerGroup! + 1;
    }
    var totalRetries = 0;
    for (var i = completed; i < chunks.length; i++) {
      final c = chunks[i];
      UploadedFile? file;
      var retries = 0;
      var emptyResults = 0;
      var invalidResults = 0;
      var stage = RefineStage.transcribing;
      void report({Duration? delay, String? reason}) => onProgress?.call(RefineProgress(
        stage: stage,
        completed: i,
        total: chunks.length,
        startMs: c.offsetMs,
        endMs: c.offsetMs + (c.bytes.length - wavHeaderSize) ~/ bytesPerMs,
        retries: retries,
        totalRetries: totalRetries,
        retryAt: delay == null ? null : DateTime.now().add(delay),
        reason: reason,
      ));

      try {
        while (true) {
          job.check();
          await beforeAttempt?.call();
          final abort = job._beginAttempt();
          var seconds = _delays[retries.clamp(0, _delays.length - 1)];
          String reason;
          try {
            if (!inline && file == null) {
              stage = RefineStage.uploading;
              report();
              file = await client.uploadFile(
                c.bytes, mimeType: 'audio/wav', displayName: 'meeting-$i', abortTrigger: abort,
              );
            }
            job.check();
            stage = RefineStage.transcribing;
            report();
            final res = await client.transcribe(
              model: model,
              fileUri: file?.uri,
              data: inline ? c.bytes : null,
              mimeType: file?.mimeType ?? 'audio/wav',
              languageCodes: languageCodes,
              vocabulary: vocabulary,
              abortTrigger: abort,
            );
            job.check();
            final segments = parseInteraction(res, offsetMs: c.offsetMs);
            // Real silence is possible. Only temporary service/network failures
            // warrant unlimited retries. Jobs checks for an entirely empty result.
            if (segments.any((s) => s.text.trim().isNotEmpty) || ++emptyResults >= 3) {
              final groups = <String, int>{};
              for (final s in segments) {
                if (s.speaker.isNotEmpty) s.speakerGroup = groups.putIfAbsent(s.speaker, () => nextGroup++);
              }
              out.addAll(segments);
              break;
            }
            reason = tr('Gemini returned no speech.');
          } on GeminiException catch (e) {
            final status = e.status;
            if (status == null) {
              if (++invalidResults >= 3) rethrow;
            } else if (status < 500 && status != 408 && status != 429) {
              rethrow;
            }
            if ((e.retryAfterSeconds ?? 0) > seconds) seconds = e.retryAfterSeconds!;
            reason = switch (status) {
              503 => tr('Gemini is busy (503).'),
              429 => tr('Gemini rate limit reached (429).'),
              _ => e.toString(),
            };
          } on TimeoutException {
            reason = tr('The request timed out.');
          } on http.ClientException {
            job.check();
            reason = tr('Could not reach Gemini.');
          } on FormatException {
            if (++invalidResults >= 3) rethrow;
            reason = tr('Could not read the response from Gemini.');
          }
          job.check();
          final delay = Duration(seconds: seconds);
          report(delay: delay, reason: reason);
          await job._wait(delay, waitToRetry);
          retries++;
          totalRetries++;
        }
        if (i + 1 < chunks.length) await onCheckpoint?.call(i + 1, out);
      } finally {
        // A slow cleanup must not hold a successful transcript or block stopping.
        if (file != null) unawaited(client.deleteFile(file.name));
      }
    }
    job.check();
    onProgress?.call(RefineProgress(
      stage: RefineStage.saving,
      completed: chunks.length,
      total: chunks.length,
      totalRetries: totalRetries,
    ));
    return out;
  }
}

int _offset(Object? v) {
  // "1.250s" -> 1250
  if (v is String && v.endsWith('s')) {
    return ((double.tryParse(v.substring(0, v.length - 1)) ?? 0) * 1000).round();
  }
  if (v is num) return (v * 1000).round();
  return -1;
}

/// Turns word_info annotations into utterance segments.
List<Segment> parseInteraction(Map<String, dynamic> res, {int offsetMs = 0}) {
  final segs = <Segment>[];
  var fallback = '';
  for (final step in (res['steps'] as List?) ?? const []) {
    for (final content in ((step as Map)['content'] as List?) ?? const []) {
      final c = content as Map;
      if (c['type'] != 'text') continue;
      final text = (c['text'] as String?) ?? '';
      fallback += text;
      final words = ((c['annotations'] as List?) ?? const [])
          .cast<Map>()
          .where((a) => a['type'] == 'word_info')
          .toList();
      if (words.isEmpty) continue;
      segs.addAll(_group(words, text, offsetMs));
    }
  }
  if (segs.isEmpty) {
    final t = (res['output_text'] as String?) ?? fallback;
    if (t.trim().isNotEmpty) segs.add(Segment(startMs: offsetMs, endMs: offsetMs, text: t.trim()));
  }
  return segs;
}

List<Segment> _group(List<Map> words, String text, int offsetMs) {
  final utf8Text = utf8.encode(text);
  final segs = <Segment>[];
  var cur = <Map>[];

  String join(List<Map> ws) {
    final a = ws.first['start_index'], b = ws.last['end_index'];
    if (a is int && b is int && a >= 0 && b <= utf8Text.length && a < b) {
      return utf8.decode(utf8Text.sublist(a, b), allowMalformed: true).trim();
    }
    final sb = StringBuffer();
    for (final w in ws) {
      final t = (w['text'] as String?) ?? '';
      final prev = sb.isEmpty ? '' : sb.toString();
      final latin = RegExp(r'[A-Za-z0-9]$').hasMatch(prev) && RegExp(r'^[A-Za-z0-9]').hasMatch(t);
      sb.write(latin ? ' $t' : t);
    }
    return sb.toString().trim();
  }

  void flush() {
    if (cur.isEmpty) return;
    final s = _offset(cur.first['start_offset']);
    final e = _offset(cur.last['end_offset']);
    final spk = (cur.first['speaker'] as String?) ?? '';
    segs.add(Segment(
      startMs: offsetMs + (s < 0 ? 0 : s),
      endMs: offsetMs + (e < 0 ? 0 : e),
      text: join(cur),
      speaker: spk,
      lang: (cur.first['language_code'] as String?) ?? '',
    ));
    cur = [];
  }

  for (final w in words) {
    if (cur.isNotEmpty) {
      final prevEnd = _offset(cur.last['end_offset']);
      final start = _offset(w['start_offset']);
      final lenMs = prevEnd - _offset(cur.first['start_offset']);
      final speakerChanged = (w['speaker'] ?? '') != (cur.first['speaker'] ?? '');
      final pause = prevEnd >= 0 && start >= 0 && start - prevEnd > 900;
      final prevText = (cur.last['text'] as String?) ?? '';
      final sentenceEnd = RegExp(r'[。！？.!?]$').hasMatch(prevText);
      if (speakerChanged || pause || (lenMs > 25000 && sentenceEnd) || lenMs > 45000) flush();
    }
    cur.add(w);
  }
  flush();
  return segs;
}

/// Only older transcripts used project-wide names keyed by raw labels.
String segmentSpeaker(Segment segment, Map<String, String> legacy, Map<String, String> people) {
  final name = people[segment.personId];
  if (name != null && name.isNotEmpty) return name;
  final group = segment.speakerGroup;
  if (group != null) return tr('Speaker {0}', [group + 1]);
  return speakerLabel(segment.speaker, legacy);
}

String speakerLabel(String raw, Map<String, String> names) {
  if (raw.isEmpty) return '';
  final n = names[raw];
  if (n != null && n.isNotEmpty) return n;
  final m = RegExp(r'(\d+)$').firstMatch(raw);
  return m == null ? raw : tr('Speaker {0}', [int.parse(m.group(1)!) + 1]);
}

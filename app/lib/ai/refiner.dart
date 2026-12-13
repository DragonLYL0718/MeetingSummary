import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../audio/wav.dart';
import '../core/models.dart';
import '../l10n/l10n.dart';
import 'gemini_client.dart';

/// Second pass over the saved audio with Gemini Transcribe 1: speakers and word timestamps.
///
/// Diarization works on at most 15 minutes, so longer audio is sent in 14-minute
/// chunks. Speaker labels are per chunk; the app lets users rename them.
class Refiner {
  Refiner(this.client, {required this.model, this.waitToRetry = Future<void>.delayed});
  final GeminiClient client;
  final String model;
  final Future<void> Function(Duration) waitToRetry;

  Future<List<Segment>> _retryChunk(Future<List<Segment>> Function() run) async {
    for (final seconds in const [2, 5]) {
      var wait = seconds;
      try {
        final segments = await run();
        if (segments.any((s) => s.text.trim().isNotEmpty)) return segments;
      } on GeminiException catch (e) {
        final status = e.status;
        if (status != null && status < 500 && status != 408 && status != 429) rethrow;
        wait = (e.retryAfterSeconds ?? seconds).clamp(seconds, 120);
      } catch (e) {
        if (e is! TimeoutException && e is! http.ClientException && e is! FormatException) rethrow;
      }
      await waitToRetry(Duration(seconds: wait));
    }
    // A single chunk can be silent. Jobs checks the whole recording for usable text.
    return run();
  }

  /// [inline] sends audio inside the request instead of through the Files API, which browsers cannot use.
  Future<List<Segment>> refine(
    Uint8List pcm, {
    bool inline = false,
    List<String> languageCodes = const [],
    List<String> vocabulary = const [],
    void Function(int done, int total)? onProgress,
  }) async {
    // Inline requests are capped at 20 MB, so they carry 5 minutes (about 13 MB as base64).
    final chunks = splitPcm(pcm, Duration(minutes: inline ? 5 : 14));
    final out = <Segment>[];
    for (var i = 0; i < chunks.length; i++) {
      onProgress?.call(i, chunks.length);
      final c = chunks[i];
      UploadedFile? file;
      try {
        final segments = await _retryChunk(() async {
          if (!inline) file ??= await client.uploadFile(c.bytes, mimeType: 'audio/wav', displayName: 'meeting-$i');
          final res = await client.transcribe(
            model: model,
            fileUri: file?.uri,
            data: inline ? c.bytes : null,
            mimeType: file?.mimeType ?? 'audio/wav',
            languageCodes: languageCodes,
            vocabulary: vocabulary,
          );
          return parseInteraction(res, offsetMs: c.offsetMs);
        });
        out.addAll(segments);
      } finally {
        final name = file?.name;
        if (name != null) await client.deleteFile(name);
      }
    }
    onProgress?.call(chunks.length, chunks.length);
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

/// "spk:0" -> "Speaker 1", unless the project has a name for it.
String speakerLabel(String raw, Map<String, String> names) {
  if (raw.isEmpty) return '';
  final n = names[raw];
  if (n != null && n.isNotEmpty) return n;
  final m = RegExp(r'(\d+)$').firstMatch(raw);
  return m == null ? raw : tr('Speaker {0}', [int.parse(m.group(1)!) + 1]);
}

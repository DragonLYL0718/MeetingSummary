import 'dart:js_interop';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:file_selector/file_selector.dart';
import 'package:web/web.dart' as web;

import '../l10n/l10n.dart';
import 'audio_store.dart';
import 'wav.dart';

/// The browser decodes the file; an audio context at 16 kHz resamples it on the way.
Future<int> decodeInto(XFile file, AudioSink sink) async {
  final data = await file.readAsBytes();
  final ctx = web.OfflineAudioContext(1.toJS, 1, sampleRate);
  final web.AudioBuffer buf;
  try {
    buf = await ctx.decodeAudioData(data.buffer.toJS).toDart;
  } catch (e) {
    throw StateError(tr('Could not read this file: {0}', ['$e']));
  }
  final channels = [for (var c = 0; c < buf.numberOfChannels; c++) buf.getChannelData(c).toDart];
  final frames = buf.length;
  const chunk = sampleRate * 10;
  for (var start = 0; start < frames; start += chunk) {
    final end = math.min(start + chunk, frames);
    final pcm = Int16List(end - start);
    for (var i = start; i < end; i++) {
      var sum = 0.0;
      for (final ch in channels) {
        sum += ch[i];
      }
      pcm[i - start] = (sum / channels.length * 32767).round().clamp(-32768, 32767);
    }
    await sink.add(pcm.buffer.asUint8List());
  }
  return frames * 2;
}

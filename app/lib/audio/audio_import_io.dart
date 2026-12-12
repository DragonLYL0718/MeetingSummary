import 'dart:io';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../l10n/l10n.dart';
import 'audio_store.dart';

const _channel = MethodChannel('meeting_summary/audio_decode');

/// The app runner decodes the file (AVFoundation, Media Foundation or MediaCodec) into a temporary raw PCM file.
Future<int> decodeInto(XFile file, AudioSink sink) async {
  final tmp = File(p.join((await getTemporaryDirectory()).path, 'import-${DateTime.now().microsecondsSinceEpoch}.pcm'));
  try {
    await _channel.invokeMethod('decode', {'src': file.path, 'dst': tmp.path});
    var bytes = 0;
    await for (final chunk in tmp.openRead()) {
      await sink.add(chunk is Uint8List ? chunk : Uint8List.fromList(chunk));
      bytes += chunk.length;
    }
    return bytes;
  } on MissingPluginException {
    throw StateError(tr('Importing audio files is not available on this device yet'));
  } on PlatformException catch (e) {
    throw StateError(tr('Could not read this file: {0}', [e.message ?? e.code]));
  } finally {
    if (await tmp.exists()) await tmp.delete();
  }
}

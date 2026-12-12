import 'package:file_selector/file_selector.dart';

import 'audio_store.dart';
import 'audio_import_io.dart' if (dart.library.js_interop) 'audio_import_web.dart' as platform;

/// Audio and video files that can be imported as recordings.
const importTypes = XTypeGroup(
  label: 'Audio / video',
  extensions: ['mp3', 'm4a', 'wav', 'aac', 'flac', 'ogg', 'opus', 'aif', 'aiff', 'caf', 'wma', 'amr', 'mp4', 'mov', 'm4v', 'webm', '3gp'],
  mimeTypes: ['audio/*', 'video/*'],
  uniformTypeIdentifiers: ['public.audio', 'public.movie'],
  webWildCards: ['audio/*', 'video/*'],
);

Future<XFile?> pickAudioFile() => openFile(acceptedTypeGroups: const [importTypes]);

/// Decodes [file] to mono 16 kHz PCM16 into [sink] and returns how many bytes it wrote.
/// Throws a [StateError] with a readable message when the file cannot be read.
Future<int> decodeInto(XFile file, AudioSink sink) => platform.decodeInto(file, sink);

import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/services.dart';
import 'audio_store_io.dart' if (dart.library.js_interop) 'audio_store_web.dart';

/// Where recording audio lives: WAV files on native platforms, database chunks on the web.
/// A recording's `audioPath` holds the [AudioSink.ref] returned by [create].
abstract class AudioStore {
  Future<AudioSink> create(String recordingId);

  Future<bool> exists(String? ref);

  /// Mono 16 kHz PCM16 without a header.
  Future<Uint8List> readPcm(String ref);

  /// Finishes audio left open by a crash and returns its length in ms.
  Future<int> repair(String ref);

  Future<void> delete(String ref);

  /// A file the user can be shown in the file manager, if any.
  String? filePath(String ref);
}

abstract class AudioSink {
  String get ref;
  Future<void> add(Uint8List pcm);
  Future<void> close();
}

final audioStoreProvider = Provider<AudioStore>((ref) => createAudioStore(ref.watch(dbProvider)));

final audioExistsProvider = FutureProvider.family<bool, String?>((ref, path) => ref.watch(audioStoreProvider).exists(path));

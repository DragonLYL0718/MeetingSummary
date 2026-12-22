import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../data/database.dart';
import 'audio_store.dart';
import 'wav.dart';

AudioStore createAudioStore(AppDatabase db) => FileAudioStore(db.name, relativePaths: Platform.isIOS);

class FileAudioStore implements AudioStore {
  FileAudioStore(this.library, {this.relativePaths = false, this.supportDirectory = getApplicationSupportDirectory});
  final String library;
  final bool relativePaths;
  final Future<Directory> Function() supportDirectory;
  String? _directory;

  // An iOS update can move the entire app container. Keep only the WAV name
  // in the library and resolve it under this launch's Application Support.
  Future<File> _localFile(String name) async {
    if (p.basename(name) != name || !name.endsWith('.wav')) throw const FormatException('Invalid audio file');
    _directory ??= p.join((await supportDirectory()).path, 'audio', library);
    return File(p.join(_directory!, name));
  }

  Future<File> _resolve(String ref) async => relativePaths ? _localFile(ref) : File(ref);

  @override
  Future<AudioSink> create(String recordingId) async {
    final f = await _localFile('$recordingId.wav');
    await f.parent.create(recursive: true);
    final raf = await f.open(mode: FileMode.write);
    await raf.writeFrom(wavHeader(0));
    return _FileSink(relativePaths ? p.basename(f.path) : f.path, raf);
  }

  @override
  Future<bool> exists(String? ref) async => ref != null && await (await _resolve(ref)).exists();

  @override
  Future<Uint8List> readPcm(String ref) async {
    final all = await (await _resolve(ref)).readAsBytes();
    return Uint8List.sublistView(all, wavHeaderSize);
  }

  @override
  Future<int> repair(String ref) async {
    final f = await _resolve(ref);
    if (!await f.exists()) return 0;
    final len = await f.length();
    final data = (len - wavHeaderSize).clamp(0, len);
    final raf = await f.open(mode: FileMode.append);
    await raf.setPosition(0);
    await raf.writeFrom(wavHeader(data));
    await raf.close();
    return data ~/ bytesPerMs;
  }

  @override
  Future<void> delete(String ref) async {
    final f = await _resolve(ref);
    if (await f.exists()) await f.delete();
  }

  @override
  String? filePath(String ref) {
    if (!relativePaths) return ref;
    // Playback calls exists first. Until then it can fall back to readPcm.
    if (_directory == null || p.basename(ref) != ref || !ref.endsWith('.wav')) return null;
    return p.join(_directory!, ref);
  }
}

/// Appends PCM to disk as it arrives, so a crash loses at most the last chunk.
class _FileSink implements AudioSink {
  _FileSink(this.ref, this._raf);
  @override
  final String ref;
  final RandomAccessFile _raf;
  int _data = 0;

  @override
  Future<void> add(Uint8List pcm) async {
    await _raf.writeFrom(pcm);
    _data += pcm.length;
  }

  @override
  Future<void> close() async {
    await _raf.setPosition(0);
    await _raf.writeFrom(wavHeader(_data));
    await _raf.close();
  }
}

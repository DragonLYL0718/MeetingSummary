import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../data/database.dart';
import 'audio_store.dart';
import 'wav.dart';

AudioStore createAudioStore(AppDatabase db) => _FileAudioStore(db.name);

class _FileAudioStore implements AudioStore {
  _FileAudioStore(this.library);
  final String library;

  @override
  Future<AudioSink> create(String recordingId) async {
    final dir = await getApplicationSupportDirectory();
    final path = p.join(dir.path, 'audio', library, '$recordingId.wav');
    final f = File(path);
    await f.parent.create(recursive: true);
    final raf = await f.open(mode: FileMode.write);
    await raf.writeFrom(wavHeader(0));
    return _FileSink(path, raf);
  }

  @override
  Future<bool> exists(String? ref) async => ref != null && await File(ref).exists();

  @override
  Future<Uint8List> readPcm(String ref) async {
    final all = await File(ref).readAsBytes();
    return Uint8List.sublistView(all, wavHeaderSize);
  }

  @override
  Future<int> repair(String ref) async {
    final f = File(ref);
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
    final f = File(ref);
    if (await f.exists()) await f.delete();
  }

  @override
  String? filePath(String ref) => ref;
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

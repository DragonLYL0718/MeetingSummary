import 'dart:io';
import 'dart:typed_data';

const sampleRate = 16000;
const bytesPerMs = sampleRate * 2 ~/ 1000; // mono PCM16
const _headerSize = 44;

Uint8List wavHeader(int dataBytes, {int rate = sampleRate}) {
  final b = ByteData(_headerSize);
  void str(int o, String s) {
    for (var i = 0; i < s.length; i++) {
      b.setUint8(o + i, s.codeUnitAt(i));
    }
  }

  str(0, 'RIFF');
  b.setUint32(4, 36 + dataBytes, Endian.little);
  str(8, 'WAVE');
  str(12, 'fmt ');
  b.setUint32(16, 16, Endian.little);
  b.setUint16(20, 1, Endian.little); // PCM
  b.setUint16(22, 1, Endian.little); // mono
  b.setUint32(24, rate, Endian.little);
  b.setUint32(28, rate * 2, Endian.little);
  b.setUint16(32, 2, Endian.little);
  b.setUint16(34, 16, Endian.little);
  str(36, 'data');
  b.setUint32(40, dataBytes, Endian.little);
  return b.buffer.asUint8List();
}

/// Appends PCM to disk as it arrives, so a crash loses at most the last chunk.
class WavWriter {
  WavWriter._(this._raf);
  final RandomAccessFile _raf;
  int _data = 0;

  int get durationMs => _data ~/ bytesPerMs;

  static Future<WavWriter> create(String path) async {
    final f = File(path);
    await f.parent.create(recursive: true);
    final raf = await f.open(mode: FileMode.write);
    await raf.writeFrom(wavHeader(0));
    return WavWriter._(raf);
  }

  Future<void> add(Uint8List pcm) async {
    await _raf.writeFrom(pcm);
    _data += pcm.length;
  }

  Future<void> close() async {
    await _raf.setPosition(0);
    await _raf.writeFrom(wavHeader(_data));
    await _raf.close();
  }
}

/// Repairs the header of a file left open by a crash; returns its duration.
Future<int> repairWav(String path) async {
  final f = File(path);
  if (!await f.exists()) return 0;
  final len = await f.length();
  final data = (len - _headerSize).clamp(0, len);
  final raf = await f.open(mode: FileMode.append);
  await raf.setPosition(0);
  await raf.writeFrom(wavHeader(data));
  await raf.close();
  return data ~/ bytesPerMs;
}

/// Splits a 16 kHz mono WAV produced by [WavWriter] into standalone WAV chunks.
Future<List<({Uint8List bytes, int offsetMs})>> splitWav(String path, Duration maxChunk) async {
  final all = await File(path).readAsBytes();
  final pcm = Uint8List.sublistView(all, _headerSize);
  final chunkBytes = maxChunk.inMilliseconds * bytesPerMs;
  final out = <({Uint8List bytes, int offsetMs})>[];
  for (var o = 0; o < pcm.length; o += chunkBytes) {
    final end = (o + chunkBytes).clamp(0, pcm.length);
    final part = Uint8List.sublistView(pcm, o, end);
    final bytes = BytesBuilder(copy: false)
      ..add(wavHeader(part.length))
      ..add(part);
    out.add((bytes: bytes.takeBytes(), offsetMs: o ~/ bytesPerMs));
  }
  return out;
}

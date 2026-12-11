import 'dart:typed_data';

const sampleRate = 16000;
const bytesPerMs = sampleRate * 2 ~/ 1000; // mono PCM16
const wavHeaderSize = 44;

Uint8List wavHeader(int dataBytes, {int rate = sampleRate}) {
  final b = ByteData(wavHeaderSize);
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

/// Splits mono 16 kHz PCM into standalone WAV chunks.
List<({Uint8List bytes, int offsetMs})> splitPcm(Uint8List pcm, Duration maxChunk) {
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

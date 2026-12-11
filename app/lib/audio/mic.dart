import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:record/record.dart';

import 'wav.dart';

/// Microphone capture as 100 ms PCM16 frames plus a 0..1 input level.
class Mic {
  final _rec = AudioRecorder();
  StreamSubscription<Uint8List>? _sub;
  final _buf = BytesBuilder(copy: true);
  static const frameBytes = bytesPerMs * 100;

  Future<bool> hasPermission() => _rec.hasPermission();

  Future<void> start({
    required void Function(Uint8List frame) onFrame,
    required void Function(double level) onLevel,
  }) async {
    final stream = await _rec.startStream(const RecordConfig(
      encoder: AudioEncoder.pcm16bits,
      sampleRate: sampleRate,
      numChannels: 1,
    ));
    _sub = stream.listen((data) {
      _buf.add(data);
      while (_buf.length >= frameBytes) {
        final all = _buf.takeBytes();
        final frame = Uint8List.sublistView(all, 0, frameBytes);
        _buf.add(Uint8List.sublistView(all, frameBytes));
        onLevel(_level(frame));
        onFrame(Uint8List.fromList(frame));
      }
    });
  }

  Future<void> pause() => _rec.pause();
  Future<void> resume() => _rec.resume();

  Future<void> stop() async {
    await _rec.stop();
    await _sub?.cancel();
    _sub = null;
    _buf.clear();
  }

  Future<void> dispose() async {
    await _sub?.cancel();
    await _rec.dispose();
  }

  static double _level(Uint8List frame) {
    final view = ByteData.sublistView(frame);
    var sum = 0.0;
    final n = frame.length ~/ 2;
    for (var i = 0; i < n; i++) {
      final s = view.getInt16(i * 2, Endian.little) / 32768.0;
      sum += s * s;
    }
    final rms = math.sqrt(sum / n);
    // Map roughly -60..0 dBFS to 0..1.
    final db = 20 * math.log(rms + 1e-9) / math.ln10;
    return ((db + 60) / 60).clamp(0.0, 1.0);
  }
}

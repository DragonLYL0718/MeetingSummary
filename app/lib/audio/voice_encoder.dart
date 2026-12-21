import 'dart:math';
import 'dart:typed_data';

import 'voice_encoder_io.dart' if (dart.library.js_interop) 'voice_encoder_web.dart';
import 'wav.dart';

const String voiceModelId = 'campplus-zh-en-16k-53cab20b-v1';
const _model = 'assets/voice/campplus.onnx';

/// A lazy, serialized inference worker. Only a copy of the requested excerpt
/// crosses the worker boundary, even if the caller passes a view of a meeting.
class VoiceEncoder {
  VoiceBackend? _backend;
  Future<void> _queue = Future.value();
  bool _disposed = false;

  /// Takes little-endian signed PCM16 at 16 kHz, mono, without a WAV header.
  Future<List<double>> encode(Uint8List pcm) async {
    if (_disposed) throw StateError('Voice encoder disposed');
    if (pcm.length.isOdd || pcm.length < bytesPerMs * 2000 || pcm.length > bytesPerMs * 12000) {
      throw ArgumentError('Expected 2 to 12 seconds of PCM16');
    }
    final clip = Uint8List.fromList(pcm);
    final result = _queue.then((_) async {
      if (_disposed) throw StateError('Voice encoder disposed');
      final worker = _backend ??= await VoiceBackend.open(_model);
      if (_disposed) throw StateError('Voice encoder disposed');
      final output = await worker.encode(clip);
      if (_disposed) throw StateError('Voice encoder disposed');
      final norm = sqrt(output.fold<double>(0, (sum, v) => sum + v * v));
      if (!norm.isFinite || norm == 0) throw StateError('Invalid speaker embedding');
      return [for (final value in output) value / norm];
    });
    _queue = result.then<void>((_) {}, onError: (Object error) => _close());
    return result;
  }

  void _close() {
    _backend?.dispose();
    _backend = null;
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    // Let any active FFI call finish before freeing the model.
    _queue.then((_) => _close());
  }
}

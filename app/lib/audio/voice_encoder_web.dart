import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

/// The sherpa_onnx web bindings do not expose speaker embedding extraction.
/// Run the same packaged model with ONNX Runtime Web in a dedicated worker.
class VoiceBackend {
  VoiceBackend._(this._worker);

  final web.Worker _worker;

  static Future<VoiceBackend> open(String asset) async {
    final backend = VoiceBackend._(web.Worker('voice/encoder.js'.toJS));
    try {
      await backend._send('assets/$asset'.toJS);
      return backend;
    } catch (_) {
      backend.dispose();
      rethrow;
    }
  }

  Future<JSAny?> _send(JSAny message) {
    final result = Completer<JSAny?>();
    void fail(web.Event _) {
      if (!result.isCompleted) result.completeError(StateError('Voice worker failed'));
    }
    _worker.onerror = fail.toJS;
    _worker.onmessageerror = fail.toJS;
    _worker.onmessage = ((web.MessageEvent event) {
      if (result.isCompleted) return;
      final data = event.data;
      if (data.isA<JSString>()) {
        result.completeError(StateError((data as JSString).toDart));
      } else {
        result.complete(data);
      }
    }).toJS;
    _worker.postMessage(message);
    return result.future.timeout(const Duration(minutes: 2));
  }

  Future<Float32List> encode(Uint8List pcm) async =>
      (await _send(pcm.toJS) as JSFloat32Array).toDart;

  void dispose() => _worker.terminate();
}

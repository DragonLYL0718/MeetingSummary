import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../l10n/l10n.dart';

/// What the computer is playing (other people in a call), as PCM16 mono 16 kHz.
///
/// macOS 13+ uses ScreenCaptureKit and Windows uses WASAPI loopback; both live in the app runner.
class SystemAudio {
  static const _control = MethodChannel('meeting_summary/system_audio');
  static const _pcm = EventChannel('meeting_summary/system_audio/pcm');

  static bool get supported =>
      !kIsWeb && (defaultTargetPlatform == TargetPlatform.macOS || defaultTargetPlatform == TargetPlatform.windows);

  StreamSubscription<dynamic>? _sub;

  /// Throws a [PlatformException] when capture is unavailable or not permitted.
  Future<void> start(void Function(Uint8List data) onData) async {
    _sub = _pcm.receiveBroadcastStream().listen((d) => onData(d as Uint8List));
    try {
      await _control.invokeMethod('start');
    } on PlatformException catch (e) {
      await stop();
      throw StateError(switch (e.code) {
        'permission' => tr(
          'MeetingSummary is not allowed to record system audio. Turn it on in System Settings > Privacy & Security > Screen & System Audio Recording, then restart the app.',
        ),
        'unsupported' => tr('Recording system audio needs macOS 13 or later.'),
        _ => tr('Could not record system audio: {0}', [e.message ?? e.code]),
      });
    }
  }

  Future<void> stop() async {
    await _control.invokeMethod('stop');
    await _sub?.cancel();
    _sub = null;
  }
}

import 'dart:async';
import 'dart:collection';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/l10n.dart';
import 'live_transcriber.dart';

const _channel = MethodChannel('meeting_summary/system_live');

bool get systemLivePlatform => !kIsWeb && (defaultTargetPlatform == TargetPlatform.macOS || defaultTargetPlatform == TargetPlatform.iOS);
bool get _ios => defaultTargetPlatform == TargetPlatform.iOS;
String get systemLiveName => _ios ? tr('iOS') : tr('macOS');
String get systemLanguageLabel => _ios ? tr('Device language') : tr('Mac language');
String get translationDownloadHint => _ios
    ? tr('Download both languages in Settings → Apps → Translate → Languages.')
    : tr('Download both languages in System Settings → General → Language & Region → Translation Languages.');

final systemLiveCapabilitiesProvider = FutureProvider((ref) async {
  const unavailable = (transcription: false, translation: false);
  if (!systemLivePlatform) return unavailable;
  try {
    final result = await _channel.invokeMapMethod<String, bool>('capabilities');
    return (transcription: result?['transcription'] == true, translation: result?['translation'] == true);
  } on MissingPluginException {
    return unavailable;
  } on PlatformException {
    return unavailable;
  }
});

/// Feeds the recorded mix to SpeechAnalyzer. Never opens a second microphone.
class SystemTranscriber implements Transcriber {
  SystemTranscriber({
    required this.language,
    required this.vocabulary,
    required this.onInterim,
    required this.onFinal,
    required this.onStatus,
  });

  static String get model => _ios ? 'ios-speech-transcriber' : 'macos-speech-transcriber';
  final String? language;
  final List<String> vocabulary;
  final void Function(String) onInterim;
  final void Function(String, int, int) onFinal;
  final void Function(String?) onStatus;

  final _pending = Queue<Uint8List>();
  int _offsetMs = 0;
  Future<void>? _starting;
  bool _ready = false;
  bool _closed = false;

  @override
  Future<void> start() => _starting = _start();

  Future<void> _start() async {
    _channel.setMethodCallHandler(_handle);
    onStatus(tr('Preparing on-device transcription. {0} may need to download the speech model.', [systemLiveName]));
    try {
      await _channel.invokeMethod<void>('start', {'language': language, 'vocabulary': vocabulary});
      if (_closed) return;
      _ready = true;
      onStatus(null);
      while (_pending.isNotEmpty) {
        unawaited(_send(_pending.removeFirst()));
      }
    } catch (e) {
      _fail(e);
    }
  }

  Future<void> _handle(MethodCall call) async {
    if (_closed) return;
    if (call.method == 'error') {
      _fail(call.arguments);
    } else if (call.method == 'result') {
      final args = call.arguments as Map;
      final text = (args['text'] as String).trim();
      if (args['final'] == true) {
        onInterim('');
        if (text.isNotEmpty) onFinal(text, _offsetMs + (args['startMs'] as int), _offsetMs + (args['endMs'] as int));
      } else {
        onInterim(text);
      }
    }
  }

  @override
  void addAudio(Uint8List chunk, int chunkMs) {
    if (_closed) return;
    if (_ready) {
      unawaited(_send(chunk));
    } else {
      // Keep up to a minute of 100 ms frames during the first model download.
      _pending.add(chunk);
      if (_pending.length > 600) {
        _pending.removeFirst();
        _offsetMs += chunkMs;
      }
    }
  }

  Future<void> _send(Uint8List chunk) async {
    try {
      await _channel.invokeMethod<void>('audio', chunk);
    } catch (e) {
      _fail(e);
    }
  }

  void _fail(Object error) {
    if (_closed) return;
    onInterim('');
    onStatus(switch (error) {
      PlatformException(code: 'language') => tr('{0} cannot transcribe this language. Audio recording continues.', [systemLiveName]),
      MissingPluginException() => tr('On-device transcription is unavailable on this device. Audio recording continues.'),
      _ => tr('On-device transcription stopped. Audio recording continues. {0}', [
        error is PlatformException ? error.message ?? error.code : error,
      ]),
    });
    _close();
    unawaited(_cancel());
  }

  void _close() {
    _closed = true;
    _pending.clear();
    _channel.setMethodCallHandler(null);
  }

  Future<void> _cancel() async {
    try {
      await _channel.invokeMethod<void>('cancel').timeout(const Duration(seconds: 1));
    } catch (_) {
      // The native service may already be unavailable.
    }
  }

  @override
  Future<void> finish() async {
    if (_closed) return;
    try {
      await _starting?.timeout(const Duration(seconds: 2));
      if (!_closed) await _channel.invokeMethod<void>('finish').timeout(const Duration(seconds: 4));
    } catch (_) {
      // Do not block saving on a model download or a stalled recognizer.
      await _cancel();
    } finally {
      _close();
    }
  }
}

Future<String> translateOnDevice(String text, String? source, String target) async {
  try {
    final translated = await _channel.invokeMethod<String>('translate', {
      'text': text, 'source': source, 'target': target,
    }).timeout(const Duration(seconds: 10));
    return translated ?? '';
  } catch (e) {
    throw StateError(switch (e) {
      PlatformException(code: 'download') => translationDownloadHint,
      PlatformException(code: 'language') => tr('{0} cannot translate this language pair.', [systemLiveName]),
      _ => tr('On-device translation failed. The original transcript is still available.'),
    });
  }
}

Future<void> endSystemTranslation() async {
  try {
    await _channel.invokeMethod<void>('endTranslation').timeout(const Duration(seconds: 1));
  } catch (_) {
    // Translation is optional and must never prevent saving the recording.
  }
}

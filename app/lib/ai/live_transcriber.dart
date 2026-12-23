import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:web_socket_channel/web_socket_channel.dart';

import '../l10n/l10n.dart';

abstract interface class Transcriber {
  Future<void> start();
  void addAudio(Uint8List chunk, int chunkMs);
  Future<void> finish();
}

/// Streams 16 kHz PCM16 audio to Gemini Transcribe Live.
///
/// A Live session lasts at most 10 minutes, so the transcriber opens a fresh
/// session every [rotateAfter] (or when the server sends goAway), switches the
/// audio over once the new one is ready, and lets the old one flush its last
/// utterance. Audio that arrives while no session is ready is buffered.
class LiveTranscriber implements Transcriber {
  LiveTranscriber({
    required this.apiKey,
    required this.model,
    required this.onInterim,
    required this.onFinal,
    required this.onStatus,
    this.languageCodes = const [],
    this.vocabulary = const [],
    this.rotateAfter = const Duration(minutes: 9),
  });

  final String apiKey;
  final String model;
  final List<String> languageCodes;
  final List<String> vocabulary;
  final Duration rotateAfter;

  final void Function(String text) onInterim;

  /// [startMs]/[endMs] are positions on the audio timeline (paused time excluded).
  final void Function(String text, int startMs, int endMs) onFinal;

  /// null = connected; otherwise a short human-readable problem.
  final void Function(String? problem) onStatus;

  _Session? _active;
  _Session? _connecting;
  final List<Uint8List> _pending = [];
  int _audioMs = 0;
  int? _utteranceStart;
  bool _closed = false;
  int _retries = 0;
  Timer? _rotateTimer;

  @override
  Future<void> start() => _open();

  /// Feed one chunk (ideally 100 ms) of PCM16 mono audio.
  @override
  void addAudio(Uint8List chunk, int chunkMs) {
    _audioMs += chunkMs;
    final s = _active;
    if (s != null && s.ready) {
      s.sendAudio(chunk);
    } else {
      _pending.add(chunk);
      // Keep at most ~60 s while reconnecting.
      if (_pending.length > 600) _pending.removeAt(0);
    }
  }

  /// Flushes the current utterance and closes all sessions.
  @override
  Future<void> finish() async {
    _closed = true;
    _rotateTimer?.cancel();
    final s = _active;
    _active = null;
    if (s != null) await s.drain();
    _connecting?.close();
  }

  Future<void> _open() async {
    if (_closed) return;
    final session = _Session(this);
    _connecting = session;
    try {
      await session.connect();
    } catch (e) {
      _connecting = null;
      _scheduleReconnect(tr('Could not connect to the transcription service: {0}', [e]));
      return;
    }
    if (_closed) {
      session.close();
      return;
    }
    _connecting = null;
    final old = _active;
    _active = session;
    _retries = 0;
    onStatus(null);
    for (final c in _pending) {
      session.sendAudio(c);
    }
    _pending.clear();
    _rotateTimer?.cancel();
    _rotateTimer = Timer(rotateAfter, _rotate);
    if (old != null) unawaited(old.drain());
  }

  void _rotate() {
    if (_closed || _connecting != null) return;
    unawaited(_open());
  }

  void _scheduleReconnect(String problem) {
    if (_closed) return;
    onStatus(problem);
    _retries++;
    final delay = Duration(seconds: (_retries * 2).clamp(1, 15));
    Timer(delay, () {
      if (!_closed && _connecting == null) unawaited(_open());
    });
  }

  void _onSessionLost(_Session s, String reason) {
    if (identical(s, _active)) {
      _active = null;
      _scheduleReconnect(reason);
    }
  }

  void _handleInterim(String text) {
    _utteranceStart ??= (_audioMs - 1500).clamp(0, _audioMs);
    onInterim(text);
  }

  void _handleFinal(String text) {
    final start = _utteranceStart ?? (_audioMs - 2000).clamp(0, _audioMs);
    _utteranceStart = null;
    onInterim('');
    if (text.trim().isNotEmpty) onFinal(text.trim(), start, _audioMs);
  }
}

class _Session {
  _Session(this.owner);
  final LiveTranscriber owner;
  WebSocketChannel? _ch;
  StreamSubscription? _sub;
  bool ready = false;
  bool _draining = false;
  final _setup = Completer<void>();
  Completer<void>? _drained;

  Future<void> connect() async {
    final uri = Uri.parse(
      'wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.'
      'GenerativeService.BidiGenerateContent?key=${owner.apiKey}',
    );
    final ch = WebSocketChannel.connect(uri);
    _ch = ch;
    await ch.ready.timeout(const Duration(seconds: 15));
    _sub = ch.stream.listen(_onMessage, onError: (e) => _lost(tr('Transcription connection error: {0}', [e])), onDone: () {
      final reason = ch.closeReason;
      _lost(reason == null || reason.isEmpty ? tr('Transcription disconnected') : tr('Transcription disconnected: {0}', [reason]));
    });
    ch.sink.add(jsonEncode({
      'setup': {
        'model': 'models/${owner.model}',
        'generationConfig': {'responseModalities': ['TEXT']},
        'inputAudioTranscription': {
          'languageCodes': owner.languageCodes,
          if (owner.vocabulary.isNotEmpty) 'customVocabulary': owner.vocabulary.take(1000).toList(),
        },
      },
    }));
    await _setup.future.timeout(const Duration(seconds: 15));
    ready = true;
  }

  void sendAudio(Uint8List chunk) {
    if (_draining) return;
    _ch?.sink.add(jsonEncode({
      'realtimeInput': {
        'audio': {'data': base64Encode(chunk), 'mimeType': 'audio/pcm;rate=16000'},
      },
    }));
  }

  /// Ends the audio stream, waits briefly for the last final transcript, then closes.
  Future<void> drain() async {
    if (_ch == null || _draining) return;
    _draining = true;
    _drained = Completer<void>();
    try {
      _ch!.sink.add(jsonEncode({'realtimeInput': {'audioStreamEnd': true}}));
      await _drained!.future.timeout(const Duration(seconds: 4));
    } catch (_) {}
    close();
  }

  void close() {
    _sub?.cancel();
    _ch?.sink.close();
    _ch = null;
  }

  void _lost(String reason) {
    if (!_setup.isCompleted) _setup.completeError(reason);
    if (_draining) {
      if (_drained?.isCompleted == false) _drained!.complete();
      return;
    }
    owner._onSessionLost(this, reason);
  }

  void _onMessage(dynamic raw) {
    final text = raw is String ? raw : utf8.decode(raw as List<int>);
    final Map<String, dynamic> msg;
    try {
      msg = jsonDecode(text) as Map<String, dynamic>;
    } catch (_) {
      return;
    }
    if (msg.containsKey('setupComplete')) {
      if (!_setup.isCompleted) _setup.complete();
      return;
    }
    if (msg.containsKey('goAway')) {
      owner._rotate();
      return;
    }
    final sc = msg['serverContent'] as Map<String, dynamic>?;
    if (sc == null) return;
    final interim = (sc['interimInputTranscription'] as Map?)?['text'] as String?;
    if (interim != null && !_draining) owner._handleInterim(interim);
    final fin = sc['inputTranscription'] as Map?;
    if (fin != null) {
      owner._handleFinal((fin['text'] as String?) ?? '');
      if (_draining && _drained?.isCompleted == false) _drained!.complete();
    }
    if ((sc['turnComplete'] == true || sc['generationComplete'] == true) &&
        _draining &&
        _drained?.isCompleted == false) {
      _drained!.complete();
    }
  }
}

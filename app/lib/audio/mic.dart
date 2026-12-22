import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:record/record.dart';

import '../l10n/l10n.dart';

import 'system_audio.dart';
import 'wav.dart';

enum AudioSource { mic, system, both }

/// Audio capture as 100 ms PCM16 frames plus a 0..1 input level.
///
/// With [AudioSource.both], each microphone frame is mixed with the system audio received meanwhile.
/// With [AudioSource.system] alone a clock paces the frames, since loopback sends nothing during silence.
class Mic {
  Mic(this.source);
  final AudioSource source;

  static const frameBytes = bytesPerMs * 100;
  static const _background = MethodChannel('meeting_summary/background');
  static bool get _android => !kIsWeb && defaultTargetPlatform == TargetPlatform.android;
  static bool get _ios => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  late final _rec = AudioRecorder();
  final _sys = SystemAudio();
  StreamSubscription<Uint8List>? _sub;
  StreamSubscription<RecordState>? _states;
  bool _disconnected = false;
  final _buf = BytesBuilder(copy: false);
  final _sysBuf = BytesBuilder(copy: false);
  Timer? _clock;
  final _watch = Stopwatch();
  int _emitted = 0;
  bool _paused = false;
  late void Function(Uint8List frame) _onFrame;
  late void Function(double level) _onLevel;

  bool get _usesMic => source != AudioSource.system;
  bool get _usesSystem => source != AudioSource.mic;

  Future<bool> hasPermission() async => !_usesMic || await _rec.hasPermission();

  Future<void> start({
    required void Function(Uint8List frame) onFrame,
    required void Function(double level) onLevel,
    required void Function({required bool paused, required bool disconnected}) onCaptureChange,
  }) async {
    _onFrame = onFrame;
    _onLevel = onLevel;
    // A microphone foreground service lets Android keep recording with the screen off.
    await _backgroundCall('start', {
      'title': tr('Recording'),
      'text': tr('MeetingSummary keeps recording while the screen is off.'),
    });
    if (_usesSystem) {
      await _sys.start((data) {
        if (!_paused) _sysBuf.add(data);
      });
    }
    if (_usesMic) {
      if (_ios) {
        // iOS can pause or end capture independently of the Flutter controls.
        _states = _rec.onStateChanged().listen((state) {
          _disconnected = state == RecordState.stop;
          onCaptureChange(paused: state != RecordState.record, disconnected: _disconnected);
        });
      }
      await _startInput();
    } else {
      _watch.start();
      _clock = Timer.periodic(const Duration(milliseconds: 20), (_) => _tick());
    }
  }

  Future<void> _startInput() async {
    await _sub?.cancel();
    _disconnected = false;
    const config = RecordConfig(encoder: AudioEncoder.pcm16bits, sampleRate: sampleRate, numChannels: 1);
    // The Darwin plugin's default playAndRecord session supports Bluetooth HFP.
    // Only resume an interrupted take if the OS explicitly allows it.
    final stream = await _rec.startStream(
      _ios
          ? config.copyWith(audioInterruption: AudioInterruptionMode.pauseResume, audioRouteChange: AudioRouteChangeMode.follow)
          : config,
    );
    _sub = stream.listen((data) {
      _buf.add(data);
      while (_buf.length >= frameBytes) {
        _emit(_take(_buf, frameBytes));
      }
    });
  }

  void _tick() {
    if (_paused) return;
    final due = _watch.elapsedMilliseconds ~/ 100;
    while (_emitted < due) {
      _emitted++;
      _emit(Uint8List(frameBytes));
    }
  }

  void _emit(Uint8List frame) {
    if (_usesSystem) {
      // Keep at most half a second queued so drift between the two clocks cannot build up latency.
      if (_sysBuf.length > frameBytes * 5) _take(_sysBuf, _sysBuf.length - frameBytes * 2);
      mixInto(frame, _take(_sysBuf, math.min(frameBytes, _sysBuf.length)));
    }
    _onLevel(_level(frame));
    _onFrame(frame);
  }

  Future<void> pause() async {
    _paused = true;
    _sysBuf.clear();
    _watch.stop();
    if (_usesMic) await _rec.pause();
  }

  Future<void> resume() async {
    if (_usesMic) {
      if (_disconnected) {
        try {
          await _startInput();
        } catch (_) {
          _disconnected = true;
          rethrow;
        }
      } else {
        await _rec.resume();
      }
    }
    _paused = false;
    _watch.start();
  }

  Future<void> stop() async {
    _clock?.cancel();
    _clock = null;
    if (_usesSystem) await _sys.stop();
    await _states?.cancel();
    _states = null;
    if (_usesMic && !_disconnected) await _rec.stop();
    await _sub?.cancel();
    _sub = null;
    _buf.clear();
    _sysBuf.clear();
    await _backgroundCall('stop');
  }

  Future<void> dispose() async {
    _clock?.cancel();
    await _states?.cancel();
    await _backgroundCall('stop');
    await _sub?.cancel();
    if (_usesMic) await _rec.dispose();
  }

  /// Recording still works in the foreground if the service cannot run, so failures are only logged.
  static Future<void> _backgroundCall(String method, [Map<String, String>? args]) async {
    if (!_android) return;
    try {
      await _background.invokeMethod(method, args);
    } catch (e) {
      debugPrint('Background recording service: $e');
    }
  }

  static Uint8List _take(BytesBuilder b, int n) {
    final all = b.takeBytes();
    b.add(Uint8List.sublistView(all, n));
    return Uint8List.fromList(Uint8List.sublistView(all, 0, n));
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

/// Adds the PCM16 samples of [other] into [frame], clipping at full scale.
void mixInto(Uint8List frame, Uint8List other) {
  final a = ByteData.sublistView(frame);
  final b = ByteData.sublistView(other);
  final n = math.min(frame.length, other.length) ~/ 2;
  for (var i = 0; i < n; i++) {
    final s = a.getInt16(i * 2, Endian.little) + b.getInt16(i * 2, Endian.little);
    a.setInt16(i * 2, s.clamp(-32768, 32767), Endian.little);
  }
}

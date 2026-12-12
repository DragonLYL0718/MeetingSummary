import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:material_ui/material_ui.dart';

import '../audio/audio_store.dart';
import '../audio/wav.dart';
import '../core/format.dart';
import '../l10n/l10n.dart';
import 'theme.dart';

/// Plays a recording's audio kept on this device; transcript lines call [seek] to jump.
class Playback extends ChangeNotifier {
  Playback(this.store, this.audioRef) {
    _subs = [
      _player.onPositionChanged.listen((p) => _set(() => position = p)),
      _player.onDurationChanged.listen((d) => _set(() => duration = d)),
      _player.onPlayerStateChanged.listen((s) => _set(() => playing = s == PlayerState.playing)),
      _player.onPlayerComplete.listen((_) => _set(() {
        playing = false;
        position = Duration.zero;
      })),
    ];
  }

  final AudioStore store;
  final String audioRef;
  final _player = AudioPlayer();
  late final List<StreamSubscription> _subs;
  Future<void>? _ready;
  Duration position = Duration.zero;
  Duration duration = Duration.zero;
  bool playing = false;
  double rate = 1;

  void _set(VoidCallback f) {
    f();
    notifyListeners();
  }

  Future<void> _prepare() => _ready ??= () async {
    final path = store.filePath(audioRef);
    if (path != null) {
      await _player.setSourceDeviceFile(path, mimeType: 'audio/wav');
    } else {
      final pcm = await store.readPcm(audioRef);
      final wav = BytesBuilder(copy: false)
        ..add(wavHeader(pcm.length))
        ..add(pcm);
      await _player.setSourceBytes(wav.takeBytes(), mimeType: 'audio/wav');
    }
  }();

  Future<void> toggle() async {
    await _prepare();
    playing ? await _player.pause() : await _player.resume();
  }

  Future<void> seek(Duration to, {bool play = true}) async {
    await _prepare();
    _set(() => position = to);
    await _player.seek(to);
    if (play && !playing) await _player.resume();
  }

  Future<void> setRate(double r) async {
    _set(() => rate = r);
    await _player.setPlaybackRate(r);
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    _player.dispose();
    super.dispose();
  }
}

/// Loudness of [pcm] (16-bit mono) in [buckets] slices, scaled to 0..1.
List<double> waveformPeaks(Uint8List pcm, {int buckets = 600}) {
  final samples = pcm.buffer.asInt16List(pcm.offsetInBytes, pcm.lengthInBytes ~/ 2);
  if (samples.isEmpty) return const [];
  final per = (samples.length / buckets).ceil();
  final out = <double>[];
  for (var o = 0; o < samples.length; o += per) {
    final end = (o + per).clamp(0, samples.length);
    var sum = 0.0;
    for (var i = o; i < end; i += 4) {
      final v = samples[i].toDouble();
      sum += v * v;
    }
    out.add(math.sqrt(sum / ((end - o) / 4).ceil()));
  }
  final top = out.reduce(math.max);
  return top == 0 ? out : [for (final v in out) math.pow(v / top, 1.2).toDouble()];
}

/// Play button, time, waveform with marks, and playback speed, as in the design.
class PlayerBar extends StatefulWidget {
  const PlayerBar({super.key, required this.playback, required this.totalMs, this.marks = const []});
  final Playback playback;

  /// Recording length, used until the player reports its own.
  final int totalMs;
  final List<int> marks;

  @override
  State<PlayerBar> createState() => _PlayerBarState();
}

class _PlayerBarState extends State<PlayerBar> {
  static const _rates = [0.75, 1.0, 1.25, 1.5, 2.0];
  List<double> _peaks = const [];
  double? _drag; // 0..1 while scrubbing

  @override
  void initState() {
    super.initState();
    _loadPeaks();
  }

  Future<void> _loadPeaks() async {
    final p = widget.playback;
    final pcm = await p.store.readPcm(p.audioRef);
    final peaks = await compute(waveformPeaks, pcm);
    if (mounted) setState(() => _peaks = peaks);
  }

  String _rate(double r) => '${r.toStringAsFixed((r * 10) % 1 == 0 ? 1 : 2)}×';

  @override
  Widget build(BuildContext context) {
    final c = context.c;
    return SelectionContainer.disabled(
      child: ListenableBuilder(
        listenable: widget.playback,
        builder: (context, _) {
          final p = widget.playback;
          final total = p.duration.inMilliseconds > 0 ? p.duration.inMilliseconds : widget.totalMs;
          final at = _drag ?? (total <= 0 ? 0.0 : (p.position.inMilliseconds / total).clamp(0.0, 1.0));
          void seekTo(double f) => p.seek(Duration(milliseconds: (f * total).round()), play: p.playing);
          return Container(
            padding: const EdgeInsets.fromLTRB(16, 12, 20, 12),
            decoration: BoxDecoration(color: c.subtle, borderRadius: BorderRadius.circular(12)),
            child: Row(children: [
              Tooltip(
                message: p.playing ? tr('Pause') : tr('Play'),
                child: Material(
                  color: c.inverse,
                  shape: const CircleBorder(),
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: p.toggle,
                    child: SizedBox.square(
                      dimension: 40,
                      child: Icon(p.playing ? Icons.pause_rounded : Icons.play_arrow_rounded, size: 22, color: c.page),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 16),
              Text('${clock((at * total).round())} / ${clock(total)}', style: TStyle.mono(context, size: 12, color: c.text2)),
              const SizedBox(width: 16),
              Expanded(
                child: LayoutBuilder(builder: (context, box) {
                  double frac(Offset o) => (o.dx / box.maxWidth).clamp(0.0, 1.0);
                  return GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTapUp: (d) => seekTo(frac(d.localPosition)),
                    onHorizontalDragUpdate: (d) => setState(() => _drag = frac(d.localPosition)),
                    onHorizontalDragEnd: (_) {
                      if (_drag != null) seekTo(_drag!);
                      setState(() => _drag = null);
                    },
                    child: MouseRegion(
                      cursor: SystemMouseCursors.click,
                      child: CustomPaint(
                        size: Size(box.maxWidth, 40),
                        painter: _WavePainter(
                          peaks: _peaks,
                          at: at,
                          marks: [for (final m in widget.marks) if (total > 0) m / total],
                          played: c.brand,
                          rest: c.borderStrong,
                          mark: c.amber,
                        ),
                      ),
                    ),
                  );
                }),
              ),
              const SizedBox(width: 16),
              PopupMenuButton<double>(
                tooltip: tr('Playback speed'),
                initialValue: p.rate,
                onSelected: p.setRate,
                itemBuilder: (_) => [for (final r in _rates) PopupMenuItem(value: r, child: Text(_rate(r)))],
                child: Text(_rate(p.rate), style: TStyle.bodyStrong(context).copyWith(color: c.text2)),
              ),
            ]),
          );
        },
      ),
    );
  }
}

class _WavePainter extends CustomPainter {
  _WavePainter({required this.peaks, required this.at, required this.marks, required this.played, required this.rest, required this.mark});
  final List<double> peaks;
  final double at;
  final List<double> marks;
  final Color played, rest, mark;

  static const _bar = 3.0, _gap = 2.0, _maxH = 28.0, _minH = 4.0;

  @override
  void paint(Canvas canvas, Size size) {
    final n = (size.width / (_bar + _gap)).floor();
    final mid = size.height / 2 + 4;
    final paint = Paint();
    for (var i = 0; i < n; i++) {
      var v = 0.0;
      if (peaks.isNotEmpty) {
        final a = i * peaks.length ~/ n, b = math.min(peaks.length, math.max(a + 1, (i + 1) * peaks.length ~/ n));
        for (var j = a; j < b; j++) {
          v += peaks[j];
        }
        v /= b - a;
      }
      final h = _minH + (_maxH - _minH) * v;
      final x = i * (_bar + _gap);
      paint.color = (x + _bar / 2) / size.width <= at ? played : rest;
      canvas.drawRRect(RRect.fromRectAndRadius(Rect.fromLTWH(x, mid - h / 2, _bar, h), const Radius.circular(1.5)), paint);
    }
    // Marks: a small flag above the bars.
    final flag = Paint()..color = mark;
    for (final m in marks) {
      final x = m * size.width;
      canvas.drawRect(Rect.fromLTWH(x, 0, 1.5, 12), flag);
      canvas.drawPath(Path()..moveTo(x + 1.5, 0)..lineTo(x + 9, 2.5)..lineTo(x + 1.5, 5)..close(), flag);
    }
  }

  @override
  bool shouldRepaint(_WavePainter old) => old.at != at || old.peaks != peaks || old.played != played || old.marks.length != marks.length;
}

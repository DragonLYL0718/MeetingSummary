import 'dart:async';
import 'dart:collection';
import 'dart:typed_data';

import '../ai/live_transcriber.dart';
import '../core/lang.dart';
import '../l10n/l10n.dart';
import 'packs.dart';
import 'runtime.dart';

/// The capture loop never waits on a download or model initialization.
class LocalTranscriber implements Transcriber {
  LocalTranscriber({
    required this.source,
    required this.catalog,
    required this.create,
    required this.onInterim,
    required this.onFinal,
    required this.onStatus,
    required this.onStart,
  });

  final String source;
  final PackState Function() catalog;
  final RuntimeFactory create;
  final void Function(String) onInterim;
  final void Function(String, int, int) onFinal;
  final void Function(String?) onStatus;
  final void Function(int, String) onStart;
  final _pending = Queue<(Uint8List, int)>();
  LocalRuntime? _engine;
  Future<void>? _opening;
  Future<void>? _sending;
  int _elapsed = 0, _offset = 0;
  bool _closed = false, _ready = false, _failed = false;
  bool incomplete = false;

  @override
  Future<void> start() async {
    _prepare();
  }

  bool _prepare() {
    if (_closed || _failed) return false;
    if (_engine != null) return true;
    final state = catalog();
    if (state.loading) return true;
    final route = state.route(source, '', speech: true, translation: false);
    if (!route.speechSupported || route.missing.isNotEmpty) return false;
    final pack = route.packs.single;
    _engine = create();
    _opening = _open(pack);
    return true;
  }

  Future<void> _open(ModelPack pack) async {
    try {
      onStatus(tr('Loading local speech model…'));
      final engine = _engine!;
      await engine
          .open(pack, (event) {
            if (identical(_engine, engine)) _event(event);
          })
          .timeout(const Duration(seconds: 90));
      if (_closed || _failed) return;
      _ready = true;
      onStatus(null);
      onStart(_offset, pack.id);
      _drain();
    } catch (_) {
      if (_closed) return;
      if (!catalog().status(pack.id).installed) {
        // A stale inventory entry can disappear or fail validation at open.
        // Let a replacement join this recording just like a first install.
        _engine?.dispose();
        _engine = null;
        _pending.clear();
        _offset = _elapsed;
        incomplete = true;
        onStatus(null);
        return;
      }
      _fail();
    }
  }

  void _event(Map<String, dynamic> event) {
    if (_closed || _failed) return;
    if (event['failed'] == true) return _fail();
    final text = event['text'] as String;
    if (event['end'] == null) {
      onInterim(text);
    } else {
      onInterim('');
      final start = (_offset + (event['start'] as int)).clamp(0, _elapsed);
      final end = (_offset + (event['end'] as int)).clamp(start, _elapsed);
      if (text.trim().isNotEmpty) onFinal(text.trim(), start, end);
    }
  }

  @override
  void addAudio(Uint8List chunk, int chunkMs) {
    if (_closed) return;
    _elapsed += chunkMs;
    if (!_prepare()) {
      _pending.clear();
      _offset = _elapsed;
      incomplete = true;
      return;
    }
    _pending.add((chunk, chunkMs));
    // Bound the queue during slow startup. Never grow it for an entire meeting.
    if (_pending.length > 600) {
      if (_ready) return _fail();
      _offset += _pending.removeFirst().$2;
      incomplete = true;
    }
    _drain();
  }

  void _drain() {
    if (!_ready || _closed || _sending != null || _pending.isEmpty) return;
    _sending = _send().whenComplete(() {
      _sending = null;
      _drain();
    });
  }

  Future<void> _send() async {
    try {
      while (!_closed && _ready && _pending.isNotEmpty) {
        await _engine!.feed(_pending.removeFirst().$1);
      }
    } catch (_) {
      _fail();
    }
  }

  void _fail() {
    if (_closed || _failed) return;
    incomplete = true;
    _failed = true;
    _ready = false;
    _pending.clear();
    _engine?.dispose();
    onInterim('');
    onStatus(tr('Local transcription stopped. Audio recording continues.'));
  }

  void close() {
    _closed = true;
    _pending.clear();
    _engine?.dispose();
  }

  @override
  Future<void> finish() async {
    if (_closed) return;
    try {
      if (_opening != null) {
        await _opening!.timeout(const Duration(seconds: 4));
        await _sending?.timeout(const Duration(seconds: 2));
        if (_ready) {
          await _engine!.request('finish').timeout(const Duration(seconds: 4));
        }
      } else if (_elapsed > 0) {
        incomplete = true;
      }
    } catch (_) {
      incomplete = true;
    } finally {
      close();
    }
  }
}

/// Invoked in segment order by LiveTranslator. The intermediate language is never saved.
class LocalTranslation {
  LocalTranslation(this.source, this.catalog, this.create);
  final String source;
  final PackState Function() catalog;
  final RuntimeFactory create;
  final Map<String, LocalRuntime> _loaded = {};
  bool _closed = false;

  PackRoute route(String target) =>
      catalog().route(source, target, speech: false, translation: true);

  bool ready(String target) {
    final path = route(target);
    return path.translationSupported && path.missing.isEmpty;
  }

  Future<String> translate(String text, Lang target) async {
    final path = route(target.code);
    if (!path.translationSupported || path.missing.isNotEmpty) {
      throw StateError(tr('The local translation pack is unavailable.'));
    }
    final needed = path.packs.map((p) => p.id).toSet();
    for (final id in _loaded.keys.toList()) {
      if (!needed.contains(id)) _loaded.remove(id)?.dispose();
    }
    var output = text;
    for (final p in path.packs) {
      if (_closed) throw StateError('Closed');
      try {
        if (!_loaded.containsKey(p.id)) {
          final worker = _loaded[p.id] = create();
          await worker.open(p, (_) {}).timeout(const Duration(seconds: 90));
        }
        if (_closed) throw StateError('Closed');
        output = (await _loaded[p.id]!.request('translate', output)).trim();
        if (output.isEmpty) throw StateError('Empty translation');
      } catch (_) {
        _loaded.remove(p.id)?.dispose();
        throw StateError(
          tr('Local translation failed. The original text is still available.'),
        );
      }
    }
    return output;
  }

  void dispose() {
    _closed = true;
    for (final engine in _loaded.values) {
      engine.dispose();
    }
    _loaded.clear();
  }
}

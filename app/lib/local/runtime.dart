import 'dart:async';
import 'dart:convert';

import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'host_io.dart' if (dart.library.js_interop) 'host_web.dart';
import 'assets.dart';
import 'packs.dart';

abstract interface class LocalRuntime {
  Future<void> open(
    ModelPack pack,
    void Function(Map<String, dynamic>) onEvent,
  );
  Future<void> feed(Uint8List bytes);
  Future<String> request(String method, [String? text]);
  void dispose();
}

typedef RuntimeFactory = LocalRuntime Function();
final localRuntimeProvider = Provider<RuntimeFactory>((ref) {
  final manager = ref.read(localPacksProvider.notifier);
  return () => _Worker(manager);
});

class _Worker implements LocalRuntime {
  _Worker(this.manager);
  final LocalPacks manager;
  final _host = ModelHost();
  void Function()? _release;
  bool _closed = false;

  @override
  Future<void> open(
    ModelPack pack,
    void Function(Map<String, dynamic>) onEvent,
  ) async {
    _release = manager.acquire(pack);
    final dir = pack.folder;
    final runtime = utf8.decode(await loadLocalAsset('runtime.js'));
    final module = utf8.decode(await loadLocalAsset('$dir/engine.js'));
    if (_closed) throw StateError('Closed');
    await _host.init('$module\n$runtime', (data) {
      if (!_closed) onEvent(jsonDecode(data) as Map<String, dynamic>);
    });
    for (final name in pack.assets) {
      if (_closed) throw StateError('Closed');
      final data = await loadLocalAsset('$dir/$name');
      await _host.supply(name, true, data);
    }
    for (final file in pack.files) {
      if (_closed) throw StateError('Closed');
      await _host.supply(file.name, false, await manager.read(pack, file));
    }
    await _host.request(
      jsonEncode({
        'method': 'open',
        'value': {'source': pack.source, 'target': pack.target, 'id': pack.id},
      }),
    );
  }

  @override
  Future<void> feed(Uint8List bytes) => _host.feed(bytes);

  @override
  Future<String> request(String method, [String? text]) => _host
      .request(jsonEncode({'method': method, 'value': text}))
      .timeout(const Duration(seconds: 30));

  @override
  void dispose() {
    if (_closed) return;
    _closed = true;
    _release?.call();
    unawaited(_host.dispose().catchError((_) {}));
  }
}

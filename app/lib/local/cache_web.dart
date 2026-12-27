import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

import 'packs.dart';

/// No account data enters this origin-scoped cache. We never call fetch on a cache key.
class DeviceCache implements ModelCache, CapacityCheck {
  DeviceCache([this.name = 'meeting-local-models-v1']);
  final String name;
  Future<web.Cache> get _cache => web.window.caches.open(name).toDart;
  JSString _url(String key) =>
      Uri.base.resolve('/.meeting-models/$key').toString().toJS;

  @override
  Future<int?> freeBytes() async {
    final estimate = await web.window.navigator.storage.estimate().toDart;
    return (estimate.quota - estimate.usage).toInt();
  }

  @override
  Future<Map<String, int>> inventory() async {
    final cache = await _cache;
    final files = <String, int>{};
    for (final request in (await cache.keys().toDart).toDart) {
      final hit = await cache.match(request).toDart;
      if (hit != null) {
        files[Uri.parse(request.url).pathSegments.last] =
            int.tryParse(hit.headers.get('x-model-size') ?? '') ?? 0;
      }
    }
    return files;
  }

  @override
  Future<Uint8List> read(String key) async {
    final hit = await (await _cache).match(_url(key)).toDart;
    if (hit == null) throw StateError('Missing model');
    return (await hit.arrayBuffer().toDart).toDart.asUint8List();
  }

  @override
  Future<void> put(String key, Uint8List bytes) async {
    final res = web.Response(bytes.toJS);
    res.headers.set('x-model-size', bytes.length.toString());
    await (await _cache).put(_url(key), res).toDart;
  }

  @override
  Future<void> remove(String key) async {
    await (await _cache).delete(_url(key)).toDart;
  }
}

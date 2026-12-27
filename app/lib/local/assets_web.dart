import 'package:crypto/crypto.dart' show Digest;
import 'package:cryptography/cryptography.dart';
import 'package:flutter/services.dart';

import 'asset_hashes.dart';
import 'assets_native.dart' as bundle;
import 'cache_web.dart';

// A web build can load a previously unused Flutter asset over HTTP. Cache the
// exact app version of each worker and catalog before reporting a pack ready.
final _cache = DeviceCache('meeting-local-engines-v1');
final _assets = <String, Future<Uint8List>>{};

Future<Uint8List> loadAsset(String path) =>
    _assets.putIfAbsent(path, () => _read(path));

Future<Uint8List> _read(String path) async {
  final digest = localAssetHashes[path]!;
  Future<bool> valid(Uint8List data) async =>
      Digest((await Sha256().hash(data)).bytes).toString() == digest;
  try {
    try {
      final data = await _cache.read(digest);
      if (await valid(data)) return data;
    } catch (_) {
      // The first visit, browser eviction and private browsing can all miss.
    }
    final data = await bundle.loadAsset(path);
    if (!await valid(data)) throw StateError('Mismatched local engine asset');
    try {
      await _cache.put(digest, data);
    } catch (_) {
      // The in-memory copy still works offline while this tab is open.
    }
    return data;
  } catch (_) {
    _assets.remove(path);
    rethrow;
  }
}

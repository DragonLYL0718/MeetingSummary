import 'dart:async';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart' show compute, kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:crypto/crypto.dart' as crypto;

import '../l10n/l10n.dart';
import 'assets.dart';
import 'catalog.dart';
import 'cache_io.dart' if (dart.library.js_interop) 'cache_web.dart';

export 'catalog.dart';

abstract class ModelCache {
  Future<Map<String, int>> inventory();
  Future<Uint8List> read(String key);
  Future<void> put(String key, Uint8List bytes);
  Future<void> remove(String key);
}

abstract interface class CapacityCheck {
  Future<int?> freeBytes();
}

class _OutOfSpace implements Exception {}

Future<void> _prepareAssets(ModelPack pack) async {
  if (!kIsWeb || pack.assets.isEmpty) return;
  await Future.wait([
    loadLocalAsset('runtime.js'),
    loadLocalAsset('${pack.folder}/engine.js'),
    for (final name in pack.assets) loadLocalAsset('${pack.folder}/$name'),
  ]);
}

final modelCacheProvider = Provider<ModelCache>((ref) => DeviceCache());
final modelCatalogProvider = Provider((ref) => bundledCatalog);
final modelClientProvider = Provider<http.Client Function()>(
  (ref) => http.Client.new,
);
final localPacksProvider = NotifierProvider<LocalPacks, PackState>(
  LocalPacks.new,
);

String _sha(Uint8List data) => crypto.sha256.convert(data).toString();

Future<bool> _valid(PackFile file, Uint8List data) async {
  if (data.length != file.bytes) return false;
  // Use Web Crypto on the browser, and an isolate on native platforms.
  final hash = kIsWeb
      ? crypto.Digest((await Sha256().hash(data)).bytes).toString()
      : await compute(_sha, data);
  return hash == file.hash;
}

class _Download {
  _Download(this.client);
  final http.Client client;
  final abort = Completer<void>();
  int reserved = 0;
  void cancel() {
    if (!abort.isCompleted) abort.complete();
    client.close();
  }
}

class LocalPacks extends Notifier<PackState> {
  final _jobs = <String, _Download>{};
  final _leases = <String, int>{};
  final _removing = <String>{};
  late ModelCache _cache;
  int _generation = 0;

  @override
  PackState build() {
    _cache = ref.watch(modelCacheProvider);
    ref.onDispose(() {
      _generation++;
      for (final job in _jobs.values) {
        job.cancel();
      }
      _jobs.clear();
    });
    Future.microtask(reload);
    return const PackState(loading: true);
  }

  Future<void> reload() async {
    if (!ref.mounted || _jobs.isNotEmpty || _removing.isNotEmpty) return;
    final version = ++_generation;
    try {
      final packs = await ref.read(modelCatalogProvider)();
      final available = await _cache.inventory();
      if (kIsWeb) {
        final warmed = <String>{};
        for (final p in packs) {
          if (p.files.every((f) => available[p.key(f)] == f.bytes) &&
              warmed.add(p.folder)) {
            await _prepareAssets(p);
          }
        }
      }
      if (!ref.mounted || version != _generation) return;
      state = PackState(
        packs: packs,
        statuses: {
          for (final p in packs)
            p.id: PackStatus(
              installed: p.files.every((f) => available[p.key(f)] == f.bytes),
              inUse: _leases.containsKey(p.id),
            ),
        },
      );
    } catch (_) {
      if (ref.mounted && version == _generation) {
        state = PackState(
          packs: state.packs,
          statuses: state.statuses,
          error: tr('Could not read language packs. Please retry.'),
        );
      }
    }
  }

  void _set(String id, PackStatus value) {
    if (!ref.mounted) return;
    state = PackState(
      packs: state.packs,
      statuses: {...state.statuses, id: value},
    );
  }

  /// Keep the bytes available until the last runtime that uses them has closed.
  void Function() acquire(ModelPack p) {
    if (!state.status(p.id).installed || _removing.contains(p.id)) {
      throw StateError('Model not installed');
    }
    _leases[p.id] = (_leases[p.id] ?? 0) + 1;
    _set(p.id, const PackStatus(installed: true, inUse: true));
    var done = false;
    return () {
      if (done) return;
      done = true;
      final n = (_leases[p.id] ?? 1) - 1;
      if (n > 0) {
        _leases[p.id] = n;
      } else {
        _leases.remove(p.id);
        if (ref.mounted) {
          final old = state.status(p.id);
          _set(p.id, PackStatus(installed: old.installed, error: old.error));
        }
      }
    };
  }

  Future<Uint8List> read(ModelPack pack, PackFile file) async {
    final key = pack.key(file);
    try {
      final bytes = await _cache.read(key);
      if (await _valid(file, bytes)) return bytes;
      await _cache.remove(key);
    } catch (_) {
      // Cache eviction and incomplete external storage are recoverable.
    }
    _set(
      pack.id,
      PackStatus(
        error: tr('Missing or damaged language pack. Download it again.'),
      ),
    );
    throw StateError('Invalid local model');
  }

  void cancel(String id) => _jobs[id]?.cancel();

  Future<void> _checkSpace() async {
    final cache = _cache;
    if (cache is! CapacityCheck) return;
    int? free;
    try {
      free = await (cache as CapacityCheck).freeBytes();
    } catch (_) {
      // Estimates are not exposed in every browser or platform environment.
    }
    final pending = _jobs.values.fold<int>(0, (n, j) => n + j.reserved);
    // Workers decompress into memory. Leave additional space for the recording.
    if (free != null && free < pending + 64 * 1024 * 1024) {
      throw _OutOfSpace();
    }
  }

  Future<void> download(ModelPack pack) async {
    final id = pack.id;
    if (_jobs.containsKey(id) ||
        _removing.contains(id) ||
        state.status(id).installed) {
      return;
    }
    _generation++;
    final job = _Download(ref.read(modelClientProvider)());
    job.reserved = pack.bytes;
    _jobs[id] = job;
    _set(id, const PackStatus(downloading: true));
    int written = 0;
    final total = pack.bytes;
    var last = -1;
    void check() {
      if (job.abort.isCompleted || !ref.mounted) throw StateError('Cancelled');
    }

    try {
      await _checkSpace();
      check();
      await _prepareAssets(pack);
      final available = await _cache.inventory();
      for (final file in pack.files) {
        check();
        final key = pack.key(file);
        if (available[key] == file.bytes &&
            await _valid(file, await _cache.read(key))) {
          written += file.bytes;
          job.reserved -= file.bytes;
          continue;
        }
        final partial = '$key.partial';
        final bytes = Uint8List(file.bytes);
        var offset = 0;
        final saved = available[partial] ?? 0;
        if (saved > 0 && saved < file.bytes) {
          try {
            final chunk = await _cache.read(partial);
            if (chunk.length == saved) {
              bytes.setAll(0, chunk);
              offset = saved;
            }
          } catch (_) {
            // The browser or OS may have evicted a partial download.
          }
        }
        check();
        final req = http.AbortableRequest(
          'GET',
          file.url,
          abortTrigger: job.abort.future,
        );
        if (offset > 0) req.headers['Range'] = 'bytes=$offset-';
        final res = await job.client
            .send(req)
            .timeout(const Duration(seconds: 45));
        if (res.statusCode == 200) {
          offset = 0;
        } else if (res.statusCode != 206 || offset == 0) {
          if (res.statusCode == 416) await _cache.remove(partial);
          throw StateError('Download failed');
        }
        try {
          await for (final chunk in res.stream.timeout(
            const Duration(seconds: 45),
          )) {
            check();
            if (offset + chunk.length > file.bytes) {
              throw const FormatException('Unexpected file size');
            }
            bytes.setRange(offset, offset + chunk.length, chunk);
            offset += chunk.length;
            final progress = (written + offset) / total;
            if ((progress * 100).floor() != last) {
              last = (progress * 100).floor();
              _set(id, PackStatus(downloading: true, progress: progress));
            }
          }
          if (offset != file.bytes) throw StateError('Incomplete download');
        } on FormatException {
          rethrow;
        } catch (_) {
          if (!job.abort.isCompleted && offset > saved && offset < file.bytes) {
            await _checkSpace();
            await _cache.put(partial, Uint8List.sublistView(bytes, 0, offset));
          }
          rethrow;
        }
        check();
        if (!await _valid(file, bytes)) {
          throw const FormatException('Checksum mismatch');
        }
        check();
        if (saved > 0) await _cache.remove(partial);
        await _checkSpace();
        await _cache.put(key, bytes);
        written += offset;
        job.reserved -= file.bytes;
      }
      check();
      _set(id, const PackStatus(installed: true));
      // A revision is only retired once every replacement file has verified.
      final keep = pack.files.map(pack.key).toSet();
      for (final key in available.keys) {
        if (key.startsWith('${id}_') && !keep.contains(key)) {
          try {
            await _cache.remove(key);
          } catch (_) {}
        }
      }
    } catch (e) {
      final cancelled = job.abort.isCompleted;
      if (cancelled || e is FormatException || e is _OutOfSpace) {
        for (final file in pack.files) {
          try {
            await _cache.remove(pack.key(file));
            await _cache.remove('${pack.key(file)}.partial');
          } catch (_) {}
        }
      }
      _set(
        id,
        PackStatus(
          error: cancelled
              ? null
              : e is _OutOfSpace
              ? tr('Not enough free space. Free up storage and retry.')
              : e is FormatException
              ? tr('Language pack verification failed. Please retry.')
              : tr(
                  'Download failed. Check your connection and available storage.',
                ),
        ),
      );
    } finally {
      _jobs.remove(id);
      job.client.close();
    }
  }

  Future<void> remove(ModelPack pack) async {
    final id = pack.id;
    if (_jobs.containsKey(id) ||
        _leases.containsKey(id) ||
        !_removing.add(id)) {
      return;
    }
    _generation++;
    try {
      for (final key in (await _cache.inventory()).keys) {
        if (key.startsWith('${pack.id}_')) await _cache.remove(key);
      }
      _set(id, const PackStatus());
    } catch (_) {
      _set(id, PackStatus(error: tr('Could not remove this language pack.')));
    } finally {
      _removing.remove(id);
    }
  }
}

import 'dart:async';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:meeting_summary/local/asset_hashes.dart';
import 'package:meeting_summary/local/assets.dart';
import 'package:meeting_summary/local/packs.dart';

class _Cache implements ModelCache, CapacityCheck {
  final data = <String, Uint8List>{};
  int? free;
  @override
  Future<int?> freeBytes() async => free;
  @override
  Future<Map<String, int>> inventory() async =>
      data.map((k, v) => MapEntry(k, v.length));
  @override
  Future<Uint8List> read(String key) async => data[key]!;
  @override
  Future<void> put(String key, Uint8List bytes) async {
    data[key] = Uint8List.fromList(bytes);
  }

  @override
  Future<void> remove(String key) async {
    data.remove(key);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'the downloadable catalog and all executable assets match the web pins',
    () async {
      for (final entry in localAssetHashes.entries) {
        expect(
          sha256.convert(await loadLocalAsset(entry.key)).toString(),
          entry.value,
          reason: entry.key,
        );
      }
      final packs = await bundledCatalog();
      final state = PackState(packs: packs);
      expect(state.sources, hasLength(29));
      final pairs = packs.where((p) => !p.isSpeech);
      expect(pairs, hasLength(114));
      expect(pairs.map((p) => p.source).toSet(), hasLength(58));
      for (final pack in packs) {
        final route = state.route(
          pack.source,
          pack.target ?? '',
          speech: pack.isSpeech,
          translation: !pack.isSpeech,
        );
        expect(route.packs.single, same(pack), reason: pack.id);
        expect(route.downloadBytes, pack.bytes);
        expect(pack.license, isNotEmpty);
        expect(
          pack.files.map((f) => f.name).toSet(),
          hasLength(pack.files.length),
        );
        for (final f in pack.files) {
          expect(
            f.url.host,
            pack.isSpeech
                ? 'huggingface.co'
                : 'firefox-settings-attachments.cdn.mozilla.net',
          );
        }
      }
    },
  );

  test(
    'routes keep script distinctions and only count missing dependencies',
    () async {
      final state = PackState(
        packs: await bundledCatalog(),
        statuses: const {'moz-en-zh': PackStatus(installed: true)},
      );
      PackRoute route(String from, String to) =>
          state.route(from, to, speech: true, translation: true);
      final pivot = route('ja-JP', 'zh-Hans');
      expect(pivot.pivot, isTrue);
      expect(pivot.packs.map((p) => p.id), [
        'vosk-ja',
        'moz-ja-en',
        'moz-en-zh',
      ]);
      expect(pivot.missing.map((p) => p.id), ['vosk-ja', 'moz-ja-en']);
      expect(pivot.downloadBytes, pivot.packs[0].bytes + pivot.packs[1].bytes);
      expect(route('en-GB', 'zh-TW').packs.last.target, 'zh-Hant');
      expect(route('cmn-Hans-CN', 'zh').packs.single.id, 'vosk-zh');
      expect(route('zh-Hant', 'zh-Hans').pivot, isTrue);
      expect(route('yue', 'en').speechSupported, isFalse);
      expect(route('en', 'yue').translationSupported, isFalse);
      expect(route('eo', 'zh').translationSupported, isFalse);
      expect(
        state.targets('ja').map((p) => p.code),
        containsAll(['zh', 'zh-Hant', 'en']),
      );
      expect(state.targets('ja').map((p) => p.code), isNot(contains('ja')));
    },
  );

  group('pack installation', () {
    final contents = Uint8List.fromList([1, 2, 3, 4]);
    final pack = ModelPack({
      'id': 'test-en',
      'name': 'English',
      'source': 'en',
      'license': 'test',
      'version': '1',
      'files': [
        {
          'name': 'data',
          'url': 'https://example.invalid/pack',
          'bytes': 4,
          'sha256': sha256.convert(contents).toString(),
        },
      ],
    }, const []);
    final key = pack.key(pack.files.single);
    late _Cache cache;
    late ProviderContainer c;
    late LocalPacks manager;
    late List<http.Request> requests;
    late Future<http.Response> Function(http.Request) respond;
    PackStatus status() => c.read(localPacksProvider).status(pack.id);

    setUp(() async {
      requests = [];
      respond = (_) async => http.Response.bytes(contents, 200);
      cache = _Cache();
      c = ProviderContainer(
        overrides: [
          modelCacheProvider.overrideWithValue(cache),
          modelCatalogProvider.overrideWithValue(() async => [pack]),
          modelClientProvider.overrideWithValue(
            () => MockClient((req) {
              requests.add(req);
              return respond(req);
            }),
          ),
        ],
      );
      addTearDown(c.dispose);
      manager = c.read(localPacksProvider.notifier);
      await Future<void>.delayed(Duration.zero);
      await manager.reload();
      expect(requests, isEmpty);
    });

    test(
      'coalesces downloads, persists, protects leases and handles eviction',
      () async {
        await Future.wait([manager.download(pack), manager.download(pack)]);
        expect(requests, hasLength(1));
        await manager.reload();
        expect(status().installed, isTrue);
        final release = manager.acquire(pack), release2 = manager.acquire(pack);
        release();
        release();
        await manager.remove(pack);
        expect(status().inUse, isTrue);
        expect(await manager.read(pack, pack.files.single), contents);
        release2();
        expect(status().inUse, isFalse);
        cache.data.clear();
        await manager.reload();
        expect(status().installed, isFalse);
        expect(requests, hasLength(1));
      },
    );

    test(
      'rechecks a same-length damaged file before use and allows redownload',
      () async {
        cache.data[key] = Uint8List(4);
        await manager.reload();
        expect(status().installed, isTrue);
        await expectLater(
          manager.read(pack, pack.files.single),
          throwsStateError,
        );
        expect(status().installed, isFalse);
        expect(status().error, isNotNull);
        await manager.download(pack);
        expect(status().installed, isTrue);
        expect(status().error, isNull);
      },
    );

    test(
      'preserves the previous revision on checksum failure then retires it',
      () async {
        final old = '${pack.id}_old';
        cache.data[old] = Uint8List(1);
        respond = (_) async => http.Response.bytes(Uint8List(4), 200);
        await manager.download(pack);
        expect(status().error, contains('verification'));
        expect(cache.data.keys, [old]);
        respond = (_) async => http.Response.bytes(contents, 200);
        await manager.download(pack);
        expect(cache.data.keys, [key]);
        await manager.remove(pack);
        expect(cache.data, isEmpty);
      },
    );

    for (final ranged in [false, true]) {
      test(
        'retries interrupted transfer when server honors range: $ranged',
        () async {
          respond = (_) async => http.Response.bytes([1, 2], 200);
          await manager.download(pack);
          expect(status().installed, isFalse);
          expect(cache.data['$key.partial'], [1, 2]);
          respond = (req) async {
            expect(req.headers['range'], 'bytes=2-');
            return ranged
                ? http.Response.bytes([3, 4], 206)
                : http.Response.bytes(contents, 200);
          };
          await manager.download(pack);
          expect(status().installed, isTrue);
          expect(cache.data.keys, [key]);
          expect(cache.data[key], contents);
        },
      );
    }

    test(
      'cancel does not install or report an error even if data arrives late',
      () async {
        final wait = Completer<http.Response>();
        final started = Completer<void>();
        respond = (_) {
          started.complete();
          return wait.future;
        };
        final download = manager.download(pack);
        await started.future;
        expect(status().downloading, isTrue);
        manager.cancel(pack.id);
        wait.complete(http.Response.bytes(contents, 200));
        await download;
        expect(status().error, isNull);
        expect(status().installed, isFalse);
        expect(cache.data, isEmpty);
      },
    );

    test('storage reserve is checked before any network request', () async {
      cache.free = 1024;
      await manager.download(pack);
      expect(requests, isEmpty);
      expect(cache.data, isEmpty);
      expect(status().error, contains('space'));
    });
  });
}

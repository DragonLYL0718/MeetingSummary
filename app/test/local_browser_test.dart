// Run via node tool/local_browser_test.mjs with the local fixtures it describes.
@TestOn('browser')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:meeting_summary/core/lang.dart';
import 'package:meeting_summary/local/live.dart';
import 'package:meeting_summary/local/packs.dart';
import 'package:meeting_summary/local/runtime.dart';
import 'package:web/web.dart' as web;

const _port = int.fromEnvironment('MODEL_FIXTURE_PORT');

Future<void> _checkDigits(
  LocalRuntime speech,
  ModelPack pack,
  Uint8List pcm,
) async {
  final finals = <Map<String, dynamic>>[];
  final lastPartial = Completer<void>();
  await speech.open(pack, (event) {
    if (event['end'] != null) {
      finals.add(event);
    } else if (!lastPartial.isCompleted &&
        (event['text'] as String).endsWith('three')) {
      lastPartial.complete();
    }
  });
  for (var offset = 0; offset < pcm.length; offset += 3200) {
    final end = (offset + 3200).clamp(0, pcm.length);
    await speech.feed(Uint8List.sublistView(pcm, offset, end));
  }
  // The sample ends in speech. Flushing should produce the last segment once.
  await lastPartial.future.timeout(const Duration(seconds: 20));
  final beforeStop = finals.length;
  expect(beforeStop, greaterThan(0));
  await speech.request('finish');
  expect(finals, hasLength(beforeStop + 1));
  expect(finals.first['text'], startsWith('one'));
  expect(finals.last['text'], endsWith('three'));
  var previousEnd = 0;
  for (final event in finals) {
    final start = event['start'] as int;
    final end = event['end'] as int;
    expect(start, greaterThanOrEqualTo(previousEnd));
    expect(end, inInclusiveRange(start + 1, pcm.length ~/ 32));
    previousEnd = end;
  }
}

/// Redirect only the selected catalog URLs to a loopback server. The real
/// download, SHA-256 verification and browser storage run unchanged.
class _FixtureClient extends http.BaseClient {
  _FixtureClient(this.files);

  final Map<Uri, String> files;
  final _client = http.Client();

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    final hash = files[request.url] ?? fail('Unexpected download');
    return _client.send(
      http.Request('GET', Uri.http('127.0.0.1:$_port', '/$hash')),
    );
  }

  @override
  void close() => _client.close();
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'download into the browser cache and run real speech, direct and pivot workers',
    () async {
      // flutter test --platform chrome serves the test harness without app
      // assets. Supply the exact bundled bytes on its asset channel.
      var connected = true;
      final unexpectedRequests = <String>[];
      binding.defaultBinaryMessenger.setMockMessageHandler('flutter/assets', (
        data,
      ) async {
        final key = utf8.decode(Uint8List.sublistView(data!));
        if (!connected) {
          unexpectedRequests.add(key);
          fail('Unexpected asset request after installation');
        }
        final bytes = await http.readBytes(
          Uri.http('127.0.0.1:$_port', '/$key'),
        );
        return ByteData.sublistView(bytes);
      });
      addTearDown(
        () => binding.defaultBinaryMessenger.setMockMessageHandler(
          'flutter/assets',
          null,
        ),
      );
      final packs = (await bundledCatalog())
          .where(
            (p) => const {'vosk-en', 'moz-en-zh', 'moz-ja-en'}.contains(p.id),
          )
          .toList();
      expect(packs, hasLength(3));
      final files = {
        for (final p in packs)
          for (final f in p.files) f.url: f.hash,
      };
      final installer = ProviderContainer(
        overrides: [
          modelClientProvider.overrideWithValue(() => _FixtureClient(files)),
        ],
      );
      try {
        final manager = installer.read(localPacksProvider.notifier);
        await Future<void>.delayed(Duration.zero);
        await manager.reload();
        for (final pack in packs) {
          await manager.download(pack);
          final status = installer.read(localPacksProvider).status(pack.id);
          expect(
            status.installed,
            isTrue,
            reason: '${pack.id}: ${status.error}',
          );
        }
      } finally {
        installer.dispose();
      }

      final sample = const bool.fromEnvironment('HAS_VOSK_SAMPLE')
          ? await http.readBytes(Uri.http('127.0.0.1:$_port', '/digits.pcm'))
          : null;

      // The fixture server closes after the last file. Block new fetches in
      // the test frame and its Blob workers, including third-party endpoints.
      connected = false;
      web.document.head!.appendChild(
        web.HTMLMetaElement()
          ..httpEquiv = 'Content-Security-Policy'
          ..content = "connect-src 'none'",
      );
      final offline = ProviderContainer(
        overrides: [
          modelClientProvider.overrideWithValue(() {
            unexpectedRequests.add('model');
            fail('Unexpected download after installation');
          }),
        ],
      );
      addTearDown(offline.dispose);
      PackState catalog() => offline.read(localPacksProvider);
      final manager = offline.read(localPacksProvider.notifier);
      await Future<void>.delayed(Duration.zero);
      await manager.reload();
      for (final pack in packs) {
        expect(catalog().status(pack.id).installed, isTrue);
      }
      final create = offline.read(localRuntimeProvider);
      final pack = packs.singleWhere((p) => p.isSpeech);
      final speech = create();
      final results = <Map<String, dynamic>>[];
      try {
        await speech.open(pack, results.add);
        await manager.remove(pack);
        expect(catalog().status(pack.id).inUse, isTrue);
        for (var i = 0; i < 40; i++) {
          await speech.feed(Uint8List(3200));
        }
        await speech.request('finish');
        expect(results, isEmpty);
      } finally {
        speech.dispose();
      }
      expect(catalog().status(pack.id).inUse, isFalse);

      if (sample != null) {
        final digits = create();
        try {
          await _checkDigits(digits, pack, sample);
        } finally {
          digits.dispose();
        }
      }

      const target = Lang('zh-Hans', '简体中文');
      final direct = LocalTranslation('en', catalog, create);
      try {
        expect(direct.route(target.code).pivot, isFalse);
        expect(
          await direct.translate(
            'The meeting starts at three tomorrow.',
            target,
          ),
          contains('会议'),
        );
      } finally {
        direct.dispose();
      }
      final viaEnglish = LocalTranslation('ja', catalog, create);
      try {
        expect(viaEnglish.route(target.code).pivot, isTrue);
        expect(
          await viaEnglish.translate('明日の会議は午後三時に始まります。', target),
          contains('会议'),
        );
      } finally {
        viaEnglish.dispose();
      }
      for (final model in packs) {
        expect(catalog().status(model.id).inUse, isFalse);
        await manager.remove(model);
      }
      await manager.reload();
      expect(catalog().statuses.values.where((s) => s.installed), isEmpty);
      expect(unexpectedRequests, isEmpty);
    },
    skip: _port == 0,
    timeout: const Timeout(Duration(minutes: 3)),
  );
}

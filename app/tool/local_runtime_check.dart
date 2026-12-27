// Optional native smoke test. Uses an isolated temporary directory, no microphone,
// account, saved recordings or existing model files. Downloads three real packs.
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:material_ui/material_ui.dart';
import 'package:meeting_summary/local/runtime.dart';
import 'package:meeting_summary/local/packs.dart';

class _TempCache implements ModelCache {
  _TempCache(this.root);
  final Directory root;
  File file(String key) => File('${root.path}/$key');
  @override
  Future<Map<String, int>> inventory() async {
    final sizes = <String, int>{};
    await for (final entry in root.list()) {
      sizes[entry.uri.pathSegments.last] = (await entry.stat()).size;
    }
    return sizes;
  }

  @override
  Future<Uint8List> read(String key) => file(key).readAsBytes();
  @override
  Future<void> put(String key, Uint8List bytes) async =>
      file(key).writeAsBytes(bytes);
  @override
  Future<void> remove(String key) async {
    if (await file(key).exists()) await file(key).delete();
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final status = ValueNotifier<String>('Starting');
  runApp(
    MaterialApp(
      home: Scaffold(
        body: Center(
          child: ValueListenableBuilder(
            valueListenable: status,
            builder: (_, value, _) => Text(value),
          ),
        ),
      ),
    ),
  );
  final timer = Stopwatch()..start();
  void log(String line) {
    status.value = line;
    stdout.writeln('${timer.elapsedMilliseconds} ms  $line');
  }

  final dir = await Directory.systemTemp.createTemp('meeting-local-test');
  final container = ProviderContainer(
    overrides: [modelCacheProvider.overrideWithValue(_TempCache(dir))],
  );
  final factory = container.read(localRuntimeProvider);
  final manager = container.read(localPacksProvider.notifier);
  PackState state() => container.read(localPacksProvider);
  final speech = factory();
  final direct = factory();
  final pivot = factory();
  var code = 1;
  try {
    await Future<void>.delayed(Duration.zero);
    await manager.reload();
    ModelPack pack(String id) => state().packs.singleWhere((p) => p.id == id);
    for (final id in ['moz-en-zh', 'moz-ja-en', 'vosk-en']) {
      log('Downloading $id');
      await manager.download(pack(id));
      if (!state().status(id).installed) {
        throw StateError(state().status(id).error ?? id);
      }
    }
    Uint8List pcm = Uint8List(3200 * 40);
    const digits = bool.fromEnvironment('TEST_VOSK_DIGITS');
    if (digits) {
      log('Fetching Vosk public test sample');
      final wav = await http
          .readBytes(
            Uri.https(
              'raw.githubusercontent.com',
              'alphacep/vosk-api/master/python/example/test.wav',
            ),
          )
          .timeout(const Duration(seconds: 30));
      if (sha256.convert(wav).toString() !=
          'dcfea5712c43a43ba7ae8083afb39d36993e5a69c46e88b68aaa72b65cb615bb') {
        throw StateError('Unexpected Vosk sample');
      }
      pcm = Uint8List.sublistView(
        wav,
        String.fromCharCodes(wav).indexOf('data') + 8,
      );
    }
    log('Loading English speech');
    bool failed = false;
    var partials = 0;
    final finals = <Map<String, dynamic>>[];
    await speech
        .open(pack('vosk-en'), (event) {
          if (event['failed'] == true) failed = true;
          if (event['end'] != null) {
            finals.add(event);
          } else if (event['text'] != '') {
            partials++;
          }
        })
        .timeout(const Duration(seconds: 90));
    log('Feeding ${pcm.length ~/ 32} ms of PCM');
    for (int i = 0; i < pcm.length; i += 3200) {
      await speech.feed(
        Uint8List.sublistView(pcm, i, min(pcm.length, i + 3200)),
      );
    }
    await speech.request('finish');
    if (failed) throw StateError('Speech worker failed');
    log('$partials partials, ${finals.length} finals');
    if (digits &&
        (partials == 0 ||
            finals.length != 3 ||
            !(finals.last['text'] as String).endsWith('three') ||
            (finals.last['end'] as int) > pcm.length ~/ 32)) {
      throw StateError('Speech results were incomplete');
    }
    log('Loading English to Chinese');
    await direct
        .open(pack('moz-en-zh'), (_) {})
        .timeout(const Duration(seconds: 90));
    final zh = await direct.request(
      'translate',
      'The meeting starts tomorrow at three.',
    );
    log('EN → ZH  $zh');
    await pivot
        .open(pack('moz-ja-en'), (_) {})
        .timeout(const Duration(seconds: 90));
    final en = await pivot.request('translate', '明日の会議は午後三時から始まります。');
    final via = await direct.request('translate', en);
    log('JA → EN → ZH  $en → $via');
    if (!RegExp('[a-zA-Z]').hasMatch(en) ||
        [zh, via].any((s) => !RegExp('[一-鿿]').hasMatch(s))) {
      throw StateError('Unexpected translation output');
    }
    log('PASS');
    code = 0;
  } catch (e, s) {
    log('FAIL $e\n$s');
  } finally {
    for (final runtime in [speech, direct, pivot]) {
      runtime.dispose();
    }
    container.dispose();
    await dir.delete(recursive: true);
    if (Platform.isMacOS || Platform.isWindows) {
      await stdout.flush();
      exit(code);
    }
  }
}

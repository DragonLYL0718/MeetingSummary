import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_summary/ai/translator.dart';
import 'package:meeting_summary/core/lang.dart';
import 'package:meeting_summary/local/catalog.dart';
import 'package:meeting_summary/local/live.dart';
import 'package:meeting_summary/local/runtime.dart';

class _Runtime implements LocalRuntime {
  late ModelPack pack;
  late void Function(Map<String, dynamic>) event;
  final frames = <int>[];
  final calls = <(String, String?)>[];
  Completer<void>? opening, sending;
  void Function()? onFinish;
  String Function(String)? translate;
  bool disposed = false;

  @override
  Future<void> open(
    ModelPack pack,
    void Function(Map<String, dynamic>) onEvent,
  ) async {
    this.pack = pack;
    event = onEvent;
    await opening?.future;
  }

  @override
  Future<void> feed(Uint8List bytes) async {
    frames.add(bytes.first);
    await sending?.future;
  }

  @override
  Future<String> request(String method, [String? text]) async {
    calls.add((method, text));
    if (method == 'translate') return translate!(text!);
    if (method != 'finish') throw StateError('Unexpected runtime method');
    onFinish?.call();
    return '';
  }

  @override
  void dispose() => disposed = true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late List<ModelPack> packs;
  setUpAll(() async => packs = await bundledCatalog());
  PackState installed(List<String> ids) => PackState(
    packs: packs,
    statuses: {for (final id in ids) id: const PackStatus(installed: true)},
  );

  group('Local speech', () {
    late _Runtime worker;
    late PackState catalog;
    late LocalTranscriber live;
    late List<(int, String)> starts;
    late List<(String, int, int)> captions;
    late List<String> interim;
    late List<String?> status;

    void frame(int id) => live.addAudio(Uint8List.fromList([id, 0]), 100);

    setUp(() {
      worker = _Runtime();
      catalog = installed(['vosk-en']);
      starts = [];
      captions = [];
      interim = [];
      status = [];
      live = LocalTranscriber(
        source: 'en-US',
        catalog: () => catalog,
        create: () => worker,
        onInterim: interim.add,
        onFinal: (text, start, end) => captions.add((text, start, end)),
        onStatus: status.add,
        onStart: (ms, id) => starts.add((ms, id)),
      );
    });

    testWidgets(
      'a late install starts on the recorded timeline, excluding pauses',
      (tester) async {
        catalog = installed([]);
        await live.start();
        frame(1);
        frame(2);
        // A paused microphone emits no frames. Wall-clock time must not move the caption offset.
        await tester.pump(const Duration(minutes: 3));
        expect(starts, isEmpty);
        catalog = installed(['vosk-en']);
        worker.opening = Completer();
        frame(3);
        frame(4);
        expect(worker.frames, isEmpty);
        worker.opening!.complete();
        await tester.pump();
        expect(starts, [(200, 'vosk-en')]);
        expect(worker.frames, [3, 4]);
        expect(status.last, isNull);
        worker.event({'text': 'Next'});
        worker.event({'text': ' Next item ', 'start': 30, 'end': 300});
        expect(interim, ['Next', '']);
        expect(captions, [('Next item', 230, 400)]);
        expect(live.incomplete, isTrue);
        await live.finish();
      },
    );

    testWidgets('a corrupt pack can be replaced during capture', (
      tester,
    ) async {
      worker.opening = Completer<void>();
      await live.start();
      frame(1);
      catalog = installed([]);
      final stale = worker;
      stale.opening!.completeError(StateError('Evicted'));
      await tester.pump();
      expect(stale.disposed, isTrue);
      frame(2);
      worker = _Runtime();
      catalog = installed(['vosk-en']);
      frame(3);
      await tester.pump();
      stale.event({'text': 'Ignore me', 'start': 0, 'end': 20});
      expect(captions, isEmpty);
      expect(starts, [(200, 'vosk-en')]);
      expect(worker.frames, [3]);
      expect(live.incomplete, isTrue);
      await live.finish();
    });

    testWidgets('startup backlog is bounded and advances the caption origin', (
      tester,
    ) async {
      worker.opening = Completer();
      await live.start();
      frame(1);
      for (var i = 0; i < 600; i++) {
        frame(2);
      }
      worker.opening!.complete();
      await tester.pump();
      expect(worker.frames, hasLength(600));
      expect(worker.frames.first, 2);
      expect(starts.single, (100, 'vosk-en'));
      expect(live.incomplete, isTrue);
      await live.finish();
    });

    testWidgets(
      'stop drains pending frames and accepts the final result once',
      (tester) async {
        worker.sending = Completer();
        worker.onFinish = () =>
            worker.event({'text': 'Done', 'start': 20, 'end': 180});
        await live.start();
        frame(1);
        frame(2);
        await tester.pump();
        final stop = live.finish();
        await tester.pump();
        expect(worker.frames, [1]);
        expect(worker.calls, isEmpty);
        worker.sending!.complete();
        await stop;
        expect(worker.frames, [1, 2]);
        expect(worker.disposed, isTrue);
        worker.event({'text': 'Late', 'start': 180, 'end': 190});
        frame(3);
        await live.finish();
        expect(worker.calls, [('finish', null)]);
        expect(captions, [('Done', 20, 180)]);
        expect(live.incomplete, isFalse);
      },
    );

    testWidgets(
      'stop does not wait indefinitely or restart after slow initialization',
      (tester) async {
        worker.opening = Completer();
        await live.start();
        frame(1);
        final stop = live.finish();
        await tester.pump(const Duration(seconds: 5));
        await stop;
        worker.opening!.complete();
        await tester.pump();
        expect(live.incomplete, isTrue);
        expect(worker.disposed, isTrue);
        expect(worker.frames, isEmpty);
        expect(starts, isEmpty);
      },
    );

    testWidgets(
      'runtime failure keeps existing captions and ignores later callbacks',
      (tester) async {
        await live.start();
        frame(1);
        await tester.pump();
        worker.event({'text': 'Saved', 'start': 0, 'end': 80});
        worker.event({'text': 'draft'});
        worker.event({'failed': true});
        worker.event({'text': 'ignored', 'start': 80, 'end': 100});
        frame(2);
        await live.finish();
        expect(live.incomplete, isTrue);
        expect(worker.disposed, isTrue);
        expect(worker.frames, [1]);
        expect(interim.last, isEmpty);
        expect(status.last, contains('Audio recording continues'));
        expect(captions, [('Saved', 0, 80)]);
      },
    );
  });

  group('Local translation', () {
    const en = Lang('en', 'English');
    const zh = Lang('zh-Hans', '简体中文');
    late PackState catalog;
    late LocalTranslation translation;
    late List<_Runtime> workers;

    setUp(() {
      catalog = installed(['moz-ja-en', 'moz-en-zh']);
      workers = [];
      translation = LocalTranslation('ja', () => catalog, () {
        final worker = _Runtime();
        worker.translate = (text) =>
            worker.pack.source == 'ja' ? ' Hello ' : ' 你好 ';
        workers.add(worker);
        return worker;
      });
    });
    tearDown(() => translation.dispose());

    test(
      'missing second pack prevents partial translation until installed',
      () async {
        catalog = installed(['moz-ja-en']);
        expect(translation.ready(zh.code), isFalse);
        await expectLater(translation.translate('こんにちは', zh), throwsStateError);
        expect(workers, isEmpty);
        catalog = installed(['moz-ja-en', 'moz-en-zh']);
        expect(translation.ready(zh.code), isTrue);
        expect(await translation.translate('こんにちは', zh), '你好');
        expect(workers.map((w) => w.pack.id), ['moz-ja-en', 'moz-en-zh']);
        expect(workers.last.calls, [('translate', 'Hello')]);
      },
    );

    test(
      'direct translation reuses one worker and releases the unused pivot leg',
      () async {
        expect(await translation.translate('こんにちは', zh), '你好');
        expect(await translation.translate('こんにちは', en), 'Hello');
        expect(workers, hasLength(2));
        expect(workers.first.calls, hasLength(2));
        expect(workers.first.disposed, isFalse);
        expect(workers.last.disposed, isTrue);
        translation.dispose();
        expect(workers.first.disposed, isTrue);
      },
    );

    test('a failed second leg never publishes the intermediate text and can recover', () async {
      await translation.translate('こんにちは', zh);
      final second = workers.last;
      second.translate = (_) => throw StateError('synthetic failure');
      final output = <String>[];
      final status = <String?>[];
      final live = LiveTranslator(translation.translate, onStatus: status.add);
      live.translate('こんにちは', zh.encode(), output.add);
      live.translate('こんにちは', zh.encode(), output.add);
      await live.finish();
      expect(status.first, contains('original text'));
      expect(status.last, isNull);
      expect(output, ['你好']);
      expect(second.disposed, isTrue);
      expect(workers.map((w) => w.pack.id), [
        'moz-ja-en',
        'moz-en-zh',
        'moz-en-zh',
      ]);
      expect(workers.first.calls, hasLength(3));
    });
  });
}

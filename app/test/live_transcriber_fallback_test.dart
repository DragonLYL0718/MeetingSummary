import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_summary/ai/live_transcriber.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

class _Sink extends Fake implements WebSocketSink {
  final sent = <Map<String, dynamic>>[];
  bool closed = false;

  @override
  void add(dynamic data) {
    if (closed) throw StateError('Send after close');
    sent.add(jsonDecode(data as String) as Map<String, dynamic>);
  }

  @override
  Future<void> close([int? closeCode, String? closeReason]) async => closed = true;
}

class _Socket extends Fake implements WebSocketChannel {
  final incoming = StreamController<String>();
  @override
  final _Sink sink = _Sink();
  @override
  String? closeReason;
  @override
  Stream<String> get stream => incoming.stream;
  @override
  Future<void> get ready async {}

  String get model => sink.sent.first['setup']['model'] as String;
  void accept() => incoming.add('{"setupComplete":{}}');
  void limit() => incoming.add('{"error":{"code":429}}');
}

void main() {
  const key = 'synthetic-key';
  late List<_Socket> sockets;
  late List<String?> statuses;
  late List<String> changes;
  late List<String> captions;

  LiveTranscriber start({String fallback = 'backup', bool rejectUpgrade = false}) {
    sockets = [];
    statuses = [];
    changes = [];
    captions = [];
    final live = LiveTranscriber(
      apiKey: key,
      model: 'primary',
      fallbackModel: fallback,
      onModelChanged: changes.add,
      onStatus: statuses.add,
      onInterim: (_) {},
      onFinal: (text, _, _) => captions.add(text),
      connect: (uri) {
        sockets.add(_Socket());
        if (rejectUpgrade) throw WebSocketChannelException('Upgrade failed for $uri, HTTP status code: 429');
        return sockets.last;
      },
    );
    unawaited(live.start());
    return live;
  }

  testWidgets('setup quota switches once, keeps queued audio, and stays on the fallback through rotation', (tester) async {
    final live = start();
    live.addAudio(Uint8List.fromList([1, 2]), 100);
    await tester.pump();
    expect(statuses, isEmpty);
    expect(sockets.single.model, 'models/primary');
    sockets.first.limit();
    await tester.pump();
    expect(sockets.first.sink.closed, isTrue);
    expect(sockets.last.model, 'models/backup');
    expect(changes, isEmpty);
    sockets.last.accept();
    await tester.pump();
    expect(changes, ['backup']);
    expect(sockets.last.sink.sent.last['realtimeInput']['audio']['data'], 'AQI=');
    sockets.last.incoming.add('{"serverContent":{"inputTranscription":{"text":"Synthetic"}}}');
    sockets.last.incoming.add('{"goAway":{}}');
    await tester.pump();
    expect(captions, ['Synthetic']);
    expect(sockets.map((s) => s.model), ['models/primary', 'models/backup', 'models/backup']);
    sockets.last.accept();
    await tester.pump();
    sockets[1].incoming.add('{"serverContent":{"turnComplete":true}}');
    sockets.last.closeReason = 'RESOURCE_EXHAUSTED';
    unawaited(sockets.last.incoming.close());
    await tester.pump();
    expect(statuses.last, contains('primary'));
    expect(statuses.last, contains('backup'));
    expect(statuses.last, contains('429'));
    expect(changes, ['backup']);
    live.addAudio(Uint8List(2), 100);
    await tester.pump(const Duration(minutes: 20));
    expect(sockets, hasLength(3));
    await live.finish();
  });

  testWidgets('an HTTP 429 with no fallback stops immediately without exposing the key', (tester) async {
    final live = start(fallback: '', rejectUpgrade: true);
    await tester.pump(const Duration(minutes: 10));
    expect(sockets, hasLength(1));
    expect(statuses.single, contains('429'));
    expect(statuses.single, isNot(contains(key)));
    expect(changes, isEmpty);
    await live.finish();
  });

  testWidgets('ordinary disconnect retries the primary and a quota failure cancels a parallel rotation', (tester) async {
    final live = start();
    await tester.pump();
    sockets.first.accept();
    await tester.pump();
    sockets.first.incoming.addError(WebSocketChannelException('Disconnected from wss://example.invalid?key=$key'));
    await tester.pump();
    expect(statuses.last, isNot(contains(key)));
    expect(sockets, hasLength(1));
    await tester.pump(const Duration(seconds: 2));
    expect(sockets.last.model, 'models/primary');
    sockets.last.accept();
    await tester.pump();
    sockets.last.incoming.add('{"goAway":{}}');
    await tester.pump();
    expect(sockets[2].model, 'models/primary');
    sockets[1].limit();
    await tester.pump();
    expect(sockets[2].sink.closed, isTrue);
    expect(sockets[3].model, 'models/backup');
    sockets[3].accept();
    await tester.pump();
    expect(changes, ['backup']);
    sockets[3].incoming.add('{"error":{"message":"Quota exceeded"}}');
    await tester.pump();
    expect(statuses.last, contains('429'));
    await tester.pump(const Duration(minutes: 10));
    expect(sockets, hasLength(4));
    await live.finish();
  });

  testWidgets('a late primary close cannot exhaust the fallback during handover', (tester) async {
    final live = start();
    await tester.pump();
    sockets.first.accept();
    await tester.pump();
    await tester.pump(const Duration(minutes: 9));
    sockets[1].limit();
    await tester.pump();
    sockets.first.closeReason = 'Too many requests';
    unawaited(sockets.first.incoming.close());
    await tester.pump();
    sockets[2].accept();
    await tester.pump();
    expect(changes, ['backup']);
    expect(statuses.last, isNull);
    final done = live.finish();
    sockets[2].incoming.add('{"serverContent":{"turnComplete":true}}');
    await tester.pump();
    await done;
    expect(sockets, hasLength(3));
  });
}

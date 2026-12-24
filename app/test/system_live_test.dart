import 'dart:async';
import 'dart:typed_data' show BytesBuilder;

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart' show TargetPlatform, debugDefaultTargetPlatformOverride;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:meeting_summary/ai/gemini_client.dart';
import 'package:meeting_summary/ai/system_live.dart';
import 'package:meeting_summary/audio/audio_store.dart';
import 'package:meeting_summary/audio/audio_store_web.dart';
import 'package:meeting_summary/audio/mic.dart';
import 'package:meeting_summary/core/models.dart';
import 'package:meeting_summary/data/database.dart';
import 'package:meeting_summary/settings/settings.dart';
import 'package:meeting_summary/state/recording.dart';
import 'package:meeting_summary/state/services.dart';

void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const live = MethodChannel('meeting_summary/system_live');
  const system = MethodChannel('meeting_summary/system_audio');
  const pcm = MethodChannel('meeting_summary/system_audio/pcm');

  Future<void> caption(String text, {bool finalResult = true}) async {
    final data = live.codec.encodeMethodCall(MethodCall('result', {
      'text': text, 'startMs': 10, 'endMs': 90, 'final': finalResult,
    }));
    await messenger.handlePlatformMessage(live.name, data, null);
  }

  test('iOS reports each service separately and labels on-device speech and missing models', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final container = ProviderContainer();
    addTearDown(container.dispose);
    messenger.setMockMethodCallHandler(live, (call) async {
      switch (call.method) {
        case 'capabilities':
          return {'transcription': false, 'translation': true};
        case 'start':
          throw PlatformException(code: 'language');
        case 'translate':
          throw PlatformException(code: 'download');
        default:
          return null;
      }
    });
    addTearDown(() => messenger.setMockMethodCallHandler(live, null));
    expect(await container.read(systemLiveCapabilitiesProvider.future), (transcription: false, translation: true));
    expect(SystemTranscriber.model, 'ios-speech-transcriber');
    final statuses = <String?>[];
    final transcriber = SystemTranscriber(
      language: 'und', vocabulary: const [], onInterim: (_) {}, onFinal: (_, _, _) {}, onStatus: statuses.add,
    );
    await transcriber.start();
    expect(statuses.first, contains('iOS'));
    expect(statuses.last, contains('iOS cannot transcribe'));
    await expectLater(
      translateOnDevice('Synthetic', 'en', 'fr'),
      throwsA(isA<StateError>().having((e) => e.message, 'instructions', contains('Settings → Apps → Translate → Languages'))),
    );
    messenger.setMockMethodCallHandler(live, null);
    container.invalidate(systemLiveCapabilitiesProvider);
    expect(await container.read(systemLiveCapabilitiesProvider.future), (transcription: false, translation: false));
  });

  ProviderContainer setup(AppSettings settings, {GeminiClient? client}) {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(overrides: [
      dbProvider.overrideWithValue(db),
      audioStoreProvider.overrideWithValue(createAudioStore(db)),
      initialSettingsProvider.overrideWithValue(settings.copyWith(audioSource: AudioSource.system)),
      geminiProvider.overrideWith((_) => client ?? fail('Unexpected Gemini client')),
    ]);
    addTearDown(container.dispose);
    messenger.setMockMethodCallHandler(system, (_) async => null);
    messenger.setMockMethodCallHandler(pcm, (_) async => null);
    addTearDown(() {
      for (final channel in [live, system, pcm]) {
        messenger.setMockMethodCallHandler(channel, null);
      }
    });
    return container;
  }

  test('system captions use the project languages, recorded mix and final translation without a key', () async {
    final container = setup(const AppSettings(
      systemTranscription: true, systemTranslation: true, liveTranslate: true, languageCodes: 'ja-JP|日本語',
    ));
    final repo = container.read(repoProvider);
    final project = await repo.createProject('Synthetic');
    await repo.updateProject(project, const ProjectsCompanion(
      languageCodes: Value('cmn-Hans-CN|中文,en-US|English'),
      vocabulary: Value('Sample,Meeting'),
      translateTo: Value('fr|Français'),
    ));

    final frames = BytesBuilder();
    final firstFrame = Completer<void>();
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(live, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'audio':
          frames.add(call.arguments as Uint8List);
          if (!firstFrame.isCompleted) firstFrame.complete();
        case 'finish':
          await caption('你好');
        case 'translate':
          await Future<void>.delayed(Duration.zero);
          return 'Bonjour';
      }
      return null;
    });

    final ctl = container.read(recordingControllerProvider.notifier);
    await ctl.start(projectId: project);
    await firstFrame.future.timeout(const Duration(seconds: 5));
    await caption('你', finalResult: false);
    final state = container.read(recordingControllerProvider);
    expect(state.interim, '你');
    expect(state.segments, isEmpty);
    expect(state.problem, isNull);
    expect(calls.first.arguments, {'language': 'cmn-Hans-CN', 'vocabulary': ['Sample', 'Meeting']});

    final id = (await ctl.stop())!;
    expect((await repo.recording(id))!.languages, 'zh');
    expect(calls.singleWhere((call) => call.method == 'translate').arguments,
        {'text': '你好', 'source': 'cmn-Hans-CN', 'target': 'fr'});
    expect(calls.last.method, 'endTranslation');
    final audio = await container.read(audioStoreProvider).readPcm('db:$id');
    expect(audio, frames.takeBytes());
    final transcript = (await repo.bestTranscript(id))!;
    expect(transcript.model, SystemTranscriber.model);
    expect(transcript.plainText, '你好');
    final segment = Segment.decodeList(transcript.segments).single;
    expect((segment.startMs, segment.endMs, segment.translation), (10, 90, 'Bonjour'));
  });

  test('missing translation models leave the transcript intact and allow recovery', () async {
    final container = setup(const AppSettings(systemTranscription: true, systemTranslation: true));
    messenger.setMockMethodCallHandler(live, (call) async {
      if (call.method != 'translate') return null;
      if (call.arguments['target'] == 'en') throw PlatformException(code: 'download');
      return 'Salut';
    });
    final ctl = container.read(recordingControllerProvider.notifier);
    await ctl.start();
    await caption('First');
    ctl.setTranslate(true);
    await caption('Second');
    await Future<void>.delayed(Duration.zero);
    final state = container.read(recordingControllerProvider);
    expect(state.translationProblem, contains('Translation Languages'));
    expect(state.status, RecStatus.recording);
    expect(state.problem, isNull);
    ctl.setTranslate(true, target: 'fr');
    await caption('Third');
    await Future<void>.delayed(Duration.zero);
    expect(container.read(recordingControllerProvider).translationProblem, isNull);
    final id = (await ctl.stop())!;
    final saved = (await container.read(repoProvider).bestTranscript(id))!;
    expect(saved.plainText, 'First\nSecond\nThird');
    expect(Segment.decodeList(saved.segments).map((s) => s.translation), [null, null, 'Salut']);
  });

  test('system speech can send just the final text to the selected Gemini translator', () async {
    final requests = <http.Request>[];
    final client = GeminiClient('test', client: MockClient((request) async {
      requests.add(request);
      return http.Response('{"candidates":[{"content":{"parts":[{"text":"Good morning"}]}}]}', 200);
    }));
    addTearDown(client.close);
    final container = setup(const AppSettings(
      geminiKey: 'test', systemTranscription: true, liveTranslate: true, translateModel: 'custom-translation',
    ), client: client);
    final methods = <String>[];
    messenger.setMockMethodCallHandler(live, (call) async {
      methods.add(call.method);
      return null;
    });
    final ctl = container.read(recordingControllerProvider.notifier);
    await ctl.start();
    await caption('Bonjour', finalResult: false);
    expect(requests, isEmpty);
    await caption('Bonjour');
    final id = (await ctl.stop())!;
    expect(methods, isNot(contains('translate')));
    expect(requests.single.url.path, '/v1beta/models/custom-translation:generateContent');
    expect(requests.single.body, contains('Bonjour'));
    final saved = (await container.read(repoProvider).bestTranscript(id))!;
    expect(Segment.decodeList(saved.segments).single.translation, 'Good morning');
  });

  test('speech failure keeps recording and never switches to Gemini even with a key', () async {
    final container = setup(const AppSettings(geminiKey: 'test', systemTranscription: true, systemTranslation: true));
    messenger.setMockMethodCallHandler(live, (call) async {
      if (call.method == 'start') throw PlatformException(code: 'language');
      return null;
    });
    final ctl = container.read(recordingControllerProvider.notifier);
    await ctl.start();
    await Future<void>.delayed(Duration.zero);
    expect(container.read(recordingControllerProvider).problem, contains('cannot transcribe'));
    expect(container.read(recordingControllerProvider).status, RecStatus.recording);
    final id = (await ctl.stop())!;
    final saved = await container.read(repoProvider).recording(id);
    expect(saved!.endedAt, isNotNull);
  });
}

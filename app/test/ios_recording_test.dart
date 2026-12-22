import 'dart:async';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_summary/audio/audio_store.dart';
import 'package:meeting_summary/audio/audio_store_io.dart';
import 'package:meeting_summary/audio/mic.dart';
import 'package:meeting_summary/audio/wav.dart';
import 'package:meeting_summary/data/database.dart';
import 'package:meeting_summary/settings/settings.dart';
import 'package:meeting_summary/state/recording.dart';
import 'package:meeting_summary/state/services.dart';
import 'package:record/record.dart';

class _Recorder extends RecordPlatform {
  final changes = StreamController<RecordState>.broadcast();
  final samples = StreamController<Uint8List>.broadcast();
  bool permitted = true;
  bool unavailable = false;
  bool disconnectOnResume = false;
  int starts = 0;
  bool disposed = false;

  @override
  Future<void> create(String recorderId) async {}

  @override
  Future<bool> hasPermission(String recorderId, {bool request = true}) async => permitted;

  @override
  Stream<RecordState> onStateChanged(String recorderId) => changes.stream;

  @override
  Future<Stream<Uint8List>> startStream(String recorderId, RecordConfig config) async {
    expect(config.audioInterruption, AudioInterruptionMode.pauseResume);
    expect(config.audioRouteChange, AudioRouteChangeMode.follow);
    expect(config.iosConfig.categoryOptions, contains(IosAudioCategoryOption.allowBluetooth));
    expect(config.encoder, AudioEncoder.pcm16bits);
    expect(config.sampleRate, 16000);
    expect(config.numChannels, 1);
    starts++;
    return samples.stream;
  }

  @override
  Future<void> resume(String recorderId) async {
    if (unavailable) throw StateError('No input');
    changes.add(disconnectOnResume ? RecordState.stop : RecordState.record);
    await Future<void>.delayed(Duration.zero);
  }

  @override
  Future<bool> isRecording(String recorderId) async => false;

  @override
  Future<String?> stop(String recorderId) async {
    changes.add(RecordState.stop);
    return null;
  }

  @override
  Future<void> dispose(String recorderId) async => disposed = true;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory root;
  late _Recorder input;
  late FileAudioStore audio;
  late ProviderContainer container;

  setUp(() async {
    final original = RecordPlatform.instance;
    input = _Recorder();
    RecordPlatform.instance = input;
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    root = await Directory.systemTemp.createTemp('ios-recording-');
    final db = AppDatabase(NativeDatabase.memory());
    audio = FileAudioStore(db.name, relativePaths: true, supportDirectory: () async => root);
    container = ProviderContainer(overrides: [
      dbProvider.overrideWithValue(db),
      audioStoreProvider.overrideWithValue(audio),
      initialSettingsProvider.overrideWithValue(const AppSettings()),
    ]);
    addTearDown(() async {
      container.dispose();
      await db.close();
      await input.changes.close();
      await input.samples.close();
      RecordPlatform.instance = original;
      debugDefaultTargetPlatformOverride = null;
      await root.delete(recursive: true);
    });
  });

  test('a denied microphone creates no recording and releases the input', () async {
    input.permitted = false;
    final controller = container.read(recordingControllerProvider.notifier);
    await expectLater(controller.start(), throwsStateError);
    expect(input.disposed, isTrue);
    expect(container.read(recordingControllerProvider).active, isFalse);
    expect(await root.list().toList(), isEmpty);
  });

  test('calls pause the timer and losing the input can resume into the same WAV', () async {
    final controller = container.read(recordingControllerProvider.notifier);
    RecState state() => container.read(recordingControllerProvider);
    Future<void> tick() => Future<void>.delayed(Duration.zero);
    final frame = Uint8List(Mic.frameBytes)..[0] = 42;
    await controller.start();
    final id = state().recordingId!;
    input.samples.add(frame);
    await tick();
    expect(state().elapsedMs, 100);
    input.changes.add(RecordState.pause);
    await tick();
    expect(state().status, RecStatus.paused);
    input.samples.add(frame);
    await tick();
    expect(state().elapsedMs, 100);
    input.unavailable = true;
    await controller.resume();
    expect(state().captureProblem, isNotNull);
    expect(state().status, RecStatus.paused);
    input.changes.add(RecordState.record);
    await tick();
    expect(state().captureProblem, isNull);
    expect(state().status, RecStatus.recording);
    input.changes.add(RecordState.pause);
    await tick();
    input.unavailable = false;
    input.disconnectOnResume = true;
    await controller.resume();
    expect(state().status, RecStatus.paused);
    expect(state().captureProblem, isNotNull);
    await controller.resume();
    expect(input.starts, 2);
    input.samples.add(frame);
    await tick();
    expect(await controller.stop(), id);
    expect(input.disposed, isTrue);
    final saved = (await container.read(repoProvider).recording(id))!;
    expect(saved.durationMs, 200);
    expect(saved.audioPath, '$id.wav');
    expect(await audio.readPcm(saved.audioPath!), [...frame, ...frame]);
  });

  test('WAV references survive an iOS container move, remain library-local and support repair', () async {
    final sink = await audio.create('synthetic');
    final frame = Uint8List(Mic.frameBytes)..[1] = 33;
    await sink.add(frame);
    await sink.close();
    final old = File(audio.filePath(sink.ref)!);
    await old.writeAsBytes([...wavHeader(0), ...frame]);
    root = await root.rename('${root.path}-moved');
    FileAudioStore reopen(String name) => FileAudioStore(name, relativePaths: true, supportDirectory: () async => root);
    final next = reopen(audio.library);
    expect(await reopen('different-library').exists(sink.ref), isFalse);
    expect(await next.exists(sink.ref), isTrue);
    expect(next.filePath(sink.ref), startsWith(root.path));
    expect(await next.repair(sink.ref), 100);
    expect(await File(next.filePath(sink.ref)!).readAsBytes(), [...wavHeader(frame.length), ...frame]);
    await expectLater(next.delete('../synthetic.wav'), throwsFormatException);
    await next.delete(sink.ref);
    expect(await next.exists(sink.ref), isFalse);
  });
}

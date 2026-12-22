import 'dart:io';

import 'package:drift/native.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_summary/audio/audio_store.dart';
import 'package:meeting_summary/audio/audio_store_io.dart';
import 'package:meeting_summary/data/database.dart';
import 'package:meeting_summary/settings/settings.dart';
import 'package:meeting_summary/state/services.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  const decoder = MethodChannel('meeting_summary/audio_decode');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  for (final failure in ['decoder', 'too short', 'database']) {
    test('failed import ($failure) cleans up PCM and WAV copies, preserving the source for retry', () async {
      final dir = await Directory.systemTemp.createTemp('meeting-import-retry-');
      addTearDown(() => dir.delete(recursive: true));
      final source = await File('${dir.path}/sample.wav').writeAsBytes([1, 2, 3]);
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final audio = FileAudioStore(db.name, relativePaths: true, supportDirectory: () async => dir);
      final container = ProviderContainer(overrides: [
        dbProvider.overrideWithValue(db),
        audioStoreProvider.overrideWithValue(audio),
        initialSettingsProvider.overrideWithValue(const AppSettings()),
      ]);
      addTearDown(container.dispose);
      final jobs = container.read(jobsProvider);
      final repo = container.read(repoProvider);
      var retry = false;
      messenger.setMockMethodCallHandler(paths, (_) async => dir.path);
      messenger.setMockMethodCallHandler(decoder, (call) async {
        expect(call.method, 'decode');
        expect(call.arguments['src'], source.path);
        final pcm = File(call.arguments['dst'] as String);
        await pcm.writeAsBytes(Uint8List(!retry && failure == 'too short' ? 120 : 32000));
        if (!retry && failure == 'decoder') throw PlatformException(code: 'invalid');
        return null;
      });
      addTearDown(() {
        messenger.setMockMethodCallHandler(paths, null);
        messenger.setMockMethodCallHandler(decoder, null);
      });

      if (failure == 'database') {
        await db.customStatement("CREATE TRIGGER reject_import BEFORE INSERT ON recordings BEGIN SELECT RAISE(ABORT, 'insert failed'); END");
      }
      await expectLater(jobs.importAudio(XFile(source.path)), throwsA(failure == 'database' ? isA<Exception>() : isA<StateError>()));
      expect(jobs.busy, isFalse);
      expect(await repo.watchRecordings().first, isEmpty);
      expect(await source.readAsBytes(), [1, 2, 3]);
      expect(dir.listSync(recursive: true).whereType<File>().map((f) => f.path), [source.path]);

      retry = true;
      if (failure == 'database') await db.customStatement('DROP TRIGGER reject_import');
      final id = await jobs.importAudio(XFile(source.path));
      final recording = (await repo.recording(id))!;
      expect(recording.durationMs, 1000);
      expect(recording.audioPath, '$id.wav');
      expect(await audio.exists(recording.audioPath), isTrue);
      expect(await source.readAsBytes(), [1, 2, 3]);
    });
  }
}

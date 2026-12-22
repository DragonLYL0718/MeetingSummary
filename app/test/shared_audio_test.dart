import 'package:file_selector/file_selector.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_summary/settings/settings.dart';
import 'package:meeting_summary/state/services.dart';
import 'package:meeting_summary/ui/import_audio.dart';
import 'package:meeting_summary/ui/pages/recording_detail.dart';
import 'package:meeting_summary/ui/theme.dart';

class _ImportJobs extends Jobs {
  _ImportJobs(super.ref, this.log, this.fail);

  final List<String> log;
  final bool fail;

  @override
  Future<String> importAudio(XFile file, {String? projectId}) async {
    log.add('import ${file.name} into ${projectId ?? 'Unfiled'}');
    if (fail) throw StateError('Invalid recording');
    return 'recording';
  }
}

void main() {
  const channel = MethodChannel('meeting_summary/audio_decode');
  final ios = TargetPlatformVariant.only(TargetPlatform.iOS);
  const file = {'id': 'queued', 'path': '/shared/queued/sample.wav'};
  late List<Map<String, String>> files;
  late List<String> log;

  Future<void> show(WidgetTester tester, {bool fail = false, bool transcribe = false, bool tablet = false}) async {
    log = [];
    files = [file];
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = Size(tablet ? 1024 : 375, 800);
    addTearDown(tester.view.reset);
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'listShared':
          return files;
        case 'removeShared':
          log.add('remove ${call.arguments}');
          files.removeWhere((item) => item['id'] == call.arguments);
          return null;
        default:
          throw MissingPluginException();
      }
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    const page = Scaffold(body: SharedAudioInbox());
    await tester.pumpWidget(ProviderScope(
      overrides: [
        initialSettingsProvider.overrideWithValue(AppSettings(geminiKey: transcribe ? 'test-key' : '')),
        projectsProvider.overrideWithValue(const []),
        jobsProvider.overrideWith((ref) => _ImportJobs(ref, log, fail)),
        recordingProvider('recording').overrideWith((ref) => Stream.value(null)),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.light),
        home: tablet ? Navigator(onGenerateRoute: (_) => MaterialPageRoute(builder: (_) => page)) : page,
      ),
    ));
    await tester.pumpAndSettle();
  }

  Future<void> tap(WidgetTester tester, Finder target) async {
    await tester.tap(target);
    await tester.pumpAndSettle();
  }

  testWidgets('only import after choosing the library destination, then remove just that copy', (tester) async {
    await show(tester, transcribe: true, tablet: true);
    await tap(tester, find.text('Shared files (1)'));
    expect(find.textContaining('sent to Gemini'), findsOneWidget);
    await tap(tester, find.text('sample.wav'));
    expect(find.text('Import into the local library'), findsOneWidget);
    expect(log, isEmpty);
    await tap(tester, find.text('Unfiled'));
    expect(log, ['import sample.wav into Unfiled', 'remove queued']);
    expect(find.byType(RecordingDetailPage), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
  }, variant: ios);

  testWidgets('failed import stays available, discard requires confirmation', (tester) async {
    await show(tester, fail: true);
    await tap(tester, find.text('Shared files (1)'));
    expect(find.textContaining('sent to Gemini'), findsNothing);
    await tap(tester, find.text('sample.wav'));
    await tap(tester, find.text('Unfiled'));
    expect(find.text('Invalid recording'), findsOneWidget);
    await tap(tester, find.text('Shared files (1)'));
    await tap(tester, find.byTooltip('Discard'));
    await tap(tester, find.text('Cancel'));
    expect(log, ['import sample.wav into Unfiled']);
    await tap(tester, find.text('Shared files (1)'));
    await tap(tester, find.byTooltip('Discard'));
    await tap(tester, find.text('Discard'));
    expect(log.last, 'remove queued');
    expect(find.textContaining('Shared files'), findsNothing);
  }, variant: ios);

  testWidgets('resume discovers a second shared file without auto-importing', (tester) async {
    await show(tester);
    expect(find.text('Shared files (1)'), findsOneWidget);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    files.add({'id': 'second', 'path': '/shared/second/movie.mov'});
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('Shared files (2)'), findsOneWidget);
    expect(log, isEmpty);
  }, variant: ios);

  testWidgets('other platforms do not display the iOS inbox', (tester) async {
    await show(tester);
    expect(find.textContaining('Shared files'), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}

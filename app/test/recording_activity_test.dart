import 'package:drift/native.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart' show Icons;
import 'package:meeting_summary/data/database.dart';
import 'package:meeting_summary/main.dart';
import 'package:meeting_summary/settings/settings.dart';
import 'package:meeting_summary/state/recording.dart';
import 'package:meeting_summary/state/services.dart';
import 'package:meeting_summary/ui/ios_recording.dart';
import 'package:meeting_summary/ui/pages/live.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Capture extends RecordingController {
  @override
  Future<void> start({String? projectId}) async => emit(RecStatus.recording);

  void emit(RecStatus status, [int elapsed = 0]) {
    state = RecState(
      status: status,
      recordingId: 'private-recording-id',
      interim: 'Private meeting content',
      elapsedMs: elapsed,
    );
  }
}

void main() {
  final messenger = TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  const channel = MethodChannel('meeting_summary/recording_activity');
  late _Capture capture;
  late List<MethodCall> events;
  late int starts;
  late bool shortcut;

  setUp(() {
    events = [];
    starts = 0;
    shortcut = false;
    capture = _Capture();
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method != 'takeShortcut') {
        events.add(call);
        return null;
      }
      final pending = shortcut;
      shortcut = false;
      return pending;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  Future<void> mount(WidgetTester tester) async {
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpWidget(ProviderScope(
      overrides: [recordingControllerProvider.overrideWith(() => capture)],
      child: IosRecording(onStart: (_, _) => starts++, child: const SizedBox()),
    ));
    await tester.pump();
  }

  Future<void> notifyShortcut() async {
    final data = channel.codec.encodeMethodCall(const MethodCall('shortcut'));
    await messenger.handlePlatformMessage(channel.name, data, null);
  }

  for (final size in [const Size(320, 568), const Size(390, 844), const Size(1024, 1366)]) {
    testWidgets('a shortcut opens the live page at ${size.width} logical pixels', (tester) async {
      await initializeDateFormatting();
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final db = AppDatabase(NativeDatabase.memory());
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = size;
      addTearDown(tester.view.reset);
      shortcut = true;
      await tester.pumpWidget(ProviderScope(
        overrides: [
          dbProvider.overrideWithValue(db),
          initialSettingsProvider.overrideWithValue(const AppSettings()),
          settingsStoreProvider.overrideWithValue(await SettingsStore.open()),
          recordingControllerProvider.overrideWith(() => capture),
        ],
        child: const MeetingSummaryApp(),
      ));
      await tester.pumpAndSettle();
      expect(find.byType(LivePage), findsOneWidget);
      expect(events.single.method, 'start');
      await tester.tap(find.byIcon(Icons.pause_rounded));
      await tester.pumpAndSettle();
      expect(find.text('Resume'), findsOneWidget);
      expect(events.last.arguments['paused'], isTrue);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      await db.close();
    }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
  }

  testWidgets('a shortcut waits for an active library and never duplicates an ongoing recording', (tester) async {
    shortcut = true;
    await mount(tester);
    expect(starts, 1);
    await notifyShortcut();
    expect(starts, 1);

    capture.emit(RecStatus.paused);
    shortcut = true;
    await notifyShortcut();
    expect(starts, 1);
    expect(shortcut, isFalse);

    capture.emit(RecStatus.idle);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    shortcut = true;
    await notifyShortcut();
    expect(starts, 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(starts, 2);
    shortcut = true;
    await notifyShortcut();
    expect(starts, 3);
  });

  testWidgets('the Live Activity gets only status changes and no meeting content', (tester) async {
    await mount(tester);
    capture.emit(RecStatus.starting);
    capture.emit(RecStatus.idle);
    expect(events, isEmpty);
    capture.emit(RecStatus.starting);
    capture.emit(RecStatus.recording);
    capture.emit(RecStatus.recording, 1400);
    capture.emit(RecStatus.paused, 1400);
    capture.emit(RecStatus.recording, 1400);
    capture.emit(RecStatus.stopping, 2200);
    capture.emit(RecStatus.idle);
    await tester.pump();

    expect(events.map((event) => event.method), ['start', 'update', 'update', 'end']);
    expect(events.map((event) => event.arguments), [
      {'label': 'Recording', 'elapsedMs': 0, 'paused': false},
      {'label': 'Paused', 'elapsedMs': 1400, 'paused': true},
      {'label': 'Recording', 'elapsedMs': 1400, 'paused': false},
      null,
    ]);
  });
}

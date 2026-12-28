import 'package:drift/native.dart';
import 'package:flutter/foundation.dart' show TargetPlatform, defaultTargetPlatform;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_summary/data/database.dart';
import 'package:meeting_summary/l10n/l10n.dart';
import 'package:meeting_summary/l10n/zh.dart';
import 'package:meeting_summary/main.dart';
import 'package:meeting_summary/settings/settings.dart';
import 'package:meeting_summary/state/app_updates.dart';
import 'package:meeting_summary/state/services.dart';
import 'package:meeting_summary/ui/app_updates.dart';
import 'package:meeting_summary/ui/pages/settings_page.dart';
import 'package:meeting_summary/ui/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _release = UpdateRelease(
  version: '1.1.0',
  build: 2,
  notes: 'Improved microphone selection.',
  bytes: 50 << 20,
  sha256: '0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef',
);

class _Updates extends AppUpdates {
  int installs = 0;
  bool automatic = true;

  @override
  AppUpdateState build() => const AppUpdateState(version: '1.0.0');

  void show(UpdatePhase phase, {String error = ''}) => state = AppUpdateState(
    version: '1.0.0',
    automatic: automatic,
    phase: phase,
    release: switch (phase) {
      UpdatePhase.idle || UpdatePhase.checking || UpdatePhase.current || UpdatePhase.failed => null,
      _ => _release,
    },
    error: error,
    received: 25 << 20,
  );

  @override
  Future<void> setAutomatic(bool value) async {
    automatic = value;
    show(state.phase);
  }

  @override
  Future<void> check() async => show(UpdatePhase.available);

  @override
  Future<bool> remindIfDue() async {
    await check();
    return true;
  }

  @override
  Future<void> download() async => show(UpdatePhase.downloading);

  @override
  void cancel() => show(UpdatePhase.available);

  @override
  void later() => show(UpdatePhase.idle);

  @override
  Future<void> install() async {
    installs++;
    show(UpdatePhase.started);
  }
}

Future<_Updates> _show(WidgetTester tester, {bool supported = true, bool settings = true, VoidCallback? onLater}) async {
  final updates = _Updates();
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = settings ? const Size(400, 800) : const Size(320, 740);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(ProviderScope(
    overrides: [
      initialSettingsProvider.overrideWithValue(const AppSettings()),
      updatesSupportedProvider.overrideWithValue(supported),
      appUpdatesProvider.overrideWith(() => updates),
    ],
    child: MaterialApp(
      theme: buildTheme(settings ? Brightness.light : Brightness.dark),
      home: Scaffold(
        body: settings
            ? const SettingsPage()
            : SingleChildScrollView(padding: const EdgeInsets.all(20), child: AppUpdatesCard(onLater: onLater)),
      ),
    ),
  ));
  await tester.pumpAndSettle();
  return updates;
}

Future<void> _tap(WidgetTester tester, String label) async {
  final target = find.text(label);
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('startup reminder can be deferred without installing on mobile and desktop', (tester) async {
    await initializeDateFormatting();
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    final db = AppDatabase(NativeDatabase.memory());
    final updates = _Updates();
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = defaultTargetPlatform == TargetPlatform.android ? const Size(390, 844) : const Size(1366, 900);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(ProviderScope(
      overrides: [
        dbProvider.overrideWithValue(db),
        initialSettingsProvider.overrideWithValue(const AppSettings()),
        settingsStoreProvider.overrideWithValue(await SettingsStore.open()),
        updatesSupportedProvider.overrideWithValue(true),
        appUpdatesProvider.overrideWith(() => updates),
      ],
      child: const MeetingSummaryApp(),
    ));
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsOneWidget);
    expect(find.text('Version 1.1.0 available'), findsOneWidget);
    await _tap(tester, 'Download and install');
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byType(Dialog), findsOneWidget);
    await _tap(tester, 'Cancel');
    await _tap(tester, 'Update later');
    expect(find.byType(AppUpdatesCard), findsNothing);
    expect(updates.installs, 0);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    await db.close();
  }, variant: TargetPlatformVariant({TargetPlatform.android, TargetPlatform.windows}));

  testWidgets('unsupported platforms omit the settings card', (tester) async {
    await _show(tester, supported: false);
    expect(find.byType(AppUpdatesCard), findsNothing);
  });

  testWidgets('turning off reminders leaves manual check, download and cancellation available', (tester) async {
    final updates = await _show(tester);
    expect(find.text('Current version 1.0.0'), findsOneWidget);
    await _tap(tester, 'Automatically check for updates');
    expect(updates.automatic, isFalse);
    await _tap(tester, 'Check for updates');
    expect(find.text('Version 1.1.0 available'), findsOneWidget);
    expect(find.text(_release.notes), findsOneWidget);
    expect(find.text('50 MiB'), findsOneWidget);
    await _tap(tester, 'Download and install');
    expect(find.text('Downloading 50% · 25 MiB / 50 MiB'), findsOneWidget);
    expect(tester.widget<LinearProgressIndicator>(find.byType(LinearProgressIndicator)).value, .5);
    await _tap(tester, 'Cancel');
    expect(find.text('Download and install'), findsOneWidget);
    await _tap(tester, 'Update later');
    expect(updates.installs, 0);
    expect(find.text('Check for updates'), findsOneWidget);
  });

  testWidgets('installer requests can resume after a busy session or Android permission prompt', (tester) async {
    var dismissed = false;
    final updates = await _show(tester, settings: false, onLater: () => dismissed = true);
    for (final phase in [UpdatePhase.busy, UpdatePhase.permission]) {
      updates.show(phase);
      await tester.pumpAndSettle();
      expect(find.textContaining(phase == UpdatePhase.busy ? 'processing' : 'Android settings'), findsOneWidget);
      await _tap(tester, 'Install update');
      expect(find.textContaining('installer prompts'), findsOneWidget);
    }
    expect(updates.installs, 2);
    await _tap(tester, 'Update later');
    expect(dismissed, isTrue);
  });

  testWidgets('reports errors, allows retry and localizes update states', (tester) async {
    L10n.use('zh-Hans', '简体中文', zh);
    addTearDown(() => L10n.use('en', 'English', const {}));
    final updates = await _show(tester, settings: false);
    updates.show(UpdatePhase.current);
    await tester.pumpAndSettle();
    expect(find.text('已是最新版本'), findsOneWidget);
    updates.show(UpdatePhase.failed, error: tr('Could not check for updates. Try again later.'));
    await tester.pumpAndSettle();
    expect(find.text('无法检查更新，请稍后重试。'), findsOneWidget);
    await _tap(tester, '重试');
    expect(find.text('发现新版本 1.1.0'), findsOneWidget);
    expect(find.text('下载并安装'), findsOneWidget);
  });
}

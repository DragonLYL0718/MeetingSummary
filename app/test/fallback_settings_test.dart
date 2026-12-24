import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_summary/l10n/l10n.dart';
import 'package:meeting_summary/l10n/zh.dart';
import 'package:meeting_summary/settings/settings.dart';
import 'package:meeting_summary/ui/pages/settings_page.dart';
import 'package:meeting_summary/ui/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<ProviderContainer> _show(WidgetTester tester, double width) async {
  addTearDown(tester.view.reset);
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = Size(width, 800);
  SharedPreferences.setMockInitialValues({});
  FlutterSecureStorage.setMockInitialValues({});
  final store = await SettingsStore.open();
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        initialSettingsProvider.overrideWithValue(const AppSettings()),
        settingsStoreProvider.overrideWithValue(store),
      ],
      child: MaterialApp(
        theme: buildTheme(Brightness.light),
        home: const Scaffold(body: SettingsPage()),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return ProviderScope.containerOf(tester.element(find.byType(SettingsPage)));
}

Future<void> _tap(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.pumpAndSettle();
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('Chinese summary fallback remains selectable and can be disabled after resizing', (tester) async {
    L10n.use('zh-Hans', '简体中文', zh);
    addTearDown(() => L10n.use('en', 'English', const {}));
    final container = await _show(tester, 1160);
    expect(find.text('备用模型'), findsNWidgets(4));
    await _tap(tester, find.byTooltip('总结 · 备用模型'));
    await _tap(tester, find.text('gemini-3.5-flash-lite'));
    expect(container.read(settingsProvider).summaryFallbackModel, 'gemini-3.5-flash-lite');
    tester.view.physicalSize = const Size(375, 800);
    await tester.pumpAndSettle();
    await _tap(tester, find.byTooltip('总结 · 备用模型'));
    await _tap(tester, find.text('不使用备用模型'));
    expect(container.read(settingsProvider).summaryFallbackModel, isEmpty);
    expect(container.read(settingsProvider).summaryModel, Models.summary);
  });

  testWidgets('each step has its own optional fallback on a compact screen', (tester) async {
    final container = await _show(tester, 375);
    expect(find.text('Disabled'), findsNWidgets(4));
    for (final (step, primary, fallback) in [
      ('Live transcript', Models.live, 'gemini-3.5-transcribe-live'),
      ('Refine transcript', Models.refine, 'gemini-3.5-transcribe'),
      ('Live translation', Models.translate, 'gemini-3.1-flash-lite'),
      ('Summary', Models.summary, 'gemini-3.6-flash'),
    ]) {
      await _tap(tester, find.byTooltip('$step · Fallback'));
      expect(find.text(primary), findsNothing);
      await _tap(tester, find.text(fallback));
    }
    final saved = container.read(settingsProvider);
    expect(saved.liveFallbackModel, 'gemini-3.5-transcribe-live');
    expect(saved.refineFallbackModel, 'gemini-3.5-transcribe');
    expect(saved.translateFallbackModel, 'gemini-3.1-flash-lite');
    expect(saved.summaryFallbackModel, 'gemini-3.6-flash');
    await _tap(tester, find.byTooltip('Summary · Fallback'));
    await _tap(tester, find.text('No fallback'));
    expect(container.read(settingsProvider).summaryFallbackModel, isEmpty);
    expect(container.read(settingsProvider).translateFallbackModel, saved.translateFallbackModel);
  });

  testWidgets('custom IDs cannot duplicate the primary and promoting a fallback clears it', (tester) async {
    final container = await _show(tester, 1200);
    Future<void> custom(String id) async {
      await _tap(tester, find.byTooltip('Summary · Fallback'));
      await _tap(tester, find.text('Custom model ID…'));
      await tester.enterText(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)), id);
      await _tap(tester, find.text('OK'));
    }

    await custom(' test-model ');
    expect(container.read(settingsProvider).summaryFallbackModel, 'test-model');
    await custom(Models.summary);
    expect(find.text('Choose a different model for the fallback.'), findsOneWidget);
    expect(container.read(settingsProvider).summaryFallbackModel, 'test-model');
    await tester.pump(const Duration(seconds: 4));
    await tester.pumpAndSettle();
    await _tap(tester, find.byTooltip('Summary · Fallback'));
    await _tap(tester, find.text('gemini-3.6-flash'));
    await _tap(tester, find.byTooltip('Summary · Primary'));
    await _tap(tester, find.text('gemini-3.6-flash'));
    expect(container.read(settingsProvider).summaryModel, 'gemini-3.6-flash');
    expect(container.read(settingsProvider).summaryFallbackModel, isEmpty);
  });
}

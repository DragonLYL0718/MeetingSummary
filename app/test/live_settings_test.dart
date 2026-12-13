import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_summary/ai/system_live.dart';
import 'package:meeting_summary/settings/settings.dart';
import 'package:meeting_summary/ui/pages/home.dart';
import 'package:meeting_summary/ui/pages/settings_page.dart';
import 'package:meeting_summary/ui/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets(
    'unsupported Macs keep the Gemini models without unusable controls',
    (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            initialSettingsProvider.overrideWithValue(const AppSettings()),
            systemLiveCapabilitiesProvider.overrideWith(
              (_) async => (transcription: false, translation: false),
            ),
          ],
          child: MaterialApp(
            theme: buildTheme(Brightness.light),
            home: const SettingsPage(),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('macOS'), findsNothing);
      expect(find.textContaining('macOS 26'), findsOneWidget);
      expect(find.text('Live transcript'), findsOneWidget);
      expect(find.text('Live translation'), findsOneWidget);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );

  testWidgets(
    'macOS live services can be selected independently without a Gemini key',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      FlutterSecureStorage.setMockInitialValues({});
      final store = await SettingsStore.open();
      final container = ProviderContainer(
        overrides: [
          settingsStoreProvider.overrideWithValue(store),
          initialSettingsProvider.overrideWithValue(
            const AppSettings(
              liveModel: 'custom-live',
              translateModel: 'custom-translation',
              languageCodes: 'cmn-Hans-CN|中文,en-US|English',
              liveTranslate: true,
            ),
          ),
          systemLiveCapabilitiesProvider.overrideWith(
            (_) async => (transcription: true, translation: true),
          ),
        ],
      );
      addTearDown(container.dispose);
      Future<void> show(Widget page) async {
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: MaterialApp(
              theme: buildTheme(Brightness.light),
              home: Scaffold(body: page),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await show(const SettingsPage());
      expect(find.text('custom-live'), findsOneWidget);
      expect(find.text('custom-translation'), findsOneWidget);
      await tester.tap(find.text('macOS').first);
      await tester.pumpAndSettle();
      expect(find.text('custom-live'), findsNothing);
      expect(find.text('custom-translation'), findsOneWidget);
      expect((await store.load()).systemTranscription, isTrue);
      expect((await store.load()).systemTranslation, isFalse);

      await tester.ensureVisible(find.text('macOS').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('macOS').last);
      await tester.pumpAndSettle();
      expect(find.text('custom-translation'), findsNothing);
      final saved = await store.load();
      expect(saved.systemTranscription, isTrue);
      expect(saved.systemTranslation, isTrue);
      expect(saved.liveModel, 'custom-live');
      expect(saved.translateModel, 'custom-translation');
      expect(saved.languages, hasLength(2));
      expect(
        (await store.forLibrary('other').load()).systemTranscription,
        isFalse,
      );

      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      tester.view.devicePixelRatio = 1;
      for (final width in [1200.0, 420.0, 900.0]) {
        tester.view.physicalSize = Size(width, 800);
        await tester.pumpAndSettle();
        expect(find.text('macOS'), findsNWidgets(2));
      }

      await show(const NewRecordingCard());
      expect(find.text('macOS · 中文'), findsOneWidget);
      expect(find.text('macOS → English'), findsOneWidget);
      expect(find.textContaining('API key'), findsNothing);
      await tester.tap(find.text('macOS · 中文'));
      await tester.pumpAndSettle();
      expect(find.text('Mac language'), findsOneWidget);
      expect(find.text('Detect language'), findsNothing);
      expect(find.text('Chinese + English'), findsNothing);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.macOS),
  );
}

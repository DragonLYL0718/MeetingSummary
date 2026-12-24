import 'package:flutter/foundation.dart' show defaultTargetPlatform;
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
  const apple = TargetPlatformVariant({TargetPlatform.macOS, TargetPlatform.iOS});
  String platformName() => defaultTargetPlatform == TargetPlatform.iOS ? 'iOS' : 'macOS';

  testWidgets(
    'unsupported Apple devices keep the Gemini models without unusable controls',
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
      expect(find.text(platformName()), findsNothing);
      expect(find.textContaining('${platformName()} 26'), findsOneWidget);
      expect(find.text('Live transcript'), findsOneWidget);
      expect(find.text('Live translation'), findsOneWidget);
    },
    variant: apple,
  );

  testWidgets(
    'Apple live services can be selected independently without a Gemini key',
    (tester) async {
      final os = platformName();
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
              translateFallbackModel: 'custom-translation-alt',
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
      expect(find.textContaining(os == 'iOS' ? 'Apps → Translate' : 'Translation Languages'), findsOneWidget);
      await tester.tap(find.text(os).first);
      await tester.pumpAndSettle();
      expect(find.text('custom-live'), findsNothing);
      expect(find.text('custom-translation'), findsOneWidget);
      expect((await store.load()).systemTranscription, isTrue);
      expect((await store.load()).systemTranslation, isFalse);

      await tester.ensureVisible(find.text(os).last);
      await tester.pumpAndSettle();
      await tester.tap(find.text(os).last);
      await tester.pumpAndSettle();
      expect(find.text('Interface translation'), findsOneWidget);
      expect(find.text('custom-translation'), findsOneWidget);
      expect(find.text('custom-translation-alt'), findsOneWidget);
      final saved = await store.load();
      expect(saved.systemTranscription, isTrue);
      expect(saved.systemTranslation, isTrue);
      expect(saved.liveModel, 'custom-live');
      expect(saved.translateModel, 'custom-translation');
      expect(saved.translateFallbackModel, 'custom-translation-alt');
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
        expect(find.text(os), findsNWidgets(2));
      }

      await show(const NewRecordingCard());
      expect(find.text('$os · 中文'), findsOneWidget);
      expect(find.text('$os → English'), findsOneWidget);
      expect(find.textContaining('API key'), findsNothing);
      await tester.tap(find.text('$os · 中文'));
      await tester.pumpAndSettle();
      expect(find.text(os == 'iOS' ? 'Device language' : 'Mac language'), findsOneWidget);
      expect(find.text('Detect language'), findsNothing);
      expect(find.text('Chinese + English'), findsNothing);
    },
    variant: apple,
  );
}

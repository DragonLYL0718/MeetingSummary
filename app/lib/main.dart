import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';

import 'core/lang.dart';
import 'data/database.dart';
import 'l10n/l10n.dart';
import 'settings/settings.dart';
import 'state/services.dart';
import 'state/sync.dart';
import 'state/ui_language.dart';
import 'ui/shell.dart';
import 'ui/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initializeDateFormatting();
  final store = await SettingsStore.open();
  final settings = await store.load();
  final missing = applyLang(store, Lang.decode(settings.uiLanguage) ?? systemLang());
  final container = ProviderContainer(overrides: [
    dbProvider.overrideWithValue(AppDatabase()),
    settingsStoreProvider.overrideWithValue(store),
    initialSettingsProvider.overrideWithValue(settings),
  ]);
  await container.read(jobsProvider).recoverUnfinished();
  if (missing > 0) container.read(uiLangProvider.notifier).translateMissing();
  runApp(UncontrolledProviderScope(container: container, child: const MeetingSummaryApp()));
}

class MeetingSummaryApp extends ConsumerStatefulWidget {
  const MeetingSummaryApp({super.key});

  @override
  ConsumerState<MeetingSummaryApp> createState() => _MeetingSummaryAppState();
}

class _MeetingSummaryAppState extends ConsumerState<MeetingSummaryApp> {
  @override
  Widget build(BuildContext context) {
    final mode = ref.watch(settingsProvider.select((s) => s.themeMode));
    // Keep the sync controller alive for the whole session.
    ref.watch(syncProvider.select((s) => s.signedIn));
    // Strings come from a global table, so a language change has to rebuild every widget.
    ref.listen(uiLangProvider.select((s) => (s.lang.code, s.busy)), (_, _) {
      void rebuild(Element e) {
        e.markNeedsBuild();
        e.visitChildren(rebuild);
      }
      (context as Element).visitChildren(rebuild);
    });
    ref.watch(uiLangProvider.select((s) => s.lang.code));
    final base = L10n.code.split('-').first;
    final locale = Locale(kMaterialSupportedLanguages.contains(base) ? base : 'en');
    return MaterialApp(
      title: 'MeetingSummary',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(Brightness.light),
      darkTheme: buildTheme(Brightness.dark),
      themeMode: mode,
      locale: locale,
      supportedLocales: [locale, const Locale('en')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      // In the phone layout on macOS the title bar acts like a status bar: report it as a top
      // inset so SafeArea keeps content clear of the traffic lights.
      builder: macTitlebar > 0
          ? (context, child) {
              final mq = MediaQuery.of(context);
              if (context.isDesktop) return child!;
              return MediaQuery(
                data: mq.copyWith(
                  padding: mq.padding.copyWith(top: macTitlebar),
                  viewPadding: mq.viewPadding.copyWith(top: macTitlebar),
                ),
                child: child!,
              );
            }
          : null,
      home: const Shell(),
    );
  }
}

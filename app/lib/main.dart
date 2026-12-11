import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import 'data/database.dart';
import 'settings/settings.dart';
import 'state/services.dart';
import 'state/sync.dart';
import 'ui/shell.dart';
import 'ui/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final store = await SettingsStore.open();
  final settings = await store.load();
  final container = ProviderContainer(overrides: [
    dbProvider.overrideWithValue(AppDatabase()),
    settingsStoreProvider.overrideWithValue(store),
    initialSettingsProvider.overrideWithValue(settings),
  ]);
  await container.read(jobsProvider).recoverUnfinished();
  runApp(UncontrolledProviderScope(container: container, child: const MeetingSummaryApp()));
}

class MeetingSummaryApp extends ConsumerWidget {
  const MeetingSummaryApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final mode = ref.watch(settingsProvider.select((s) => s.themeMode));
    // Keep the sync controller alive for the whole session.
    ref.watch(syncProvider.select((s) => s.signedIn));
    return MaterialApp(
      title: 'MeetingSummary',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(Brightness.light),
      darkTheme: buildTheme(Brightness.dark),
      themeMode: mode,
      home: const Shell(),
    );
  }
}

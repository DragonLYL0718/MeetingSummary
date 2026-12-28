import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';

import 'core/lang.dart';
import 'data/database.dart';
import 'data/libraries.dart';
import 'data/voice_store.dart';
import 'l10n/l10n.dart';
import 'settings/settings.dart';
import 'state/app_updates.dart';
import 'state/services.dart';
import 'state/summary_sharing.dart';
import 'state/sync.dart';
import 'state/ui_language.dart';
import 'state/voice_authority.dart';
import 'sync/firebase_auth.dart';
import 'ui/app_updates.dart';
import 'ui/ios_recording.dart';
import 'ui/shell.dart';
import 'ui/theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await initializeDateFormatting();
  runApp(LibraryHost(store: await SettingsStore.open()));
}

/// Every library has its own database, navigation stack, and Riverpod state.
class LibraryHost extends StatefulWidget {
  const LibraryHost({super.key, required this.store, this.openDatabase = _openDatabase});

  final SettingsStore store;
  final AppDatabase Function(String name) openDatabase;

  static AppDatabase _openDatabase(String name) => AppDatabase(null, name);

  @override
  State<LibraryHost> createState() => _LibraryHostState();
}

class _LibraryHostState extends State<LibraryHost> {
  final _startup = GlobalKey<NavigatorState>();
  late Libraries _libraries;
  ProviderContainer? _current;
  bool _switching = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    _start();
  }

  Future<void> _start() async {
    final store = widget.store;
    FirebaseAuthRest? auth;
    try {
      applyLang(store, Lang.decode(store.uiLanguage) ?? systemLang());
      if (store.firebaseApiKey.isNotEmpty && store.firebaseProjectId.isNotEmpty) {
        auth = FirebaseAuthRest(store.firebaseApiKey, projectId: store.firebaseProjectId);
        if (await auth.restore() == null) {
          auth.close();
          auth = null;
        }
      }
      final session = auth;
      final original = widget.openDatabase(AppDatabase.originalName);
      try {
        _libraries = await Libraries.resolve(
          original,
          previousUid: session?.user?.uid,
          projectId: session?.projectId,
          confirm: session == null ? null : () => _confirmUpgrade(session),
        );
      } catch (_) {
        await original.close();
        rethrow;
      }
      await _open(session, original: original);
    } catch (_) {
      auth?.close();
      if (mounted) setState(() => _failed = true);
    }
  }

  Future<bool> _confirmUpgrade(FirebaseAuthRest auth) async {
    var failed = false;
    while (mounted) {
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) break;
      final connect = await showDialog<bool>(
        context: _startup.currentContext!,
        barrierDismissible: false,
        builder: (context) => PopScope(
          canPop: false,
          child: AlertDialog(
            title: Text(tr('Connect this library to {0}?', [auth.user!.email])),
            content: SingleChildScrollView(
              child: Text(failed
                  ? tr('Could not verify this account. Check your connection and try again, or keep the library local.')
                  : tr('Earlier versions shared one library on this device. Connect it only if all meetings belong to this account in Firebase project {0}. Pending edits will upload. If you keep it separate, sign out to access it.', [auth.projectId])),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context, false), child: Text(tr('Keep separate'))),
              FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(tr('Connect and sync'))),
            ],
          ),
        ),
      );
      if (connect != true) return false;
      try {
        await auth.idToken().timeout(const Duration(seconds: 15));
        return true;
      } catch (_) {
        failed = true;
      }
    }
    throw StateError('Library host closed');
  }

  AppDatabase _openDistinct(String name, ProviderContainer? old) {
    if (old == null) return widget.openDatabase(name);
    if (old.read(dbProvider).name == name) throw StateError('Library already open');
    // Distinct names use independent executors. Both stay open only during the handoff.
    final previous = driftRuntimeOptions.dontWarnAboutMultipleDatabases;
    driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
    try {
      return widget.openDatabase(name);
    } finally {
      driftRuntimeOptions.dontWarnAboutMultipleDatabases = previous;
    }
  }

  Future<void> _open(FirebaseAuthRest? auth, {String? receivedKey, String? voiceGrant, AppDatabase? original}) async {
    final old = _current;
    final owner = auth == null ? Libraries.local : Libraries.account(auth.projectId, auth.user!.uid);
    final name = _libraries.nameFor(owner);
    final store = widget.store.forLibrary(name);
    if (mounted) setState(() => _switching = true);
    AppDatabase? db = original;
    ProviderContainer? next;
    try {
      if (!mounted) throw StateError('Library host closed');
      if (db != null && db.name != name) {
        await db.close();
        db = null;
      }
      db ??= _openDistinct(name, old);
      final initial = await store.load(receivedKey: receivedKey);
      next = ProviderContainer(overrides: [
        dbProvider.overrideWithValue(db),
        settingsStoreProvider.overrideWithValue(store),
        initialSettingsProvider.overrideWithValue(initial),
        sessionAuthProvider.overrideWithValue(auth),
        switchLibraryProvider.overrideWithValue(_open),
      ]);
      if (auth != null) {
        final repo = next.read(repoProvider);
        await next.read(settingsProvider.notifier).openAccount(repo);
        await repo.restoreVoiceUnlock(owner);
        if (voiceGrant != null) await next.read(voiceAuthorityProvider).acceptGrant(voiceGrant);
      }
      final settings = next.read(settingsProvider);
      await next.read(jobsProvider).recoverUnfinished();
      if (!mounted) throw StateError('Library host closed');
      if (old != null) {
        if (auth == null) {
          await old.read(sessionAuthProvider)!.signOut();
        } else {
          await auth.activate();
        }
      }
      if (!mounted) throw StateError('Library host closed');
      final missing = applyLang(store, Lang.decode(settings.uiLanguage) ?? systemLang());
      if (missing > 0) next.read(uiLangProvider.notifier).translateMissing();
      _current = next;
    } catch (_) {
      next?.dispose();
      await db?.close();
      rethrow;
    } finally {
      if (mounted) setState(() => _switching = false);
    }
    if (old != null) {
      // Let Flutter unmount the old routes before disposing their providers.
      WidgetsBinding.instance.addPostFrameCallback((_) => _close(old));
    }
  }

  void _close(ProviderContainer container) {
    final db = container.read(dbProvider);
    final auth = container.read(sessionAuthProvider);
    container.dispose();
    auth?.close();
    db.close();
  }

  @override
  void dispose() {
    if (_current != null) _close(_current!);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final current = _current;
    if (current == null) {
      return MaterialApp(
        navigatorKey: _startup,
        theme: buildTheme(Brightness.light),
        darkTheme: buildTheme(Brightness.dark),
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          body: Center(
            child: _failed
                ? TextButton(
                    onPressed: () {
                      setState(() => _failed = false);
                      _start();
                    },
                    child: Text(tr('Could not open the library. Retry')),
                  )
                : const CircularProgressIndicator(),
          ),
        ),
      );
    }
    return AbsorbPointer(
      absorbing: _switching,
      child: UncontrolledProviderScope(
        key: ObjectKey(current),
        container: current,
        child: const MeetingSummaryApp(),
      ),
    );
  }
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
    ref.watch(sharingProvider);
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
    final updates = ref.watch(updatesSupportedProvider);
    final app = MaterialApp(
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
      home: IosRecording.supported
          ? IosRecording(
              onStart: (context, ref) {
                if (context.findAncestorStateOfType<_LibraryHostState>()?._switching != true) {
                  startRecording(context, ref);
                }
              },
              child: const Shell(),
            )
          : updates ? const _UpdateReminder() : const Shell(),
    );
    if (!updates) return app;
    // Block new interactions during native verification and installer handoff.
    return AbsorbPointer(
      absorbing: ref.watch(appUpdatesProvider.select((s) => s.phase == UpdatePhase.installing)),
      child: app,
    );
  }
}

class _UpdateReminder extends ConsumerStatefulWidget {
  const _UpdateReminder();

  @override
  ConsumerState<_UpdateReminder> createState() => _UpdateReminderState();
}

class _UpdateReminderState extends ConsumerState<_UpdateReminder> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || !await ref.read(appUpdatesProvider.notifier).remindIfDue()) return;
      if (!mounted || ModalRoute.of(context)?.isCurrent != true ||
          ref.read(sectionProvider).kind != SectionKind.home ||
          ref.read(contentNavKeyProvider).currentState?.canPop() == true) {
        return;
      }
      await showDialog<void>(
        context: context,
        builder: (ctx) => Dialog(
          backgroundColor: Colors.transparent,
          insetPadding: const EdgeInsets.all(20),
          constraints: const BoxConstraints(maxWidth: 500),
          child: Consumer(builder: (context, ref, _) {
            final phase = ref.watch(appUpdatesProvider.select((s) => s.phase));
            return PopScope(
              canPop: phase != UpdatePhase.downloading && phase != UpdatePhase.installing,
              child: SingleChildScrollView(child: AppUpdatesCard(onLater: () => Navigator.of(ctx).pop())),
            );
          }),
        ),
      );
    });
  }

  @override
  Widget build(BuildContext context) => const Shell();
}

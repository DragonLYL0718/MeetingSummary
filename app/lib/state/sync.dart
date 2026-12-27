import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/summary_editor.dart';
import '../data/voice_store.dart';
import '../l10n/l10n.dart';
import '../settings/settings.dart';
import '../sync/firebase_auth.dart';
import '../sync/firestore_rules.dart';
import '../sync/firestore_sync.dart';
import '../sync/google_sign_in.dart';
import 'recording.dart';
import 'services.dart';
import 'ui_language.dart';
import 'voice_authority.dart';

class SyncState {
  const SyncState({this.email, this.syncing = false, this.lastSync, this.error, this.rulesDenied = false});
  final String? email;
  final bool syncing;
  final DateTime? lastSync;
  final String? error;
  final bool rulesDenied;

  bool get signedIn => email != null;
}

typedef SwitchLibrary = Future<void> Function(FirebaseAuthRest? auth, {String? receivedKey, String? voiceGrant});

final switchLibraryProvider = Provider<SwitchLibrary>((ref) => throw UnimplementedError());
final sessionAuthProvider = Provider<FirebaseAuthRest?>((ref) => null);

class SyncController extends Notifier<SyncState> {
  FirestoreSync? _sync;
  Timer? _timer;
  Timer? _debounce;
  StreamSubscription? _changes;
  bool _running = false;
  bool _switching = false;

  FirebaseAuthRest? get auth => ref.read(sessionAuthProvider);

  @override
  SyncState build() {
    final session = auth;
    if (session == null) return const SyncState();
    final repo = ref.read(repoProvider);
    _sync = FirestoreSync(
      db: ref.read(dbProvider),
      auth: session,
      projectId: session.projectId,
      reconcileTasks: repo.reconcileSyncedTasks,
      reconcileVoices: repo.reconcileAccountVoices,
      activeVoiceKey: () => repo.voiceAccess?.active,
    );
    ref.onDispose(_stop);
    _startLoop();
    scheduleMicrotask(() {
      if (ref.mounted) unawaited(syncNow());
    });
    return SyncState(email: session.user!.email);
  }

  void _checkIdle() {
    if (ref.read(recordingControllerProvider).active || ref.read(jobsProvider).busy || ref.read(uiLangProvider).busy) {
      throw AuthException(tr('Finish recording and wait for background work to complete before switching accounts.'));
    }
  }

  Future<void> signIn(String email, String password, {bool create = false}) =>
      _login((a) => a.signIn(email.trim(), password, create: create));

  Future<void> signInWithGoogle({Future<void>? cancel}) => _login((a) async {
    final user = await googleSignIn(apiKey: a.apiKey, projectId: a.projectId, cancel: cancel);
    return user == null ? null : await a.adopt(user);
  });

  Future<FirebaseAuthRest?> adopt(FirebaseUser user, {String? receivedKey, String? voiceGrant}) =>
      _login((a) => a.adopt(user), receivedKey: receivedKey, voiceGrant: voiceGrant);

  Future<FirebaseAuthRest?> _login(Future<FirebaseUser?> Function(FirebaseAuthRest) verify, {
    String? receivedKey, String? voiceGrant,
  }) async {
    if (auth != null || _switching) return null;
    _checkIdle();
    final settings = ref.read(settingsProvider);
    if (!settings.hasFirebase) throw AuthException(tr('Enter the Firebase Web API key and project ID first'));
    final candidate = FirebaseAuthRest(settings.firebaseApiKey.trim(), projectId: settings.firebaseProjectId.trim());
    _switching = true;
    var activated = false;
    try {
      if (await verify(candidate) == null || !ref.mounted) return null;
      _checkIdle();
      await ref.read(switchLibraryProvider)(candidate, receivedKey: receivedKey, voiceGrant: voiceGrant);
      activated = true;
      return candidate;
    } finally {
      if (!activated) candidate.close();
      _switching = false;
    }
  }

  Future<void> signOut() async {
    if (auth == null || _switching) return;
    _checkIdle();
    _switching = true;
    try {
      await ref.read(switchLibraryProvider)(null);
    } finally {
      _switching = false;
    }
  }

  void _startLoop() {
    _timer = Timer.periodic(const Duration(minutes: 2), (_) => syncNow());
    final db = ref.read(dbProvider);
    _changes = db.tableUpdates().listen((updates) {
      if (_running || updates.every((u) => u.table == db.localKv.actualTableName || u.table == db.audioChunks.actualTableName)) return;
      _debounce?.cancel();
      _debounce = Timer(const Duration(seconds: 8), syncNow);
    });
  }

  void _stop() {
    _timer?.cancel();
    _debounce?.cancel();
    _changes?.cancel();
    _sync?.close();
  }

  Future<void> syncNow() async {
    final sync = _sync;
    if (sync == null || !state.signedIn || _running || _switching) return;
    _running = true;
    state = SyncState(email: state.email, syncing: true, lastSync: state.lastSync);
    try {
      try {
        Object? voiceError;
        try {
          await ref.read(voiceAuthorityProvider).refresh();
        } catch (e) {
          voiceError = e;
        }
        if (!ref.mounted) return;
        await sync.syncOnce(skipEncryptedVoices: voiceError != null);
        if (voiceError != null) throw voiceError;
      } finally {
        // A conflict may have changed local settings before a later request failed.
        if (ref.mounted) await ref.read(settingsProvider.notifier).refreshFromAccount();
      }
      if (ref.mounted) state = SyncState(email: state.email, lastSync: DateTime.now());
    } catch (e) {
      if (ref.mounted) {
        state = SyncState(email: state.email, lastSync: state.lastSync, error: '$e', rulesDenied: e is FirestoreRulesException);
      }
    } finally {
      // Allow Drift to deliver notifications from this round of pulls.
      await Future<void>.delayed(Duration.zero);
      _running = false;
    }
  }
}

final syncProvider = NotifierProvider<SyncController, SyncState>(SyncController.new);

// Only calculate while Settings is visible, once per successful sync.
final firestoreUsageProvider = FutureProvider.autoDispose<FirestoreUsage?>((ref) async {
  if (ref.watch(syncProvider.select((s) => s.lastSync)) == null) return null;
  return ref.read(syncProvider.notifier)._sync?.estimateStorage();
});

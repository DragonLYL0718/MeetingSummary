import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/l10n.dart';
import '../settings/settings.dart';
import '../sync/firebase_auth.dart';
import '../sync/firestore_sync.dart';
import '../sync/google_sign_in.dart';
import 'services.dart';

class SyncState {
  const SyncState({this.email, this.syncing = false, this.lastSync, this.error});
  final String? email;
  final bool syncing;
  final DateTime? lastSync;
  final String? error;

  bool get signedIn => email != null;
}

class SyncController extends Notifier<SyncState> {
  FirebaseAuthRest? _auth;
  FirestoreSync? _sync;
  Timer? _timer;
  Timer? _debounce;
  StreamSubscription? _changes;
  bool _running = false;

  @override
  SyncState build() {
    final s = ref.watch(settingsProvider.select((s) => (s.firebaseApiKey, s.firebaseProjectId)));
    ref.onDispose(_stop);
    if (s.$1.trim().isEmpty || s.$2.trim().isEmpty) return const SyncState();
    _auth = FirebaseAuthRest(s.$1.trim());
    _sync = FirestoreSync(db: ref.read(dbProvider), auth: _auth!, projectId: s.$2.trim());
    Future.microtask(_restore);
    return const SyncState();
  }

  Future<void> _restore() async {
    final u = await _auth?.restore();
    if (u == null) return;
    state = SyncState(email: u.email);
    _startLoop();
    unawaited(syncNow());
  }

  Future<void> signIn(String email, String password, {bool create = false}) async {
    final auth = _auth;
    if (auth == null) throw AuthException(tr('Enter the Firebase Web API key and project ID first'));
    final u = await auth.signIn(email.trim(), password, create: create);
    state = SyncState(email: u.email);
    _startLoop();
    await syncNow();
  }

  /// The signed-in session, for handing to another device.
  FirebaseAuthRest? get auth => state.signedIn ? _auth : null;

  Future<void> signInWithGoogle({Future<void>? cancel}) async {
    final s = ref.read(settingsProvider);
    if (_auth == null) throw AuthException(tr('Enter the Firebase Web API key and project ID first'));
    final u = await googleSignIn(apiKey: s.firebaseApiKey.trim(), projectId: s.firebaseProjectId.trim(), cancel: cancel);
    if (u != null) await adopt(u);
  }

  /// Signs in with a session obtained elsewhere (Google, another device).
  Future<void> adopt(FirebaseUser u) async {
    final auth = _auth;
    if (auth == null) throw AuthException(tr('Enter the Firebase Web API key and project ID first'));
    await auth.adopt(u);
    state = SyncState(email: u.email);
    _startLoop();
    await syncNow();
  }

  Future<void> signOut() async {
    _stop();
    await _auth?.signOut();
    state = const SyncState();
  }

  void _startLoop() {
    _timer?.cancel();
    _timer = Timer.periodic(const Duration(minutes: 2), (_) => syncNow());
    _changes?.cancel();
    // Push local edits shortly after they happen.
    _changes = ref.read(dbProvider).tableUpdates().listen((_) {
      if (_running) return;
      _debounce?.cancel();
      _debounce = Timer(const Duration(seconds: 8), syncNow);
    });
  }

  void _stop() {
    _timer?.cancel();
    _debounce?.cancel();
    _changes?.cancel();
  }

  Future<void> syncNow() async {
    final sync = _sync;
    if (sync == null || !state.signedIn || _running) return;
    _running = true;
    state = SyncState(email: state.email, syncing: true, lastSync: state.lastSync);
    try {
      await sync.syncOnce();
      state = SyncState(email: state.email, lastSync: DateTime.now());
    } catch (e) {
      state = SyncState(email: state.email, lastSync: state.lastSync, error: '$e');
    } finally {
      // Let the table updates caused by pulling settle before listening again.
      Future.delayed(const Duration(seconds: 1), () => _running = false);
    }
  }
}

final syncProvider = NotifierProvider<SyncController, SyncState>(SyncController.new);

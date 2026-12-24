import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../sync/firestore_rules.dart';
import 'sync.dart';

/// Check once per signed-in library. Rechecks are explicit, independent
/// of periodic meeting sync.
final firestoreRulesProvider = NotifierProvider<FirestoreRulesController, FirestoreRulesStatus>(
  FirestoreRulesController.new,
);

class FirestoreRulesController extends Notifier<FirestoreRulesStatus> {
  Future<void>? _pending;
  int _generation = 0;

  @override
  FirestoreRulesStatus build() {
    final auth = ref.watch(sessionAuthProvider);
    final generation = ++_generation;
    _pending = null;
    if (auth?.user == null) return FirestoreRulesStatus.signedOut;
    scheduleMicrotask(() {
      if (ref.mounted && generation == _generation) unawaited(check());
    });
    return FirestoreRulesStatus.checking;
  }

  Future<void> check() {
    final running = _pending;
    if (running != null) return running;
    final auth = ref.read(sessionAuthProvider);
    if (auth?.user == null) {
      state = FirestoreRulesStatus.signedOut;
      return Future.value();
    }
    final generation = _generation;
    final client = http.Client();
    final removeDispose = ref.onDispose(client.close);
    state = FirestoreRulesStatus.checking;
    return _pending = checkFirestoreRules(auth!, client)
        .then((result) {
          if (ref.mounted && generation == _generation) state = result;
        })
        .whenComplete(() {
          if (ref.mounted && generation == _generation) {
            removeDispose();
            client.close();
            _pending = null;
          }
        });
  }
}

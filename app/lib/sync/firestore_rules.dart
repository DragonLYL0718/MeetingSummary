import 'dart:convert';
import 'dart:math';

import 'package:flutter/services.dart' show rootBundle;
import 'package:http/http.dart' as http;

import '../l10n/l10n.dart';
import 'firebase_auth.dart';

// This is the version of the bundled template. Firebase's rules_version
// directive describes the rules language, not MeetingSummary features.
const firestoreRulesVersion = '2';

Future<String> loadFirestoreRules() => rootBundle.loadString('assets/firestore.rules', cache: false);

bool validFirebaseProjectId(String projectId) => RegExp(r'^[a-z][a-z0-9-]{4,28}[a-z0-9]$').hasMatch(projectId.trim());

Uri firestoreRulesUri(String projectId) => Uri.https(
  'console.firebase.google.com',
  validFirebaseProjectId(projectId) ? '/project/${projectId.trim()}/firestore/databases/-default-/security/rules' : '/',
);

class FirestoreRulesException extends AuthException {
  FirestoreRulesException()
    : super(
        tr(
          'Firestore denied access. Check the project ID and ask the project administrator to review the published rules.',
        ),
      );
}

enum FirestoreRulesStatus {
  signedOut,
  checking,
  compatible,
  voiceDenied,
  denied,
  unsafe,
  unavailable,
  unauthenticated,
  missingDatabase;

  bool get needsAttention => switch (this) {
    voiceDenied || denied || unsafe || unauthenticated || missingDatabase => true,
    _ => false,
  };

  String get message => switch (this) {
    signedOut => tr('Publish the rules once per project. Sign in to check access.'),
    checking => tr('Checking Firestore access…'),
    compatible => tr('Account and voiceprint read checks passed.'),
    voiceDenied => tr(
      'Account access works. To authorize voiceprints, ask the project administrator to publish rules v{0}.',
      [firestoreRulesVersion],
    ),
    denied => FirestoreRulesException().message,
    unsafe => tr(
      'The rules allowed a read outside this account. Check access restrictions before syncing private data.',
    ),
    unavailable => tr('Could not check access. Check your connection and try again.'),
    unauthenticated => tr('Sign in again to check Firestore access.'),
    missingDatabase => tr('Check the project ID and make sure the default Firestore database is enabled.'),
  };
}

/// Read only synthetic, randomly named paths. A batchGet "missing" result
/// confirms read access without treating an absent database as a success.
/// Normal Firebase accounts cannot inspect the deployed rules source.
Future<FirestoreRulesStatus> checkFirestoreRules(FirebaseAuthRest auth, http.Client client) async {
  final uid = auth.user?.uid;
  if (uid == null) return FirestoreRulesStatus.signedOut;
  if (!validFirebaseProjectId(auth.projectId) || uid.isEmpty || uid.contains('/')) {
    return FirestoreRulesStatus.missingDatabase;
  }
  const limit = Duration(seconds: 12);
  final root = 'projects/${auth.projectId}/databases/(default)/documents';
  final random = Random.secure();
  String fresh() => base64Url.encode(List.generate(18, (_) => random.nextInt(256)));
  try {
    final token = await auth.idToken().timeout(limit);
    if (auth.user?.uid != uid) return FirestoreRulesStatus.signedOut;
    Future<bool> allowed(String path) async {
      final document = '$root/$path/${fresh()}';
      final result = await client
          .post(
            Uri.https('firestore.googleapis.com', '/v1/$root:batchGet'),
            headers: {'Authorization': 'Bearer $token', 'Content-Type': 'application/json'},
            body: jsonEncode({
              'documents': [document],
              'mask': {
                'fieldPaths': ['probe'],
              },
            }),
          )
          .timeout(limit);
      if (result.statusCode == 401) throw FirestoreRulesStatus.unauthenticated;
      if (result.statusCode == 404) throw FirestoreRulesStatus.missingDatabase;
      final body = jsonDecode(utf8.decode(result.bodyBytes));
      if (result.statusCode == 200 && body is List && body.length == 1 && body.single['missing'] == document) {
        return true;
      }
      final error = (body is List ? body.last : body)['error'];
      if (error?['status'] == 'UNAUTHENTICATED') throw FirestoreRulesStatus.unauthenticated;
      if (error?['details'] is List && (error['details'] as List).any((v) => v['reason'] == 'SERVICE_DISABLED')) {
        throw FirestoreRulesStatus.missingDatabase;
      }
      if (result.statusCode == 403 && error?['status'] == 'PERMISSION_DENIED') return false;
      throw FirestoreRulesStatus.unavailable;
    }

    // The negative checks prevent a permissive test-mode database from
    // passing solely because the two expected reads were allowed.
    final other = 'probe-${fresh()}';
    final reads = await Future.wait([
      for (final id in [uid, other]) ...[allowed('users/$id/synced_settings'), allowed('voiceVaults/$id/transfers')],
    ]);
    if (auth.user?.uid != uid) return FirestoreRulesStatus.signedOut;
    if (reads[2] || reads[3]) return FirestoreRulesStatus.unsafe;
    if (!reads[0]) return FirestoreRulesStatus.denied;
    if (!reads[1]) return FirestoreRulesStatus.voiceDenied;
    return FirestoreRulesStatus.compatible;
  } on FirestoreRulesStatus catch (status) {
    return status;
  } on AuthException {
    return FirestoreRulesStatus.unauthenticated;
  } catch (_) {
    return FirestoreRulesStatus.unavailable;
  }
}

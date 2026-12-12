import '../l10n/l10n.dart';
import 'firebase_auth.dart';
import 'google_sign_in_io.dart' if (dart.library.js_interop) 'google_sign_in_web.dart' as impl;

export 'google_sign_in_io.dart' if (dart.library.js_interop) 'google_sign_in_web.dart' show preloadGoogle;

/// Firebase JS SDK used for the Google pop-up; the session is then handed to the REST client.
const firebaseJsVersion = '13.5.0';

/// Signs in with Google through the Firebase pop-up. Returns null when the user cancels.
Future<FirebaseUser?> googleSignIn({required String apiKey, required String projectId, Future<void>? cancel}) async {
  final r = await impl.googlePopup(apiKey: apiKey, projectId: projectId, cancel: cancel);
  if (r == null) return null;
  final error = r['error'] as String?;
  if (error != null) {
    switch (error) {
      case 'auth/popup-closed-by-user' || 'auth/cancelled-popup-request' || 'auth/user-cancelled':
        return null;
      case 'auth/operation-not-allowed':
        throw AuthException(tr('Turn on Google under Authentication → Sign-in method in the Firebase console first'));
      case 'auth/unauthorized-domain':
        throw AuthException(tr('Add {0} under Authentication → Settings → Authorized domains in the Firebase console', [impl.authHost]));
      case 'auth/popup-blocked':
        throw AuthException(tr('The browser blocked the sign-in window. Allow pop-ups and try again.'));
      case _ when error.startsWith('auth/api-key-not-valid'):
        throw AuthException(tr('The Firebase Web API key is not valid'));
      default:
        throw AuthException(tr('Google sign-in failed: {0}', [error]));
    }
  }
  return FirebaseUser(uid: r['uid'] as String, email: r['email'] as String, refreshToken: r['refreshToken'] as String);
}

import 'dart:convert';

import 'package:http/http.dart' as http;

import '../l10n/l10n.dart';
import '../settings/settings.dart';

class AuthException implements Exception {
  AuthException(this.message);
  final String message;
  @override
  String toString() => message;
}

class FirebaseUser {
  FirebaseUser({required this.uid, required this.email, required this.refreshToken});
  final String uid;
  final String email;
  final String refreshToken;
}

/// Firebase Auth over its REST API (email + password), so every platform shares one code path.
class FirebaseAuthRest {
  FirebaseAuthRest(this.apiKey, {http.Client? client}) : _http = client ?? http.Client();
  final String apiKey;
  final http.Client _http;

  String? _idToken;
  DateTime _expires = DateTime(0);
  FirebaseUser? user;

  static Map<String, String> get _messages => {
    'EMAIL_EXISTS': tr('This email is already registered. Sign in instead.'),
    'EMAIL_NOT_FOUND': tr('Wrong email or password'),
    'INVALID_PASSWORD': tr('Wrong email or password'),
    'INVALID_LOGIN_CREDENTIALS': tr('Wrong email or password'),
    'USER_DISABLED': tr('This account has been disabled'),
    'WEAK_PASSWORD': tr('Password needs at least 6 characters'),
    'INVALID_EMAIL': tr('Invalid email address'),
    'OPERATION_NOT_ALLOWED': tr('Enable Email/Password sign-in under Authentication in the Firebase console first'),
    'CONFIGURATION_NOT_FOUND': tr('Enable Authentication in the Firebase console first'),
    'TOO_MANY_ATTEMPTS_TRY_LATER': tr('Too many attempts. Try again later.'),
  };

  Never _fail(http.Response r) {
    var code = 'HTTP ${r.statusCode}';
    try {
      code = (jsonDecode(r.body) as Map)['error']['message'] as String;
    } catch (_) {}
    final key = code.split(' ').first.split(':').first;
    throw AuthException(_messages[key] ?? code);
  }

  Future<FirebaseUser> signIn(String email, String password, {bool create = false}) async {
    final op = create ? 'signUp' : 'signInWithPassword';
    final r = await _http.post(
      Uri.parse('https://identitytoolkit.googleapis.com/v1/accounts:$op?key=$apiKey'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({'email': email, 'password': password, 'returnSecureToken': true}),
    );
    if (r.statusCode != 200) _fail(r);
    final j = jsonDecode(r.body) as Map<String, dynamic>;
    _idToken = j['idToken'] as String;
    _expires = DateTime.now().add(Duration(seconds: int.parse('${j['expiresIn']}') - 60));
    user = FirebaseUser(
      uid: j['localId'] as String,
      email: j['email'] as String? ?? email,
      refreshToken: j['refreshToken'] as String,
    );
    await _persist();
    return user!;
  }

  /// Takes over a session obtained elsewhere (Google sign-in, another device) and checks it works.
  Future<FirebaseUser> adopt(FirebaseUser u) async {
    user = u;
    _idToken = null;
    try {
      await idToken();
    } catch (_) {
      user = null;
      rethrow;
    }
    return user!;
  }

  /// Restores the session saved in the keychain, if any.
  Future<FirebaseUser?> restore() async {
    final raw = await SettingsStore.secure.read(key: 'firebase_session');
    if (raw == null) return null;
    final j = jsonDecode(raw) as Map<String, dynamic>;
    user = FirebaseUser(
      uid: j['uid'] as String,
      email: j['email'] as String,
      refreshToken: j['refreshToken'] as String,
    );
    return user;
  }

  Future<void> signOut() async {
    user = null;
    _idToken = null;
    await SettingsStore.secure.delete(key: 'firebase_session');
  }

  Future<String> idToken() async {
    final u = user;
    if (u == null) throw AuthException(tr('Not signed in'));
    if (_idToken != null && DateTime.now().isBefore(_expires)) return _idToken!;
    final r = await _http.post(
      Uri.parse('https://securetoken.googleapis.com/v1/token?key=$apiKey'),
      headers: {'Content-Type': 'application/x-www-form-urlencoded'},
      body: {'grant_type': 'refresh_token', 'refresh_token': u.refreshToken},
    );
    if (r.statusCode != 200) _fail(r);
    final j = jsonDecode(r.body) as Map<String, dynamic>;
    _idToken = j['id_token'] as String;
    _expires = DateTime.now().add(Duration(seconds: int.parse('${j['expires_in']}') - 60));
    user = FirebaseUser(uid: u.uid, email: u.email, refreshToken: j['refresh_token'] as String);
    await _persist();
    return _idToken!;
  }

  Future<void> _persist() => SettingsStore.secure.write(
    key: 'firebase_session',
    value: jsonEncode({'uid': user!.uid, 'email': user!.email, 'refreshToken': user!.refreshToken}),
  );
}

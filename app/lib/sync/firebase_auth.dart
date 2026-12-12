import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:uuid/uuid.dart';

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
  FirebaseAuthRest(this.apiKey, {this.projectId = '', http.Client? client}) : _http = client ?? http.Client();
  final String apiKey;
  final String projectId;
  static const _sessionKey = 'firebase_session';
  String? _savedSession;
  bool _signingOut = false;
  Future<String>? _refreshing;
  Future<void>? _saving;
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
    final verifiedEmail = _checkIdentity(j['idToken'] as String, j['localId'] as String);
    _clear();
    _idToken = j['idToken'] as String;
    _expires = DateTime.now().add(Duration(seconds: int.parse('${j['expiresIn']}') - 60));
    user = FirebaseUser(
      uid: j['localId'] as String,
      email: verifiedEmail ?? j['email'] as String? ?? email,
      refreshToken: j['refreshToken'] as String,
    );
    return user!;
  }

  /// Takes over a session obtained elsewhere (Google sign-in, another device) and checks it works.
  Future<FirebaseUser> adopt(FirebaseUser u) async {
    _clear();
    user = u;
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
    final raw = await SettingsStore.secure.read(key: _sessionKey);
    if (raw == null) return null;
    final j = jsonDecode(raw) as Map<String, dynamic>;
    if (j['projectId'] != null && j['projectId'] != projectId) return null;
    _clear();
    _savedSession = raw;
    user = FirebaseUser(
      uid: j['uid'] as String,
      email: j['email'] as String,
      refreshToken: j['refreshToken'] as String,
    );
    return user;
  }

  /// Called only after the account's database is ready to replace the current one.
  Future<void> activate() => _persist(user!);

  // A new login can replace this tab's session, even for the same account.
  // Legacy sessions have no ID, so only the exact original value matches.
  Future<Map<String, dynamic>?> _currentSession() async {
    final saved = _savedSession;
    if (saved == null) return null;
    final raw = await SettingsStore.secure.read(key: _sessionKey);
    if (raw == null) return null;
    final current = jsonDecode(raw) as Map<String, dynamic>;
    if (raw == saved) return current;
    final id = current['sessionId'];
    if (id == null || id != jsonDecode(saved)['sessionId']) return null;
    if (current['uid'] != user?.uid || current['projectId'] != projectId) return null;
    return current;
  }

  Future<void> signOut() async {
    _signingOut = true;
    try {
      await _saving;
      if (await _currentSession() != null) await SettingsStore.secure.delete(key: _sessionKey);
      _clear();
    } finally {
      _signingOut = false;
    }
  }

  void _clear() {
    _savedSession = null;
    _refreshing = null;
    user = null;
    _idToken = null;
  }

  void close() {
    _clear();
    _http.close();
  }

  Future<String> idToken() async {
    final u = user;
    if (u == null || _signingOut) throw AuthException(tr('Not signed in'));
    if (_idToken != null && DateTime.now().isBefore(_expires)) return _idToken!;
    final pending = _refreshing ??= _refresh(u);
    try {
      return await pending;
    } finally {
      if (_refreshing == pending) _refreshing = null;
    }
  }

  Future<String> _refresh(FirebaseUser u) async {
    final r = await _http.post(
      Uri.parse('https://securetoken.googleapis.com/v1/token?key=$apiKey'),
      headers: {'Content-Type': 'application/x-www-form-urlencoded'},
      body: {'grant_type': 'refresh_token', 'refresh_token': u.refreshToken},
    );
    if (user != u || _signingOut) throw AuthException(tr('Not signed in'));
    if (r.statusCode != 200) _fail(r);
    final j = jsonDecode(r.body) as Map<String, dynamic>;
    final token = j['id_token'] as String;
    final email = _checkIdentity(token, u.uid) ?? u.email;
    var next = FirebaseUser(uid: u.uid, email: email, refreshToken: j['refresh_token'] as String);
    if (_savedSession != null) {
      final current = await _currentSession();
      if (current == null || user != u || _signingOut) throw AuthException(tr('Not signed in'));
      final sessionId = current['sessionId'] as String?;
      if (current['refreshToken'] != u.refreshToken) {
        // Another tab already rotated the token for this login.
        next = FirebaseUser(uid: u.uid, email: email, refreshToken: current['refreshToken'] as String);
      } else if (sessionId == null ||
          current['projectId'] == null ||
          next.refreshToken != u.refreshToken ||
          email != u.email) {
        await _persist(next, sessionId: sessionId);
        if (user != u || _signingOut) throw AuthException(tr('Not signed in'));
      }
    }
    _idToken = token;
    _expires = DateTime.now().add(Duration(seconds: int.parse('${j['expires_in']}') - 60));
    user = next;
    return token;
  }

  // Compare only tokens received directly from Firebase with the requested library.
  String? _checkIdentity(String token, String uid) {
    final parts = token.split('.');
    if (parts.length == 3) {
      final claims = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(parts[1]))));
      if (uid.isNotEmpty && projectId.isNotEmpty && claims['sub'] == uid && claims['aud'] == projectId) {
        final email = claims['email'];
        return email is String && email.isNotEmpty ? email : null;
      }
    }
    throw AuthException(tr('The Firebase account or project does not match. Check your sign-in settings.'));
  }

  Future<void> _persist(FirebaseUser u, {String? sessionId}) {
    final raw = jsonEncode({
      'sessionId': sessionId ?? const Uuid().v4(),
      'projectId': projectId,
      'uid': u.uid,
      'email': u.email,
      'refreshToken': u.refreshToken,
    });
    return _saving = SettingsStore.secure
        .write(key: _sessionKey, value: raw)
        .then((_) {
          _savedSession = raw;
        })
        .whenComplete(() => _saving = null);
  }
}

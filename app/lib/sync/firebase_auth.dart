import 'dart:convert';

import 'package:http/http.dart' as http;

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

  static const _messages = {
    'EMAIL_EXISTS': '这个邮箱已经注册过了，请直接登录',
    'EMAIL_NOT_FOUND': '邮箱或密码不对',
    'INVALID_PASSWORD': '邮箱或密码不对',
    'INVALID_LOGIN_CREDENTIALS': '邮箱或密码不对',
    'USER_DISABLED': '这个账号已被停用',
    'WEAK_PASSWORD': '密码至少 6 位',
    'INVALID_EMAIL': '邮箱格式不对',
    'OPERATION_NOT_ALLOWED': '请先在 Firebase 控制台的 Authentication 里启用「电子邮件/密码」登录',
    'CONFIGURATION_NOT_FOUND': '请先在 Firebase 控制台启用 Authentication',
    'TOO_MANY_ATTEMPTS_TRY_LATER': '尝试次数太多，请稍后再试',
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
    if (u == null) throw AuthException('未登录');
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

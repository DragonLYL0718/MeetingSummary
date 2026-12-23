import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;

import '../data/libraries.dart';
import '../l10n/l10n.dart';
import '../settings/settings.dart';
import '../sync/device_login.dart' show confirmCode;
import '../sync/firebase_auth.dart';
import 'sync.dart';

final shareAuthorityProvider = Provider<ShareAuthority>((ref) {
  final authority = ShareAuthority(ref.watch(sessionAuthProvider));
  ref.onDispose(authority.close);
  return authority;
});

const shareCodePrefix = 'MSAUTHORIZE1.';
const _ttl = Duration(minutes: 3);
final _exchange = X25519();
final _cipher = AesGcm.with256bits();

String _encode(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');
List<int> _decode(String text) => base64Url.decode(base64Url.normalize(text));
String _fingerprint(List<int> bytes) => _encode(const DartSha256().hashSync(bytes).bytes);

AuthException _invalid() => AuthException(tr('Invalid link authorization code.'));
AuthException _expired() => AuthException(tr('This code has expired. Show a new one on the other device.'));
AuthException _wrongAccount() => AuthException(tr('Use the same Firebase project and account on both devices.'));

/// The QR code contains only the requester's ephemeral public key and request details.
class ShareDeviceCode {
  const ShareDeviceCode._(this._scope, this._sid, this._publicKey, this.expires);
  final String _scope;
  final String _sid;
  final String _publicKey;
  final DateTime expires;

  String get text => '$shareCodePrefix$_scope.$_sid.$_publicKey.${expires.millisecondsSinceEpoch}';
  String get digits => confirmCode(_sid, _publicKey);

  void _check(String scope, DateTime now) {
    if (scope != _scope) throw _wrongAccount();
    if (!now.isBefore(expires) || expires.isAfter(now.add(_ttl + const Duration(minutes: 1)))) throw _expired();
  }

  Future<SecretKey> _transportKey(SimpleKeyPair mine, String other) async {
    final secret = await _exchange.sharedSecretKey(
      keyPair: mine,
      remotePublicKey: SimplePublicKey(_decode(other), type: KeyPairType.x25519),
    );
    if ((await secret.extractBytes()).every((byte) => byte == 0)) throw _invalid();
    return Hkdf(hmac: Hmac.sha256(), outputLength: 32).deriveKey(
      secretKey: secret,
      nonce: _decode(_sid),
      info: utf8.encode(text),
    );
  }
}

class ShareDeviceRequest {
  ShareDeviceRequest._(this.code, this._keys);
  final ShareDeviceCode code;
  final SimpleKeyPair _keys;
  bool _cancelled = false;

  void cancel() => _cancelled = true;
}

/// Each account has one management key. Firestore holds only a fingerprint
/// and short-lived transfers encrypted to the requesting device. The local
/// library never joins the account, even when both use the original database.
class ShareAuthority {
  ShareAuthority(this._auth, {http.Client? client, FlutterSecureStorage? storage, DateTime Function()? now})
      : _client = client ?? http.Client(),
        _storage = storage ?? SettingsStore.secure,
        _now = now ?? DateTime.now,
        _uid = _auth?.user?.uid;

  final FirebaseAuthRest? _auth;
  final String? _uid;
  final http.Client _client;
  final FlutterSecureStorage _storage;
  final DateTime Function() _now;
  bool _closed = false;
  Future<SecretKey?>? _creating;
  late final _scope = _auth == null ? Libraries.local : Libraries.account(_auth.projectId, _uid!);
  late final _label = 'share_authority_v1_$_scope';

  void close() {
    _closed = true;
    _client.close();
  }

  void _check({bool signedIn = false}) {
    if (_closed || (_auth == null ? signedIn : _uid == null || _uid != _auth.user?.uid)) {
      throw AuthException(tr('Not signed in'));
    }
  }

  /// Reading an authorized key does not require a connection. A missing key
  /// on another device must never create a second authority for that account.
  Future<SecretKey?> key({bool create = false}) async {
    _check();
    final raw = await _storage.read(key: _label);
    _check();
    if (raw != null) {
      final bytes = _decode(raw);
      if (bytes.length != 32) throw _invalid();
      return SecretKey(bytes);
    }
    if (!create) return null;
    final pending = _creating;
    if (pending != null) return pending;
    try {
      return await (_creating = _provision());
    } finally {
      _creating = null;
    }
  }

  Future<SecretKey?> _provision() async {
    if (_auth == null) {
      final bytes = await (await _cipher.newSecretKey()).extractBytes();
      return _save(bytes);
    }
    var id = await _registered();
    if (id == null) {
      final bytes = await (await _cipher.newSecretKey()).extractBytes();
      final candidate = _fingerprint(bytes);
      // Persist before claiming the account, so a lost response is recoverable.
      await _storage.write(key: '${_label}_$candidate', value: _encode(bytes));
      final won = await _create('authority', {'fingerprint': candidate});
      id = won ? candidate : await _registered();
      if (id != candidate) await _storage.delete(key: '${_label}_$candidate');
    }
    if (id == null) throw _invalid();
    final pending = await _storage.read(key: '${_label}_$id');
    if (pending == null) return key();
    final bytes = _decode(pending);
    if (bytes.length != 32 || _fingerprint(bytes) != id) throw _invalid();
    final result = await _save(bytes);
    await _storage.delete(key: '${_label}_$id');
    return result;
  }

  Future<SecretKey> _save(List<int> bytes) async {
    _check();
    await _storage.write(key: _label, value: _encode(bytes));
    _check();
    return SecretKey(bytes);
  }

  /// Null means no link has been created on this account yet.
  Future<ShareDeviceRequest?> request() async {
    _check(signedIn: true);
    if (await _registered() == null) return null;
    final pair = await _exchange.newKeyPair();
    final random = Random.secure();
    final sid = _encode(List.generate(18, (_) => random.nextInt(256)));
    final pub = _encode((await pair.extractPublicKey()).bytes);
    _check();
    return ShareDeviceRequest._(ShareDeviceCode._(_scope, sid, pub, _now().add(_ttl)), pair);
  }

  ShareDeviceCode parse(String text) {
    _check(signedIn: true);
    final parts = text.trim().split('.');
    if (parts.length != 5 || '${parts.first}.' != shareCodePrefix) throw _invalid();
    final milliseconds = int.tryParse(parts[4]);
    if (milliseconds == null || milliseconds < 0 || milliseconds > 8640000000000000 ||
        !RegExp(r'^[a-zA-Z0-9_-]{24}$').hasMatch(parts[2]) ||
        !RegExp(r'^[a-zA-Z0-9_-]{43}$').hasMatch(parts[3])) {
      throw _invalid();
    }
    final code = ShareDeviceCode._(parts[1], parts[2], parts[3], DateTime.fromMillisecondsSinceEpoch(milliseconds));
    code._check(_scope, _now());
    return code;
  }

  /// Only called once the user has compared the confirmation digits.
  Future<void> approve(ShareDeviceCode code) async {
    _check(signedIn: true);
    code._check(_scope, _now());
    final bytes = await (await key())?.extractBytes();
    if (bytes == null || _fingerprint(bytes) != await _registered()) throw _wrongAccount();
    final pair = await _exchange.newKeyPair();
    final box = await _cipher.encrypt(bytes, secretKey: await code._transportKey(pair, code._publicKey));
    code._check(_scope, _now());
    final created = await _create(code._sid, {
      'pub': _encode((await pair.extractPublicKey()).bytes),
      'box': _encode(box.concatenation()),
    });
    if (!created) throw _expired();
  }

  Future<bool> receive(ShareDeviceRequest request) async {
    _check(signedIn: true);
    if (request._cancelled) return false;
    final code = request.code;
    code._check(_scope, _now());
    final fields = await _get(code._sid);
    if (fields == null) return false;
    final box = SecretBox.fromConcatenation(
      _decode(fields['box']!),
      nonceLength: _cipher.nonceLength,
      macLength: _cipher.macAlgorithm.macLength,
    );
    final bytes = await _cipher.decrypt(box, secretKey: await code._transportKey(request._keys, fields['pub']!));
    if (bytes.length != 32 || _fingerprint(bytes) != await _registered()) throw _invalid();
    code._check(_scope, _now());
    if (request._cancelled) return false;
    await _save(bytes);
    request.cancel();
    try {
      await _send('DELETE', code._sid);
    } catch (_) {
      // The grant is already installed. Only the in-memory request could open this box.
    }
    return true;
  }

  Future<String?> _registered() async {
    final fields = await _get('authority');
    if (fields == null) return null;
    final id = fields['fingerprint'];
    if (id == null || !RegExp(r'^[a-zA-Z0-9_-]{43}$').hasMatch(id)) throw _invalid();
    return id;
  }

  // Use the existing owner-only /users/{uid} rules, outside synced tables.
  Future<http.Response> _send(String method, String id, [Map<String, String>? fields]) async {
    _check(signedIn: true);
    final auth = _auth!;
    final token = await auth.idToken();
    _check();
    final path = 'v1/projects/${auth.projectId}/databases/(default)/documents/users/$_uid/shareAuthority';
    final uri = method == 'POST'
        ? Uri.https('firestore.googleapis.com', path, {'documentId': id})
        : Uri.https('firestore.googleapis.com', '$path/$id');
    final request = http.Request(method, uri)
      ..headers['Authorization'] = 'Bearer $token';
    if (fields != null) {
      request.headers['Content-Type'] = 'application/json';
      request.body = jsonEncode({
        'fields': {for (final e in fields.entries) e.key: {'stringValue': e.value}},
      });
    }
    final response = await _client.send(request).then(http.Response.fromStream).timeout(const Duration(seconds: 15));
    _check();
    if (response.statusCode != 200 && !(method == 'GET' && response.statusCode == 404) &&
        !(method == 'POST' && response.statusCode == 409)) {
      throw AuthException(tr('Could not verify share access with Firebase (HTTP {0}).', [response.statusCode]));
    }
    return response;
  }

  Future<bool> _create(String id, Map<String, String> fields) async =>
      (await _send('POST', id, fields)).statusCode == 200;

  Future<Map<String, String>?> _get(String id) async {
    final response = await _send('GET', id);
    if (response.statusCode == 404) return null;
    final fields = jsonDecode(response.body)['fields'] as Map<String, dynamic>;
    return {for (final e in fields.entries) e.key: e.value['stringValue'] as String};
  }
}

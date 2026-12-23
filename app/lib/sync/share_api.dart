import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:http/http.dart' as http;

import '../l10n/l10n.dart';

const shareOrigin = String.fromEnvironment('SHARE_ORIGIN', defaultValue: 'https://meeting.rayleigh-lin.top');
final _aes = AesGcm.with256bits();
final _random = Random.secure();

String _encode(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');
List<int> _decode(String s) => base64Url.decode(base64Url.normalize(s));
String _randomId(int size) => _encode(List.generate(size, (_) => _random.nextInt(256)));

String newSharePassword() {
  const chars = '23456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz';
  return List.generate(16, (_) => chars[_random.nextInt(chars.length)]).join();
}

Future<List<int>> _derive(({String pass, String key, String salt}) input) async {
  final key = await Pbkdf2(macAlgorithm: Hmac.sha256(), iterations: 600000, bits: 256)
      .deriveKeyFromPassword(password: input.pass, nonce: [..._decode(input.salt), ..._decode(input.key)]);
  return key.extractBytes();
}

/// The random URL key, the password and the management token have distinct
/// purposes. Only the token travels to the Worker, never in the URL.
class ShareKeys {
  const ShareKeys._(this.id, this.reader, this.token, this.salt, this.password, this.contentKey);

  final String id, reader, token, salt, password;
  final SecretKey contentKey;

  static Future<ShareKeys> generate(String password) async {
    final reader = _randomId(32);
    final salt = password.isEmpty ? '' : _randomId(16);
    final key = password.isEmpty
        ? _decode(reader)
        : await compute(_derive, (pass: password, key: reader, salt: salt));
    return ShareKeys._(_randomId(16), reader, _randomId(32), salt, password, SecretKey(key));
  }

  String url(String origin) => '$origin/share/#$id.$reader';

  Future<String> sealContent(String text) async {
    final bytes = utf8.encode(text);
    if (bytes.length > 380 * 1024) throw StateError(tr('This summary is too large to share.'));
    final box = await _aes.encrypt(bytes, secretKey: contentKey, aad: utf8.encode(id));
    return _encode(box.concatenation());
  }

  // Bind the authority to the selected summary and language. Editing the
  // synced association must never publish an unrelated private summary.
  Future<String> wrap(SecretKey authority, String summaryId, String language) async {
    final data = jsonEncode([reader, token, salt, password, _encode(await contentKey.extractBytes())]);
    final box = await _aes.encrypt(utf8.encode(data), secretKey: authority,
        aad: utf8.encode(jsonEncode([id, summaryId, language])));
    return _encode(box.concatenation());
  }

  static Future<ShareKeys> unwrap(
    SecretKey authority, String id, String summaryId, String language, String payload,
  ) async {
    final box = SecretBox.fromConcatenation(_decode(payload), nonceLength: 12, macLength: 16);
    final data = await _aes.decrypt(box, secretKey: authority,
        aad: utf8.encode(jsonEncode([id, summaryId, language])));
    final values = (jsonDecode(utf8.decode(data)) as List).cast<String>();
    return ShareKeys._(id, values[0], values[1], values[2], values[3], SecretKey(_decode(values[4])));
  }
}

class ShareFailure implements Exception {
  const ShareFailure(this.status, {this.revision});
  final int status;
  final int? revision;
  @override
  String toString() => switch (status) {
    404 || 405 => tr('The sharing service is not configured at this address.'),
    410 => tr('This link has expired or was revoked.'),
    429 => tr('Sharing limit reached. Try again later.'),
    413 => tr('This summary is too large to share.'),
    409 => tr('A newer version is already shared. Sync this device first.'),
    _ => tr('Sharing service unavailable. Check your connection and try again.'),
  };
}

class ShareApi {
  ShareApi(this.client, {this.origin = shareOrigin});
  final http.Client client;
  final String origin;

  Future<void> create(ShareKeys keys, String box, int expiresAt, int revision) =>
      _send('POST', keys, {'box': box, 'salt': keys.salt, 'expiresAt': expiresAt, 'revision': revision});

  Future<void> publish(ShareKeys keys, String box, int revision) =>
      _send('PUT', keys, {'box': box, 'revision': revision});

  Future<void> setExpiry(ShareKeys keys, int expiresAt) => _send('PATCH', keys, {'expiresAt': expiresAt});
  Future<void> revoke(ShareKeys keys) => _send('DELETE', keys, null);

  Future<void> _send(String method, ShareKeys keys, Map<String, Object>? data) async {
    try {
      final request = http.Request(method, Uri.parse('$origin/api/shares/${keys.id}'))
        ..followRedirects = false
        ..headers['Authorization'] = 'Bearer ${keys.token}';
      if (data != null) {
        request.headers['Content-Type'] = 'application/json';
        request.body = jsonEncode(data);
      }
      final response = await client.send(request).then(http.Response.fromStream).timeout(const Duration(seconds: 25));
      // An unconfigured reverse proxy may return an HTML 404 or 405.
      // A rejected POST needs no background recovery request.
      if (response.statusCode >= 400 && response.statusCode < 500 &&
          response.statusCode != 409 && response.statusCode != 410) {
        throw ShareFailure(response.statusCode);
      }
      final result = jsonDecode(response.body) as Map;
      if (response.statusCode == 410 && result['error'] == 'unavailable' && method == 'DELETE') return;
      if (response.statusCode != (method == 'POST' ? 201 : 200) || result['ok'] != true) {
        throw ShareFailure(response.statusCode, revision: result['revision'] as int?);
      }
    } on ShareFailure {
      rethrow;
    } catch (_) {
      throw const ShareFailure(0);
    }
  }
}

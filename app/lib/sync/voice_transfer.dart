import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;

import '../data/libraries.dart';
import '../l10n/l10n.dart';
import 'device_login.dart' show confirmCode, deviceName;
import 'firebase_auth.dart';
import 'firestore_rules.dart';

const voiceCodePrefix = 'MSVOICE1.';
const _ttl = Duration(minutes: 3);
final _exchange = X25519();
final _cipher = AesGcm.with256bits();

String _encode(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');
List<int> _decode(String text) => base64Url.decode(base64Url.normalize(text));

AuthException _invalid() => AuthException(tr('Invalid voiceprint authorization code.'));
AuthException _expired() =>
    AuthException(tr('This code has expired or was already used. Show a new one on the other device.'));

/// Only a signed-in recipient shows a code. The QR contains no reusable secrets.
class VoiceTransferCode {
  VoiceTransferCode._(this._scope, this._id, this._pub, this.device, this.expires);

  final String _scope, _id, _pub, device;
  final DateTime expires;

  String get text =>
      '$voiceCodePrefix$_scope.$_id.$_pub.${_encode(utf8.encode(device))}.${expires.millisecondsSinceEpoch}';
  String get digits => confirmCode(text, _pub);

  Future<SecretKey> _transport(SimpleKeyPair local, String peer) async {
    if (!RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(peer)) throw _invalid();
    final shared = await _exchange.sharedSecretKey(
      keyPair: local,
      remotePublicKey: SimplePublicKey(_decode(peer), type: KeyPairType.x25519),
    );
    if ((await shared.extractBytes()).every((byte) => byte == 0)) throw _invalid();
    // Bind the transfer to this purpose, account and exact on-screen request.
    return Hkdf(
      hmac: Hmac.sha256(),
      outputLength: 32,
    ).deriveKey(secretKey: shared, nonce: _decode(_id), info: utf8.encode(text));
  }
}

class VoiceTransferRequest {
  VoiceTransferRequest._(this.code, this._key);
  final VoiceTransferCode code;
  final SimpleKeyPair _key;
  bool _closed = false;
  void cancel() => _closed = true;
}

/// Transport for an opaque device grant. The authority verifies the grant
/// against the current vault before installing any voiceprint keys.
class VoiceTransfer {
  VoiceTransfer(this._auth, {http.Client? client, DateTime Function()? now})
    : _uid = _auth?.user?.uid,
      _client = client ?? http.Client(),
      _now = now ?? DateTime.now;

  final FirebaseAuthRest? _auth;
  final String? _uid;
  final http.Client _client;
  final DateTime Function() _now;
  late final String _scope = Libraries.account(_auth!.projectId, _uid!);
  bool _closed = false;

  void close() {
    _closed = true;
    _client.close();
  }

  void _check([VoiceTransferCode? code]) {
    if (_closed || _uid == null || _uid != _auth?.user?.uid) throw AuthException(tr('Not signed in'));
    if (code == null) return;
    if (code._scope != _scope) throw AuthException(tr('Use the same Firebase project and account on both devices.'));
    final now = _now();
    if (!now.isBefore(code.expires) || code.expires.isAfter(now.add(_ttl + const Duration(minutes: 1)))) {
      throw _expired();
    }
  }

  Future<VoiceTransferRequest> request() async {
    _check();
    final keys = await _exchange.newKeyPair();
    final random = Random.secure();
    final id = _encode(List.generate(18, (_) => random.nextInt(256)));
    final pub = _encode((await keys.extractPublicKey()).bytes);
    _check();
    final expires = DateTime.fromMillisecondsSinceEpoch(_now().add(_ttl).millisecondsSinceEpoch);
    return VoiceTransferRequest._(VoiceTransferCode._(_scope, id, pub, deviceName, expires), keys);
  }

  VoiceTransferCode parse(String text) {
    final parts = text.trim().split('.');
    if (parts.length != 6 ||
        '${parts[0]}.' != voiceCodePrefix ||
        !RegExp(r'^[a-f0-9]{64}$').hasMatch(parts[1]) ||
        !RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(parts[2]) ||
        !RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(parts[3]) ||
        !RegExp(r'^[A-Za-z0-9_-]{1,86}$').hasMatch(parts[4])) {
      throw _invalid();
    }
    final time = int.tryParse(parts.last);
    if (time == null || time < 0 || time > 8640000000000000) throw _invalid();
    String name;
    try {
      name = utf8.decode(_decode(parts[4]));
    } on FormatException {
      throw _invalid();
    }
    if (name.trim().isEmpty || RegExp(r'[\x00-\x1f\u202a-\u202e\u2066-\u2069]').hasMatch(name)) throw _invalid();
    final code = VoiceTransferCode._(parts[1], parts[2], parts[3], name, DateTime.fromMillisecondsSinceEpoch(time));
    if (text.trim() != code.text) throw _invalid();
    _check(code);
    return code;
  }

  /// Called only after the user has checked the digits and approved.
  Future<void> approve(VoiceTransferCode code, Future<String> Function(String) exportGrant) async {
    _check(code);
    final keys = await _exchange.newKeyPair();
    final key = await code._transport(keys, code._pub);
    _check(code);
    final grant = await exportGrant(code.device);
    final box = await _cipher.encrypt(utf8.encode(grant), secretKey: key);
    await _send(
      'POST',
      code,
      fields: {
        'pub': {'stringValue': _encode((await keys.extractPublicKey()).bytes)},
        'box': {'stringValue': _encode(box.concatenation())},
        'exp': {'timestampValue': code.expires.toUtc().toIso8601String()},
      },
    );
  }

  Future<String?> receive(VoiceTransferRequest request) async {
    if (request._closed) return null;
    final code = request.code;
    final response = await _send('GET', code);
    if (response.statusCode == 404 || request._closed) return null;
    final fields = jsonDecode(response.body)['fields'] as Map;
    final expiry = DateTime.tryParse(fields['exp']['timestampValue'] as String);
    if (expiry == null || !expiry.isAtSameMomentAs(code.expires)) throw _invalid();
    final pub = fields['pub']['stringValue'] as String;
    final box = fields['box']['stringValue'] as String;
    if (box.length > 16384) throw _invalid();
    final bytes = await _cipher.decrypt(
      SecretBox.fromConcatenation(
        _decode(box),
        nonceLength: _cipher.nonceLength,
        macLength: _cipher.macAlgorithm.macLength,
      ),
      secretKey: await code._transport(request._key, pub),
    );
    _check(code);
    if (request._closed) return null;
    request.cancel();
    try {
      await _send('DELETE', code);
    } catch (_) {
      // The in-memory request is spent. Rules also reject expired transfers.
    }
    _check(code);
    return utf8.decode(bytes);
  }

  Future<http.Response> _send(String method, VoiceTransferCode code, {Map<String, Object>? fields}) async {
    _check(code);
    final auth = _auth!;
    final token = await auth.idToken();
    _check(code);
    final path = 'v1/projects/${auth.projectId}/databases/(default)/documents/voiceVaults/$_uid/transfers';
    final uri = method == 'POST'
        ? Uri.https('firestore.googleapis.com', path, {'documentId': code._id})
        : Uri.https('firestore.googleapis.com', '$path/${code._id}');
    final request = http.Request(method, uri)..headers['Authorization'] = 'Bearer $token';
    if (fields != null) {
      request.headers['Content-Type'] = 'application/json';
      request.body = jsonEncode({'fields': fields});
    }
    final response = await _client.send(request).then(http.Response.fromStream).timeout(const Duration(seconds: 15));
    // The rules also deny reads of expired transfers. Check the deadline
    // after the request before attributing a 403 to project permissions.
    _check(code);
    if (response.statusCode == 409) throw _expired();
    if (response.statusCode == 403) throw FirestoreRulesException();
    if (response.statusCode != 200 && !(method == 'GET' && response.statusCode == 404)) {
      throw AuthException(tr('Unable to authorize this device. Try again.'));
    }
    return response;
  }
}

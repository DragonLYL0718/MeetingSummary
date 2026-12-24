import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import '../l10n/l10n.dart';
import 'firebase_auth.dart';
import 'firestore_rules.dart';

/// Signing in a new device from one that is already signed in, without a server.
///
/// The two devices meet in a short-lived Firestore document `qrLogin/{sid}`; the sid is a
/// random secret that only travels inside the QR code. The signed-in device encrypts its
/// session and approved extras to the new device's X25519 key, so the document
/// never holds anything readable, and nothing is sent until the user approves on the
/// signed-in device. See firebase/firestore.rules for what each side may write.

const _ttl = Duration(minutes: 3);
const _prefix = 'MSLOGIN1.';
// The original claim rules permit only device and pub. Only use this tag
// when the offer advertised support, so old devices see ordinary names.
const _voiceTag = 'voice1:';
final _invalidDevice = RegExp(r'[\x00-\x1f\u2028-\u202e\u2066-\u2069]');

String _deviceLabel(String value) {
  if (value.length > 64 || _invalidDevice.hasMatch(value)) {
    throw AuthException(tr('This is not a MeetingSummary sign-in code'));
  }
  return value;
}

/// What the signed-in device hands over.
class LoginGrant {
  LoginGrant({required this.user, this.geminiKey, this.voiceGrant});
  final FirebaseUser user;
  final String? geminiKey;
  final String? voiceGrant;

  Map<String, dynamic> toJson() => {
    'uid': user.uid,
    'email': user.email,
    'rt': user.refreshToken,
    if (geminiKey != null && geminiKey!.isNotEmpty) 'gk': geminiKey,
    'vg': ?voiceGrant,
  };

  static LoginGrant fromJson(Map<String, dynamic> j) => LoginGrant(
    user: FirebaseUser(uid: j['uid'] as String, email: j['email'] as String, refreshToken: j['rt'] as String),
    geminiKey: j['gk'] as String?,
    voiceGrant: j['vg'] as String?,
  );
}

/// The text inside a sign-in QR code, also shown as a code to copy and paste.
class LoginCode {
  LoginCode({required this.offer, required this.apiKey, required this.projectId, required this.sid, this.pub, this.device, this.voiceCapable = false});

  /// True when shown by a signed-in device; false when shown by a device that wants to sign in.
  final bool offer;
  final String apiKey;
  final String projectId;
  final String sid;
  final String? pub;
  final String? device;
  final bool voiceCapable;

  String encode() => _prefix +
      _b64(utf8.encode(jsonEncode({
        't': offer ? 'o' : 'r',
        'k': apiKey,
        'p': projectId,
        's': sid,
        'x': ?pub,
        'd': ?device,
        if (voiceCapable) 'v': 1,
      })));

  static LoginCode parse(String text) {
    final t = text.trim();
    final i = t.indexOf(_prefix);
    try {
      if (i < 0) throw const FormatException();
      final j = jsonDecode(utf8.decode(_unb64(t.substring(i + _prefix.length)))) as Map<String, dynamic>;
      if (!RegExp(r'^[A-Za-z0-9_-]{24}$').hasMatch(j['s'] as String) ||
          j['t'] != 'o' && (j['t'] != 'r' || !RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(j['x'] as String))) {
        throw const FormatException();
      }
      return LoginCode(
        offer: j['t'] == 'o',
        apiKey: j['k'] as String,
        projectId: j['p'] as String,
        sid: j['s'] as String,
        pub: j['x'] as String?,
        device: j['d'] == null ? null : _deviceLabel(j['d'] as String),
        voiceCapable: j['v'] == 1,
      );
    } catch (_) {
      throw AuthException(tr('This is not a MeetingSummary sign-in code'));
    }
  }
}

/// A short name for this device, shown on the other side before approving.
String get deviceName => kIsWeb
    ? tr('Browser')
    : switch (defaultTargetPlatform) {
        TargetPlatform.macOS => 'Mac',
        TargetPlatform.windows => 'Windows',
        TargetPlatform.android => 'Android',
        TargetPlatform.iOS => 'iPhone',
        _ => 'Linux',
      };

/// Six digits both screens show, so the user can tell their own device from anyone else's.
String confirmCode(String sid, String pub) {
  final h = const DartSha256().hashSync(utf8.encode('$sid.$pub')).bytes;
  final n = ((h[0] << 16 | h[1] << 8 | h[2]) % 1000000).toString().padLeft(6, '0');
  return '${n.substring(0, 3)} ${n.substring(3)}';
}

/// Signed-in device: a code for a new device to scan.
class LoginOffer {
  LoginOffer._(this._doc, this.code, this.expires);
  final _Doc _doc;
  final LoginCode code;
  final DateTime expires;

  static Future<LoginOffer> start(FirebaseAuthRest auth, String projectId) async {
    final uid = auth.user!.uid;
    final doc = _Doc(auth.apiKey, projectId, _newSid(), auth: auth);
    final exp = DateTime.now().add(_ttl);
    await doc.create({'state': 'offered', 'uid': uid}, exp);
    return LoginOffer._(doc, LoginCode(offer: true, apiKey: auth.apiKey, projectId: projectId, sid: doc.sid, voiceCapable: true), exp);
  }

  /// The device that scanned the code, once there is one.
  Future<({String device, String pub, String confirm, bool voiceCapable})?> claim() async {
    final d = await _doc.get();
    if (d == null || d['state'] != 'claimed') return null;
    final name = d['device'] ?? '';
    final pub = d['pub']!;
    if (!RegExp(r'^[A-Za-z0-9_-]{43}$').hasMatch(pub)) throw AuthException(tr('This is not a MeetingSummary sign-in code'));
    return (
      device: _deviceLabel(name.replaceFirst(RegExp('^$_voiceTag'), '')),
      pub: pub,
      confirm: confirmCode(_doc.sid, pub),
      voiceCapable: name.startsWith(_voiceTag),
    );
  }

  Future<void> approve(String pub, LoginGrant grant) async =>
      _doc.patch({'state': 'approved', 'uid': grant.user.uid, ...await _seal(grant, pub, _doc.sid)});

  Future<void> decline() async {
    try {
      await _doc.delete();
    } catch (_) {}
  }
}

/// Signed-in device: approve a code shown on a new device.
Future<void> approveRequest(FirebaseAuthRest auth, LoginCode code, LoginGrant grant) async {
  if (code.projectId != auth.projectId || grant.user.uid != auth.user?.uid) {
    throw AuthException(tr('Use the same Firebase project and account on both devices.'));
  }
  final doc = _Doc(code.apiKey, code.projectId, code.sid, auth: auth);
  if ((await doc.get())?['state'] != 'requested') throw AuthException(tr('This code has expired. Show a new one on the other device.'));
  await doc.patch({'state': 'approved', 'uid': grant.user.uid, ...await _seal(grant, code.pub!, code.sid)});
}

/// A missing handshake cannot be retried, unlike a temporary network failure.
class LoginUnavailable extends AuthException {
  LoginUnavailable() : super(tr('The other device declined, or the code expired.'));
}

/// New device: waits for a signed-in device to approve it.
class LoginRequest {
  LoginRequest._(this._doc, this._keys, this.pub, this.expires, {this.code});
  final _Doc _doc;
  final SimpleKeyPair _keys;
  final String pub;
  final DateTime expires;

  /// The code this device shows, when it started the request itself.
  final LoginCode? code;

  String get apiKey => _doc.apiKey;
  String get projectId => _doc.projectId;
  String get confirm => confirmCode(_doc.sid, pub);

  /// Shows a code for a signed-in device to scan. Needs this device's Firebase settings.
  static Future<LoginRequest> start(String apiKey, String projectId) async {
    final doc = _Doc(apiKey, projectId, _newSid());
    final keys = await _x.newKeyPair();
    final pub = _b64((await keys.extractPublicKey()).bytes);
    final exp = DateTime.now().add(_ttl);
    await doc.create({'state': 'requested'}, exp);
    final code = LoginCode(offer: false, apiKey: apiKey, projectId: projectId, sid: doc.sid, pub: pub, device: deviceName, voiceCapable: true);
    return LoginRequest._(doc, keys, pub, exp, code: code);
  }

  /// Answers a code shown by a signed-in device; its Firebase settings come with the code.
  static Future<LoginRequest> claim(LoginCode offer) async {
    final doc = _Doc(offer.apiKey, offer.projectId, offer.sid);
    final d = await doc.get();
    if (d == null || d['state'] != 'offered') {
      throw AuthException(tr('This code has expired or was already used. Show a new one on the other device.'));
    }
    final keys = await _x.newKeyPair();
    final pub = _b64((await keys.extractPublicKey()).bytes);
    await doc.patch({'state': 'claimed', 'pub': pub, 'device': offer.voiceCapable ? '$_voiceTag$deviceName' : deviceName});
    return LoginRequest._(doc, keys, pub, DateTime.now().add(_ttl));
  }

  /// The grant once approved, null while still waiting.
  Future<LoginGrant?> poll() async {
    final d = await _doc.get();
    if (d == null) throw LoginUnavailable();
    if (d['state'] != 'approved') return null;
    return _open(_keys, d['apub']!, d['box']!, _doc.sid);
  }

  /// Removes the handshake once this device is signed in.
  Future<void> finish(FirebaseAuthRest auth) async {
    try {
      await _Doc(apiKey, projectId, _doc.sid, auth: auth).delete();
    } catch (_) {}
  }
}

// ---------- crypto ----------

final _x = X25519();
final _aes = AesGcm.with256bits();

Future<SecretKey> _key(SimpleKeyPair mine, String theirPub, String sid) async {
  final shared = await _x.sharedSecretKey(
    keyPair: mine,
    remotePublicKey: SimplePublicKey(_unb64(theirPub), type: KeyPairType.x25519),
  );
  if ((await shared.extractBytes()).every((byte) => byte == 0)) {
    throw AuthException(tr('This is not a MeetingSummary sign-in code'));
  }
  return Hkdf(hmac: Hmac.sha256(), outputLength: 32)
      .deriveKey(secretKey: shared, nonce: utf8.encode(sid), info: utf8.encode('meetingsummary-login'));
}

Future<Map<String, String>> _seal(LoginGrant grant, String theirPub, String sid) async {
  final mine = await _x.newKeyPair();
  final box = await _aes.encrypt(utf8.encode(jsonEncode(grant.toJson())), secretKey: await _key(mine, theirPub, sid));
  return {'apub': _b64((await mine.extractPublicKey()).bytes), 'box': _b64(box.concatenation())};
}

Future<LoginGrant> _open(SimpleKeyPair mine, String apub, String box, String sid) async {
  final clear = await _aes.decrypt(
    SecretBox.fromConcatenation(_unb64(box), nonceLength: _aes.nonceLength, macLength: _aes.macAlgorithm.macLength),
    secretKey: await _key(mine, apub, sid),
  );
  return LoginGrant.fromJson(jsonDecode(utf8.decode(clear)) as Map<String, dynamic>);
}

String _newSid() {
  final r = Random.secure();
  return _b64(List.generate(18, (_) => r.nextInt(256)));
}

String _b64(List<int> b) => base64Url.encode(b).replaceAll('=', '');
List<int> _unb64(String s) => base64Url.decode(s.padRight((s.length + 3) ~/ 4 * 4, '='));

// ---------- Firestore REST ----------

class _Doc {
  _Doc(this.apiKey, this.projectId, this.sid, {this.auth});
  final String apiKey;
  final String projectId;
  final String sid;
  final FirebaseAuthRest? auth;
  DateTime? _expires;

  String get _base => 'https://firestore.googleapis.com/v1/projects/$projectId/databases/(default)/documents/qrLogin';

  Future<Map<String, String>> _headers() async => {
    'Content-Type': 'application/json',
    if (auth?.user != null) 'Authorization': 'Bearer ${await auth!.idToken()}',
  };

  static Map<String, dynamic> _fields(Map<String, String> f) => {
    for (final e in f.entries) e.key: {'stringValue': e.value},
  };

  Never _fail(http.Response r) {
    if (r.statusCode == 403) {
      if (_expired) throw LoginUnavailable();
      throw FirestoreRulesException();
    }
    // Server errors may echo parts of the request, including the session ID.
    throw AuthException(tr('Could not complete device sign-in. Check your connection and try again.'));
  }

  Future<void> create(Map<String, String> f, DateTime exp) async {
    _expires = exp;
    final r = await http.post(
      Uri.parse('$_base?documentId=$sid&key=$apiKey'),
      headers: await _headers(),
      body: jsonEncode({
        'fields': {..._fields(f), 'exp': {'timestampValue': exp.toUtc().toIso8601String()}},
      }),
    );
    if (r.statusCode != 200) _fail(r);
  }

  /// Null when the document is gone or expired (the rules hide expired ones).
  Future<Map<String, String>?> get() async {
    final r = await http.get(Uri.parse('$_base/$sid?key=$apiKey'), headers: await _headers());
    if (r.statusCode == 404 || r.statusCode == 403) return null;
    if (r.statusCode != 200) _fail(r);
    final f = (jsonDecode(r.body) as Map)['fields'] as Map<String, dynamic>? ?? {};
    _expires ??= DateTime.tryParse(f['exp']?['timestampValue'] as String? ?? '');
    return {
      for (final e in f.entries)
        if ((e.value as Map)['stringValue'] != null) e.key: (e.value as Map)['stringValue'] as String,
    };
  }

  bool get _expired => _expires != null && !DateTime.now().isBefore(_expires!);

  Future<void> patch(Map<String, String> f) async {
    if (_expired) throw LoginUnavailable();
    final mask = f.keys.map((k) => 'updateMask.fieldPaths=$k').join('&');
    final r = await http.patch(
      Uri.parse('$_base/$sid?key=$apiKey&currentDocument.exists=true&$mask'),
      headers: await _headers(),
      body: jsonEncode({'fields': _fields(f)}),
    );
    if (r.statusCode != 200) _fail(r);
  }

  Future<void> delete() async {
    final r = await http.delete(Uri.parse('$_base/$sid?key=$apiKey'), headers: await _headers());
    if (r.statusCode != 200 && r.statusCode != 404) _fail(r);
  }
}

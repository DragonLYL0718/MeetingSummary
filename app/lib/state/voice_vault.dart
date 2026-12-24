part of 'voice_authority.dart';

typedef _Json = Map<String, dynamic>;

final _aes = AesGcm.with256bits();
final _exchange = X25519();

String _encode(List<int> bytes) => base64Url.encode(bytes).replaceAll('=', '');
List<int> _decode(String text) => base64Url.decode(base64Url.normalize(text));
List<int> _random(int count) {
  final random = Random.secure();
  return List.generate(count, (_) => random.nextInt(256));
}

SecretKey _secret(String value) {
  final bytes = _decode(value);
  if (bytes.length != 32) throw const FormatException();
  return SecretKey(bytes);
}

Future<String> _seal(SecretKey key, String context, List<int> bytes) async {
  final box = await _aes.encrypt(bytes, secretKey: key, aad: utf8.encode(context));
  return _encode(box.concatenation());
}

Future<List<int>> _open(SecretKey key, String context, String box) => _aes.decrypt(
  SecretBox.fromConcatenation(_decode(box), nonceLength: _aes.nonceLength, macLength: 16),
  secretKey: key,
  aad: utf8.encode(context),
);

Future<SecretKey> _derive(SecretKey secret, String scope, String purpose) => Hkdf(
  hmac: Hmac.sha256(),
  outputLength: 32,
).deriveKey(secretKey: secret, nonce: utf8.encode(scope), info: utf8.encode('MeetingSummary voice v2/$purpose'));

Future<SecretKey> _deviceKey(SimpleKeyPair mine, String peer, String scope, String id) async {
  final shared = await _exchange.sharedSecretKey(
    keyPair: mine,
    remotePublicKey: SimplePublicKey(_decode(peer), type: KeyPairType.x25519),
  );
  if ((await shared.extractBytes()).every((b) => b == 0)) throw const FormatException();
  return _derive(shared, scope, 'device/$id');
}

Future<String> _public(SimpleKeyPair pair) async => _encode((await pair.extractPublicKey()).bytes);

class VoiceDevice {
  const VoiceDevice({required this.id, required this.name, required this.createdAt, required this.current});
  final String id, name;
  final int createdAt;
  final bool current;
}

/// The outer fields hold only public keys and wrapped secrets. The whole
/// envelope is authenticated as AAD, including version, roster and tickets.
/// Device names, timestamps and historical data keys stay inside the box.
class _Envelope {
  _Envelope(this.scope, this.version, this.metadata, this.box);
  final String scope, version, box;
  final _Json metadata;
  int get sequence => metadata['sequence'] as int;
  String get active => metadata['active'] as String;
  _Json? get passkey => metadata['passkey'] as _Json?;

  Future<_Vault> unlock(SecretKey root) async {
    final plain = await _open(root, _aad(scope, metadata), box);
    final data = jsonDecode(utf8.decode(plain)) as _Json;
    final keys = (data['keys'] as _Json).map((id, encoded) => MapEntry(id, _secret(encoded as String)));
    final devices = data['devices'] as _Json;
    if (!active.startsWith(managedVoicePrefix) ||
        keys.keys.first != active ||
        keys.keys.any((id) => !id.startsWith('key:') || id.contains('.')) ||
        devices.length != (metadata['boxes'] as Map).length ||
        devices.keys.any((id) => !(metadata['boxes'] as Map).containsKey(id))) {
      throw const FormatException();
    }
    return _Vault(
      scope: scope,
      root: root,
      keys: keys,
      devices: devices,
      sequence: sequence,
      version: version,
      backup: metadata['backup'] as String,
      passkey: passkey,
      tickets: metadata['tickets'] as _Json,
    );
  }

  Future<_Vault?> forDevice(VoiceAccess access) async {
    if (sequence < access.sequence) throw const FormatException();
    final pair = await _exchange.newKeyPairFromSeed(_decode(access.seed));
    final id = await _public(pair);
    final wrapped = metadata['boxes'][id] as String?;
    if (wrapped == null) return null;
    final key = await _deviceKey(pair, metadata['pub'] as String, scope, id);
    final root = await _open(key, '$scope/$active/device/$id', wrapped);
    final vault = await unlock(SecretKey(root));
    if (!vault.keys.containsKey(access.active)) throw const FormatException();
    return vault;
  }
}

String _aad(String scope, _Json metadata) => jsonEncode(['MeetingSummary/voice/v2', scope, metadata]);

class _Vault {
  _Vault({
    required this.scope,
    required this.root,
    required this.keys,
    required this.devices,
    required this.tickets,
    this.version,
    this.sequence = 0,
    this.backup = '',
    this.passkey,
  });

  final String scope;
  final String? version;
  final int sequence;
  final _Json devices, tickets;
  SecretKey root;
  Map<String, SecretKey> keys;
  String backup;
  _Json? passkey;
  String get active => keys.keys.first;

  Future<void> setBackup(SecretKey code) async {
    backup = await _seal(code, '$scope/$active/recovery', await root.extractBytes());
  }

  Future<_Json> encrypted(int now) async {
    if (devices.isEmpty || devices.length > 64 || backup.isEmpty) throw _invalid();
    final ephemeral = await _exchange.newKeyPair();
    final boxes = <String, String>{};
    for (final id in devices.keys) {
      final key = await _deviceKey(ephemeral, id, scope, id);
      boxes[id] = await _seal(key, '$scope/$active/device/$id', await root.extractBytes());
    }
    tickets.removeWhere((_, ticket) => (ticket['expires'] as int) <= now);
    if (tickets.length > 24) throw _invalid();
    final metadata = <String, dynamic>{
      'sequence': sequence + 1,
      'active': active,
      'backup': backup,
      'passkey': ?passkey,
      'pub': await _public(ephemeral),
      'boxes': boxes,
      'tickets': tickets,
    };
    final encoded = <String, String>{};
    for (final entry in keys.entries) {
      encoded[entry.key] = _encode(await entry.value.extractBytes());
    }
    final data = utf8.encode(jsonEncode({'keys': encoded, 'devices': devices}));
    final box = await _seal(root, _aad(scope, metadata), data);
    return {
      'sequence': {'integerValue': '${sequence + 1}'},
      'active': {'stringValue': active},
      'payload': {
        'stringValue': jsonEncode([metadata, box]),
      },
    };
  }
}

/// Use a separate document and update-time preconditions. Neither first
/// setup nor overlapping approvals can silently overwrite another device.
class _Registry {
  _Registry(this.auth, this.uid, this.scope, this.client);
  final FirebaseAuthRest auth;
  final String uid, scope;
  final http.Client client;

  Future<http.Response> _request(String method, {String? version, _Json? fields}) async {
    final path = 'projects/${auth.projectId}/databases/(default)/documents';
    final name = '$path/voiceVaults/$uid';
    final uri = Uri.https('firestore.googleapis.com', fields == null ? 'v1/$name' : 'v1/$path:commit');
    final token = await auth.idToken();
    if (auth.user?.uid != uid) throw _invalid();
    final request = http.Request(method, uri)..headers['Authorization'] = 'Bearer $token';
    if (fields != null) {
      request.headers['Content-Type'] = 'application/json';
      request.body = jsonEncode({
        'writes': [
          {
            'update': {'name': name, 'fields': fields},
            'currentDocument': {if (version == null) 'exists': false else 'updateTime': version},
          },
        ],
      });
    }
    final response = await client.send(request).then(http.Response.fromStream).timeout(const Duration(seconds: 15));
    if (auth.user?.uid != uid) throw _invalid();
    if (response.statusCode == 403) throw FirestoreRulesException();
    if (response.statusCode == 409 ||
        response.statusCode == 412 ||
        (response.statusCode == 400 && response.body.contains('FAILED_PRECONDITION'))) {
      throw AuthException(tr('Voiceprint sync changed. Please try again.'));
    }
    if (response.statusCode != 200 && !(method == 'GET' && response.statusCode == 404)) throw _invalid();
    return response;
  }

  Future<_Envelope?> read() async {
    final response = await _request('GET');
    if (response.statusCode == 404) return null;
    final doc = jsonDecode(utf8.decode(response.bodyBytes)) as _Json;
    final fields = doc['fields'] as _Json;
    final payload = jsonDecode(fields['payload']['stringValue'] as String) as List;
    final result = _Envelope(scope, doc['updateTime'] as String, payload[0] as _Json, payload[1] as String);
    if (result.active != fields['active']['stringValue'] ||
        '${result.sequence}' != fields['sequence']['integerValue'] ||
        result.sequence < 1) {
      throw _invalid();
    }
    return result;
  }

  Future<void> publish(_Vault vault, int now) async {
    final fields = await vault.encrypted(now);
    try {
      await _request('POST', version: vault.version, fields: fields);
    } catch (_) {
      // A lost response can still mean the conditional write committed.
      final latest = await read();
      if (latest == null ||
          latest.sequence != vault.sequence + 1 ||
          jsonEncode([latest.metadata, latest.box]) != fields['payload']['stringValue']) {
        rethrow;
      }
    }
  }
}

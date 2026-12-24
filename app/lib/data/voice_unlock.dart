part of 'voice_store.dart';

const _savedUnlock = 'voice:unlock:v1';
const _voiceStorage = FlutterSecureStorage(
  iOptions: IOSOptions(accessibility: KeychainAccessibility.unlocked_this_device),
  mOptions: MacOsOptions(usesDataProtectionKeychain: false),
  aOptions: AndroidOptions(storageNamespace: 'meeting_summary_voice_v1'),
);

/// The local database holds only an encrypted key bundle. Secure storage
/// holds a random wrapping key, so leftover Keychain items after uninstall
/// cannot unlock a newly downloaded library. Neither part is synced.
class _DeviceUnlock {
  _DeviceUnlock(String owner, this.storage, this.installationId) : label = 'voice_unlock_v1_$owner';

  final String label;
  final FlutterSecureStorage storage;
  final Future<String> Function() installationId;
  Future<void> _pending = Future.value();

  // Serialize saves and revocations without holding a database transaction
  // open while the OS may be waiting for Keychain access.
  Future<void> change(Future<void> Function() action) {
    final next = _pending.then((_) => action());
    _pending = next.catchError((_) {});
    return next;
  }

  Future<String> seal(Map<String, SecretKey> keys, {VoiceAccess? access}) async {
    final encoded = <String, String>{};
    for (final entry in keys.entries) {
      encoded[entry.key] = base64Encode(await entry.value.extractBytes());
    }
    if (access != null) encoded['device'] = jsonEncode(access.toJson());
    // A pending registry update must not invalidate the last committed bundle.
    final current = await storage.read(key: label);
    SecretKey? existing;
    if (current != null) {
      try {
        final bytes = base64Decode(current);
        if (bytes.length == 32) existing = SecretKey(bytes);
      } on FormatException {
        // An invalid key cannot open any previous bundle. Recovery can
        // replace it, while a storage read error must still stop the write.
      }
    }
    final wrappingKey = existing ?? await _cipher.newSecretKey();
    final box = await _encrypt('$label:${await installationId()}', jsonEncode(encoded), wrappingKey);
    if (existing == null) await storage.write(key: label, value: base64Encode(await wrappingKey.extractBytes()));
    return box;
  }

  Future<({Map<String, SecretKey> keys, VoiceAccess? access})> read(String box) async {
    final value = await storage.read(key: label);
    if (value == null) throw const FormatException();
    final wrappingKey = SecretKey(base64Decode(value));
    final json = await _decrypt('$label:${await installationId()}', box, wrappingKey);
    final encoded = jsonDecode(json) as Map<String, dynamic>;
    final device = encoded.remove('device') as String?;
    return (
      keys: encoded.map((id, bytes) => MapEntry(id, SecretKey(base64Decode(bytes as String)))),
      access: device == null ? null : VoiceAccess.fromJson(jsonDecode(device)),
    );
  }

  Future<void> delete() => storage.delete(key: label);
}

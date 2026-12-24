part of 'voice_store.dart';

/// Only stored inside the installation-bound local key bundle. The private
/// device seed is never included in grants, recovery backups or sync rows.
class VoiceAccess {
  const VoiceAccess({
    required this.seed,
    required this.active,
    required this.sequence,
    required this.legacy,
    required this.hasPasskey,
  });

  final String seed, active;
  final int sequence;
  final Set<String> legacy;
  final bool hasPasskey;

  Map<String, dynamic> toJson() => {
    'seed': seed,
    'active': active,
    'sequence': sequence,
    'legacy': legacy.toList(),
    'passkey': hasPasskey,
  };

  factory VoiceAccess.fromJson(Map<String, dynamic> data) => VoiceAccess(
    seed: data['seed'] as String,
    active: data['active'] as String,
    sequence: data['sequence'] as int,
    legacy: Set<String>.from(data['legacy'] as List),
    hasPasskey: data['passkey'] == true,
  );
}

extension AccountVoices on Repo {
  VoiceAccess? get voiceAccess => _session.access;
  int get voiceRevision => _session.revision;
  Map<String, SecretKey> get openVoiceKeys => Map.unmodifiable(_session.keys);

  void checkVoiceOwner(String scope, int revision) {
    if (_session.device?.label != 'voice_unlock_v1_$scope' || revision != voiceRevision) throw _locked();
  }

  // A legacy passphrase must never select the key for new data once an
  // account vault exists. Hold new samples locally until access is complete.
  Future<bool> _canSeal(Map<String, SecretKey> keys) async {
    final managed = (await _headers()).keys.where((id) => id.startsWith(managedVoicePrefix));
    return managed.isEmpty || (keys.keys.first.startsWith(managedVoicePrefix) && managed.every(keys.containsKey));
  }

  Future<void> _sealPending(MapEntry<String, SecretKey> active) async {
    final pending = await (db.select(db.localKv)..where((k) => k.key.like('$_local%'))).get();
    for (final row in pending) {
      final sample = VoiceSample.fromJson(jsonDecode(row.value));
      if (await _encrypted('$_sample${sample.id}') == null) {
        await _sealSample(sample.id, jsonEncode(sample), active);
      }
      await (db.delete(db.localKv)..where((k) => k.key.equals(row.key))).go();
    }
  }

  /// Verify secure storage BEFORE publishing a new account or converting
  /// the only local copies. A lost server reply leaves the old bundle intact.
  Future<void> installVoiceAccess({
    required String scope,
    required int revision,
    required VoiceAccess access,
    required Map<String, SecretKey> keys,
    required Future<void> Function() publish,
  }) async {
    checkVoiceOwner(scope, revision);
    final device = _session.device!;
    if (keys.keys.first != access.active || !access.active.startsWith(managedVoicePrefix)) throw _locked();
    await device.change(() async {
      checkVoiceOwner(scope, revision);
      final headers = await _headers();
      for (final entry in headers.entries) {
        final key = keys[entry.key];
        if (key == null) {
          if (entry.key.startsWith(managedVoicePrefix)) throw _locked();
        } else if (!await _verified(entry.key, entry.value, key)) {
          throw _locked();
        }
      }
      final String saved;
      try {
        saved = await device.seal(keys, access: access);
        final check = await device.read(saved);
        if (check.access?.seed != access.seed || check.keys.length != keys.length) throw const FormatException();
      } catch (_) {
        throw StateError(tr('Could not save voiceprint access securely. Check device storage and try again.'));
      }
      checkVoiceOwner(scope, revision);
      await publish();
      checkVoiceOwner(scope, revision);
      await db.transaction(() async {
        if (!mapEquals(headers, await _headers())) throw StateError(tr('Voiceprint sync changed. Please try again.'));
        for (final entry in keys.entries) {
          if (headers.containsKey(entry.key)) continue;
          if (!entry.key.startsWith(_header) || await _encrypted(entry.key) != null) throw _locked();
          await db
              .into(db.encryptedVoices)
              .insert(
                EncryptedVoicesCompanion.insert(
                  id: entry.key,
                  payload: await _encrypt(entry.key, _check, entry.value),
                  updatedAt: nowMs(),
                ),
              );
        }
        await setKv(_savedUnlock, saved);
        await _sealPending(keys.entries.first);
        await _resealOldSamples(keys);
        checkVoiceOwner(scope, revision);
      });
      checkVoiceOwner(scope, revision);
      _session.unlockWatch?.cancel();
      _session.keys = keys;
      _session.access = access;
      _session.revision++;
      _watchUnlock(saved);
      db.markTablesUpdated({db.localKv});
    });
    await removeRetiredEncryptedSamples();
  }

  /// Keep old data keys to authenticate delayed offline edits. Never replace
  /// a tombstone, an unknown vault or a sample that failed authentication.
  Future<bool> _resealOldSamples(Map<String, SecretKey> keys) async {
    if (keys.length < 2) return false;
    // Keep previously synced passphrase samples readable on older clients
    // until rotation. Unsent samples must use the current key immediately.
    final rotated = keys.keys.where((id) => id.startsWith(managedVoicePrefix)).length > 1;
    final active = keys.entries.first;
    final rows =
        await (db.select(db.encryptedVoices)..where(
              (v) =>
                  v.id.like('sample:%') &
                  v.deleted.equals(false) &
                  (rotated ? const Constant(true) : v.dirty.equals(true)) &
                  v.payload.like('${active.key}.%').not(),
            ))
            .get();
    var changed = false;
    for (final row in rows) {
      final sample = await _openSample(row.id, row.payload, keys);
      if (sample == null) continue;
      final box = await _encrypt(row.id, jsonEncode(sample), active.value);
      await (db.update(db.encryptedVoices)..where((v) => v.id.equals(row.id))).write(
        EncryptedVoicesCompanion(
          payload: Value('${active.key}.$box'),
          updatedAt: Value(max(nowMs(), row.updatedAt + 1)),
          dirty: const Value(true),
        ),
      );
      changed = true;
    }
    return changed;
  }

  Future<bool> reconcileAccountVoices() async {
    final removed = await removeRetiredEncryptedSamples();
    if (voiceAccess == null) return removed;
    final keys = _session.keys;
    final changed = await db.transaction(() async {
      final updated = await _resealOldSamples(keys);
      if (!identical(keys, _session.keys)) throw _locked();
      return updated;
    });
    return changed || removed;
  }
}

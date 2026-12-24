import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart' show compute, mapEquals;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../core/voice.dart';
import '../l10n/l10n.dart';
import 'database.dart';
import 'repo.dart';
import 'voice_installation.dart';

part 'voice_unlock.dart';
part 'voice_access.dart';

const _local = 'voice:sample:';
const _sample = 'sample:';
const _header = 'key:';
const managedVoicePrefix = 'key:managed:';
const _check = 'MeetingSummary voiceprints v1';
final _cipher = AesGcm.with256bits();

// Live keys belong to one open library. Only signed-in libraries attach
// device storage, and only after the account owner is known.
final _sessions = Expando<_VoiceSession>();

class _VoiceSession {
  Map<String, SecretKey> keys = const {};
  _DeviceUnlock? device;
  VoiceAccess? access;
  String? saved;
  StreamSubscription<LocalKvData?>? unlockWatch;
  int revision = 0;
}

Future<List<int>> _derive(({String passphrase, String salt}) input) async {
  final algorithm = Pbkdf2(macAlgorithm: Hmac.sha256(), iterations: 600000, bits: 256);
  final key = await algorithm.deriveKeyFromPassword(password: input.passphrase, nonce: utf8.encode(input.salt));
  return key.extractBytes();
}

Future<String> _encrypt(String id, String value, SecretKey key) async {
  final box = await _cipher.encrypt(utf8.encode(value), secretKey: key, aad: utf8.encode(id));
  return base64Encode(box.concatenation());
}

Future<String> _decrypt(String id, String value, SecretKey key) async {
  final box = SecretBox.fromConcatenation(base64Decode(value), nonceLength: _cipher.nonceLength, macLength: 16);
  return utf8.decode(await _cipher.decrypt(box, secretKey: key, aad: utf8.encode(id)));
}

// A locked, malformed or unauthenticated entry must never identify a speaker
// or be used as evidence for deleting a sample.
Future<VoiceSample?> _openSample(String id, String data, Map<String, SecretKey> keys) async {
  final parts = data.split('.');
  final key = keys[parts.first];
  if (key == null || parts.length != 2) return null;
  try {
    final sample = VoiceSample.fromJson(jsonDecode(await _decrypt(id, parts[1], key)));
    return id == '$_sample${sample.id}' ? sample : null;
  } catch (_) {
    return null;
  }
}

StateError _missingPerson() => StateError(tr('This person was removed or merged. Open the list again.'));
StateError _locked() => StateError(tr('Unlock all synced voiceprints before changing or removing people.'));

extension VoiceStore on Repo {
  _VoiceSession get _session => _sessions[this] ??= _VoiceSession();

  static const _profiles =
      "SELECT id, profile AS data, merged_into AS alias FROM voice_profiles WHERE deleted = 0 OR merged_into <> ''";

  /// Summary generation only needs names, even if the voice vault is damaged.
  Future<Map<String, String>> voiceNames() async => (await _voiceLibrary(await db.customSelect(_profiles).get())).names;

  // One snapshot also covers a local-to-encrypted migration and a person merge.
  Selectable<QueryRow> _voiceRows() => db.customSelect(
    '''
    $_profiles
    UNION ALL
    SELECT id, payload, NULL FROM encrypted_voices WHERE deleted = 0
    UNION ALL
    SELECT key, value, NULL FROM local_kv WHERE key LIKE '$_local%'
  ''',
    readsFrom: {db.voiceProfiles, db.encryptedVoices, db.localKv},
  );

  // LocalKv is also used for cursors and refinement checkpoints. An unrelated
  // write must not restart live speaker recognition or decrypt every sample.
  Stream<VoiceLibrary> watchVoices() => _voiceRows()
      .watch()
      .map((rows) => (rows: rows, revision: _session.revision))
      .distinct((a, b) {
        if (a.revision != b.revision || a.rows.length != b.rows.length) return false;
        for (var i = 0; i < a.rows.length; i++) {
          if (!mapEquals(a.rows[i].data, b.rows[i].data)) return false;
        }
        return true;
      })
      .asyncMap((snapshot) => _voiceLibrary(snapshot.rows));

  Future<VoiceLibrary> voices() async => _voiceLibrary(await _voiceRows().get());

  Future<VoiceLibrary> _voiceLibrary(List<QueryRow> rows) async {
    final people = <String, VoicePerson>{};
    final aliases = <String, String>{};
    final samples = <VoiceSample>[];
    final keys = _session.keys;
    var hasVault = false;
    var hasLockedVault = false;
    var managed = false, hasLegacy = false, hasLockedLegacy = false;
    for (final row in rows) {
      final id = row.read<String>('id');
      final data = row.read<String>('data');
      final alias = row.readNullable<String>('alias');
      if (alias != null) {
        if (alias.isEmpty) {
          final person = VoicePerson.fromJson(jsonDecode(data));
          if (id == person.id) people[id] = person;
        } else {
          aliases[id] = alias;
        }
      } else if (id.startsWith(_header)) {
        hasVault = true;
        if (id.startsWith(managedVoicePrefix)) {
          managed = true;
        } else {
          hasLegacy = true;
          if (!keys.containsKey(id)) hasLockedLegacy = true;
        }
        if (!keys.containsKey(id)) hasLockedVault = true;
      } else if (id.startsWith(_local)) {
        final sample = VoiceSample.fromJson(jsonDecode(data));
        if (id == '$_local${sample.id}') samples.add(sample);
      } else if (id.startsWith(_sample)) {
        final sample = await _openSample(id, data, keys);
        if (sample != null) samples.add(sample);
      }
    }
    // A merge can itself be merged later. Ignore dangling or cyclic references.
    for (final source in aliases.keys.toList()) {
      final seen = {source};
      var id = aliases[source]!;
      while (aliases.containsKey(id) && seen.add(id)) {
        id = aliases[id]!;
      }
      if (people.containsKey(id)) {
        aliases[source] = id;
      } else {
        aliases.remove(source);
      }
    }
    if (!identical(keys, _session.keys)) return voices();
    samples.sort((a, b) => b.createdAt.compareTo(a.createdAt));
    return VoiceLibrary(
      people: people.values.toList()..sort((a, b) => a.name.compareTo(b.name)),
      aliases: aliases,
      samples: [
        for (final s in samples)
          if (people.containsKey(s.personId)) s else if (aliases[s.personId] case final target?) s.forPerson(target),
      ],
      hasVault: hasVault,
      managed: managed,
      hasLegacy: hasLegacy,
      hasLockedLegacy: hasLockedLegacy,
      hasLockedVault: hasLockedVault,
      unlocked: keys.isNotEmpty,
      remembered: _session.unlockWatch != null,
    );
  }

  Future<VoiceProfile?> _profile(String id) =>
      (db.select(db.voiceProfiles)..where((v) => v.id.equals(id))).getSingleOrNull();

  Future<void> savePerson(VoicePerson person) => db.transaction(() async {
    final old = await _profile(person.id);
    if (old?.deleted == true) throw _missingPerson();
    if (person.name.trim().isEmpty) throw StateError(tr('Enter a name for this person.'));
    await db
        .into(db.voiceProfiles)
        .insertOnConflictUpdate(
          VoiceProfilesCompanion.insert(
            id: person.id,
            profile: jsonEncode(person.copyWith(name: person.name.trim())),
            updatedAt: max(nowMs(), (old?.updatedAt ?? 0) + 1),
            dirty: const Value(true),
          ),
        );
  });

  Future<void> addVoiceSample(VoiceSample sample) => db.transaction(() async {
    final person = await _profile(sample.personId);
    if (person == null || person.deleted) throw _missingPerson();
    final id = sample.id;
    // Enrollment uses new IDs. Retrying an old enrollment cannot undo a deletion.
    if (await kv('$_local$id') != null || await _encrypted('$_sample$id') != null) return;
    final data = jsonEncode(VoiceSample.fromJson(sample.toJson()));
    final keys = _session.keys;
    if (keys.isEmpty || !await _canSeal(keys)) {
      await setKv('$_local$id', data);
    } else {
      await _sealSample(id, data, keys.entries.first);
      if (!identical(keys, _session.keys)) throw _locked();
    }
  });

  /// Commit a whole learning pass or none of it. A lock during a write must
  /// never redirect the remaining samples to unencrypted local storage.
  Future<void> saveLearnedVoices(
    List<VoicePerson> people,
    List<VoiceSample> samples, {
    required bool Function() stopped,
  }) => db.transaction(() async {
    final keys = _session.keys;
    void check() {
      if (stopped()) throw StateError(tr('Voiceprint learning stopped.'));
      if (!identical(_session.keys, keys)) throw _locked();
    }
    if (!(await _headers()).keys.every(keys.containsKey)) throw _locked();
    for (final p in people) {
      check();
      await savePerson(p);
    }
    for (final sample in samples) {
      check();
      await addVoiceSample(sample);
    }
    check();
  });

  Future<EncryptedVoice?> _encrypted(String id) =>
      (db.select(db.encryptedVoices)..where((v) => v.id.equals(id))).getSingleOrNull();

  Future<void> _sealSample(String id, String data, MapEntry<String, SecretKey> key) async {
    final row = '$_sample$id';
    final box = await _encrypt(row, data, key.value);
    await db
        .into(db.encryptedVoices)
        .insert(EncryptedVoicesCompanion.insert(id: row, payload: '${key.key}.$box', updatedAt: nowMs()));
  }

  Future<void> deleteVoiceSamples(Set<String> ids) => db.transaction(() async {
    for (final id in ids) {
      await (db.delete(db.localKv)..where((k) => k.key.equals('$_local$id'))).go();
      final sealed = await _encrypted('$_sample$id');
      if (sealed == null || sealed.deleted) continue;
      if (!_session.keys.containsKey(sealed.payload.split('.').first)) throw _locked();
      await (db.update(db.encryptedVoices)..where((v) => v.id.equals(sealed.id))).write(
        EncryptedVoicesCompanion(
          payload: const Value(''),
          deleted: const Value(true),
          updatedAt: Value(max(nowMs(), sealed.updatedAt + 1)),
          dirty: const Value(true),
        ),
      );
    }
  });

  Future<void> deletePerson(String id) => _retirePerson(id, null);

  Future<void> mergePeople(String sourceId, String targetId) => _retirePerson(sourceId, targetId);

  // Only a known deletion authorizes erasure. A profile might just be missing
  // from a partial sync, or it might have been merged into a live person.
  static Future<Set<String>> _deletedPeople(AppDatabase db) async {
    final retired = {
      for (final p in await (db.select(db.voiceProfiles)..where((v) => v.deleted.equals(true))).get())
        p.id: p.mergedInto,
    };
    final deleted = <String>{};
    for (final id in retired.keys) {
      var person = id;
      final seen = <String>{};
      while (retired.containsKey(person) && seen.add(person)) {
        person = retired[person]!;
      }
      if (person.isEmpty) deleted.add(id);
    }
    return deleted;
  }

  /// A profile deletion and an offline transcript edit can arrive in either order.
  /// Only scan the whole library when a deletion arrives.
  static Future<bool> removeRetiredReferences(AppDatabase db, {String? transcriptId}) async {
    final deleted = await _deletedPeople(db);
    if (deleted.isEmpty) return false;
    if (transcriptId == null) {
      final local = await (db.select(db.localKv)..where((r) => r.key.like('$_local%'))).get();
      for (final row in local) {
        final person = VoiceSample.fromJson(jsonDecode(row.value)).personId;
        if (deleted.contains(person)) await (db.delete(db.localKv)..where((k) => k.key.equals(row.key))).go();
      }
    }
    return _rewriteAssignments(db, deleted, transcriptId: transcriptId);
  }

  /// A device can enroll an encrypted sample offline while another deletes
  /// the person. Reconcile after both collections arrive and again on unlock.
  Future<bool> removeRetiredEncryptedSamples() => db.transaction(() async {
    final keys = _session.keys;
    if (keys.isEmpty) return false;
    final deleted = await _deletedPeople(db);
    if (deleted.isEmpty) return false;
    final entries = await (db.select(
      db.encryptedVoices,
    )..where((v) => v.id.like('$_sample%') & v.deleted.equals(false))).get();
    final ids = <String>{};
    for (final row in entries) {
      if (!identical(keys, _session.keys)) return false;
      final sample = await _openSample(row.id, row.payload, keys);
      if (sample != null && deleted.contains(sample.personId)) ids.add(sample.id);
    }
    if (ids.isEmpty || !identical(keys, _session.keys)) return false;
    await deleteVoiceSamples(ids);
    return true;
  });

  Future<void> _retirePerson(String id, String? targetId) => db.transaction(() async {
    if (targetId == id) return;
    final keys = _session.keys;
    final headers = await _headers();
    if (!headers.keys.every(keys.containsKey)) throw _locked();
    final library = await voices();
    final old = await _profile(id);
    if (old == null || old.deleted) throw _missingPerson();
    final source = library.person(id)!;
    if (targetId == null) {
      await deleteVoiceSamples({
        for (final s in library.samples)
          if (s.personId == id) s.id,
      });
    } else {
      final target = library.person(targetId);
      if (target == null || target.id != targetId) throw _missingPerson();
      await savePerson(
        target.copyWith(projects: {...source.projects, ...target.projects}, global: source.global && target.global),
      );
    }
    await (db.update(db.voiceProfiles)..where((v) => v.id.equals(id))).write(
      VoiceProfilesCompanion(
        profile: const Value(''),
        mergedInto: Value(targetId ?? ''),
        deleted: const Value(true),
        updatedAt: Value(max(nowMs(), old.updatedAt + 1)),
        dirty: const Value(true),
      ),
    );

    await _rewriteAssignments(db, {
      id,
      for (final entry in library.aliases.entries)
        if (entry.value == id) entry.key,
    }, targetId: targetId);
    if (!identical(keys, _session.keys)) throw _locked();
  });

  // Preserve translations and any fields written by newer versions.
  static Future<bool> _rewriteAssignments(
    AppDatabase db,
    Set<String> ids, {
    String? targetId,
    String? transcriptId,
  }) async {
    final query = db.select(db.transcripts)..where((t) => t.deleted.equals(false) & t.segments.contains('"pid"'));
    if (transcriptId != null) query.where((t) => t.id.equals(transcriptId));
    var updated = false;
    for (final t in await query.get()) {
      final segments = jsonDecode(t.segments) as List;
      var changed = false;
      for (final segment in segments.cast<Map>()) {
        final pid = segment['pid'];
        if (!ids.contains(pid)) continue;
        if (targetId == null) {
          segment.remove('pid');
          segment.remove('auto');
        } else {
          segment['pid'] = targetId;
        }
        changed = true;
      }
      if (!changed) continue;
      await (db.update(db.transcripts)..where((row) => row.id.equals(t.id))).write(
        TranscriptsCompanion(
          segments: Value(jsonEncode(segments)),
          updatedAt: Value(max(nowMs(), t.updatedAt + 1)),
          dirty: const Value(true),
        ),
      );
      updated = true;
    }
    return updated;
  }

  Future<Map<String, String>> _headers() async => {
    for (final r in await (db.select(
      db.encryptedVoices,
    )..where((v) => v.id.like('$_header%') & v.deleted.equals(false))).get())
      r.id: r.payload,
  };

  /// Called once when opening a signed-in library. A saved key only grants
  /// access to the vault whose verifier it opens.
  /// Recovery must never create a vault or block opening the rest of the app.
  Future<void> restoreVoiceUnlock(
    String owner, {
    FlutterSecureStorage storage = _voiceStorage,
    Future<String> Function() installationId = voiceInstallationId,
  }) async {
    final session = _session;
    if (session.device != null || session.keys.isNotEmpty) {
      throw StateError('Voice storage must be bound to a fresh library');
    }
    final device = _DeviceUnlock(owner, storage, installationId);
    session.device = device;
    final revision = ++session.revision;
    try {
      final saved = await kv(_savedUnlock);
      if (saved == null) return;
      final headers = await _headers();
      if (headers.isEmpty) return;
      final keys = <String, SecretKey>{};
      final bundle = await device.read(saved);
      for (final entry in bundle.keys.entries) {
        if (await _verified(entry.key, headers[entry.key], entry.value)) keys[entry.key] = entry.value;
      }
      if (keys.isEmpty || revision != session.revision) return;
      if (bundle.access != null && keys.keys.first != bundle.access!.active) return;
      await _activateVoices(headers, keys, revision, saved: saved, access: bundle.access);
    } catch (_) {
      // A missing device key or damaged local copy still permits manual unlock.
    }
  }

  Future<bool> _verified(String id, String? verifier, SecretKey key) async {
    if (verifier == null) return false;
    try {
      return await _decrypt(id, verifier, key) == _check;
    } catch (_) {
      return false;
    }
  }

  /// A random salt identifies each independent first-time setup. Two devices
  /// setting up offline cannot overwrite each other's verifier or samples.
  Future<void> unlockVoices(String passphrase) async {
    if (passphrase.trim().length < 12) throw StateError(tr('Use a voiceprint passphrase of at least 12 characters.'));
    final session = _session;
    final revision = ++session.revision;
    final headers = await _headers();
    final keys = <String, SecretKey>{};
    final pendingKeys = headers.keys.where((id) => !id.startsWith(managedVoicePrefix) && !session.keys.containsKey(id));
    if (headers.isNotEmpty && pendingKeys.isEmpty) {
      if (headers.keys.any((id) => !session.keys.containsKey(id))) throw _locked();
      return;
    }
    for (final id in headers.isEmpty ? ['$_header${newId()}'] : pendingKeys) {
      final bytes = await compute(_derive, (passphrase: passphrase, salt: id));
      final key = SecretKey(bytes);
      if (headers.isNotEmpty && !await _verified(id, headers[id], key)) continue;
      keys[id] = key;
    }
    if (keys.isEmpty) throw StateError(tr('Incorrect voiceprint passphrase or damaged sync data.'));
    final combined = session.access == null ? {...keys, ...session.keys} : {...session.keys, ...keys};
    await _activateVoices(headers, combined, revision, access: session.access);
  }

  Future<void> _activateVoices(
    Map<String, String> headers,
    Map<String, SecretKey> keys,
    int revision, {
    String? saved,
    VoiceAccess? access,
  }) async {
    final session = _session;
    final active = keys.entries.first;
    await db.transaction(() async {
      if (saved != null && saved != await kv(_savedUnlock)) throw _locked();
      if (!mapEquals(headers, await _headers())) throw StateError(tr('Voiceprint sync changed. Please try again.'));
      if (headers.isEmpty) {
        await db
            .into(db.encryptedVoices)
            .insert(
              EncryptedVoicesCompanion.insert(
                id: active.key,
                payload: await _encrypt(active.key, _check, active.value),
                updatedAt: nowMs(),
              ),
            );
      }
      if (await _canSeal(keys)) await _sealPending(active);
      if (revision != session.revision) throw _locked();
    });
    if (revision != session.revision) return;
    session.unlockWatch?.cancel();
    session.unlockWatch = null;
    session.keys = keys;
    session.access = access;
    final generation = ++session.revision;
    if (saved != null) _watchUnlock(saved);
    db.markTablesUpdated({db.localKv});
    final device = session.device;
    if (saved == null && device != null) {
      await device.change(() async {
        try {
          final box = await device.seal(keys, access: access);
          if (generation != session.revision) return;
          await setKv(_savedUnlock, box);
          if (generation != session.revision) return;
          _watchUnlock(box);
          session.revision++;
          db.markTablesUpdated({db.localKv});
        } catch (_) {
          // Keep the verified keys in memory for this session only.
        }
      });
    }
    await removeRetiredEncryptedSamples();
  }

  // A lock in another tab removes the local bundle from the shared library.
  // Drop live keys there too. Drift closes the stream with the library.
  void _watchUnlock(String box) {
    final session = _session;
    session.saved = box;
    final query = db.select(db.localKv)..where((row) => row.key.equals(_savedUnlock));
    session.unlockWatch = query.watchSingleOrNull().listen((row) {
      if (row == null) _forgetVoiceKeys();
    });
  }

  void _forgetVoiceKeys() {
    final session = _session;
    session.unlockWatch?.cancel();
    session.unlockWatch = null;
    session.revision++;
    session.keys = const {};
    session.access = null;
    session.saved = null;
    db.markTablesUpdated({db.localKv});
  }

  // A stale tab can observe revocation after another tab has already
  // enrolled again. Remove only the bundle this session actually opened.
  // The random storage key may now wrap the other tab's new bundle.
  Future<void> forgetRevokedVoiceAccess() async {
    final saved = _session.saved;
    _forgetVoiceKeys();
    if (saved != null) {
      await (db.delete(db.localKv)..where((k) => k.key.equals(_savedUnlock) & k.value.equals(saved))).go();
    }
  }

  Future<void> lockVoices() async {
    _forgetVoiceKeys();
    final device = _session.device;
    if (device == null) return;
    await device.change(() async {
      // Either deletion invalidates the saved unlock, even if the other
      // store is temporarily unavailable.
      var removed = false;
      try {
        await (db.delete(db.localKv)..where((row) => row.key.equals(_savedUnlock))).go();
        removed = true;
      } catch (_) {
        // Still revoke the wrapping key.
      }
      try {
        await device.delete();
      } catch (_) {
        if (!removed) rethrow;
      }
    });
  }
}

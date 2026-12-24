import 'dart:convert';
import 'dart:math';

import 'package:cryptography/cryptography.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../data/libraries.dart';
import '../data/repo.dart';
import '../data/voice_recovery.dart';
import '../data/voice_store.dart';
import '../l10n/l10n.dart';
import '../sync/device_login.dart' show deviceName;
import '../sync/firebase_auth.dart';
import '../sync/firestore_rules.dart';
import 'services.dart';
import 'sync.dart';

part 'voice_vault.dart';

final voiceAuthorityProvider = Provider<VoiceAuthority>((ref) {
  final authority = VoiceAuthority(ref.watch(sessionAuthProvider), ref.watch(repoProvider));
  ref.onDispose(authority.close);
  return authority;
});

AuthException _invalid() => AuthException(tr('Could not verify voiceprint access. Check the account and try again.'));
AuthException _changed() => AuthException(tr('Voiceprint sync changed. Please try again.'));
AuthException _badCode() => AuthException(tr('Incorrect or expired voiceprint recovery code.'));

/// Firebase authenticates the owner. An authorized installation, recovery
/// code or explicit passkey assertion is also needed to unwrap the vault.
class VoiceAuthority {
  VoiceAuthority(
    this._auth,
    this._repo, {
    http.Client? client,
    int Function()? now,
    this.createPasskey = createVoicePasskey,
    this.openPasskey = openVoicePasskey,
  }) : _client = client ?? http.Client(),
       _now = now ?? nowMs,
       _uid = _auth?.user?.uid;

  final FirebaseAuthRest? _auth;
  final Repo _repo;
  final http.Client _client;
  final int Function() _now;
  final String? _uid;
  final Future<({String credential, List<int> secret})> Function(String) createPasskey;
  final Future<List<int>> Function(String, String) openPasskey;
  late final _scope = Libraries.account(_auth!.projectId, _uid!);
  late final _registry = _Registry(_auth!, _uid!, _scope, _client);
  bool _closed = false;
  bool _busy = false;
  static const _lastDevice = 'voice:device:public';
  static const _ttl = Duration(minutes: 3);

  bool get authorized => !_closed && _uid != null && _uid == _auth?.user?.uid && _repo.voiceAccess != null;
  bool get hasPasskey => _repo.voiceAccess?.hasPasskey == true;
  bool get needsLegacyImport =>
      authorized &&
      _repo.openVoiceKeys.keys.any(
        (id) => !id.startsWith(managedVoicePrefix) && !_repo.voiceAccess!.legacy.contains(id),
      );

  void close() {
    _closed = true;
    _client.close();
  }

  void _check(int revision) {
    if (_closed || _uid == null || _auth?.user?.uid != _uid) throw AuthException(tr('Not signed in'));
    _repo.checkVoiceOwner(_scope, revision);
  }

  Future<T> _run<T>(Future<T> Function(int) action) async {
    if (_busy) throw _changed();
    final revision = _repo.voiceRevision;
    _check(revision);
    _busy = true;
    try {
      return await action(revision);
    } on AuthException {
      rethrow;
    } on StateError {
      rethrow;
    } catch (_) {
      throw _invalid();
    } finally {
      _busy = false;
    }
  }

  String newRecoveryCode() {
    final text = _random(20).map((v) => v.toRadixString(16).padLeft(2, '0')).join().toUpperCase();
    return RegExp('.{4}').allMatches(text).map((m) => m[0]).join('-');
  }

  Future<SecretKey> _recoveryKey(String code) async {
    final raw = code.toUpperCase().replaceAll(RegExp(r'[-\s]'), '');
    if (!RegExp(r'^[A-F0-9]{40}$').hasMatch(raw)) throw _badCode();
    return _derive(SecretKey(utf8.encode(raw)), _scope, 'recovery');
  }

  Future<_Envelope> _existing() async =>
      await _registry.read() ??
      (throw AuthException(
        tr('No voiceprint recovery is set up. Check the account or unlock with the original passphrase.'),
      ));

  Future<_Vault> _mine(int revision) async {
    final access = _repo.voiceAccess;
    if (access == null) throw _invalid();
    final vault = await (await _existing()).forDevice(access);
    _check(revision);
    if (vault == null) {
      await _repo.forgetRevokedVoiceAccess();
      throw AuthException(tr('Voiceprint access for this device was revoked.'));
    }
    return vault;
  }

  Future<void> _install(_Vault vault, String seed, int revision, {bool publish = true}) async {
    _check(revision);
    final access = VoiceAccess(
      active: vault.active,
      seed: seed,
      sequence: vault.sequence + (publish ? 1 : 0),
      legacy: vault.keys.keys.where((id) => !id.startsWith(managedVoicePrefix)).toSet(),
      hasPasskey: vault.passkey != null,
    );
    final keys = {
      ...vault.keys,
      for (final entry in _repo.openVoiceKeys.entries)
        if (!entry.key.startsWith(managedVoicePrefix) && !vault.keys.containsKey(entry.key)) entry.key: entry.value,
    };
    await _repo.installVoiceAccess(
      scope: _scope,
      revision: revision,
      access: access,
      keys: keys,
      publish: () async {
        _check(revision);
        if (publish) await _registry.publish(vault, _now());
        _check(revision);
      },
    );
  }

  Future<void> _enroll(_Vault vault, int revision) async {
    final current = _repo.voiceAccess;
    if (current != null) {
      final existing = await _public(await _exchange.newKeyPairFromSeed(_decode(current.seed)));
      if (vault.devices.containsKey(existing)) {
        await _install(vault, current.seed, revision);
        return;
      }
    }
    final seed = _random(32);
    final id = await _public(await _exchange.newKeyPairFromSeed(seed));
    final previous = await _repo.kv(_lastDevice);
    if (previous != null) vault.devices.remove(previous);
    vault.devices[id] = {'name': deviceName, 'created': _now()};
    await _install(vault, _encode(seed), revision);
    await _repo.setKv(_lastDevice, id);
  }

  Future<void> setup(String code) => _run((revision) async {
    final library = await _repo.voices();
    if (library.hasLockedVault || library.managed || await _registry.read() != null) {
      throw AuthException(tr('A voiceprint vault already exists. Authorize this device or use recovery.'));
    }
    final vault = _Vault(
      scope: _scope,
      root: await _aes.newSecretKey(),
      devices: {},
      tickets: {},
      keys: {'$managedVoicePrefix${newId()}': await _aes.newSecretKey(), ..._repo.openVoiceKeys},
    );
    await vault.setBackup(await _recoveryKey(code));
    await _enroll(vault, revision);
  });

  Future<_Vault> _byCode(String code) async {
    final key = await _recoveryKey(code);
    final envelope = await _existing();
    try {
      final root = await _open(key, '$_scope/${envelope.active}/recovery', envelope.metadata['backup'] as String);
      return await envelope.unlock(SecretKey(root));
    } catch (_) {
      throw _badCode();
    }
  }

  Future<void> recover(String code) => _run((revision) async => _enroll(await _byCode(code), revision));

  Future<void> includeLegacy() => _run((revision) async {
    final vault = await _mine(revision);
    vault.keys.addAll(
      Map.fromEntries(_repo.openVoiceKeys.entries.where((entry) => !entry.key.startsWith(managedVoicePrefix))),
    );
    await _install(vault, _repo.voiceAccess!.seed, revision);
  });

  /// Before pushing new samples, replace retired write keys and lock a
  /// removed device. No network request is needed for local-only accounts.
  Future<void> refresh() async {
    if (!authorized) return;
    await _run((revision) async {
      final access = _repo.voiceAccess!;
      final vault = await _mine(revision);
      if (vault.sequence != access.sequence) await _install(vault, access.seed, revision, publish: false);
    });
  }

  Future<List<VoiceDevice>> devices() => _run((revision) async {
    final access = _repo.voiceAccess;
    final vault = await _mine(revision);
    final id = await _public(await _exchange.newKeyPairFromSeed(_decode(access!.seed)));
    if (vault.sequence != access.sequence) await _install(vault, access.seed, revision, publish: false);
    return [
      for (final entry in vault.devices.entries)
        VoiceDevice(
          id: entry.key,
          name: entry.value['name'] as String,
          createdAt: entry.value['created'] as int,
          current: entry.key == id,
        ),
    ];
  });

  Future<void> rotate(String newCode, {String? revokeId}) => _run((revision) async {
    final vault = await _mine(revision);
    final seed = _repo.voiceAccess!.seed;
    if (revokeId != null) {
      final current = await _public(await _exchange.newKeyPairFromSeed(_decode(seed)));
      if (current == revokeId || vault.devices.remove(revokeId) == null) throw _invalid();
    }
    vault.root = await _aes.newSecretKey();
    vault.keys = {'$managedVoicePrefix${newId()}': await _aes.newSecretKey(), ...vault.keys};
    vault.passkey = null;
    vault.tickets.clear();
    await vault.setBackup(await _recoveryKey(newCode));
    await _install(vault, seed, revision);
    await _discardObsoleteBiometrics();
  });

  Future<void> setRecoveryCode(String newCode) => _run((revision) async {
    final vault = await _mine(revision);
    await vault.setBackup(await _recoveryKey(newCode));
    await _install(vault, _repo.voiceAccess!.seed, revision);
    await _discardObsoleteBiometrics();
  });

  // Only an expiring single-use ticket travels inside a sealed QR transfer
  // or login grant. A declined login never registers a new device.
  Future<String> exportGrant(String deviceName) => _run((revision) async {
    final vault = await _mine(revision);
    final secret = await _aes.newSecretKey();
    final id = _encode(_random(18));
    final expires = _now() + _ttl.inMilliseconds;
    vault.tickets[id] = {
      'expires': expires,
      'box': await _seal(secret, '$_scope/${vault.active}/ticket/$id/$expires', await vault.root.extractBytes()),
    };
    await _install(vault, _repo.voiceAccess!.seed, revision);
    return jsonEncode({'v': 1, 'scope': _scope, 'id': id, 'key': _encode(await secret.extractBytes())});
  });

  Future<void> acceptGrant(String grant) => _run((revision) async {
    final data = jsonDecode(grant) as _Json;
    if (data['v'] != 1 || data['scope'] != _scope) throw _invalid();
    final envelope = await _existing();
    final id = data['id'] as String;
    final ticket = envelope.metadata['tickets'][id] as _Json?;
    if (ticket == null) throw _invalid();
    final expires = ticket['expires'] as int;
    if (expires <= _now() || expires > _now() + _ttl.inMilliseconds + 60000) throw _invalid();
    final root = await _open(_secret(data['key']), '$_scope/${envelope.active}/ticket/$id/$expires', ticket['box']);
    final vault = await envelope.unlock(SecretKey(root));
    vault.tickets.remove(id);
    await _enroll(vault, revision);
  });

  Future<void> addPasskey() => _run((revision) async {
    final credential = await createPasskey(_scope);
    final vault = await _mine(revision);
    final id = credential.credential;
    final key = await _derive(SecretKey(credential.secret), _scope, 'passkey/$id');
    vault.passkey = {
      'id': id,
      'box': await _seal(key, '$_scope/${vault.active}/passkey/$id', await vault.root.extractBytes()),
    };
    await _install(vault, _repo.voiceAccess!.seed, revision);
  });

  Future<void> removePasskey() => _run((revision) async {
    final vault = await _mine(revision);
    vault.passkey = null;
    await _install(vault, _repo.voiceAccess!.seed, revision);
  });

  Future<void> recoverWithPasskey() => _run((revision) async {
    final envelope = await _existing();
    final passkey = envelope.passkey;
    if (passkey == null) throw AuthException(tr('No voiceprint passkey is registered for this account.'));
    final id = passkey['id'] as String;
    final secret = await openPasskey(_scope, id);
    final key = await _derive(SecretKey(secret), _scope, 'passkey/$id');
    final root = await _open(key, '$_scope/${envelope.active}/passkey/$id', passkey['box']);
    await _enroll(await envelope.unlock(SecretKey(root)), revision);
  });

  Future<bool> get biometricsSaved async => _uid != null && await hasBiometricRecovery(_scope);

  Future<void> saveBiometrics(String code) => _run((revision) async {
    final vault = await _byCode(code);
    _check(revision);
    if (vault.active != _repo.voiceAccess?.active) throw _invalid();
    await saveBiometricRecovery(_scope, code);
  });

  Future<void> recoverWithBiometrics() => _run((revision) async {
    final code = await readBiometricRecovery(_scope);
    if (code == null) throw _invalid();
    await _enroll(await _byCode(code), revision);
  });

  Future<void> removeBiometrics() => _run((_) => deleteBiometricRecovery(_scope));

  Future<void> _discardObsoleteBiometrics() async {
    try {
      await deleteBiometricRecovery(_scope);
    } catch (_) {
      // Recovery already rejects copies of the old code on every device.
    }
  }
}

import 'dart:convert';
import 'dart:math';

import 'package:drift/drift.dart';
import 'package:http/http.dart' as http;

import '../data/database.dart';
import '../data/recording_notes.dart';
import '../data/repo.dart' show Repo;
import '../data/voice_store.dart' show VoiceStore, managedVoicePrefix;
import '../l10n/l10n.dart';
import 'firebase_auth.dart';
import 'firestore_rules.dart';

typedef _Json = Map<String, dynamic>;
typedef FirestoreUsage = ({int documentBytes, int indexBytes});

/// Local edits win only if newer than the stored copy. Firestore's updateTime
/// protects that decision from other writers until the commit completes.
class FirestoreSync {
  FirestoreSync({required this.db, required this.auth, required this.projectId, this.reconcileVoices,
      this.activeVoiceKey, this.reconcileTasks, http.Client? client})
    : _http = client ?? http.Client();

  final Future<bool> Function()? reconcileVoices;
  final Future<void> Function(Set<String>)? reconcileTasks;
  final _changedSummaries = <String>{};
  final String? Function()? activeVoiceKey;
  final AppDatabase db;
  final FirebaseAuthRest auth;
  final String projectId;
  final http.Client _http;
  bool _closed = false;
  bool _repairedAssignments = false;

  void close() {
    _closed = true;
    _http.close();
  }

  static const _localOnly = {'dirty', 'audio_path', 'refine_error'};
  static const _pageSize = 300;
  static const _overlapMs = 2 * 60 * 1000;

  List<TableInfo> get _tables => [
    db.projects,
    db.memoryRevisions,
    db.recordings,
    db.recordingNotes,
    db.transcripts,
    db.summaryEdits,
    db.summaries,
    db.actionItems,
    db.summaryTranslations,
    db.summaryShares,
    db.syncedSettings,
    db.voiceProfiles,
    db.encryptedVoices,
  ];

  // These IDs are never reused. Even a fast clock cannot resurrect them.
  bool _permanentDeletes(TableInfo t) => t == db.voiceProfiles || t == db.encryptedVoices ||
      t == db.summaryShares || t == db.recordingNotes || t == db.summaryEdits;

  // An offline revocation must survive a newer edit from another device.
  // Confirmed deletion outranks revocation, which outranks an active link.
  int _retirement(TableInfo t, Map<String, Object?> row) {
    if (!_permanentDeletes(t)) return 0;
    if (row['deleted'] == 1) return 2;
    return t == db.summaryShares && row['revoking'] == 1 ? 1 : 0;
  }

  String get _root => 'projects/$projectId/databases/(default)/documents';
  String get _api => 'https://firestore.googleapis.com/v1';

  void _checkUser(String uid) {
    if (_closed || auth.user?.uid != uid) throw AuthException(tr('Not signed in'));
  }

  Future<http.Response> _post(String uid, String path, _Json body) async {
    _checkUser(uid);
    final token = await auth.idToken();
    _checkUser(uid);
    final response = await _http.post(
      Uri.parse('$_api/$_root$path'),
      headers: {'Authorization': 'Bearer $token', 'Content-Type': 'application/json'},
      body: jsonEncode(body),
    ).timeout(const Duration(seconds: 60));
    _checkUser(uid);
    if (response.statusCode == 403) throw FirestoreRulesException();
    return response;
  }

  Future<List<_Json>> _read(String uid, String path, _Json body) async {
    final res = await _post(uid, path, body);
    if (res.statusCode != 200) throw Exception(tr('Sync download failed: {0}', [_err(res)]));
    final results = (jsonDecode(utf8.decode(res.bodyBytes)) as List).cast<_Json>();
    // A streamed response may fail after returning part of a page.
    final error = results.lastOrNull?['error'];
    if (error?['status'] == 'PERMISSION_DENIED' || error?['code'] == 403) throw FirestoreRulesException();
    if (error != null) throw Exception(tr('Sync download failed: {0}', [error['message'] ?? error['status']]));
    return results;
  }

  Future<({int pushed, int pulled})> syncOnce({bool skipEncryptedVoices = false}) async {
    final uid = auth.user?.uid;
    if (uid == null || _closed) throw AuthException(tr('Not signed in'));
    var pushed = 0, pulled = 0;
    for (final t in _tables) {
      if (skipEncryptedVoices && t == db.encryptedVoices) continue;
      pushed += await _push(t, uid);
    }
    for (final t in _tables) {
      if (skipEncryptedVoices && t == db.encryptedVoices) continue;
      pulled += await _pull(t, uid);
    }
    _checkUser(uid);
    if (_changedSummaries.isNotEmpty && reconcileTasks != null) {
      await reconcileTasks!(Set.of(_changedSummaries));
      _changedSummaries.clear();
    }
    if (_repairedAssignments) {
      _repairedAssignments = false;
      pushed += await _push(db.transcripts, uid);
    }
    if (!skipEncryptedVoices && await reconcileVoices?.call() == true) {
      pushed += await _push(db.encryptedVoices, uid);
    }
    return (pushed: pushed, pulled: pulled);
  }

  /// Estimate this account's synced documents and default single-field indexes.
  /// A pending edit can hide the previous cloud version. Wait for a clean sync
  /// instead of counting the edit or omitting the document.
  Future<FirestoreUsage?> estimateStorage() async {
    final uid = auth.user?.uid;
    if (uid == null || _closed) return null;
    final parent = _stringBytes('users') + _stringBytes(uid) + 16;
    // One SQLite snapshot, including soft deletes. Only totals leave SQLite.
    final query = _tables.map((t) => _storageQuery(t, parent)).join(' UNION ALL ');
    final rows = await db.customSelect(query).get();
    _checkUser(uid);
    var documents = 0, indexes = 0;
    for (final row in rows) {
      if (row.readNullable<int>('pending') == 1) return null;
      documents += row.readNullable<int>('documents') ?? 0;
      indexes += row.readNullable<int>('indexes') ?? 0;
    }
    return (documentBytes: documents, indexBytes: indexes);
  }

  static int _stringBytes(String s) => utf8.encode(s).length + 1;

  // https://firebase.google.com/docs/firestore/storage-size
  static String _storageQuery(TableInfo t, int parent) {
    final name = '(${parent + _stringBytes(t.actualTableName)} + octet_length(id) + 1)';
    final fields = {
      for (final c in t.$columns)
        if (!_localOnly.contains(c.name))
          c.name: switch (c.type) {
            DriftSqlType.bool => '1',
            DriftSqlType.int => 'CASE WHEN "${c.name}" IS NULL THEN 1 ELSE 8 END',
            // Both a null and an empty string take one byte.
            _ => '(coalesce(octet_length("${c.name}"), 0) + 1)',
          },
      'synced_at': '8',
    };
    final names = fields.keys.fold(0, (sum, key) => sum + _stringBytes(key));
    final values = fields.values.join(' + ');
    // Each scalar has ascending and descending entries, capped per value.
    final indexed = fields.values.map((v) => 'min($v, 1500)').join(' + ');
    return 'SELECT max(dirty) AS pending, '
        'sum($name + 32 + $names + $values) AS documents, '
        'sum(2 * (${fields.length} * ($name + $parent + 32) + $names + $indexed)) AS indexes '
        'FROM ${t.actualTableName}';
  }

  // ---------- push ----------

  Future<int> _push(TableInfo t, String uid) async {
    final dirty = await db.customSelect('SELECT * FROM ${t.actualTableName} WHERE dirty = 1').get();
    // A locked device may have unsent samples from a retired epoch. Keep
    // them dirty until an authorized unlock can re-encrypt them.
    var rows = dirty;
    if (t == db.encryptedVoices && activeVoiceKey != null) {
      final active = activeVoiceKey!();
      bool legacy(String payload) => payload.startsWith('key:') && !payload.startsWith(managedVoicePrefix);
      var allowLegacy = false;
      if (active == null && dirty.any((row) => legacy(row.read<String>('payload')))) {
        // A passphrase-only device may have gone offline before another
        // device set up account authorization. Check before the first push.
        final registry = '$_root/voiceVaults/$uid';
        final docs = await _read(uid, ':batchGet', {'documents': [registry]});
        allowLegacy = docs.single['missing'] == registry;
      }
      rows = dirty.where((row) {
        final payload = row.read<String>('payload');
        if (legacy(payload)) return allowLegacy;
        return !payload.startsWith(managedVoicePrefix) || (active != null && payload.startsWith('$active.'));
      }).toList();
    }
    var pushed = 0;
    for (var i = 0; i < rows.length; i += 200) {
      final batch = {
        for (final row in rows.skip(i).take(200)) '$_root/users/$uid/${t.actualTableName}/${row.data['id']}': row.data,
      };
      pushed += await _commitBatch(t, uid, batch);
    }
    return pushed;
  }

  Future<int> _commitBatch(TableInfo t, String uid, Map<String, _Json> batch) async {
    for (var attempt = 0; ; attempt++) {
      final docs = await _read(uid, ':batchGet', {'documents': batch.keys.toList()});
      // batchGet can return documents in any order.
      final remote = <String, _Json?>{
        for (final d in docs) (d['missing'] ?? d['found']['name']) as String: d['found'] as _Json?,
      };
      final writes = <_Json>[];
      final winners = <String, Map<String, Object?>>{};
      for (final entry in batch.entries) {
        final name = entry.key;
        final row = entry.value;
        if (!remote.containsKey(name)) throw const FormatException('Incomplete Firestore batch');
        final doc = remote[name];
        if (doc != null) {
          final data = _decode(t, doc['fields'] as _Json);
          final newer = (data['updated_at'] as int) >= (row['updated_at'] as int);
          final remoteState = _retirement(t, data);
          final localState = _retirement(t, row);
          if (remoteState != localState ? remoteState > localState : newer) {
            winners[name] = data;
            continue;
          }
        }
        writes.add({
          'update': {'name': name, 'fields': _encode(t, row)},
          'currentDocument': doc == null ? {'exists': false} : {'updateTime': doc['updateTime'] as String},
          'updateTransforms': [{'fieldPath': 'synced_at', 'setToServerValue': 'REQUEST_TIME'}],
        });
      }

      if (writes.isNotEmpty) {
        final res = await _post(uid, ':commit', {'writes': writes});
        if (res.statusCode != 200) {
          // The commit is atomic. Reread the whole batch before retrying.
          if (attempt < 2 && _isConflict(res)) continue;
          throw Exception(tr('Sync upload failed: {0}', [_err(res)]));
        }
      }

      await db.transaction(() async {
        for (final entry in batch.entries) {
          // A new local edit, even in the same millisecond, must remain dirty.
          final snapshot = entry.value;
          final changed = await db.customUpdate(
            'UPDATE ${t.actualTableName} SET dirty = 0 WHERE ${snapshot.keys.map((c) => '$c IS ?').join(' AND ')}',
            variables: [for (final v in snapshot.values) Variable(v)],
            updates: {t},
          );
          final winner = winners[entry.key];
          if (changed == 1 && winner != null) await _upsert(t, winner);
          if (changed == 0 && winner == null) {
            // Distinguish a same-tick edit from the version we just committed.
            await db.customUpdate(
              'UPDATE ${t.actualTableName} SET updated_at = updated_at + 1 WHERE id = ? AND dirty = 1 AND updated_at = ?',
              variables: [Variable(snapshot['id']), Variable(snapshot['updated_at'])],
              updates: {t},
            );
          }
        }
      });
      return writes.length;
    }
  }

  bool _isConflict(http.Response res) {
    if (res.statusCode == 409 || res.statusCode == 412) return true;
    try {
      final status = jsonDecode(res.body)['error']['status'];
      return status == 'FAILED_PRECONDITION' || status == 'NOT_FOUND';
    } catch (_) {
      return false;
    }
  }

  Map<String, dynamic> _encode(TableInfo t, Map<String, dynamic> row) {
    final out = <String, dynamic>{};
    for (final c in t.$columns) {
      if (_localOnly.contains(c.name)) continue;
      final v = row[c.name];
      if (v == null) {
        out[c.name] = {'nullValue': null};
      } else if (c.type == DriftSqlType.bool) {
        out[c.name] = {'booleanValue': v == 1 || v == true};
      } else if (c.type == DriftSqlType.int) {
        out[c.name] = {'integerValue': '$v'};
      } else {
        out[c.name] = {'stringValue': '$v'};
      }
    }
    return out;
  }

  // ---------- pull ----------

  Future<int> _pull(TableInfo t, String uid) async {
    // The previous cursor could skip a timestamp shared by multiple pages.
    // Rebuild once, then read both legacy edits and late offline uploads.
    final key = 'cursor:$uid:v2:${t.actualTableName}';
    final edited = int.tryParse(await _kv('$key:updated_at') ?? '');
    final synced = int.tryParse(await _kv('$key:synced_at') ?? '');
    var maxEdited = edited ?? 0;
    var maxSynced = synced ?? 0;
    var total = 0;
    String? readTime;
    for (final field in ['updated_at', if (synced != null) 'synced_at']) {
      final server = field == 'synced_at';
      final since = max(0, (server ? synced! : edited ?? 0) - _overlapMs);
      final value = server
          ? {'timestampValue': DateTime.fromMillisecondsSinceEpoch(since, isUtc: true).toIso8601String()}
          : {'integerValue': '$since'};
      _Json? after;
      while (true) {
        final results = await _read(uid, '/users/$uid:runQuery', {
          'readTime': ?readTime,
          'structuredQuery': {
            'from': [{'collectionId': t.actualTableName}],
            'where': {
              'fieldFilter': {
                'field': {'fieldPath': field},
                'op': 'GREATER_THAN_OR_EQUAL',
                'value': value,
              },
            },
            'orderBy': [
              for (final name in [field, '__name__']) {'field': {'fieldPath': name}, 'direction': 'ASCENDING'},
            ],
            'startAt': ?after,
            'limit': _pageSize,
          },
        });
        readTime ??= results.firstOrNull?['readTime'] as String?;
        final docs = results.map((r) => r['document']).whereType<_Json>().toList();
        await db.transaction(() async {
          for (final doc in docs) {
            final fields = doc['fields'] as _Json;
            final row = _decode(t, fields);
            await _upsert(t, row);
            maxEdited = max(maxEdited, row['updated_at'] as int);
            final stamp = fields['synced_at']?['timestampValue'] as String?;
            if (stamp != null) maxSynced = max(maxSynced, DateTime.parse(stamp).millisecondsSinceEpoch);
          }
        });
        total += docs.length;
        if (docs.length < _pageSize) break;
        after = {
          'before': false,
          'values': [docs.last['fields'][field], {'referenceValue': docs.last['name']}],
        };
      }
    }
    if (readTime != null) maxSynced = max(maxSynced, DateTime.parse(readTime).millisecondsSinceEpoch);
    await db.transaction(() async {
      if (maxEdited != edited) await _setKv('$key:updated_at', '$maxEdited');
      if (maxSynced != synced) await _setKv('$key:synced_at', '$maxSynced');
    });
    return total;
  }

  Map<String, Object?> _decode(TableInfo t, Map<String, dynamic> fields) {
    final row = <String, Object?>{};
    for (final c in t.$columns) {
      if (_localOnly.contains(c.name)) continue;
      final f = fields[c.name] as Map<String, dynamic>?;
      if (f == null || f.containsKey('nullValue')) {
        // Pre-v6 summaries have no recorded language or pending actions.
        row[c.name] = t == db.summaries && c.name == 'language' ? ''
            : t == db.summaries && c.name == 'pending_actions' ? '[]' : null;
      } else if (f.containsKey('booleanValue')) {
        row[c.name] = f['booleanValue'] == true ? 1 : 0;
      } else if (f.containsKey('integerValue')) {
        row[c.name] = int.parse('${f['integerValue']}');
      } else {
        row[c.name] = f['stringValue'];
      }
    }
    return row;
  }

  Future<void> _upsert(TableInfo t, Map<String, Object?> row) async {
    String? taskParent = row['summary_id'] as String?;
    if (t == db.actionItems && reconcileTasks != null && taskParent == null) {
      final existing = await (db.select(db.actionItems)..where((a) => a.id.equals(row['id'] as String))).getSingleOrNull();
      taskParent = existing?.summaryId;
    }
    final cols = row.keys.toList();
    final name = t.actualTableName;
    final fields = cols.where((c) => c != 'id');
    final sets = fields.map((c) => '$c = excluded.$c').join(', ');
    // On a tie, converge on the cloud copy without rewriting identical rows in overlapping pages.
    final changed = fields.map((c) => '$name.$c IS NOT excluded.$c').join(' OR ');
    final newer = 'excluded.updated_at >= $name.updated_at';
    final withinState = t == db.summaryShares
        ? '(excluded.revoking > $name.revoking OR (excluded.revoking = $name.revoking AND $newer))'
        : newer;
    final wins = _permanentDeletes(t)
        ? '(excluded.deleted > $name.deleted OR (excluded.deleted = $name.deleted AND $withinState))'
        : newer;
    final applied = await db.customUpdate(
      'INSERT INTO $name (${cols.join(', ')}, dirty) VALUES (${List.filled(cols.length, '?').join(', ')}, 0) '
      'ON CONFLICT(id) DO UPDATE SET $sets, dirty = 0 '
      'WHERE $name.dirty = 0 AND $wins AND ($changed)',
      variables: [for (final c in cols) Variable(row[c])],
      updates: {t},
    );
    if (applied > 0 && reconcileTasks != null) {
      if (t == db.summaries) _changedSummaries.add(row['id'] as String);
      if (t == db.actionItems && taskParent != null) _changedSummaries.add(taskParent);
    }
    if (applied > 0 && t == db.recordings && row['deleted'] == 1) {
      await Repo.deleteLocalCheckpoint(db, row['id'] as String);
      await Repo.clearVoiceHints(db, row['id'] as String);
      await clearRecordingNotes(db, row['id'] as String);
    }
    // Older clients can delete a recording without knowing its notes exist.
    // A delayed upload must also respect a parent deleted on an earlier pull.
    if (applied > 0 && t == db.recordingNotes && row['deleted'] == 0) {
      final id = row['recording_id'] as String;
      final parent = await (db.select(db.recordings)..where((r) => r.id.equals(id))).getSingleOrNull();
      if (parent?.deleted == true) await clearRecordingNotes(db, id);
    }
    if (applied > 0 && t == db.summaries && row['deleted'] == 1) {
      await Repo.clearSummaryEdits(db, row['id'] as String);
    }
    if (applied > 0 && t == db.summaryEdits && row['deleted'] == 0) {
      final id = row['summary_id'] as String;
      final parent = await (db.select(db.summaries)..where((r) => r.id.equals(id))).getSingleOrNull();
      if (parent?.deleted == true) await Repo.clearSummaryEdits(db, id);
    }
    final retired = t == db.voiceProfiles && row['deleted'] == 1;
    final assigned = t == db.transcripts && row['deleted'] == 0 && (row['segments'] as String).contains('"pid"');
    if (applied > 0 && (retired || assigned)) {
      final repaired = await VoiceStore.removeRetiredReferences(db, transcriptId: assigned ? row['id'] as String : null);
      if (repaired) _repairedAssignments = true;
    }
  }

  Future<String?> _kv(String key) async =>
      (await (db.select(db.localKv)..where((k) => k.key.equals(key))).getSingleOrNull())?.value;

  Future<void> _setKv(String key, String value) =>
      db.into(db.localKv).insertOnConflictUpdate(LocalKvCompanion.insert(key: key, value: value));

  String _err(http.Response r) {
    try {
      final data = jsonDecode(utf8.decode(r.bodyBytes));
      final error = (data is List ? data.last : data)['error'];
      return (error['message'] ?? error['status']) as String;
    } catch (_) {
      return 'HTTP ${r.statusCode}';
    }
  }
}

import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:http/http.dart' as http;

import '../data/database.dart';
import '../l10n/l10n.dart';
import 'firebase_auth.dart';

/// Local-first sync: SQLite is the source of truth; Firestore is a per-user mirror.
///
/// Push: rows with dirty=1 are committed in batches. Pull: each collection is
/// queried for updated_at > cursor. Conflicts resolve by last writer wins on
/// updated_at. Device-only columns (dirty, audio_path) never leave the device.
class FirestoreSync {
  FirestoreSync({required this.db, required this.auth, required this.projectId, http.Client? client})
    : _http = client ?? http.Client();

  final AppDatabase db;
  final FirebaseAuthRest auth;
  final String projectId;
  final http.Client _http;

  static const _localOnly = {'dirty', 'audio_path', 'refine_error'};
  static const _overlapMs = 2 * 60 * 1000;

  List<TableInfo> get _tables => [
    db.projects,
    db.memoryRevisions,
    db.recordings,
    db.transcripts,
    db.summaries,
    db.actionItems,
  ];

  String get _root => 'projects/$projectId/databases/(default)/documents';
  String get _api => 'https://firestore.googleapis.com/v1';

  Future<Map<String, String>> _headers() async => {
    'Authorization': 'Bearer ${await auth.idToken()}',
    'Content-Type': 'application/json',
  };

  Future<({int pushed, int pulled})> syncOnce() async {
    final uid = auth.user!.uid;
    var pushed = 0, pulled = 0;
    for (final t in _tables) {
      pushed += await _push(t, uid);
    }
    for (final t in _tables) {
      pulled += await _pull(t, uid);
    }
    return (pushed: pushed, pulled: pulled);
  }

  // ---------- push ----------

  Future<int> _push(TableInfo t, String uid) async {
    final rows = await db.customSelect('SELECT * FROM ${t.actualTableName} WHERE dirty = 1').get();
    if (rows.isEmpty) return 0;
    for (var i = 0; i < rows.length; i += 200) {
      final batch = rows.sublist(i, (i + 200).clamp(0, rows.length));
      final writes = batch.map((r) => {
        'update': {
          'name': '$_root/users/$uid/${t.actualTableName}/${r.data['id']}',
          'fields': _encode(t, r.data),
        },
      }).toList();
      final res = await _http.post(
        Uri.parse('$_api/$_root:commit'),
        headers: await _headers(),
        body: jsonEncode({'writes': writes}),
      );
      if (res.statusCode != 200) throw Exception(tr('Sync upload failed: {0}', [_err(res)]));
      for (final r in batch) {
        await db.customUpdate(
          'UPDATE ${t.actualTableName} SET dirty = 0 WHERE id = ? AND updated_at = ?',
          variables: [Variable(r.data['id']), Variable(r.data['updated_at'])],
          updates: {t},
        );
      }
    }
    return rows.length;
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
    final key = 'cursor:$uid:${t.actualTableName}';
    var cursor = int.tryParse(await _kv(key) ?? '') ?? 0;
    var total = 0;
    while (true) {
      final res = await _http.post(
        Uri.parse('$_api/$_root/users/$uid:runQuery'),
        headers: await _headers(),
        body: jsonEncode({
          'structuredQuery': {
            'from': [{'collectionId': t.actualTableName}],
            'where': {
              'fieldFilter': {
                'field': {'fieldPath': 'updated_at'},
                'op': 'GREATER_THAN',
                'value': {'integerValue': '${(cursor - _overlapMs).clamp(0, 1 << 53)}'},
              },
            },
            'orderBy': [{'field': {'fieldPath': 'updated_at'}, 'direction': 'ASCENDING'}],
            'limit': 300,
          },
        }),
      );
      if (res.statusCode != 200) throw Exception(tr('Sync download failed: {0}', [_err(res)]));
      final docs = (jsonDecode(utf8.decode(res.bodyBytes)) as List)
          .map((e) => (e as Map)['document'] as Map<String, dynamic>?)
          .whereType<Map<String, dynamic>>()
          .toList();
      var maxSeen = cursor;
      for (final d in docs) {
        final row = _decode(t, d['fields'] as Map<String, dynamic>);
        await _upsert(t, row);
        final u = row['updated_at'] as int? ?? 0;
        if (u > maxSeen) maxSeen = u;
      }
      total += docs.length;
      // Avoid looping on the overlap window when a page brings nothing newer.
      if (docs.length < 300 || maxSeen <= cursor) {
        cursor = maxSeen;
        break;
      }
      cursor = maxSeen + _overlapMs;
    }
    await _setKv(key, '$cursor');
    return total;
  }

  Map<String, Object?> _decode(TableInfo t, Map<String, dynamic> fields) {
    final row = <String, Object?>{};
    for (final c in t.$columns) {
      if (_localOnly.contains(c.name)) continue;
      final f = fields[c.name] as Map<String, dynamic>?;
      if (f == null || f.containsKey('nullValue')) {
        row[c.name] = null;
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
    final cols = row.keys.toList();
    final name = t.actualTableName;
    final sets = cols.where((c) => c != 'id').map((c) => '$c = excluded.$c').join(', ');
    await db.customUpdate(
      'INSERT INTO $name (${cols.join(', ')}, dirty) VALUES (${List.filled(cols.length, '?').join(', ')}, 0) '
      'ON CONFLICT(id) DO UPDATE SET $sets, dirty = 0 WHERE excluded.updated_at > $name.updated_at',
      variables: [for (final c in cols) Variable(row[c])],
      updates: {t},
    );
  }

  Future<String?> _kv(String key) async =>
      (await (db.select(db.localKv)..where((k) => k.key.equals(key))).getSingleOrNull())?.value;

  Future<void> _setKv(String key, String value) =>
      db.into(db.localKv).insertOnConflictUpdate(LocalKvCompanion.insert(key: key, value: value));

  String _err(http.Response r) {
    try {
      return (jsonDecode(r.body) is List
              ? ((jsonDecode(r.body) as List).first as Map)['error']['message']
              : (jsonDecode(r.body) as Map)['error']['message'])
          as String;
    } catch (_) {
      return 'HTTP ${r.statusCode}';
    }
  }
}

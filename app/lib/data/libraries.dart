import 'dart:convert';

import 'package:cryptography/dart.dart';
import 'package:drift/drift.dart';

import 'database.dart';

/// The original database stays in place, including browser audio and existing file references.
class Libraries {
  Libraries._(this._originalOwner);

  static const local = 'local';
  static const _ownerKey = 'library_owner';
  final String _originalOwner;

  static String account(String projectId, String uid) {
    final bytes = utf8.encode(jsonEncode([projectId.trim(), uid]));
    return const DartSha256().hashSync(bytes).bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
  }

  String nameFor(String owner) =>
      owner == _originalOwner ? AppDatabase.originalName : '${AppDatabase.originalName}_$owner';

  /// Legacy cursors identify a possible owner, but cannot establish who created
  /// unsynced meetings. Never attach a library without explicit confirmation.
  static Future<Libraries> resolve(
    AppDatabase original, {
    String? previousUid,
    String? projectId,
    Future<bool> Function()? confirm,
  }) async {
    final table = original.localKv;
    final stored = original.select(table)..where((k) => k.key.equals(_ownerKey));
    final existing = await stored.getSingleOrNull();
    if (existing != null) return Libraries._(existing.value);

    var owner = local;
    if (previousUid != null &&
        previousUid.isNotEmpty &&
        projectId != null &&
        projectId.trim().isNotEmpty &&
        confirm != null) {
      final cursors = await (original.select(table)..where((k) => k.key.like('cursor:%'))).get();
      final prefix = 'cursor:$previousUid:';
      if (cursors.isNotEmpty &&
          cursors.every((c) => c.key.startsWith(prefix) && !c.key.substring(prefix.length).contains(':')) &&
          await confirm()) {
        owner = account(projectId, previousUid);
      }
    }
    // Never hold a transaction open while the user decides. The first decision wins across tabs.
    await original
        .into(table)
        .insert(
          LocalKvCompanion.insert(key: _ownerKey, value: owner),
          mode: InsertMode.insertOrIgnore,
        );
    return Libraries._((await stored.getSingle()).value);
  }
}

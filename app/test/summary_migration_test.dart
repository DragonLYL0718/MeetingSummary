import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_summary/data/database.dart';

void main() {
  test('v5 summaries survive migration with an unknown language and no pending tasks', () async {
    final db = AppDatabase(
      NativeDatabase.memory(
        setup: (sqlite) {
          sqlite.execute('''
          CREATE TABLE summaries (
            id TEXT NOT NULL PRIMARY KEY,
            project_id TEXT,
            recording_ids TEXT NOT NULL DEFAULT '[]',
            title TEXT NOT NULL,
            content TEXT NOT NULL DEFAULT '{}',
            model TEXT NOT NULL DEFAULT '',
            prompt TEXT NOT NULL DEFAULT '',
            suggestions TEXT NOT NULL DEFAULT '[]',
            created_at INTEGER NOT NULL,
            updated_at INTEGER NOT NULL,
            deleted INTEGER NOT NULL DEFAULT 0,
            dirty INTEGER NOT NULL DEFAULT 1
          )
        ''');
          sqlite.execute('''
          INSERT INTO summaries (id, recording_ids, title, content, created_at, updated_at, dirty)
          VALUES ('old', '["rec"]', 'Example', '{"tldr":"Synthetic meeting"}', 1, 2, 0)
        ''');
          sqlite.execute('PRAGMA user_version = 5');
        },
      ),
    );
    addTearDown(db.close);

    final row = await db.select(db.summaries).getSingle();
    expect((await db.customSelect('PRAGMA user_version').getSingle()).read<int>('user_version'), 7);
    expect(await db.select(db.recordingNotes).get(), isEmpty);
    expect(await db.select(db.summaryEdits).get(), isEmpty);
    expect(row.id, 'old');
    expect(row.recordingIds, '["rec"]');
    expect(row.title, 'Example');
    expect(row.content, '{"tldr":"Synthetic meeting"}');
    expect(row.updatedAt, 2);
    expect(row.dirty, isFalse);
    expect(row.language, isEmpty);
    expect(row.pendingActions, '[]');
    expect(await db.select(db.summaryTranslations).get(), isEmpty);
    expect(await db.select(db.summaryShares).get(), isEmpty);
  });
}

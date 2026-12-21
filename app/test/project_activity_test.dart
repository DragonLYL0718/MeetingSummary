import 'dart:async';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_summary/audio/audio_store_io.dart';
import 'package:meeting_summary/data/database.dart';
import 'package:meeting_summary/data/repo.dart';

void main() {
  late AppDatabase db;
  late Repo repo;

  setUp(() async {
    db = AppDatabase(NativeDatabase.memory());
    repo = Repo(db, createAudioStore(db));
    await db.customStatement('''
      INSERT INTO projects (id, name, created_at, updated_at, archived, deleted) VALUES
        ('p', 'Active', 1, 10, 0, 0),
        ('a', 'Archived', 2, 20, 1, 0),
        ('d', 'Deleted', 3, 30, 0, 1)
    ''');
  });
  tearDown(() => db.close());

  test('archived projects are optional and deleted projects never appear', () async {
    expect((await repo.watchProjects().first).map((p) => p.id), ['p']);
    expect((await repo.watchProjects(includeArchived: true).first).map((p) => p.id), ['p', 'a']);
    expect(await repo.watchProjectActivity().first, {
      'p': (updatedAt: 10, recordings: 0, summaries: 0, openTodos: 0, durationMs: 0),
      'a': (updatedAt: 20, recordings: 0, summaries: 0, openTodos: 0, durationMs: 0),
    });
  });

  test('counts each recording once and ignores unfinished, deleted and unfiled content', () async {
    await db.customStatement('''
      INSERT INTO recordings (id, project_id, title, started_at, ended_at, duration_ms, created_at, updated_at, deleted) VALUES
        ('r1', 'p', 'One', 1, 11, 10, 1, 11, 0),
        ('r2', 'p', 'Two', 1, 21, 20, 1, 21, 0),
        ('r3', 'p', 'Live', 1, NULL, 30, 1, 90, 0),
        ('r4', 'p', 'Deleted', 1, 41, 40, 1, 90, 1),
        ('r5', NULL, 'Unfiled', 1, 51, 50, 1, 90, 0),
        ('r6', 'a', 'Archived', 1, 61, 60, 1, 61, 0),
        ('r7', 'd', 'Deleted project', 1, 71, 70, 1, 90, 0)
    ''');
    await db.customStatement('''
      INSERT INTO transcripts (id, recording_id, kind, created_at, updated_at, deleted) VALUES
        ('t1', 'r1', 'live', 1, 22, 0),
        ('t2', 'r1', 'refined', 1, 70, 0),
        ('t3', 'r3', 'live', 1, 90, 0),
        ('t4', 'r4', 'live', 1, 90, 0),
        ('t5', 'r2', 'live', 1, 90, 1)
    ''');
    await db.customStatement('''
      INSERT INTO summaries (id, project_id, title, created_at, updated_at, deleted) VALUES
        ('s1', 'p', 'One', 1, 30, 0),
        ('s2', 'p', 'Two', 1, 31, 0),
        ('s3', 'p', 'Deleted', 1, 90, 1)
    ''');
    await db.customStatement('''
      INSERT INTO action_items (id, project_id, body, created_at, updated_at, done, deleted) VALUES
        ('a1', 'p', 'Open', 1, 40, 0, 0),
        ('a2', 'p', 'Done', 1, 41, 1, 0),
        ('a3', 'p', 'Deleted', 1, 90, 0, 1)
    ''');
    await db.customStatement('''
      INSERT INTO memory_revisions (id, project_id, content, created_at, updated_at, deleted)
      VALUES ('m', 'p', 'Deleted', 1, 90, 1)
    ''');
    expect(await repo.watchProjectActivity().first, {
      'p': (updatedAt: 70, recordings: 2, summaries: 2, openTodos: 1, durationMs: 30),
      'a': (updatedAt: 61, recordings: 1, summaries: 0, openTodos: 0, durationMs: 60),
    });
  });

  test('activity stream reacts to all project content without rewriting the project', () async {
    final updates = StreamIterator(repo.watchProjectActivity());
    addTearDown(updates.cancel);
    Future<ProjectActivity> next() async {
      expect(await updates.moveNext(), isTrue);
      return updates.current['p']!;
    }

    expect((await next()).updatedAt, 10);
    await repo.insertRecording(RecordingsCompanion.insert(
      id: 'r', projectId: const Value('p'), title: 'Meeting', startedAt: 1, endedAt: const Value(2),
      createdAt: 1, updatedAt: 11,
    ));
    expect((await next()).updatedAt, 11);
    await db.into(db.transcripts).insert(TranscriptsCompanion.insert(
      id: 't', recordingId: 'r', kind: 'live', createdAt: 1, updatedAt: 12,
    ));
    expect((await next()).updatedAt, 12);
    await repo.insertSummary(SummariesCompanion.insert(
      id: 's', projectId: const Value('p'), title: 'Summary', createdAt: 1, updatedAt: 13,
    ));
    expect((await next()).updatedAt, 13);
    await repo.insertActionItem(ActionItemsCompanion.insert(
      id: 'todo', projectId: const Value('p'), body: 'Done', done: const Value(true), createdAt: 1, updatedAt: 14,
    ));
    expect(await next(), (updatedAt: 14, recordings: 1, summaries: 1, openTodos: 0, durationMs: 0));
    await db.into(db.memoryRevisions).insert(MemoryRevisionsCompanion.insert(
      id: 'm', projectId: 'p', content: 'Note', createdAt: 1, updatedAt: 15,
    ));
    expect((await next()).updatedAt, 15);
    expect((await repo.project('p'))!.updatedAt, 10);
    await repo.updateProject('p', const ProjectsCompanion(name: Value('Renamed')));
    expect((await next()).updatedAt, (await repo.project('p'))!.updatedAt);
  });
}

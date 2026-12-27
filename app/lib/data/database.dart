import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';

part 'database.g.dart';

// Synced rows carry updatedAt (ms since epoch, last-writer-wins) and a local
// dirty flag that the sync engine clears. Deletable records use soft deletes.

class Projects extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();
  TextColumn get description => text().withDefault(const Constant(''))();
  IntColumn get color => integer().withDefault(const Constant(0))();
  TextColumn get summaryPrompt => text().withDefault(const Constant(''))();
  TextColumn get template => text().withDefault(const Constant('meeting'))();
  TextColumn get languageCodes => text().withDefault(const Constant(''))();
  TextColumn get translateTo => text().nullable()();
  TextColumn get audioPolicy => text().nullable()();
  TextColumn get vocabulary => text().withDefault(const Constant(''))();
  TextColumn get speakers => text().withDefault(const Constant('{}'))();
  BoolColumn get archived => boolean().withDefault(const Constant(false))();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();
  BoolColumn get deleted => boolean().withDefault(const Constant(false))();
  BoolColumn get dirty => boolean().withDefault(const Constant(true))();

  @override
  Set<Column> get primaryKey => {id};
}

class MemoryRevisions extends Table {
  TextColumn get id => text()();
  TextColumn get projectId => text()();
  TextColumn get content => text()();
  TextColumn get source => text().withDefault(const Constant('user'))();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();
  BoolColumn get deleted => boolean().withDefault(const Constant(false))();
  BoolColumn get dirty => boolean().withDefault(const Constant(true))();

  @override
  Set<Column> get primaryKey => {id};
}

class Recordings extends Table {
  TextColumn get id => text()();
  TextColumn get projectId => text().nullable()();
  TextColumn get title => text()();
  IntColumn get startedAt => integer()();
  IntColumn get endedAt => integer().nullable()();
  IntColumn get durationMs => integer().withDefault(const Constant(0))();
  TextColumn get device => text().withDefault(const Constant(''))();
  // Local file path; never synced.
  TextColumn get audioPath => text().nullable()();
  // local | deleted | none
  TextColumn get audioStatus => text().withDefault(const Constant('local'))();
  TextColumn get languages => text().withDefault(const Constant(''))();
  TextColumn get marks => text().withDefault(const Constant('[]'))();
  // none | running | stopped | done | failed
  TextColumn get refineStatus => text().withDefault(const Constant('none'))();
  // Why the last refine failed, shown on the recording page.
  TextColumn get refineError => text().withDefault(const Constant(''))();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();
  BoolColumn get deleted => boolean().withDefault(const Constant(false))();
  BoolColumn get dirty => boolean().withDefault(const Constant(true))();

  @override
  Set<Column> get primaryKey => {id};
}

/// Separate rows keep edits to the recording and other notes independent.
class RecordingNotes extends Table {
  TextColumn get id => text()();
  TextColumn get recordingId => text()();
  IntColumn get ms => integer()();
  TextColumn get body => text()();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();
  BoolColumn get deleted => boolean().withDefault(const Constant(false))();
  BoolColumn get dirty => boolean().withDefault(const Constant(true))();

  @override
  Set<Column> get primaryKey => {id};
}

/// The summary row is the current document. Independent revisions preserve
/// both branches when two offline edits have the same parent.
class SummaryEdits extends Table {
  TextColumn get id => text()();
  TextColumn get summaryId => text()();
  TextColumn get parents => text()();
  TextColumn get markdown => text()();
  IntColumn get updatedAt => integer()();
  BoolColumn get deleted => boolean().withDefault(const Constant(false))();
  BoolColumn get dirty => boolean().withDefault(const Constant(true))();

  @override
  Set<Column> get primaryKey => {id};
}

class Transcripts extends Table {
  TextColumn get id => text()();
  TextColumn get recordingId => text()();
  // live | refined
  TextColumn get kind => text()();
  TextColumn get model => text().withDefault(const Constant(''))();
  // JSON list of Segment.
  TextColumn get segments => text().withDefault(const Constant('[]'))();
  TextColumn get plainText => text().withDefault(const Constant(''))();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();
  BoolColumn get deleted => boolean().withDefault(const Constant(false))();
  BoolColumn get dirty => boolean().withDefault(const Constant(true))();

  @override
  Set<Column> get primaryKey => {id};
}

class Summaries extends Table {
  TextColumn get id => text()();
  TextColumn get projectId => text().nullable()();
  TextColumn get recordingIds => text().withDefault(const Constant('[]'))();
  TextColumn get title => text()();
  // JSON SummaryContent.
  TextColumn get content => text().withDefault(const Constant('{}'))();
  TextColumn get model => text().withDefault(const Constant(''))();
  TextColumn get prompt => text().withDefault(const Constant(''))();
  // JSON list of MemorySuggestion (with status).
  TextColumn get suggestions => text().withDefault(const Constant('[]'))();
  TextColumn get language => text().withDefault(const Constant(''))();
  TextColumn get pendingActions => text().withDefault(const Constant('[]'))();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();
  BoolColumn get deleted => boolean().withDefault(const Constant(false))();
  BoolColumn get dirty => boolean().withDefault(const Constant(true))();

  @override
  Set<Column> get primaryKey => {id};
}

// One independently synced translation per (summary id, language code).
class SummaryTranslations extends Table {
  TextColumn get id => text()();
  TextColumn get summaryId => text()();
  TextColumn get language => text()();
  TextColumn get sourceHash => text()();
  TextColumn get content => text()();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();
  BoolColumn get deleted => boolean().withDefault(const Constant(false))();
  BoolColumn get dirty => boolean().withDefault(const Constant(true))();

  @override
  Set<Column> get primaryKey => {id};
}

// Only the encrypted capability is replicated. Access requires device approval.
class SummaryShares extends Table {
  TextColumn get id => text()();
  TextColumn get summaryId => text()();
  TextColumn get language => text()();
  TextColumn get payload => text()();
  IntColumn get revision => integer()();
  IntColumn get expiresAt => integer()();
  BoolColumn get protected => boolean()();
  BoolColumn get revoking => boolean().withDefault(const Constant(false))();
  IntColumn get updatedAt => integer()();
  BoolColumn get deleted => boolean().withDefault(const Constant(false))();
  BoolColumn get dirty => boolean().withDefault(const Constant(true))();

  @override
  Set<Column> get primaryKey => {id};
}

class ActionItems extends Table {
  TextColumn get id => text()();
  TextColumn get projectId => text().nullable()();
  TextColumn get summaryId => text().nullable()();
  TextColumn get body => text()();
  TextColumn get owner => text().withDefault(const Constant(''))();
  TextColumn get due => text().withDefault(const Constant(''))();
  BoolColumn get done => boolean().withDefault(const Constant(false))();
  IntColumn get createdAt => integer()();
  IntColumn get updatedAt => integer()();
  BoolColumn get deleted => boolean().withDefault(const Constant(false))();
  BoolColumn get dirty => boolean().withDefault(const Constant(true))();

  @override
  Set<Column> get primaryKey => {id};
}

// One row per portable setting. Resetting a preference writes its default value.
class SyncedSettings extends Table {
  TextColumn get id => text()();
  TextColumn get value => text()();
  IntColumn get updatedAt => integer()();
  BoolColumn get dirty => boolean().withDefault(const Constant(true))();

  @override
  Set<Column> get primaryKey => {id};
}

// A named person is independent of any recording's temporary speaker labels.
// Merged IDs still resolve for samples left on another device.
class VoiceProfiles extends Table {
  TextColumn get id => text()();
  TextColumn get profile => text()();
  TextColumn get mergedInto => text().withDefault(const Constant(''))();
  IntColumn get updatedAt => integer()();
  BoolColumn get deleted => boolean().withDefault(const Constant(false))();
  BoolColumn get dirty => boolean().withDefault(const Constant(true))();

  @override
  Set<Column> get primaryKey => {id};
}

// Opt-in sync only. Each sealed sample has its own permanent deletion marker.
// Unsynced samples live in LocalKv and never enter the replication queue.
class EncryptedVoices extends Table {
  TextColumn get id => text()();
  TextColumn get payload => text()();
  IntColumn get updatedAt => integer()();
  BoolColumn get deleted => boolean().withDefault(const Constant(false))();
  BoolColumn get dirty => boolean().withDefault(const Constant(true))();

  @override
  Set<Column> get primaryKey => {id};
}

// Device-local key/value store (sync cursors, preferences). Never synced.
class LocalKv extends Table {
  TextColumn get key => text()();
  TextColumn get value => text()();

  @override
  Set<Column> get primaryKey => {key};
}

// Recording audio on the web, where there are no files. Never synced.
class AudioChunks extends Table {
  TextColumn get recordingId => text()();
  IntColumn get seq => integer()();
  BlobColumn get data => blob()();

  @override
  Set<Column> get primaryKey => {recordingId, seq};
}

@DriftDatabase(
  tables: [
    Projects,
    MemoryRevisions,
    Recordings,
    RecordingNotes,
    Transcripts,
    Summaries,
    SummaryEdits,
    SummaryTranslations,
    SummaryShares,
    ActionItems,
    SyncedSettings,
    VoiceProfiles,
    EncryptedVoices,
    LocalKv,
    AudioChunks,
  ],
)
class AppDatabase extends _$AppDatabase {
  static const originalName = 'meeting_summary';
  final String name;

  AppDatabase([QueryExecutor? executor, this.name = originalName])
    : super(executor ??
          driftDatabase(
            name: name,
            web: DriftWebOptions(sqlite3Wasm: Uri.parse('sqlite3.wasm'), driftWorker: Uri.parse('drift_worker.js')),
          ));

  @override
  int get schemaVersion => 7;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onUpgrade: (m, from, to) async {
      if (from < 2) await m.createTable(audioChunks);
      if (from < 3) await m.addColumn(recordings, recordings.refineError);
      if (from < 4) await m.createTable(syncedSettings);
      if (from < 5) {
        await m.createTable(voiceProfiles);
        await m.createTable(encryptedVoices);
      }
      if (from < 6) {
        final columns = await customSelect('PRAGMA table_info(summaries)').get();
        if (columns.isEmpty) {
          await m.createTable(summaries);
        } else {
          await m.addColumn(summaries, summaries.language);
          await m.addColumn(summaries, summaries.pendingActions);
        }
        await m.createTable(summaryTranslations);
        await m.createTable(summaryShares);
      }
      if (from < 7) {
        await m.createTable(recordingNotes);
        await m.createTable(summaryEdits);
      }
    },
  );
}

import 'dart:convert';

import 'package:drift/drift.dart';

import '../audio/voice_matching.dart';
import '../core/models.dart';
import '../core/voice.dart';
import '../l10n/l10n.dart';
import 'database.dart';
import 'repo.dart';
import 'voice_store.dart';

/// Pending matches contain only local sample IDs. Changing the transcript or
/// moving the recording invalidates stale recommendations.
class VoiceHints {
  const VoiceHints({this.samples = const {}, this.projectId, this.version = 0, this.failed = false});
  final Map<int, String> samples;
  final int version;
  final String? projectId;
  final bool failed;

  static VoiceHints decode(String? raw) {
    if (raw == null) return const VoiceHints();
    final data = jsonDecode(raw) as Map<String, dynamic>;
    return VoiceHints(
      samples: (data['samples'] as Map).map((key, value) => MapEntry(int.parse(key), value as String)),
      projectId: data['projectId'] as String?,
      version: data['version'] as int,
      failed: data['failed'] == true,
    );
  }

  bool applies(Transcript t, Recording r) => t.kind == 'refined' && r.projectId == projectId && t.updatedAt == version;
}

extension VoiceAssignments on Repo {
  Stream<String?> watchLocalValue(String key) =>
      (db.select(db.localKv)..where((k) => k.key.equals(key))).watchSingleOrNull().map((row) => row?.value).distinct();

  Future<void> saveHints(Transcript t, String? projectId, Map<int, String> samples, {bool failed = false}) async {
    final key = 'voice:hints:${t.recordingId}';
    if (samples.isEmpty && !failed) {
      await (db.delete(db.localKv)..where((k) => k.key.equals(key))).go();
      return;
    }
    await setKv(
      key,
      jsonEncode({
        'projectId': projectId,
        'version': t.updatedAt,
        'failed': failed,
        'samples': samples.map((k, v) => MapEntry(k.toString(), v)),
      }),
    );
  }

  /// Local re-matching can take several seconds. Never overwrite a concurrent
  /// edit, project move or replacement transcript while publishing the result.
  Future<void> matchRemaining({
    required Recording recordingSnapshot,
    required Transcript transcript,
    required List<Segment> segments,
    required Future<Map<int, String>> Function() identify,
  }) => db.transaction(() async {
    final rec = await recording(recordingSnapshot.id);
    final current = await bestTranscript(recordingSnapshot.id);
    if (rec == null ||
        rec.deleted ||
        rec.audioPath == null ||
        rec.audioPath != recordingSnapshot.audioPath ||
        rec.projectId != recordingSnapshot.projectId ||
        current == null ||
        current.kind != 'refined' ||
        current.id != transcript.id ||
        current.updatedAt != transcript.updatedAt ||
        current.segments != transcript.segments) {
      throw StateError(tr('The recording changed. Reopen the speaker and try again.'));
    }
    final hints = await identify();
    final encoded = Segment.encodeList(segments);
    if (encoded != current.segments) {
      await updateTranscript(current.id, TranscriptsCompanion(segments: Value(encoded)));
    }
    await saveHints((await bestTranscript(rec.id))!, rec.projectId, hints);
  });

  Future<void> assignVoice({
    required Transcript transcript,
    required List<Segment> segments,
    required int group,
    required String? projectId,
    required VoicePerson? person,
    required bool newPerson,
    required bool join,
    VoiceSample? sample,
  }) => db.transaction(() async {
    final current = await (db.select(db.transcripts)..where((t) => t.id.equals(transcript.id))).getSingleOrNull();
    final rec = await recording(transcript.recordingId);
    if (current == null ||
        current.deleted ||
        current.segments != transcript.segments ||
        rec == null ||
        rec.deleted ||
        rec.projectId != projectId ||
        (sample != null && rec.audioPath == null)) {
      throw StateError(tr('The recording changed. Reopen the speaker and try again.'));
    }
    final lib = await voices();
    final turns = segments.where((s) => s.speakerGroup == group).toList();
    // A correction invalidates only examples learned from these turns.
    // Keep manual enrollments and samples from all other recordings.
    final invalid = {
      for (final sample in learnedFromTurns(lib, rec.id, turns))
        if (sample.personId != person?.id) sample.id,
    };
    if (invalid.isNotEmpty) await deleteVoiceSamples(invalid);
    if (person != null) {
      final p = newPerson ? person : lib.person(person.id);
      if (p == null || p.id != person.id) {
        throw StateError(tr('This person was removed or merged. Open the list again.'));
      }
      if (newPerson || (join && projectId != null && !p.projects.contains(projectId))) {
        await savePerson(join && projectId != null ? p.copyWith(projects: {...p.projects, projectId}) : p);
      }
      if (sample != null &&
          !lib.samples.any(
            (s) =>
                s.personId == p.id &&
                s.recordingId == sample.recordingId &&
                s.startMs == sample.startMs &&
                s.endMs == sample.endMs,
          )) {
        await addVoiceSample(sample);
      }
    }
    for (final seg in turns) {
      seg.personId = person?.id;
      seg.automatic = false;
      seg.rejected = person == null;
    }
    await updateTranscript(current.id, TranscriptsCompanion(segments: Value(Segment.encodeList(segments))));
    if (current.kind == 'refined') {
      final hints = VoiceHints.decode(await kv('voice:hints:${rec.id}'));
      if (hints.applies(current, rec)) {
        await saveHints(
          (await bestTranscript(rec.id))!,
          projectId,
          {...hints.samples}..remove(group),
          failed: hints.failed,
        );
      }
    }
  });
}

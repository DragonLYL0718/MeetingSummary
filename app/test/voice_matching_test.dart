import 'dart:async';
import 'dart:math';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_summary/ai/gemini_client.dart';
import 'package:meeting_summary/ai/refiner.dart';
import 'package:meeting_summary/audio/audio_store.dart';
import 'package:meeting_summary/audio/audio_store_web.dart';
import 'package:meeting_summary/audio/voice_encoder.dart';
import 'package:meeting_summary/audio/voice_matching.dart';
import 'package:meeting_summary/audio/wav.dart';
import 'package:meeting_summary/core/models.dart';
import 'package:meeting_summary/core/voice.dart';
import 'package:meeting_summary/data/database.dart';
import 'package:meeting_summary/data/repo.dart';
import 'package:meeting_summary/data/voice_assignments.dart';
import 'package:meeting_summary/data/voice_store.dart';
import 'package:meeting_summary/state/services.dart';
import 'package:meeting_summary/state/voices.dart';
import 'package:meeting_summary/ui/speaker_dialog.dart';
import 'package:meeting_summary/ui/theme.dart';
import 'package:meeting_summary/ui/widgets.dart';

const a = VoicePerson(id: 'a', name: 'Sky', projects: {'x'});
const b = VoicePerson(id: 'b', name: 'Sky', projects: {'y'}, global: true);
const c = VoicePerson(id: 'c', name: 'Another', projects: {'x'});
const probe = [1.0, 0.0];

VoiceSample sample(String person, double score, {String? id, String model = voiceModelId}) => VoiceSample(
  id: id ?? person,
  personId: person,
  model: model,
  createdAt: 1,
  vector: [score, sqrt(1 - score * score)],
);

Segment turn(int index, {int? group, String? id}) => Segment(
  startMs: index * 4000,
  endMs: index * 4000 + 3800,
  speaker: 'spk:0',
  speakerGroup: group,
  personId: id,
  text: 'Example',
);

Uint8List tone(int ms) {
  final pcm = Int16List(ms * 16);
  for (var i = 0; i < pcm.length; i++) {
    pcm[i] = (sin(i * 0.1) * 5000).round();
  }
  return pcm.buffer.asUint8List();
}

void main() {
  test('project priority, global fallback, ambiguity and incompatible vectors', () {
    VoiceMatch? match(List<VoiceSample> samples, {String? project = 'x'}) =>
        matchVoice(VoiceLibrary(people: const [a, b, c], samples: samples), voiceModelId, [probe], project);
    expect(match([sample('a', 0.85), sample('a', 0.84, id: 'a2'), sample('b', 0.99)])!.person.id, 'a');
    expect(match([sample('a', 0.35), sample('b', 0.91)])!.person.id, 'b');
    expect(match([sample('a', 0.99), sample('b', 0.8)], project: null)!.person.id, 'b');
    expect(match([sample('a', 0.99)], project: 'y'), isNull);
    expect(match([sample('a', 0.81), sample('c', 0.82)]), isNull);
    expect(match([sample('a', 0.61)])!.strong, isFalse);
    expect(match([sample('a', 0.93, model: 'earlier')]), isNull);
    expect(match([sample('b', 0.59)]), isNull);
    expect(cosine([0], [1]), -1);
    expect(cosine([1, 2], [1]), -1);
    expect(cosine([double.nan], [1]), -1);
  });

  test('quiet, clipped, short and overlapping speech never become reference clips', () {
    expect(usableAudio(Uint8List(5000 * bytesPerMs)), isFalse);
    expect(usableAudio(tone(1000)), isFalse);
    expect(usableAudio(tone(3000)), isTrue);
    final clipped = Int16List(48000)..fillRange(0, 48000, 32767);
    expect(usableAudio(clipped.buffer.asUint8List()), isFalse);
    final turns = [turn(0, group: 1), turn(0, group: 2), turn(1, group: 1)];
    expect(voiceClips(turns, 1, 8000), [(startMs: 4100, endMs: 7700)]);
    expect(voiceClips(turns, 1, 4400), isEmpty);
  });

  test('a resumed chunk cannot inherit a raw speaker ID from an earlier chunk or project', () async {
    final client = GeminiClient(
      'test',
      client: MockClient(
        (_) async => http.Response(
          '{"steps":[{"content":[{"type":"text","text":"voice","annotations":[{"type":"word_info",'
          '"text":"voice","start_offset":0,"end_offset":3,"speaker":"spk:0"}]}]}]}',
          200,
        ),
      ),
    );
    addTearDown(client.close);
    final earlier = turn(0);
    expect(segmentSpeaker(earlier, {'spk:0': 'Legacy'}, {}), 'Legacy');
    final out = await Refiner(
      client,
      model: 'test',
    ).refine(Uint8List(304000 * bytesPerMs), inline: true, completed: 1, previous: [earlier]);
    expect(out.map((s) => s.speakerGroup), [0, 1]);
    expect(segmentSpeaker(out.last, {'spk:0': 'Legacy'}, {}), 'Speaker 2');
    expect(Segment.decodeList(Segment.encodeList(out)).last.speakerGroup, 1);
  });

  test('a user decision survives renumbering but not ambiguous overlap', () {
    final next = [turn(0, group: 7), turn(1, group: 7)];
    restoreReviewedSpeakers([turn(0, id: 'a'), turn(1, id: 'b')], next);
    expect(next.every((s) => s.personId == null), isTrue);
    restoreReviewedSpeakers([turn(0, id: 'a'), turn(1, id: 'a')], next);
    expect(next.every((s) => s.personId == 'a'), isTrue);
    final original = [turn(0), turn(1), turn(80)];
    scopeLegacySpeaker(original, original.first);
    expect(original.map((s) => s.speakerGroup), [0, 0, null]);
  });

  late Repo repo;
  late VoiceService service;
  late int encodings;
  setUp(() async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    repo = Repo(db, createAudioStore(db));
    encodings = 0;
    service = VoiceService(repo, (pcm) async {
      encodings++;
      return probe;
    });
  });

  test('recognition is opt-in and revalidates the library before publishing', () async {
    await repo.savePerson(a);
    await repo.addVoiceSample(sample('a', 1));
    final turns = [for (var i = 0; i < 6; i++) turn(i, group: 0)];
    Future<Probes> analyze() => service.analyze(turns, tone(24000), stopped: () => false);
    expect(await analyze(), isEmpty);
    expect(encodings, 0);
    await service.saveOptions(const VoiceOptions(enabled: true));
    final probes = await analyze();
    expect(encodings, 3);
    expect(await service.apply(probes, turns, 'y'), isEmpty);
    expect(turns.first.personId, isNull);
    await repo.deleteVoiceSamples({'a'});
    expect(await service.apply(probes, turns, 'x'), isEmpty);
    expect(turns.first.personId, isNull);
    await repo.addVoiceSample(sample('a', 0.91, id: 'later'));
    await service.apply(probes, turns, 'x');
    expect(turns.every((s) => s.personId == 'a' && s.automatic), isTrue);
    expect((await repo.voices()).samples, hasLength(1));
  });

  test('first refinement respects reviewed live turns and keeps the live transcript', () async {
    await repo.insertRecording(
      RecordingsCompanion.insert(
        id: 'first',
        title: 'Meeting',
        startedAt: 1,
        createdAt: 1,
        updatedAt: 1,
        projectId: const Value('x'),
        audioPath: const Value('db:first'),
      ),
    );
    final live = Segment.encodeList([turn(0, group: 0, id: a.id), turn(1, group: 1)..rejected = true]);
    await repo.saveTranscript(
      id: 'live',
      recordingId: 'first',
      kind: 'live',
      model: 'test',
      segments: live,
      plainText: 'Original',
    );
    await repo.savePerson(a);
    await repo.savePerson(c);
    await repo.addVoiceSample(sample(c.id, 1));
    await service.saveOptions(const VoiceOptions(enabled: true));
    final refined = [turn(0, group: 2), turn(1, group: 0), turn(2, group: 1)];
    final probes = await service.analyze(refined, tone(12000), stopped: () => false);
    await repo.finishRefinement(
      recordingId: 'first',
      audioPath: 'db:first',
      model: 'test',
      segments: refined,
      identify: (projectId) => service.apply(probes, refined, projectId),
    );
    final versions = await repo.watchTranscripts('first').first;
    expect(versions.singleWhere((t) => t.kind == 'live').segments, live);
    final saved = Segment.decodeList(versions.singleWhere((t) => t.kind == 'refined').segments);
    expect(saved.map((s) => s.personId), [a.id, null, c.id]);
    expect(saved.map((s) => s.automatic), [false, false, true]);
    expect(saved[1].rejected, isTrue);
  });

  Future<Transcript> oldMeeting(List<Segment> turns) async {
    final duration = 4000 * turns.length;
    await repo.insertRecording(
      RecordingsCompanion.insert(
        id: 'old',
        title: 'Meeting',
        startedAt: 1,
        createdAt: 1,
        updatedAt: 1,
        endedAt: Value(duration),
        durationMs: Value(duration),
        projectId: const Value('x'),
        audioPath: const Value('db:old'),
      ),
    );
    final sink = await repo.audio.create('old');
    await sink.add(tone(duration));
    await sink.close();
    await repo.finishRefinement(recordingId: 'old', audioPath: 'db:old', model: 'test', segments: turns);
    await service.saveOptions(const VoiceOptions(enabled: true));
    return (await repo.bestTranscript('old'))!;
  }

  test('local rematch of an older transcript keeps prior decisions and rejects a stale result', () async {
    await repo.savePerson(a);
    await repo.addVoiceSample(sample('a', 1));
    final original = await oldMeeting([turn(0), turn(1, group: 1, id: 'c'), turn(2, group: 2)..rejected = true]);
    final r = (await repo.recording('old'))!;
    expect(await service.matchRemaining(r, original, stopped: () => false), isTrue);
    expect(encodings, 1);
    final saved = (await repo.bestTranscript('old'))!;
    expect(saved.plainText, original.plainText);
    final turns = Segment.decodeList(saved.segments);
    expect(turns.map((s) => s.personId), ['a', 'c', null]);
    expect(turns.first.automatic, isTrue);
    expect(turns.last.rejected, isTrue);
    expect(await service.matchRemaining(r, saved, stopped: () => false), isFalse);
    expect(encodings, 1);
    await expectLater(service.matchRemaining(r, original, stopped: () => false), throwsStateError);
  });

  testWidgets('a narrow speaker dialog previews a retained clip and saves one sample for the selected group', (
    tester,
  ) async {
    final t = await oldMeeting([turn(0), turn(1)]);
    final rec = (await repo.recording('old'))!;
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 810);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          dbProvider.overrideWithValue(repo.db),
          repoProvider.overrideWithValue(repo),
          audioStoreProvider.overrideWithValue(repo.audio),
          voiceServiceProvider.overrideWithValue(service),
        ],
        child: MaterialApp(
          theme: buildTheme(Brightness.light),
          home: Scaffold(
            body: Builder(
              builder: (context) => Btn(
                'Open',
                onPressed: () => showAppDialog<void>(
                  context,
                  (_) => SpeakerDialog(
                    recording: rec,
                    transcript: t,
                    index: 1,
                    hasAudio: true,
                    initial: null,
                    suggestion: false,
                    legacyName: null,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Play sample'), findsOneWidget);
    expect(find.byTooltip('Next sample'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Chris');
    await tester.tap(find.text('Save this voiceprint'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.byType(SpeakerDialog), findsNothing);
    final lib = await repo.voices();
    expect(lib.people.single.name, 'Chris');
    expect(lib.people.single.projects, {'x'});
    expect(lib.people.single.global, isFalse);
    expect(lib.samples.single.startMs, 4100);
    expect(lib.samples.single.recordingId, rec.id);
    final turns = Segment.decodeList((await repo.bestTranscript('old'))!.segments);
    expect(turns.every((s) => s.personId == lib.people.single.id && !s.automatic), isTrue);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  test('a tentative match stays local until confirmed and never leaks into a summary', () async {
    await repo.savePerson(b);
    await repo.addVoiceSample(sample('b', 0.97));
    await service.saveOptions(const VoiceOptions(enabled: true, autoName: false));
    await repo.insertRecording(
      RecordingsCompanion.insert(
        id: 'r',
        title: 'Example',
        startedAt: 1,
        createdAt: 1,
        updatedAt: 1,
        endedAt: const Value(4000),
        projectId: const Value('x'),
        audioPath: const Value('db:r'),
      ),
    );
    final sink = await repo.audio.create('r');
    await sink.add(tone(4000));
    await sink.close();
    final turns = [turn(0, group: 0)];
    final probes = await service.analyze(turns, await repo.audio.readPcm('db:r'), stopped: () => false);
    await repo.finishRefinement(
      recordingId: 'r',
      audioPath: 'db:r',
      model: 'test',
      segments: turns,
      identify: (id) => service.apply(probes, turns, id),
    );
    final t = (await repo.bestTranscript('r'))!;
    expect(t.segments, isNot(contains('pid')));
    expect(t.segments, isNot(contains('vector')));
    final hint = VoiceHints.decode(await repo.kv('voice:hints:r'));
    expect(hint.applies(t, (await repo.recording('r'))!), isTrue);
    expect(hint.samples[0], 'b');
    final container = ProviderContainer(overrides: [repoProvider.overrideWithValue(repo)]);
    addTearDown(container.dispose);
    Future<String> prompt() =>
        container.read(jobsProvider).buildSummaryPrompt(projectId: 'x', recordingIds: ['r'], templateId: 'meeting');
    expect(await prompt(), isNot(contains('Sky:')));
    final v = await service.sampleFromRecording('b', 'r', voiceClips(turns, 0, 4000).single);
    await repo.assignVoice(
      transcript: t,
      segments: turns,
      group: 0,
      projectId: 'x',
      person: b,
      newPerson: false,
      join: true,
      sample: v,
    );
    expect(await prompt(), contains('Sky:'));
    expect((await repo.voices()).person('b')!.projects, contains('x'));
    expect((await repo.voices()).samples, hasLength(2));
    expect(await repo.kv('voice:hints:r'), isNull);
    final confirmed = (await repo.bestTranscript('r'))!;
    expect(confirmed.dirty, isTrue);
    expect(Segment.decodeList(confirmed.segments).single.automatic, isFalse);
    await expectLater(
      repo.assignVoice(
        transcript: t,
        segments: turns,
        group: 0,
        projectId: 'x',
        person: null,
        newPerson: false,
        join: false,
      ),
      throwsStateError,
    );
    await repo.deleteVoiceSamples({v.id});
    expect(await prompt(), contains('Sky:'));
  });

  test('live estimates expire on silence and ignore late responses after pause', () async {
    final pending = Completer<List<double>>();
    var calls = 0;
    final container = ProviderContainer(
      overrides: [
        voiceOptionsProvider.overrideWith((_) => Stream.value(const VoiceOptions(enabled: true))),
        voiceLibraryProvider.overrideWith(
          (_) => Stream.value(VoiceLibrary(people: const [a], samples: [sample('a', 1)])),
        ),
        voiceServiceProvider.overrideWithValue(VoiceService(repo, (_) async => ++calls == 1 ? probe : pending.future)),
      ],
    );
    addTearDown(container.dispose);
    container.listen(liveVoiceProvider, (_, _) {});
    await container.read(voiceOptionsProvider.future);
    await container.read(voiceLibraryProvider.future);
    final ctl = container.read(liveVoiceProvider.notifier);
    ctl.add(tone(3000), 'x');
    await Future<void>.delayed(Duration.zero);
    expect(container.read(liveVoiceProvider), 'Sky');
    ctl.add(Uint8List(3000 * bytesPerMs), 'x');
    expect(container.read(liveVoiceProvider), isNull);
    ctl.add(tone(3000), 'x');
    ctl.reset();
    pending.complete(probe);
    await Future<void>.delayed(Duration.zero);
    expect(container.read(liveVoiceProvider), isNull);
  });
}

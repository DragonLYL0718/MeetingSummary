import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../ai/refiner.dart';
import '../../audio/audio_store.dart';
import '../../core/format.dart';
import '../../core/models.dart';
import '../../core/voice.dart';
import '../../data/database.dart';
import '../../data/repo.dart';
import '../../l10n/l10n.dart';
import '../../settings/settings.dart';
import '../../state/services.dart';
import '../../state/summary_jobs.dart';
import '../../state/voices.dart';
import '../common.dart';
import '../player.dart';
import '../refine_panel.dart';
import '../speaker_dialog.dart';
import '../theme.dart';
import '../voice_settings.dart';
import '../widgets.dart';
import 'summary.dart';

class RecordingDetailPage extends ConsumerStatefulWidget {
  const RecordingDetailPage({super.key, required this.recordingId});
  final String recordingId;

  @override
  ConsumerState<RecordingDetailPage> createState() => _RecordingDetailPageState();
}

class _RecordingDetailPageState extends ConsumerState<RecordingDetailPage> {
  String? version; // transcript id
  Playback? _playback;
  bool _matching = false;
  bool _learning = false;
  bool _cancelLearning = false;
  bool get _voiceBusy => _matching || _learning;

  /// One player per audio file; dropped when the audio is gone.
  Playback? _playbackFor(String? audioRef) {
    if (_playback?.audioRef != audioRef) {
      _playback?.dispose();
      _playback = audioRef == null ? null : Playback(ref.read(audioStoreProvider), audioRef);
    }
    return _playback;
  }

  @override
  void dispose() {
    _playback?.dispose();
    super.dispose();
  }

  Future<void> _refine() async {
    try {
      await ref.read(jobsProvider).refine(widget.recordingId);
      if (mounted) toast(context, tr('Refining finished'));
    } on RefineStopped {
      // The stopped panel shows where to resume, including for automatic jobs.
    } catch (e) {
      if (mounted) toast(context, tr('Refining failed: {0}', [e]));
    }
  }

  Future<void> _matchRemaining(Recording recording, Transcript transcript) async {
    setState(() => _matching = true);
    try {
      final matched = await ref.read(voiceServiceProvider).matchRemaining(recording, transcript, stopped: () => !mounted);
      if (mounted) toast(context, matched ? tr('Speaker matches updated.') : tr('No new speaker matches.'));
    } catch (e) {
      if (mounted) toast(context, e is StateError ? e.message : tr('Could not match speakers.'));
    } finally {
      if (mounted) setState(() => _matching = false);
    }
  }

  Future<void> _learn(Recording recording, Transcript transcript) async {
    if (!await confirmVoiceLearning(context, once: true) || !mounted) return;
    if (_voiceBusy || ref.read(refinementsProvider).containsKey(recording.id)) return;
    setState(() {
      _learning = true;
      _cancelLearning = false;
    });
    try {
      final result = await ref.read(voiceServiceProvider).learnRecording(
        recording,
        transcript,
        stopped: () => !mounted || _cancelLearning || widget.recordingId != recording.id,
      );
      if (!mounted || widget.recordingId != recording.id) return;
      if (result.samples > 0) {
        toast(context, tr('New voiceprints ({0}) · New profiles ({1})', [result.samples, result.people]));
      } else if (!_cancelLearning) {
        toast(context, tr('No suitable new voiceprints found.'));
      }
    } catch (e) {
      if (mounted && !_cancelLearning) toast(context, e is StateError ? e.message : tr('Could not learn voiceprints.'));
    } finally {
      if (mounted) setState(() => _learning = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.c;
    final rec = ref.watch(recordingProvider(widget.recordingId)).value;
    if (rec == null) return const PageFrame(child: SizedBox());
    final transcripts = (ref.watch(transcriptsProvider(widget.recordingId)).value ?? const [])
        .where((t) => t.plainText.trim().isNotEmpty)
        .toList();
    final project = rec.projectId == null ? null : ref.watch(projectProvider(rec.projectId!)).value;
    final names = speakerNames(project);
    final bilingual = ref.watch(settingsProvider.select((s) => s.bilingual));
    final current = transcripts.where((t) => t.id == version).firstOrNull ??
        transcripts.where((t) => t.kind == 'refined').firstOrNull ??
        transcripts.firstOrNull;
    final segs = current == null ? const <Segment>[] : Segment.decodeList(current.segments);
    final voices = ref.watch(voiceLibraryProvider).value ?? const VoiceLibrary();
    final options = ref.watch(voiceOptionsProvider).value;
    final people = voices.names;
    final hints = ref.watch(voiceHintsProvider(rec.id)).value;
    final showHints = options?.enabled == true && current != null && hints?.applies(current, rec) == true;
    final suggestions = <int, VoicePerson>{};
    if (showHints) {
      final samples = {for (final sample in voices.samples) sample.id: sample.personId};
      for (final e in hints!.samples.entries) {
        final p = voices.person(samples[e.value]);
        if (p != null && (p.global || p.projects.contains(rec.projectId))) suggestions[e.key] = p;
      }
    }
    final marks = Mark.decodeList(rec.marks);
    final start = fromMs(rec.startedAt);
    final hasAudio = ref.watch(audioExistsProvider(rec.audioPath)).value ?? false;
    final file = hasAudio ? ref.read(audioStoreProvider).filePath(rec.audioPath!) : null;
    final os = kIsWeb ? null : defaultTargetPlatform;
    final refining = ref.watch(refinementsProvider.select((all) => all.containsKey(rec.id)));
    // A local 'running' row can outlive the process that started the job.
    final showRefinement = refining || rec.refineStatus == 'failed' || rec.refineStatus == 'stopped' ||
        (rec.refineStatus == 'running' && rec.audioPath != null);
    final playback = _playbackFor(hasAudio ? rec.audioPath : null);
    final related = (ref.watch(allSummariesProvider).value ?? const <Summary>[])
        .where((s) => s.projectId == rec.projectId && summarizedIds([s]).contains(rec.id)).toList();
    final hasSummary = related.any((s) => matchesSummary(s, rec.projectId, [rec.id]));
    final job = ref.watch(summaryJobsProvider)[summaryJobKey(rec.projectId, [rec.id])];

    Widget speaker(int index, Segment s) {
      final suggestion = suggestions[s.speakerGroup];
      final person = voices.person(s.personId);
      final label = segmentSpeaker(s, names, people);
      return InkWell(
        onTap: () async {
          if (playback?.playing == true) await playback!.toggle();
          if (!context.mounted) return;
          final profileId = await showAppDialog<String>(context, (_) => SpeakerDialog(
            recording: rec, transcript: current!, index: index, hasAudio: hasAudio,
            initial: person ?? suggestion, suggestion: suggestion != null,
            legacyName: s.speakerGroup == null ? names[s.speaker] : null,
          ), dismissible: false);
          if (context.mounted && profileId != null) await openPage(context, VoicePersonPage(profileId));
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Text(
            suggestion != null
                ? tr('Possibly {0}', [suggestion.name])
                : s.automatic && person != null
                    ? tr('{0} · automatic', [label])
                    : label.isEmpty ? tr('Identify speaker') : label,
            style: TStyle.caption(context).copyWith(color: suggestion == null ? c.brand : c.amber, fontWeight: FontWeight.w600),
          ),
        ),
      );
    }

    Widget line(int index, Segment s, bool playing) => Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Material(
        color: playing ? c.selected : Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: playback == null ? null : () => playback.seek(Duration(milliseconds: s.startMs)),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(10, 8, 10, 8),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(
                width: 64,
                child: Padding(
                  padding: const EdgeInsets.only(top: 3),
                  child: Text(clock(s.startMs), style: TStyle.mono(context, color: playback == null ? null : c.brand)),
                ),
              ),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  if (s.speaker.isNotEmpty || s.speakerGroup != null || (options?.enabled == true && s.endMs > s.startMs))
                    speaker(index, s),
                  if (bilingual || (s.translation ?? '').isEmpty) Text(s.text, style: TStyle.transcript(context)),
                  if ((s.translation ?? '').isNotEmpty)
                    Text(s.translation!, style: bilingual ? TStyle.body(context).copyWith(color: c.text2) : TStyle.transcript(context)),
                ]),
              ),
            ]),
          ),
        ),
      ),
    );

    Widget lines(int current) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final (i, s) in segs.indexed) line(i, s, i == current),
    ]);

    // The line being played: the last one that starts at or before the playhead.
    int currentLine() {
      final p = playback!;
      if (!p.playing && p.position == Duration.zero) return -1;
      final ms = p.position.inMilliseconds;
      return segs.lastIndexWhere((s) => s.startMs <= ms);
    }

    return PageFrame(
      child: PageBody(maxWidth: 900, children: [
        PageHeader(
          back: true,
          kicker: 'RECORDING · ${kickerDate(start)}',
          title: rec.title,
          subtitle: [
            project?.name ?? tr('Unfiled'),
            '${dayDate(start)} ${hm(start)}',
            duration(rec.durationMs),
            hasAudio ? tr('Audio on this device') : (rec.audioStatus == 'deleted' ? tr('Audio deleted') : tr('Audio not on this device')),
          ].join(' · '),
          actions: [
            if (!showRefinement)
              Btn(
                transcripts.isEmpty ? tr('Transcribe') : (rec.refineStatus == 'done' ? tr('Refine again') : tr('Refine transcript')),
                icon: Icons.auto_fix_high,
                onPressed: hasAudio && !_voiceBusy ? _refine : null,
              ),
            Btn(tr('Move to…'), icon: Icons.drive_file_move_outline, onPressed: () async {
              final t = await pickProject(context, ref, title: tr('Move to…'), current: rec.projectId);
              if (t != null) await ref.read(repoProvider).moveRecordings([rec.id], t.id);
            }),
            Btn(job?.running == true ? tr('Generating summary…') : hasSummary ? tr('Summarize again') : tr('Summarize'),
                icon: hasSummary ? Icons.refresh : Icons.auto_awesome, kind: BtnKind.primary, onPressed: () async {
              final sid = await showSummarySheet(context, projectId: rec.projectId, recordingIds: [rec.id]);
              if (sid != null && context.mounted) await openPage(context, SummaryDetailPage(summaryId: sid));
            }),
            PopupMenuButton<String>(
              icon: Icon(Icons.more_horiz, color: c.text2),
              itemBuilder: (_) => [
                PopupMenuItem(value: 'rename', child: Text(tr('Rename'))),
                PopupMenuItem(value: 'copy', child: Text(tr('Copy transcript'))),
                if (file != null && os == TargetPlatform.macOS) PopupMenuItem(value: 'reveal', child: Text(tr('Show audio in Finder'))),
                if (file != null && os == TargetPlatform.windows) PopupMenuItem(value: 'reveal', child: Text(tr('Show audio in Explorer'))),
                if (hasAudio) PopupMenuItem(value: 'deleteAudio', child: Text(tr('Delete audio only'))),
                PopupMenuItem(value: 'delete', child: Text(tr('Delete recording'))),
              ],
              onSelected: (v) async {
                final repo = ref.read(repoProvider);
                switch (v) {
                  case 'rename':
                    final t = await promptText(context, title: tr('Rename'), initial: rec.title);
                    if (t != null && t.trim().isNotEmpty) {
                      await repo.updateRecording(rec.id, RecordingsCompanion(title: Value(t.trim())));
                    }
                  case 'copy':
                    await Clipboard.setData(ClipboardData(
                      text: segs.map((s) => '[${clock(s.startMs)}] ${segmentSpeaker(s, names, people)} ${s.text}'.trim()).join('\n'),
                    ));
                    if (context.mounted) toast(context, tr('Copied'));
                  case 'reveal':
                    os == TargetPlatform.macOS ? await Process.run('open', ['-R', file!]) : await Process.run('explorer', ['/select,', file!]);
                  case 'deleteAudio':
                    final message = transcripts.isEmpty
                        ? tr('There is no transcript. Deleting the audio will prevent playback and transcription of this recording.')
                        : tr('The transcript stays, but you will not be able to play or refine it again.');
                    if (context.mounted && await confirm(context, tr('Delete this audio?'), message)) {
                      await repo.deleteAudio(rec);
                    }
                  case 'delete':
                    if (context.mounted && await confirm(context, tr('Delete "{0}"?', [rec.title]), tr('The transcript and the audio on this device will be deleted.'))) {
                      await repo.deleteRecording(rec.id);
                      if (context.mounted) Navigator.of(context).maybePop();
                    }
                }
              },
            ),
          ],
        ),
        SummaryJobsPanel(include: (job) => job.recordingIds.contains(rec.id)),
        if (related.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 16),
            child: Wrap(spacing: 8, runSpacing: 8, children: [
              for (final s in related)
                Btn(matchesSummary(s, rec.projectId, [rec.id])
                    ? tr('View summary · {0}', [s.title]) : tr('Combined summary · {0}', [s.title]),
                    icon: Icons.article_outlined, dense: true,
                    onPressed: () => openPage(context, SummaryDetailPage(summaryId: s.id))),
            ]),
          ),
        if (showRefinement) ...[
          RefinePanel(recording: rec, project: project, onResume: hasAudio && !_voiceBusy ? _refine : null),
          const SizedBox(height: 16),
        ],
        if (!refining && hasAudio && transcripts.isEmpty && ref.watch(jobsProvider).policyFor(project) == AudioPolicy.none) ...[
          Note(tr('Text-only mode is on. This device keeps the audio until transcription succeeds. To remove it now, choose “Delete audio only” from the menu.')),
          const SizedBox(height: 16),
        ],
        if (playback != null) ...[
          PlayerBar(playback: playback, totalMs: rec.durationMs, marks: [for (final m in marks) m.ms]),
          const SizedBox(height: 18),
        ],
        Row(children: [
          if (transcripts.length > 1)
            Segmented<String>(
              options: [for (final t in transcripts) (t.id, t.kind == 'refined' ? tr('Refined version') : tr('Live version'))],
              value: current!.id,
              onChanged: (v) => setState(() => version = v),
            )
          else
            Text(current == null ? tr('No transcript') : (current.kind == 'refined' ? tr('Refined transcript') : tr('Live transcript')), style: TStyle.heading(context)),
          const Spacer(),
          if (current != null) Text(current.model, style: TStyle.mono(context, size: 11)),
        ]),
        const SizedBox(height: 12),
        if (marks.isNotEmpty) ...[
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final m in marks) Tag('${clock(m.ms)}${m.note.isEmpty ? '' : ' ${m.note}'}', icon: Icons.flag_outlined, tone: Tone.amber),
          ]),
          const SizedBox(height: 12),
        ],
        if (_learning || segs.any((s) => s.speaker.isNotEmpty || s.speakerGroup != null)) ...[
          Wrap(spacing: 10, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
            Text(tr('Tap a speaker to confirm, correct or save their voice.'), style: TStyle.caption(context)),
            if (current?.kind == 'refined' && hasAudio && options?.enabled == true && voices.samples.isNotEmpty)
              Btn(tr('Match unnamed speakers'), dense: true, icon: Icons.person_search_outlined, busy: _matching,
                  onPressed: refining || _voiceBusy ? null : () => _matchRemaining(rec, current!)),
            if (_learning) ...[
              Btn(tr('Learning voiceprints…'), dense: true, busy: true),
              Btn(tr('Cancel'), dense: true, onPressed: _cancelLearning ? null : () => setState(() => _cancelLearning = true)),
            ] else if (current?.kind == 'refined' && hasAudio)
              Btn(tr('Extract and learn voiceprints'), dense: true, icon: Icons.auto_awesome_outlined,
                  onPressed: refining || _voiceBusy || voices.hasLockedVault ? null : () => _learn(rec, current!)),
            Btn(tr('Manage voiceprints'), dense: true, icon: Icons.record_voice_over_outlined,
                onPressed: () => openPage(context, const VoiceSettingsPage())),
          ]),
          if (current?.kind == 'refined' && hasAudio && voices.hasLockedVault)
            Note(tr('Unlock all voiceprints in People and voiceprints to resume learning.'), icon: Icons.lock_outline),
          const SizedBox(height: 10),
        ],
        if (showHints && hints!.failed)
          Note(tr('Speaker recognition failed. The transcript was saved.'), tone: Tone.amber),
        AppCard(
          padding: const EdgeInsets.fromLTRB(10, 14, 10, 8),
          child: segs.isEmpty
              ? EmptyHint(tr('This recording has no transcript'), icon: Icons.notes)
              : playback == null
                  ? lines(-1)
                  : ListenableBuilder(listenable: playback, builder: (_, _) => lines(currentLine())),
        ),
        if (playback != null && segs.isNotEmpty) ...[
          const SizedBox(height: 10),
          Text(tr('Click a line to play from there.'), style: TStyle.caption(context)),
        ],
      ]),
    );
  }
}

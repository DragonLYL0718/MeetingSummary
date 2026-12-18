import 'dart:convert';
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
import '../../data/database.dart';
import '../../l10n/l10n.dart';
import '../../settings/settings.dart';
import '../../state/services.dart';
import '../common.dart';
import '../player.dart';
import '../refine_panel.dart';
import '../theme.dart';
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

  Future<void> _renameSpeaker(Project project, String raw, String current) async {
    final name = await promptText(context, title: tr('Rename speaker'), initial: current, hint: tr('e.g. Prof. Wang'));
    if (name == null) return;
    final map = speakerNames(project).map((k, v) => MapEntry(k, v));
    name.trim().isEmpty ? map.remove(raw) : map[raw] = name.trim();
    await ref.read(repoProvider).updateProject(project.id, ProjectsCompanion(speakers: Value(jsonEncode(map))));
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

    Widget line(Segment s, bool playing) => Padding(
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
                  if (s.speaker.isNotEmpty)
                    InkWell(
                      onTap: project == null ? null : () => _renameSpeaker(project, s.speaker, names[s.speaker] ?? ''),
                      child: Text(
                        speakerLabel(s.speaker, names),
                        style: TStyle.caption(context).copyWith(color: c.brand, fontWeight: FontWeight.w600),
                      ),
                    ),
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
      for (final (i, s) in segs.indexed) line(s, i == current),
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
                onPressed: hasAudio ? _refine : null,
              ),
            Btn(tr('Move to…'), icon: Icons.drive_file_move_outline, onPressed: () async {
              final t = await pickProject(context, ref, title: tr('Move to…'), current: rec.projectId);
              if (t != null) await ref.read(repoProvider).moveRecordings([rec.id], t.id);
            }),
            Btn(tr('Summarize'), icon: Icons.auto_awesome, kind: BtnKind.primary, onPressed: () async {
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
                      text: segs.map((s) => '[${clock(s.startMs)}] ${speakerLabel(s.speaker, names)} ${s.text}'.trim()).join('\n'),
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
        if (showRefinement) ...[
          RefinePanel(recording: rec, project: project, onResume: hasAudio ? _refine : null),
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
        if (project != null && segs.any((s) => s.speaker.isNotEmpty)) ...[
          const SizedBox(height: 4),
          Text(tr('Tap a speaker name to rename it; the project remembers.'), style: TStyle.caption(context)),
        ],
      ]),
    );
  }
}

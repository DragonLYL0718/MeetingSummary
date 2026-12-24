import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/format.dart';
import '../../core/models.dart';
import '../../data/database.dart';
import '../../data/repo.dart';
import '../../l10n/l10n.dart';
import '../../state/services.dart';
import '../../state/summary_jobs.dart';
import '../add_todo.dart';
import '../common.dart';
import '../import_audio.dart';
import '../shell.dart';
import '../theme.dart';
import '../widgets.dart';
import 'home.dart';
import 'project_settings.dart';
import 'recording_detail.dart';
import 'summary.dart';

class ProjectPage extends ConsumerStatefulWidget {
  const ProjectPage({super.key, required this.projectId});
  final String projectId;

  @override
  ConsumerState<ProjectPage> createState() => _ProjectPageState();
}

class _ProjectPageState extends ConsumerState<ProjectPage> {
  String tab = 'rec';

  @override
  Widget build(BuildContext context) {
    final project = ref.watch(projectProvider(widget.projectId)).value;
    if (project == null) return const PageFrame(child: SizedBox());
    final recs = ref.watch(projectRecordingsProvider(widget.projectId)).value ?? const [];
    final summaries = ref.watch(projectSummariesProvider(widget.projectId)).value ?? const [];
    final todos = ref.watch(projectTodosProvider(widget.projectId)).value ?? const [];
    final used = summarizedIds(summaries);

    return PageFrame(
      child: RecordingSelection(
        projectId: widget.projectId,
        builder: (sel) => PageBody(bottom: 140, children: [
          PageHeader(
            back: !context.isDesktop,
            kicker: 'PROJECT · SINCE ${kickerMonth(fromMs(project.createdAt))}',
            title: project.name,
            subtitle: project.description.isEmpty ? null : project.description,
            actions: [
              Btn(tr('Project settings'), icon: Icons.tune_rounded, onPressed: () => openPage(context, ProjectSettingsPage(projectId: project.id))),
              Btn(tr('Import audio file'), icon: Icons.upload_outlined, onPressed: () => importAudio(context, ref, projectId: project.id)),
              Btn(tr('Start recording'), icon: Icons.mic_none_rounded, kind: BtnKind.record,
                  onPressed: () => startRecording(context, ref, projectId: project.id)),
            ],
          ),
          Row(children: [
            Expanded(child: Segmented<String>(
              options: [('rec', tr('Recordings {0}', [recs.length])), ('sum', tr('Summaries {0}', [summaries.length])), ('todo', tr('To-dos {0}', [todos.where((t) => !t.done).length]))],
              value: tab,
              onChanged: (v) => setState(() => tab = v),
            )),
            if (tab == 'todo') ...[
              const SizedBox(width: 8),
              AddTodoButton(projectId: project.id, iconOnly: !context.isDesktop),
            ],
            if (tab == 'rec' && recs.isNotEmpty)
              Btn(sel.selected.isEmpty ? tr('Select') : tr('Select all'), kind: BtnKind.ghost, dense: true,
                  onPressed: () => sel.selectAll(recs.map((r) => r.id))),
          ]),
          const SizedBox(height: 16),
          SummaryJobsPanel(include: (job) => job.projectId == widget.projectId),
          if (tab == 'rec') ...[
            if (recs.isEmpty) EmptyHint(tr('No recordings in this project yet. Tap "Start recording" or "Import audio file" at the top right.'), icon: Icons.mic_none_rounded),
            for (final r in recs)
              RecordingRow(
                rec: r,
                selected: sel.selected.contains(r.id),
                summarized: used.contains(r.id),
                onToggle: (_) => sel.toggle(r.id),
                menu: recordingMenu,
                onTap: () => sel.selected.isNotEmpty
                    ? sel.toggle(r.id)
                    : openPage(context, RecordingDetailPage(recordingId: r.id)),
              ),
          ],
          if (tab == 'sum') ...[
            if (summaries.isEmpty) EmptyHint(tr('Select one or more recordings and tap "Summarize".'), icon: Icons.auto_awesome_outlined),
            for (final s in summaries) SummaryCard(summary: s),
          ],
          if (tab == 'todo') ...[
            if (todos.isEmpty)
              EmptyHint(tr('Add a to-do here or get one from a meeting summary.'), icon: Icons.checklist_rounded)
            else
              AppCard(padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8), child: Column(children: [
                for (final t in todos) TodoTile(t, showProject: false),
              ])),
          ],
          if (tab == 'rec' && recs.isEmpty && context.isDesktop) ...[
            const SizedBox(height: 12),
            NewRecordingCard(projectId: project.id),
          ],
        ]),
      ),
    );
  }
}

class SummaryCard extends StatelessWidget {
  const SummaryCard({super.key, required this.summary});
  final Summary summary;

  @override
  Widget build(BuildContext context) {
    final content = SummaryContent.decode(summary.content);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: AppCard(
        onTap: () => openPage(context, SummaryDetailPage(summaryId: summary.id)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text(summary.title, style: TStyle.heading(context))),
            Text(dayDate(fromMs(summary.createdAt)), style: TStyle.caption(context)),
          ]),
          if (content.tldr.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(content.tldr, maxLines: 2, overflow: TextOverflow.ellipsis, style: TStyle.body(context).copyWith(color: context.c.text2)),
          ],
        ]),
      ),
    );
  }
}

/// Selection state for recording lists, plus the floating glass selection bar.
class RecordingSelection extends ConsumerStatefulWidget {
  const RecordingSelection({super.key, required this.builder, this.projectId});
  final Widget Function(RecordingSelectionState sel) builder;
  final String? projectId;

  @override
  ConsumerState<RecordingSelection> createState() => RecordingSelectionState();
}

class RecordingSelectionState extends ConsumerState<RecordingSelection> {
  final selected = <String>{};

  void toggle(String id) => setState(() => selected.contains(id) ? selected.remove(id) : selected.add(id));
  void selectAll(Iterable<String> ids) => setState(() => selected.addAll(ids));
  void clear() => setState(selected.clear);

  @override
  Widget build(BuildContext context) {
    final c = context.c;
    final recs = (ref.watch(allRecordingsProvider).value ?? const []).where((r) => selected.contains(r.id)).toList();
    final total = recs.fold<int>(0, (a, r) => a + r.durationMs);
    final ids = recs.map((r) => r.id).toList();
    final projectId = widget.projectId ?? recs.firstOrNull?.projectId;
    final hasSummary = selected.isNotEmpty &&
        (ref.watch(allSummariesProvider).value ?? const <Summary>[]).any((s) => matchesSummary(s, projectId, ids));
    final running = selected.isNotEmpty &&
        ref.watch(summaryJobsProvider)[summaryJobKey(projectId, ids)]?.running == true;
    final desktop = context.isDesktop;
    Future<void> move() async {
      final target = await pickProject(context, ref, title: tr('Move {0} recordings to…', [selected.length]));
      if (target == null) return;
      await ref.read(repoProvider).moveRecordings(selected.toList(), target.id);
      clear();
    }

    Future<void> delete() async {
      if (!await confirm(context, tr('Delete {0} recordings?', [selected.length]), tr('Their transcripts and the audio on this device will be deleted.'))) return;
      final repo = ref.read(repoProvider);
      for (final id in selected.toList()) {
        await repo.deleteRecording(id);
      }
      clear();
    }

    return Stack(children: [
      Positioned.fill(child: widget.builder(this)),
      if (selected.isNotEmpty)
        Positioned(
          left: 0,
          right: 0,
          bottom: desktop ? 24 : 96,
          child: Center(
            child: Glass(
              radius: 999,
              strong: true,
              padding: const EdgeInsets.fromLTRB(8, 6, 6, 6),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                IconButton(icon: Icon(Icons.close, size: 18, color: c.text2), onPressed: clear, tooltip: tr('Clear selection')),
                Text(desktop ? tr('{0} selected · {1} total', [selected.length, duration(total)]) : tr('{0} selected', [selected.length]),
                    style: TStyle.bodyStrong(context)),
                const SizedBox(width: 14),
                // Phones get icon buttons so the bar fits.
                if (desktop) ...[
                  Btn(tr('Move to…'), icon: Icons.drive_file_move_outline, onPressed: move),
                  const SizedBox(width: 8),
                  Btn(tr('Delete'), icon: Icons.delete_outline, kind: BtnKind.danger, onPressed: delete),
                ] else ...[
                  CircleIconBtn(Icons.drive_file_move_outline, size: 38, tooltip: tr('Move to…'), onPressed: move),
                  const SizedBox(width: 6),
                  CircleIconBtn(Icons.delete_outline, size: 38, tooltip: tr('Delete'), color: c.record, onPressed: delete),
                ],
                const SizedBox(width: 8),
                Flexible(child: Btn(running ? tr('Generating summary…') : hasSummary ? tr('Summarize again') : tr('Summarize'),
                    icon: hasSummary ? Icons.refresh : Icons.auto_awesome, kind: BtnKind.primary, onPressed: () async {
                  final sid = await showSummarySheet(context, projectId: projectId, recordingIds: ids);
                  if (!context.mounted) return;
                  final job = ref.read(summaryJobsProvider)[summaryJobKey(projectId, ids)];
                  if (sid != null || job?.running == true) clear();
                  if (sid != null) await openPage(context, SummaryDetailPage(summaryId: sid));
                })),
              ]),
            ),
          ),
        ),
    ]);
  }
}

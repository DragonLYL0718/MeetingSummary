import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/format.dart';
import '../../core/models.dart';
import '../../data/database.dart';
import '../../state/services.dart';
import '../common.dart';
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
              Btn('项目设置', icon: Icons.tune_rounded, onPressed: () => openPage(context, ProjectSettingsPage(projectId: project.id))),
              Btn('开始录音', icon: Icons.mic_none_rounded, kind: BtnKind.record,
                  onPressed: () => startRecording(context, ref, projectId: project.id)),
            ],
          ),
          Row(children: [
            Segmented<String>(
              options: [('rec', '录音 ${recs.length}'), ('sum', '总结 ${summaries.length}'), ('todo', '待办 ${todos.where((t) => !t.done).length}')],
              value: tab,
              onChanged: (v) => setState(() => tab = v),
            ),
            const Spacer(),
            if (tab == 'rec' && recs.isNotEmpty)
              Btn(sel.selected.isEmpty ? '多选' : '全选', kind: BtnKind.ghost, dense: true,
                  onPressed: () => sel.selectAll(recs.map((r) => r.id))),
          ]),
          const SizedBox(height: 16),
          if (tab == 'rec') ...[
            if (recs.isEmpty) const EmptyHint('这个项目还没有录音。点右上角「开始录音」。', icon: Icons.mic_none_rounded),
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
            if (summaries.isEmpty) const EmptyHint('选中一段或几段录音，点「生成总结」。', icon: Icons.auto_awesome_outlined),
            for (final s in summaries) SummaryCard(summary: s),
          ],
          if (tab == 'todo') ...[
            if (todos.isEmpty) const EmptyHint('总结里提取的待办会出现在这里。', icon: Icons.checklist_rounded),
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
            Text(cnDate(fromMs(summary.createdAt)), style: TStyle.caption(context)),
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
    return Stack(children: [
      Positioned.fill(child: widget.builder(this)),
      if (selected.isNotEmpty)
        Positioned(
          left: 0,
          right: 0,
          bottom: context.isDesktop ? 24 : 96,
          child: Center(
            child: Glass(
              radius: 999,
              strong: true,
              padding: const EdgeInsets.fromLTRB(8, 6, 6, 6),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                IconButton(icon: Icon(Icons.close, size: 18, color: c.text2), onPressed: clear, tooltip: '取消选择'),
                Text('已选 ${selected.length} 段 · 共 ${duration(total)}', style: TStyle.bodyStrong(context)),
                const SizedBox(width: 14),
                Btn('移动到…', icon: Icons.drive_file_move_outline, onPressed: () async {
                  final target = await pickProject(context, ref, title: '移动 ${selected.length} 段录音到…');
                  if (target == null) return;
                  await ref.read(repoProvider).moveRecordings(selected.toList(), target.id);
                  clear();
                }),
                const SizedBox(width: 8),
                Btn('生成总结', icon: Icons.auto_awesome, kind: BtnKind.primary, onPressed: () async {
                  final ids = recs.map((r) => r.id).toList();
                  final projectId = widget.projectId ?? (recs.isEmpty ? null : recs.first.projectId);
                  final sid = await showSummarySheet(context, projectId: projectId, recordingIds: ids);
                  if (sid != null && context.mounted) {
                    clear();
                    await openPage(context, SummaryDetailPage(summaryId: sid));
                  }
                }),
              ]),
            ),
          ),
        ),
    ]);
  }
}

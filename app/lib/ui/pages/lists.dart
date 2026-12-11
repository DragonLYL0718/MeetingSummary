import 'package:drift/drift.dart' show BooleanExpressionOperators;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/format.dart';
import '../../data/database.dart';
import '../../state/services.dart';
import '../common.dart';
import '../shell.dart';
import '../theme.dart';
import '../widgets.dart';
import 'project.dart';
import 'recording_detail.dart';

/// Phone home: the list of projects.
class ProjectsPage extends ConsumerWidget {
  const ProjectsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.c;
    final projects = ref.watch(projectsProvider).value ?? const [];
    final recs = ref.watch(allRecordingsProvider).value ?? const [];
    final summaries = ref.watch(allSummariesProvider).value ?? const [];
    final unfiled = ref.watch(unfiledProvider).value ?? const [];
    return PageFrame(
      child: PageBody(bottom: 120, children: [
        PageHeader(
          kicker: kickerDate(DateTime.now()),
          title: '项目',
          actions: [
            CircleIconBtn(Icons.search, tooltip: '搜索', onPressed: () => openPage(context, const SearchPage(query: '', standalone: true))),
            CircleIconBtn(Icons.add, tooltip: '新建项目', onPressed: () async {
              final id = await createProjectDialog(context, ref);
              if (id != null && context.mounted) await openPage(context, ProjectPage(projectId: id));
            }),
          ],
        ),
        if (unfiled.isNotEmpty) ...[
          AppCard(
            color: c.amberSoft,
            padding: const EdgeInsets.all(16),
            onTap: () => ref.read(sectionProvider.notifier).go(const Section(SectionKind.unfiled)),
            child: Row(children: [
              Icon(Icons.inbox_outlined, color: c.amber),
              const SizedBox(width: 12),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text('未归档 ${unfiled.length} 段录音', style: TStyle.bodyStrong(context)),
                  Text('点开逐条放进项目', style: TStyle.caption(context)),
                ]),
              ),
              Icon(Icons.chevron_right, color: c.text3),
            ]),
          ),
          const SizedBox(height: 12),
        ],
        if (projects.isEmpty) const EmptyHint('还没有项目。点右上角 + 新建一个。', icon: Icons.folder_outlined),
        for (final p in projects) ...[
          AppCard(
            padding: const EdgeInsets.all(16),
            onTap: () => openPage(context, ProjectPage(projectId: p.id)),
            child: Row(children: [
              Container(
                width: 40,
                height: 40,
                decoration: BoxDecoration(color: c.project(p.color).withValues(alpha: 0.2), borderRadius: BorderRadius.circular(12)),
                child: Icon(Icons.folder_outlined, color: c.project(p.color), size: 20),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(p.name, style: TStyle.heading(context)),
                  Text(
                    '${recs.where((r) => r.projectId == p.id).length} 段录音 · '
                    '${summaries.where((s) => s.projectId == p.id).length} 份总结 · ${relativeDay(fromMs(p.updatedAt))}',
                    style: TStyle.caption(context),
                  ),
                ]),
              ),
              Icon(Icons.chevron_right, color: c.text3),
            ]),
          ),
          const SizedBox(height: 10),
        ],
      ]),
    );
  }
}

class UnfiledPage extends ConsumerWidget {
  const UnfiledPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final recs = ref.watch(unfiledProvider).value ?? const [];
    return PageFrame(
      child: RecordingSelection(
        builder: (sel) => PageBody(bottom: 160, children: [
          const PageHeader(
            kicker: 'INBOX',
            title: '未归档',
            subtitle: '在首页开始、没选项目的录音放在这里。选中后可以移动到项目，或者直接生成总结。',
          ),
          if (recs.isEmpty) const EmptyHint('都整理好了'),
          for (final r in recs)
            RecordingRow(
              rec: r,
              selected: sel.selected.contains(r.id),
              onToggle: (_) => sel.toggle(r.id),
              menu: recordingMenu,
              onTap: () => sel.selected.isNotEmpty ? sel.toggle(r.id) : openPage(context, RecordingDetailPage(recordingId: r.id)),
            ),
        ]),
      ),
    );
  }
}

class TodosPage extends ConsumerWidget {
  const TodosPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final todos = ref.watch(openTodosProvider).value ?? const [];
    final projects = ref.watch(projectsProvider).value ?? const [];
    final groups = <String?, List<ActionItem>>{};
    for (final t in todos) {
      groups.putIfAbsent(t.projectId, () => []).add(t);
    }
    return PageFrame(
      child: PageBody(bottom: 120, children: [
        PageHeader(kicker: 'ACTION ITEMS', title: '待办', subtitle: '${todos.length} 项未完成，来自各个总结。'),
        if (todos.isEmpty) const EmptyHint('没有待办', icon: Icons.checklist_rounded),
        for (final e in groups.entries) ...[
          SectionHeader(projects.where((p) => p.id == e.key).firstOrNull?.name ?? '未归档', count: e.value.length),
          AppCard(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            child: Column(children: [for (final t in e.value) TodoTile(t, showProject: false)]),
          ),
          const SizedBox(height: 20),
        ],
      ]),
    );
  }
}

/// Searches recording titles and transcript text.
class SearchPage extends ConsumerStatefulWidget {
  const SearchPage({super.key, required this.query, this.standalone = false});
  final String query;
  final bool standalone;

  @override
  ConsumerState<SearchPage> createState() => _SearchPageState();
}

class _SearchPageState extends ConsumerState<SearchPage> {
  late final ctl = TextEditingController(text: widget.query);
  List<(Recording, String)> hits = [];

  @override
  void initState() {
    super.initState();
    _run(widget.query);
  }

  @override
  void didUpdateWidget(SearchPage old) {
    super.didUpdateWidget(old);
    if (old.query != widget.query) {
      ctl.text = widget.query;
      _run(widget.query);
    }
  }

  Future<void> _run(String q) async {
    final db = ref.read(dbProvider);
    final all = await (db.select(db.recordings)
          ..where((r) => r.deleted.equals(false) & r.endedAt.isNotNull()))
        .get();
    all.sort((a, b) => b.startedAt.compareTo(a.startedAt));
    final needle = q.trim().toLowerCase();
    final out = <(Recording, String)>[];
    if (needle.isEmpty) {
      out.addAll(all.map((r) => (r, '')));
    } else {
      final ts = await (db.select(db.transcripts)..where((t) => t.deleted.equals(false))).get();
      for (final r in all) {
        if (r.title.toLowerCase().contains(needle)) {
          out.add((r, ''));
          continue;
        }
        for (final t in ts.where((t) => t.recordingId == r.id)) {
          final i = t.plainText.toLowerCase().indexOf(needle);
          if (i >= 0) {
            final a = (i - 30).clamp(0, t.plainText.length);
            final b = (i + needle.length + 50).clamp(0, t.plainText.length);
            out.add((r, '…${t.plainText.substring(a, b).replaceAll('\n', ' ')}…'));
            break;
          }
        }
      }
    }
    if (mounted) setState(() => hits = out);
  }

  @override
  Widget build(BuildContext context) {
    return PageFrame(
      child: PageBody(children: [
        PageHeader(kicker: 'SEARCH', title: widget.query.isEmpty ? '全部录音' : '搜索', back: widget.standalone),
        TextField(
          controller: ctl,
          autofocus: widget.standalone,
          decoration: const InputDecoration(hintText: '搜索标题和转录内容', prefixIcon: Icon(Icons.search, size: 18)),
          onSubmitted: _run,
        ),
        const SizedBox(height: 16),
        if (hits.isEmpty) const EmptyHint('没有找到'),
        for (final (r, snippet) in hits) ...[
          RecordingRow(rec: r, showProject: true, menu: recordingMenu, onTap: () => openPage(context, RecordingDetailPage(recordingId: r.id))),
          if (snippet.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Text(snippet, style: TStyle.caption(context)),
            ),
        ],
      ]),
    );
  }
}

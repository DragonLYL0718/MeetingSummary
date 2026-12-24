import 'package:drift/drift.dart' show BooleanExpressionOperators;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/format.dart';
import '../../data/database.dart';
import '../../l10n/l10n.dart';
import '../../state/services.dart';
import '../add_todo.dart';
import '../common.dart';
import '../import_audio.dart';
import '../project_list.dart';
import '../shell.dart';
import '../theme.dart';
import '../widgets.dart';
import 'project.dart';
import 'recording_detail.dart';
import 'summary.dart';

/// Phone home: the list of projects.
class ProjectsPage extends ConsumerWidget {
  const ProjectsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.c;
    final unfiled = ref.watch(unfiledProvider).value ?? const [];
    final header = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      PageHeader(
        kicker: kickerDate(DateTime.now()),
        title: tr('Projects'),
        actions: [
          CircleIconBtn(Icons.upload_outlined, tooltip: tr('Import audio file'), onPressed: () => importAudio(context, ref)),
          CircleIconBtn(Icons.search, tooltip: tr('Search'), onPressed: () => openPage(context, const SearchPage(query: '', standalone: true))),
          CircleIconBtn(Icons.add, tooltip: tr('New project'), onPressed: () async {
            final id = await createProjectDialog(context, ref);
            if (id != null && context.mounted) await openPage(context, ProjectPage(projectId: id));
          }),
        ],
      ),
      const SummaryJobsPanel(),
      const SharedAudioInbox(),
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
                Text(tr('{0} unfiled recordings', [unfiled.length]), style: TStyle.bodyStrong(context)),
                Text(tr('Open to file them into projects'), style: TStyle.caption(context)),
              ]),
            ),
            Icon(Icons.chevron_right, color: c.text3),
          ]),
        ),
        const SizedBox(height: 12),
      ],
      const ProjectListControls(),
      const SizedBox(height: 10),
    ]);
    return PageFrame(
      child: ProjectList(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 120),
        header: header,
        empty: EmptyHint(tr('No projects yet. Tap + at the top right to create one.'), icon: Icons.folder_outlined),
        itemBuilder: (p, activity, star, menu) => Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: AppCard(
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
                    tr('{0} recordings · {1} summaries · {2}', [
                      activity?.recordings ?? 0,
                      activity?.summaries ?? 0,
                      relativeDay(fromMs(activity?.updatedAt ?? p.updatedAt)),
                    ]),
                    style: TStyle.caption(context),
                  ),
                ]),
              ),
              ?star,
              ?menu,
            ]),
          ),
        ),
      ),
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
          PageHeader(
            kicker: 'INBOX',
            title: tr('Unfiled'),
            subtitle: tr('Recordings started from Home without a project land here. Select them to move into a project or summarize directly.'),
            actions: [Btn(tr('Import audio file'), icon: Icons.upload_outlined, onPressed: () => importAudio(context, ref))],
          ),
          SummaryJobsPanel(include: (job) => job.projectId == null),
          const SharedAudioInbox(),
          if (recs.isEmpty) EmptyHint(tr('All sorted')),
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
    final projects = ref.watch(allProjectsProvider).value ?? const [];
    final groups = <String?, List<ActionItem>>{};
    for (final t in todos) {
      groups.putIfAbsent(t.projectId, () => []).add(t);
    }
    return PageFrame(
      child: PageBody(bottom: 120, children: [
        PageHeader(
          kicker: 'ACTION ITEMS',
          title: tr('To-dos'),
          subtitle: tr('{0} open', [todos.length]),
          actions: const [AddTodoButton()],
        ),
        if (todos.isEmpty) EmptyHint(tr('No to-dos'), icon: Icons.checklist_rounded),
        for (final e in groups.entries) ...[
          SectionHeader(projects.where((p) => p.id == e.key).firstOrNull?.name ?? tr('Unfiled'), count: e.value.length),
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
        PageHeader(kicker: 'SEARCH', title: widget.query.isEmpty ? tr('All recordings') : tr('Search'), back: widget.standalone),
        TextField(
          controller: ctl,
          autofocus: widget.standalone,
          decoration: InputDecoration(hintText: tr('Search titles and transcripts'), prefixIcon: Icon(Icons.search, size: 18)),
          onSubmitted: _run,
        ),
        const SizedBox(height: 16),
        if (hits.isEmpty) EmptyHint(tr('Nothing found')),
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

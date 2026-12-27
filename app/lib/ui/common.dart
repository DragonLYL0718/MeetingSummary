import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../audio/mic.dart';
import '../core/format.dart';
import '../core/lang.dart';
import '../data/database.dart';
import '../l10n/l10n.dart';
import '../state/services.dart';
import 'add_todo.dart';
import 'row_actions.dart';
import 'theme.dart';
import 'widgets.dart';

/// One recording in a list, selectable for multi-select actions.
class RecordingRow extends ConsumerWidget {
  const RecordingRow({
    super.key,
    required this.rec,
    this.selected = false,
    this.onTap,
    this.onToggle,
    this.showProject = false,
    this.summarized = false,
    this.menu,
  });

  final Recording rec;
  final bool selected;
  final VoidCallback? onTap;
  final ValueChanged<bool>? onToggle;
  final bool showProject;
  final bool summarized;
  final List<PopupMenuEntry<String>>? menu;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.c;
    final start = fromMs(rec.startedAt);
    Project? project;
    if (showProject && rec.projectId != null) {
      project = ref.watch(allProjectsProvider).value?.where((p) => p.id == rec.projectId).firstOrNull;
    }
    final codes = rec.languages.split(',').map(speechLanguage).where((code) => code.isNotEmpty).toSet();
    // A legacy list is in order of first appearance, not prevalence.
    final languages = codes.length > 1 ? ref.watch(refinedLanguagesProvider(rec.id)).value ?? const <String>[] : codes;
    final meta = [
      if (project != null) project.name,
      '${dayDate(start)} ${hm(start)}',
      duration(rec.durationMs),
      if (languages.isNotEmpty) languages.map(speechLangLabel).join(' / '),
    ].join(' · ');
    final progress = ref.watch(refinementsProvider.select((all) => all[rec.id]));
    final tags = [
      if (progress != null)
        Tag(
          progress.retryAt != null
              ? tr('Retry {0} · {1}/{2}', [progress.retries + 1, progress.completed + 1, progress.total])
              : progress.completed < progress.total
                  ? tr('Refining {0}/{1}', [progress.completed + 1, progress.total])
                  : tr('Refining'),
          tone: Tone.amber,
        )
      else if (rec.refineStatus == 'running' && rec.audioPath == null)
        Tag(tr('Refining'), tone: Tone.amber)
      else if (rec.refineStatus == 'stopped' || rec.refineStatus == 'running')
        Tag(tr('Refinement stopped'))
      else if (rec.refineStatus == 'done')
        Tag(tr('Refined'), tone: Tone.green)
      else if (rec.refineStatus == 'failed')
        Tag(tr('Refine failed'), tone: Tone.red),
      if (summarized) Tag(tr('Summarized'), tone: Tone.blue),
    ];
    final r = BorderRadius.circular(14);
    final items = menu;
    final row = Material(
      color: selected ? c.selected : c.canvas,
      shape: RoundedRectangleBorder(borderRadius: r, side: BorderSide(color: selected ? Colors.transparent : c.border)),
      child: InkWell(
        borderRadius: r,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 10, 8, 10),
          child: Row(children: [
            if (onToggle != null)
              Checkbox(value: selected, onChanged: (v) => onToggle!(v ?? false))
            else
              const SizedBox(width: 8),
            const SizedBox(width: 4),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(rec.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TStyle.bodyStrong(context)),
                const SizedBox(height: 2),
                Text(meta, maxLines: 1, overflow: TextOverflow.ellipsis, style: TStyle.caption(context)),
                if (!context.isDesktop && tags.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Wrap(spacing: 6, children: tags),
                ],
              ]),
            ),
            if (context.isDesktop) ...[
              const SizedBox(width: 8),
              Wrap(spacing: 6, children: tags),
            ],
            if (items != null && items.isNotEmpty)
              PopupMenuButton<String>(
                key: ValueKey(rec.id),
                icon: Icon(Icons.more_horiz, color: c.text3, size: 20),
                useRootNavigator: true,
                onOpened: ContextMenuController.removeAny,
                itemBuilder: (_) => items,
                onSelected: (v) => _onMenu(context, ref, v),
              ),
          ]),
        ),
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: items == null || items.isEmpty ? row : RowActions(
        onMenu: (position) async {
          final action = await showRowMenu(context, position, items);
          if (context.mounted && action != null) await _onMenu(context, ref, action);
        },
        child: row,
      ),
    );
  }

  Future<void> _onMenu(BuildContext context, WidgetRef ref, String v) async {
    final repo = ref.read(repoProvider);
    switch (v) {
      case 'move':
        final target = await pickProject(context, ref, title: tr('Move to…'));
        if (target != null) await repo.moveRecordings([rec.id], target.id);
      case 'rename':
        final t = await promptText(context, title: tr('Rename'), initial: rec.title);
        if (t != null && t.trim().isNotEmpty) {
          await repo.updateRecording(rec.id, RecordingsCompanion(title: Value(t.trim())));
        }
      case 'delete':
        if (await confirm(context, tr('Delete "{0}"?', [rec.title]), tr('The transcript, personal notes and the audio on this device will be deleted.'))) {
          await repo.deleteRecording(rec.id);
        }
    }
  }
}

List<PopupMenuItem<String>> get recordingMenu => [
  PopupMenuItem(value: 'rename', child: Text(tr('Rename'))),
  PopupMenuItem(value: 'move', child: Text(tr('Move to…'))),
  PopupMenuItem(value: 'delete', child: Text(tr('Delete'))),
];

/// Result of [pickProject]: id null means the unfiled inbox.
class ProjectChoice {
  const ProjectChoice(this.id);
  final String? id;
}

Future<ProjectChoice?> pickProject(BuildContext context, WidgetRef ref, {String? title, String? current}) {
  return showAppDialog<ProjectChoice>(
    context,
    (ctx) {
      final projects = ref.read(projectsProvider);
      final c = ctx.c;
      Widget item(String? id, String name, Color color) => ListTile(
        dense: true,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
        selected: id == current,
        selectedTileColor: c.selected,
        leading: id == null ? Icon(Icons.inbox_outlined, size: 18, color: c.text2) : Dot(color, size: 10),
        title: Text(name, style: TStyle.body(ctx)),
        onTap: () => Navigator.pop(ctx, ProjectChoice(id)),
      );
      return AlertDialog(
        title: Text(title ?? tr('Choose a project'), style: TStyle.title(ctx)),
        content: SizedBox(
          width: 360,
          child: ListView(shrinkWrap: true, children: [
            item(null, tr('Unfiled'), c.text3),
            for (final p in projects) item(p.id, p.name, c.project(p.color)),
            const Divider(),
            ListTile(
              dense: true,
              leading: Icon(Icons.add, size: 18, color: c.brand),
              title: Text(tr('New project'), style: TStyle.body(ctx).copyWith(color: c.brand)),
              onTap: () async {
                final id = await createProjectDialog(ctx, ref);
                if (id != null && ctx.mounted) Navigator.pop(ctx, ProjectChoice(id));
              },
            ),
          ]),
        ),
      );
    },
  );
}

Future<String?> createProjectDialog(BuildContext context, WidgetRef ref) async {
  final name = await promptText(context, title: tr('New project'), hint: tr('e.g. Weekly lab meeting'));
  if (name == null || name.trim().isEmpty) return null;
  final count = ref.read(projectsProvider).length;
  return ref.read(repoProvider).createProject(name.trim(), color: count % 6);
}

Future<String?> promptText(BuildContext context, {required String title, String initial = '', String? hint, int lines = 1}) {
  final ctl = TextEditingController(text: initial);
  return showAppDialog<String>(
    context,
    (ctx) => AlertDialog(
      title: Text(title, style: TStyle.title(ctx)),
      content: SizedBox(
        width: 380,
        child: TextField(
          controller: ctl,
          autofocus: true,
          minLines: lines,
          maxLines: lines,
          decoration: InputDecoration(hintText: hint),
          onSubmitted: lines == 1 ? (v) => Navigator.pop(ctx, v) : null,
        ),
      ),
      actions: [
        Btn(tr('Cancel'), kind: BtnKind.ghost, onPressed: () => Navigator.pop(ctx)),
        Btn(tr('OK'), kind: BtnKind.primary, onPressed: () => Navigator.pop(ctx, ctl.text)),
      ],
    ),
  );
}

Future<bool> confirm(BuildContext context, String title, String body, {String? ok}) async {
  final r = await showAppDialog<bool>(
    context,
    (ctx) => AlertDialog(
      title: Text(title, style: TStyle.title(ctx)),
      content: SingleChildScrollView(child: Text(body, style: TStyle.body(ctx))),
      actions: [
        Btn(tr('Cancel'), kind: BtnKind.ghost, onPressed: () => Navigator.pop(ctx, false)),
        Btn(ok ?? tr('Delete'), kind: BtnKind.record, onPressed: () => Navigator.pop(ctx, true)),
      ],
    ),
  );
  return r ?? false;
}

/// Ids of recordings already used by a summary.
Set<String> summarizedIds(List<Summary> summaries) {
  final out = <String>{};
  for (final s in summaries) {
    try {
      out.addAll((jsonDecode(s.recordingIds) as List).cast<String>());
    } catch (_) {}
  }
  return out;
}

final allSummariesProvider = StreamProvider<List<Summary>>((ref) => ref.watch(repoProvider).watchSummaries());

/// Pushes a page in the current content navigator.
Future<T?> openPage<T>(BuildContext context, Widget page) =>
    Navigator.of(context).push<T>(MaterialPageRoute(builder: (_) => page));

/// Standard scrollable page body with the design's paddings.
class PageBody extends StatelessWidget {
  const PageBody({super.key, required this.children, this.maxWidth = 1100, this.bottom = 32});
  final List<Widget> children;
  final double maxWidth;
  final double bottom;

  @override
  Widget build(BuildContext context) {
    final desktop = context.isDesktop;
    // Every page's text can be selected and copied.
    return SelectionArea(
      child: ListView(
        padding: EdgeInsets.fromLTRB(desktop ? 40 : 20, desktop ? 36 + contentTopInset : 12, desktop ? 40 : 20, bottom),
        children: [
          // Centred in the content area so wide windows stay balanced.
          Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: BoxConstraints(maxWidth: maxWidth),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children),
            ),
          ),
        ],
      ),
    );
  }
}

/// Kicker + big title + trailing actions.
class PageHeader extends StatelessWidget {
  const PageHeader({super.key, required this.kicker, required this.title, this.subtitle, this.actions = const [], this.back = false});
  final String kicker;
  final String title;
  final String? subtitle;
  final List<Widget> actions;
  final bool back;

  @override
  Widget build(BuildContext context) {
    final desktop = context.isDesktop;
    final iconActions = actions.isNotEmpty && actions.every((a) => a is CircleIconBtn);
    final head = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (back && Navigator.of(context).canPop())
        Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: CircleIconBtn(Icons.arrow_back, size: 34, onPressed: () => Navigator.of(context).maybePop()),
        ),
      Kicker(kicker),
      const SizedBox(height: 8),
      Text(title, style: TStyle.display(context)),
      if (subtitle != null) ...[const SizedBox(height: 6), Text(subtitle!, style: TStyle.caption(context).copyWith(fontSize: 14))],
    ]);
    return Padding(
      padding: const EdgeInsets.only(bottom: 24),
      child: LayoutBuilder(builder: (context, box) {
        // A desktop navigator can be much narrower than the window itself.
        final buttons = Wrap(spacing: 8, runSpacing: 8, children: actions);
        if (iconActions || desktop && (actions.length < 3 || box.maxWidth >= 820)) {
          return Row(crossAxisAlignment: desktop ? CrossAxisAlignment.end : CrossAxisAlignment.start, children: [
            Expanded(child: head), buttons,
          ]);
        }
        return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          head,
          if (actions.isNotEmpty) ...[const SizedBox(height: 14), buttons],
        ]);
      }),
    );
  }
}

/// Page wrapper: transparent over the desktop ambient background, full screen on phones.
class PageFrame extends StatelessWidget {
  const PageFrame({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => context.isDesktop
      ? Material(type: MaterialType.transparency, child: child)
      : Scaffold(
          backgroundColor: context.c.page,
          body: Ambient(child: SafeArea(bottom: false, child: child)),
        );
}

/// A to-do can be checked off, edited or removed from all lists.
class TodoTile extends ConsumerWidget {
  const TodoTile(this.item, {super.key, this.showProject = true, this.editable = true, this.readOnly = false});
  final ActionItem item;
  final bool showProject;
  final bool editable;
  final bool readOnly;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.c;
    final project = showProject && item.projectId != null
        ? ref.watch(allProjectsProvider).value?.where((p) => p.id == item.projectId).firstOrNull
        : null;
    final meta = [item.owner, ?project?.name, item.due].where((s) => s.isNotEmpty).join(' · ');
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Checkbox(
          value: item.done,
          onChanged: readOnly ? null : (v) =>
              ref.read(repoProvider).updateActionItem(item.id, ActionItemsCompanion(done: Value(v ?? false))),
        ),
        const SizedBox(width: 4),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(top: 9),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(item.body,
                  style: TStyle.body(context).copyWith(
                    decoration: item.done ? TextDecoration.lineThrough : null,
                    color: item.done ? c.text3 : c.text1,
                  )),
              if (meta.isNotEmpty) Text(meta, style: TStyle.caption(context)),
            ]),
          ),
        ),
        if (editable && !readOnly)
          IconButton(
            tooltip: tr('Edit to-do'),
            icon: Icon(Icons.edit_outlined, size: 19, color: c.text3),
            onPressed: () => editTodo(context, item),
          ),
        if (!readOnly)
          IconButton(
            tooltip: tr('Remove to-do'),
            icon: Icon(Icons.delete_outline, size: 19, color: c.text3),
            onPressed: () async {
              final repo = ref.read(repoProvider);
              final navigator = Navigator.of(context, rootNavigator: true);
              final remove = await confirm(context, tr('Remove this to-do?'), item.body, ok: tr('Remove'));
              if (remove && navigator.mounted) await repo.deleteActionItem(item.id);
            },
          ),
      ]),
    );
  }
}

/// Pill that opens a menu of choices.
class PickerChip extends StatelessWidget {
  const PickerChip({super.key, required this.icon, required this.label, required this.items, required this.onSelected, this.highlight = false, this.disabled = const {}});
  final IconData icon;
  final String label;
  final List<(String, String)> items;
  final ValueChanged<String> onSelected;
  final bool highlight;
  final Set<String> disabled;

  @override
  Widget build(BuildContext context) {
    final c = context.c;
    // The menu button's hover ink is clipped by this Material, so it follows the capsule.
    return SelectionContainer.disabled(
      child: Material(
        color: highlight ? c.brand : c.glassStrong,
        shape: StadiumBorder(side: BorderSide(color: highlight ? Colors.transparent : c.glassEdge)),
        clipBehavior: Clip.antiAlias,
        child: PopupMenuButton<String>(
          tooltip: '',
          onSelected: onSelected,
          itemBuilder: (_) => [for (final (v, l) in items) PopupMenuItem(value: v, enabled: !disabled.contains(v), child: Text(l))],
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              Icon(icon, size: 15, color: highlight ? c.onBrand : c.text2),
              const SizedBox(width: 6),
              Flexible(child: Text(label, maxLines: 2, overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 13, color: highlight ? c.onBrand : c.text1))),
              const SizedBox(width: 4),
              Icon(Icons.expand_more, size: 16, color: highlight ? c.onBrand : c.text3),
            ]),
          ),
        ),
    ),
    );
  }
}

Map<AudioSource, String> get sourceLabels => {
  AudioSource.mic: tr('Microphone'),
  AudioSource.system: tr('System audio'),
  AudioSource.both: tr('Microphone + system audio'),
};

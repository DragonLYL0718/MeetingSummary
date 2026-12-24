import 'package:drift/drift.dart' show Value;
import 'package:flutter/foundation.dart' show kIsWeb, listEquals;
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart' show BrowserContextMenu;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/format.dart';
import '../data/database.dart';
import '../data/repo.dart';
import '../l10n/l10n.dart';
import '../settings/settings.dart';
import '../state/services.dart';
import 'common.dart';
import 'pages/project_settings.dart';
import 'shell.dart';
import 'theme.dart';
import 'widgets.dart';

String _sortLabel(ProjectSort sort) => switch (sort) {
  ProjectSort.manual => tr('Manual order'),
  ProjectSort.updated => tr('Recently updated'),
  ProjectSort.newest => tr('Created (newest first)'),
  ProjectSort.oldest => tr('Created (oldest first)'),
};

class ProjectListControls extends ConsumerWidget {
  const ProjectListControls({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sort = ref.watch(settingsProvider.select((s) => s.projectSort));
    final hasArchive = ref.watch(allProjectsProvider.select((v) => v.value?.any((p) => p.archived) ?? false));
    final desktop = context.isDesktop;
    final c = context.c;
    final sortButton = PopupMenuButton<ProjectSort>(
      tooltip: tr('Sort projects'),
      position: PopupMenuPosition.under,
      onSelected: (value) => ref.read(settingsProvider.notifier).update((s) => s.copyWith(projectSort: value)),
      itemBuilder: (_) => [
        for (final mode in ProjectSort.values)
          CheckedPopupMenuItem(value: mode, checked: sort == mode, child: Text(_sortLabel(mode))),
        const PopupMenuDivider(),
        PopupMenuItem(
          enabled: false,
          child: SizedBox(
            width: 200,
            child: Text(
              tr('Starred projects stay on top. Press and hold to reorder within each group.'),
              style: TStyle.caption(context),
            ),
          ),
        ),
      ],
      child: Padding(
        padding: EdgeInsets.all(desktop ? 5 : 8),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.sort_rounded, size: 18, color: sort == ProjectSort.manual ? c.text2 : c.brand),
          if (!desktop) ...[
            const SizedBox(width: 8),
            Flexible(child: Text(_sortLabel(sort), style: TStyle.bodyStrong(context))),
            Icon(Icons.expand_more, size: 16, color: c.text2),
          ],
        ]),
      ),
    );
    return Row(mainAxisSize: desktop ? MainAxisSize.min : MainAxisSize.max, children: [
      if (desktop) sortButton else Expanded(child: Align(alignment: Alignment.centerLeft, child: sortButton)),
      if (hasArchive)
        IconButton(
          tooltip: tr('Archived projects'),
          onPressed: () => _showArchive(context),
          style: desktop ? _compactButton(28) : null,
          padding: EdgeInsets.zero,
          icon: Icon(Icons.archive_outlined, size: desktop ? 18 : 20, color: c.text2),
        ),
    ]);
  }
}

ButtonStyle _compactButton(double size) => IconButton.styleFrom(
  minimumSize: Size.square(size),
  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
);

/// The sidebar and compact project page share the same drag and menu behavior.
class ProjectList extends ConsumerStatefulWidget {
  const ProjectList({
    super.key,
    required this.itemBuilder,
    required this.empty,
    this.header,
    this.padding = EdgeInsets.zero,
  });

  final Widget Function(Project project, ProjectActivity? activity, Widget? star, Widget? menu) itemBuilder;
  final Widget empty;
  final Widget? header;
  final EdgeInsets padding;

  @override
  ConsumerState<ProjectList> createState() => _ProjectListState();
}

class _ProjectListState extends ConsumerState<ProjectList> {
  List<String>? _dragOrder;

  @override
  Widget build(BuildContext context) {
    final groups = ref.watch(projectGroupsProvider);
    final slivers = <Widget>[
      if (widget.header != null) SliverToBoxAdapter(child: widget.header),
      if (groups.starred.isNotEmpty) _group(groups.starred, starred: true),
      if (groups.starred.isNotEmpty && groups.others.isNotEmpty)
        SliverToBoxAdapter(
          child: Padding(
            padding: EdgeInsets.only(bottom: context.isDesktop ? 2 : 10),
            child: Divider(height: 10, color: context.c.border),
          ),
        ),
      if (groups.others.isNotEmpty) _group(groups.others, starred: false),
      if (groups.starred.isEmpty && groups.others.isEmpty)
        SliverToBoxAdapter(
          child: ref.watch(orderedProjectsProvider).isEmpty
              ? widget.empty
              : TextButton.icon(
                  icon: const Icon(Icons.archive_outlined, size: 18),
                  label: Text(tr('Archived projects')),
                  onPressed: () => _showArchive(context),
                ),
        ),
    ];
    return CustomScrollView(slivers: [
      SliverPadding(padding: widget.padding, sliver: SliverMainAxisGroup(slivers: slivers)),
    ]);
  }

  // Separate reorderable lists keep both drag targets and accessibility moves
  // inside their group while sharing one scroll position.
  Widget _group(List<Project> projects, {required bool starred}) {
    final activity = ref.watch(projectActivityProvider).value;
    final desktop = context.isDesktop;
    return SliverReorderableList(
      key: ValueKey(starred),
      itemCount: projects.length,
      proxyDecorator: (child, index, animation) => Material(
        color: context.c.canvas,
        borderRadius: BorderRadius.circular(desktop ? 10 : 16),
        elevation: 5,
        child: child,
      ),
      onReorderStart: (_) => _dragOrder = projects.map((p) => p.id).toList(),
      onReorderItem: (from, to) {
        final ids = projects.map((p) => p.id).toList();
        // Sync or a background refinement can change the sort during a drag.
        final before = _dragOrder;
        _dragOrder = null;
        if (before != null && !listEquals(before, ids)) return;
        ids.insert(to, ids.removeAt(from));
        // Leave slots for archived, starred or not-yet-synced projects intact.
        final slots = starred
            ? ref.read(settingsProvider).starredProjectIds
            : ref.read(orderedProjectsProvider).map((p) => p.id);
        final visible = ids.toSet();
        var i = 0;
        final order = [for (final id in slots) visible.contains(id) ? ids[i++] : id];
        ref.read(settingsProvider.notifier).update((s) => starred
            ? s.copyWith(starredProjectIds: order)
            : s.copyWith(projectSort: ProjectSort.manual, projectOrder: order));
      },
      itemBuilder: (itemContext, index) {
        final p = projects[index];
        return Listener(
          key: ValueKey(p.id),
          onPointerDown: (event) {
            if (event.buttons != kPrimaryButton || projects.length < 2) return;
            // A mouse can drag immediately. Touch needs a long press so swipes still scroll.
            final recognizer = event.kind == PointerDeviceKind.mouse
                ? ImmediateMultiDragGestureRecognizer()
                : DelayedMultiDragGestureRecognizer();
            SliverReorderableList.of(itemContext).startItemDragReorder(
              index: index,
              event: event,
              recognizer: recognizer..gestureSettings = MediaQuery.maybeGestureSettingsOf(itemContext),
            );
          },
          child: _ProjectRow(
            builder: (star, menu) => widget.itemBuilder(p, activity?[p.id], star, menu),
            starred: starred,
            onStar: () => _setStarred(p.id, !starred),
            onMenu: (position) => _showActions(p.id, position),
          ),
        );
      },
    );
  }

  Future<void> _setStarred(String id, bool starred) => ref.read(settingsProvider.notifier).update((s) {
    final ids = s.starredProjectIds;
    if (ids.contains(id) == starred) return s;
    return s.copyWith(starredProjectIds: starred ? [...ids, id] : (ids.toList()..remove(id)));
  });

  Future<void> _showActions(String projectId, Offset globalPosition) async {
    // A two-finger click can end with a trackpad pan. Keep the popup independent
    // of the scrolling row so the end of that gesture cannot dismiss it.
    final overlay = Navigator.of(context, rootNavigator: true).overlay!.context.findRenderObject()! as RenderBox;
    final point = overlay.globalToLocal(globalPosition);
    PopupMenuItem<_Action> item(_Action value, IconData icon, String text) => PopupMenuItem(
      value: value,
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Icon(icon, size: 18),
        const SizedBox(width: 10),
        Flexible(child: Text(text)),
      ]),
    );
    final action = await showMenu<_Action>(
      context: context,
      useRootNavigator: true,
      position: RelativeRect.fromSize(point & Size.zero, overlay.size),
      items: [
        if (ref.read(settingsProvider).starredProjectIds.contains(projectId))
          item(_Action.unstar, Icons.star_rounded, tr('Unstar project'))
        else
          item(_Action.star, Icons.star_outline_rounded, tr('Star project')),
        item(_Action.info, Icons.info_outline, tr('Project info')),
        item(_Action.rename, Icons.edit_outlined, tr('Rename')),
        item(_Action.settings, Icons.tune_rounded, tr('Project settings')),
        const PopupMenuDivider(),
        item(_Action.archive, Icons.archive_outlined, tr('Archive project')),
      ],
    );
    if (!mounted || action == null) return;
    // Sorting or sync may have moved or removed the row while the menu was open.
    final project = ref.read(projectsProvider).where((p) => p.id == projectId).firstOrNull;
    if (project != null) await _act(project, action);
  }

  Future<void> _act(Project p, _Action action) async {
    final repo = ref.read(repoProvider);
    switch (action) {
      case _Action.star:
      case _Action.unstar:
        await _setStarred(p.id, action == _Action.star);
      case _Action.info:
        await _showProjectInfo(context, p);
      case _Action.rename:
        final name = (await promptText(context, title: tr('Rename'), initial: p.name))?.trim();
        if (name != null && name.isNotEmpty && name != p.name) {
          await repo.updateProject(p.id, ProjectsCompanion(name: Value(name)));
        }
      case _Action.settings:
        final page = ProjectSettingsPage(projectId: p.id);
        if (context.isDesktop) {
          ref.read(sectionProvider.notifier).go(Section(SectionKind.project, p.id));
          ref.read(contentNavKeyProvider).currentState?.push(MaterialPageRoute(builder: (_) => page));
        } else {
          await openPage(context, page);
        }
      case _Action.archive:
        await repo.updateProject(p.id, const ProjectsCompanion(archived: Value(true)));
        if (!mounted) return;
        if (ref.read(sectionProvider) == Section(SectionKind.project, p.id)) {
          ref.read(sectionProvider.notifier).go(const Section(SectionKind.home));
        }
        toast(context, tr('Archived "{0}"', [p.name]));
    }
  }
}

enum _Action { star, unstar, info, rename, settings, archive }

class _ProjectRow extends StatefulWidget {
  const _ProjectRow({required this.builder, required this.starred, required this.onStar, required this.onMenu});
  final Widget Function(Widget? star, Widget? menu) builder;
  final bool starred;
  final VoidCallback onStar;
  final ValueChanged<Offset> onMenu;

  @override
  State<_ProjectRow> createState() => _ProjectRowState();
}

class _ProjectRowState extends State<_ProjectRow> {
  bool hovered = false;

  void _hover(bool value) {
    setState(() => hovered = value);
    // Keep the browser's native menu available outside project rows.
    if (kIsWeb) {
      if (value) {
        BrowserContextMenu.disableContextMenu();
      } else {
        BrowserContextMenu.enableContextMenu();
      }
    }
  }

  @override
  void dispose() {
    if (kIsWeb && hovered) BrowserContextMenu.enableContextMenu();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final desktop = context.isDesktop;
    final showActions = !desktop || hovered;
    final star = IconButton(
      tooltip: widget.starred ? tr('Unstar project') : tr('Star project'),
      onPressed: widget.onStar,
      style: desktop ? _compactButton(22) : null,
      padding: EdgeInsets.zero,
      icon: Icon(
        widget.starred ? Icons.star_rounded : Icons.star_outline_rounded,
        color: widget.starred ? context.c.amber : context.c.text3,
        size: desktop ? 18 : 22,
      ),
    );
    final menu = Builder(builder: (buttonContext) => IconButton(
      tooltip: tr('Project actions'),
      onPressed: () {
        final button = buttonContext.findRenderObject()! as RenderBox;
        widget.onMenu(button.localToGlobal(button.size.bottomLeft(Offset.zero)));
      },
      style: desktop ? _compactButton(22) : null,
      padding: EdgeInsets.zero,
      icon: Icon(Icons.more_horiz, color: context.c.text2, size: 18),
    ));
    return MouseRegion(
      onEnter: (_) => _hover(true),
      onExit: (_) => _hover(false),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onSecondaryTapUp: (details) => widget.onMenu(details.globalPosition),
        child: widget.builder(widget.starred || showActions ? star : null, showActions ? menu : null),
      ),
    );
  }
}

Future<void> _showProjectInfo(BuildContext context, Project p) => showAppDialog<void>(
  context,
  (ctx) => Consumer(builder: (ctx, ref, _) {
    final activity = ref.watch(projectActivityProvider).value?[p.id];
    Widget field(String label, String value) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(children: [
        Expanded(flex: 2, child: Text(label, style: TStyle.body(ctx).copyWith(color: ctx.c.text2))),
        const SizedBox(width: 8),
        Expanded(flex: 3, child: Text(value, textAlign: TextAlign.end, style: TStyle.bodyStrong(ctx))),
      ]),
    );
    return AlertDialog(
      title: Row(children: [
        Dot(ctx.c.project(p.color), size: 12),
        const SizedBox(width: 10),
        Expanded(child: Text(p.name, maxLines: 2, overflow: TextOverflow.ellipsis, style: TStyle.title(ctx))),
      ]),
      content: SizedBox(
        width: 380,
        child: SingleChildScrollView(
          child: SelectionArea(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (p.description.isNotEmpty) ...[
              Text(p.description, style: TStyle.body(ctx)),
              const SizedBox(height: 12),
            ],
            field(tr('Created'), dateAndTime(fromMs(p.createdAt))),
            field(tr('Last updated'), dateAndTime(fromMs(activity?.updatedAt ?? p.updatedAt))),
            const Padding(padding: EdgeInsets.symmetric(vertical: 8), child: Divider()),
            field(tr('Recordings'), '${activity?.recordings ?? 0}'),
            field(tr('Total duration'), duration(activity?.durationMs ?? 0)),
            field(tr('Summaries'), '${activity?.summaries ?? 0}'),
            field(tr('Open to-dos'), '${activity?.openTodos ?? 0}'),
          ])),
        ),
      ),
      actions: [Btn(tr('Close'), onPressed: () => Navigator.pop(ctx))],
    );
  }),
);

Future<void> _showArchive(BuildContext context) => showAppDialog<void>(
  context,
  (ctx) => Consumer(builder: (ctx, ref, _) {
    final archived = ref.watch(orderedProjectsProvider).where((p) => p.archived).toList();
    return AlertDialog(
      title: Text(tr('Archived projects'), style: TStyle.title(ctx)),
      content: SizedBox(
        width: 380,
        child: ListView.builder(
          shrinkWrap: true,
          itemCount: archived.length,
          itemBuilder: (_, index) {
            final p = archived[index];
            return ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Dot(ctx.c.project(p.color)),
              title: Text(p.name, style: TStyle.bodyStrong(ctx)),
              onTap: () => _showProjectInfo(ctx, p),
              trailing: IconButton(
                tooltip: tr('Unarchive project'),
                icon: const Icon(Icons.unarchive_outlined),
                onPressed: () async {
                  await ref.read(repoProvider).updateProject(p.id, const ProjectsCompanion(archived: Value(false)));
                  if (ctx.mounted && archived.length == 1) Navigator.pop(ctx);
                },
              ),
            );
          },
        ),
      ),
      actions: [Btn(tr('Close'), onPressed: () => Navigator.pop(ctx))],
    );
  }),
);

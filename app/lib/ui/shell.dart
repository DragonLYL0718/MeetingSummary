import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/format.dart';
import '../l10n/l10n.dart';
import '../state/recording.dart';
import '../state/services.dart';
import '../state/sync.dart';
import 'common.dart';
import 'pages/home.dart';
import 'pages/lists.dart';
import 'pages/live.dart';
import 'pages/project.dart';
import 'pages/settings_page.dart';
import 'theme.dart';
import 'widgets.dart';

enum SectionKind { home, unfiled, todos, project, settings, search, projects }

class Section {
  const Section(this.kind, [this.arg]);
  final SectionKind kind;
  final String? arg;

  @override
  bool operator ==(Object other) => other is Section && other.kind == kind && other.arg == arg;
  @override
  int get hashCode => Object.hash(kind, arg);
}

class SectionNotifier extends Notifier<Section> {
  @override
  Section build() => const Section(SectionKind.home);
  void go(Section s) => state = s;
}

final sectionProvider = NotifierProvider<SectionNotifier, Section>(SectionNotifier.new);

/// Navigator for the desktop content area (right of the sidebar).
final contentNavKey = GlobalKey<NavigatorState>();

Widget pageFor(Section s) => switch (s.kind) {
  SectionKind.home => const HomePage(),
  SectionKind.projects => const ProjectsPage(),
  SectionKind.unfiled => const UnfiledPage(),
  SectionKind.todos => const TodosPage(),
  SectionKind.project => ProjectPage(projectId: s.arg!),
  SectionKind.settings => const SettingsPage(),
  SectionKind.search => SearchPage(query: s.arg ?? ''),
};

/// Starts a recording and shows the live page. Defaults to the open project.
Future<void> startRecording(BuildContext context, WidgetRef ref, {String? projectId}) async {
  final ctl = ref.read(recordingControllerProvider.notifier);
  final rec = ref.read(recordingControllerProvider);
  if (!rec.active) {
    final section = ref.read(sectionProvider);
    final target = projectId ?? (section.kind == SectionKind.project ? section.arg : null);
    try {
      await ctl.start(projectId: target);
    } catch (e) {
      if (context.mounted) toast(context, ref.read(recordingControllerProvider).problem ?? '$e');
      return;
    }
  }
  if (!context.mounted) return;
  final nav = context.isDesktop ? contentNavKey.currentState : Navigator.of(context, rootNavigator: true);
  await nav?.push(MaterialPageRoute(builder: (_) => const LivePage()));
}

class Shell extends ConsumerWidget {
  const Shell({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.listen(sectionProvider, (prev, next) {
      contentNavKey.currentState?.pushAndRemoveUntil(
        PageRouteBuilder(
          pageBuilder: (_, _, _) => pageFor(next),
          transitionDuration: Duration.zero,
        ),
        (_) => false,
      );
    });
    return context.isDesktop ? const _DesktopShell() : const _MobileShell();
  }
}

class _DesktopShell extends ConsumerWidget {
  const _DesktopShell();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final section = ref.read(sectionProvider);
    return Scaffold(
      backgroundColor: Colors.transparent,
      body: Ambient(
        child: Row(children: [
          const Padding(padding: EdgeInsets.fromLTRB(8, 8, 0, 8), child: SizedBox(width: 264, child: Sidebar())),
          Expanded(
            child: ClipRect(
              child: Stack(children: [
                Navigator(
                  key: contentNavKey,
                  onGenerateRoute: (_) => PageRouteBuilder(
                    pageBuilder: (_, _, _) => pageFor(section.kind == SectionKind.projects ? const Section(SectionKind.home) : section),
                    transitionDuration: Duration.zero,
                  ),
                ),
                // Content scrolling up under the title bar fades out instead of meeting a hard edge.
                if (macTitlebar > 0)
                  Positioned(
                    left: 0,
                    right: 0,
                    top: 0,
                    height: macTitlebar,
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [context.c.page, context.c.page.withValues(alpha: 0)],
                          ),
                        ),
                      ),
                    ),
                  ),
              ]),
            ),
          ),
        ]),
      ),
    );
  }
}

class Sidebar extends ConsumerWidget {
  const Sidebar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.c;
    final section = ref.watch(sectionProvider);
    final projects = ref.watch(projectsProvider).value ?? const [];
    final all = ref.watch(allRecordingsProvider).value ?? const [];
    final unfiled = ref.watch(unfiledProvider).value?.length ?? 0;
    final todos = ref.watch(openTodosProvider).value?.length ?? 0;
    final rec = ref.watch(recordingControllerProvider);
    final sync = ref.watch(syncProvider);
    void go(Section s) => ref.read(sectionProvider.notifier).go(s);

    Widget nav(IconData icon, String label, Section s, {int? count, Widget? lead}) {
      final sel = section == s;
      return Padding(
        padding: const EdgeInsets.only(bottom: 2),
        child: Material(
          color: sel ? c.selected : Colors.transparent,
          borderRadius: BorderRadius.circular(10),
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => go(s),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
              child: Row(children: [
                lead ?? Icon(icon, size: 18, color: sel ? c.brand : c.text2),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TStyle.body(context).copyWith(
                        color: sel ? c.brand : c.text1,
                        fontWeight: sel ? FontWeight.w600 : FontWeight.w400,
                      )),
                ),
                if (count != null && count > 0) Text('$count', style: TStyle.caption(context).copyWith(color: c.text3)),
              ]),
            ),
          ),
        ),
      );
    }

    final syncText = !sync.signedIn
        ? tr('Sync off')
        : sync.syncing
            ? tr('Syncing…')
            : sync.error != null
                ? tr('Sync error')
                : sync.lastSync == null
                    ? tr('Signed in')
                    : tr('Synced · {0}', [ago(sync.lastSync!.millisecondsSinceEpoch)]);
    final syncColor = !sync.signedIn ? c.text3 : (sync.error != null ? c.record : c.green);

    return Glass(
      radius: 22,
      // On macOS the traffic lights sit in the top band of the sidebar.
      padding: EdgeInsets.fromLTRB(14, macTitlebar > 0 ? macTitlebar - 8 + 4 : 16, 14, 14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Container(
            width: 28,
            height: 28,
            decoration: BoxDecoration(color: c.inverse, borderRadius: BorderRadius.circular(8)),
            child: Icon(Icons.mic_none_rounded, size: 17, color: c.page),
          ),
          const SizedBox(width: 10),
          Expanded(child: Text('MeetingSummary', style: TStyle.heading(context))),
          Icon(Icons.cloud_outlined, size: 18, color: syncColor),
        ]),
        const SizedBox(height: 16),
        if (rec.active)
          Btn(tr('Recording {0}', [clock(rec.elapsedMs)]), icon: Icons.graphic_eq, kind: BtnKind.record, onPressed: () => startRecording(context, ref))
        else
          Btn(tr('Start recording'), icon: Icons.add, kind: BtnKind.record, onPressed: () => startRecording(context, ref)),
        const SizedBox(height: 12),
        TextField(
          decoration: InputDecoration(
            hintText: tr('Search recordings, transcripts, summaries'),
            prefixIcon: Icon(Icons.search, size: 18, color: c.text3),
            prefixIconConstraints: const BoxConstraints(minWidth: 36),
            fillColor: c.glassStrong,
            enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(10), borderSide: BorderSide(color: c.glassEdge)),
          ),
          style: TStyle.body(context),
          onSubmitted: (q) => go(Section(SectionKind.search, q)),
        ),
        const SizedBox(height: 16),
        nav(Icons.home_outlined, tr('Home'), const Section(SectionKind.home)),
        nav(Icons.inbox_outlined, tr('Unfiled'), const Section(SectionKind.unfiled), count: unfiled),
        nav(Icons.checklist_rounded, tr('To-dos'), const Section(SectionKind.todos), count: todos),
        const SizedBox(height: 14),
        Row(children: [
          const SizedBox(width: 10),
          Expanded(child: Text(tr('Projects'), style: TStyle.caption(context).copyWith(color: c.text3))),
          InkWell(
            borderRadius: BorderRadius.circular(8),
            onTap: () async {
              final id = await createProjectDialog(context, ref);
              if (id != null) go(Section(SectionKind.project, id));
            },
            child: Padding(padding: const EdgeInsets.all(4), child: Icon(Icons.add, size: 18, color: c.text2)),
          ),
          const SizedBox(width: 6),
        ]),
        const SizedBox(height: 6),
        Expanded(
          child: ListView(padding: EdgeInsets.zero, children: [
            for (final p in projects)
              nav(
                Icons.circle,
                p.name,
                Section(SectionKind.project, p.id),
                count: all.where((r) => r.projectId == p.id).length,
                lead: Padding(padding: const EdgeInsets.symmetric(horizontal: 4), child: Dot(c.project(p.color))),
              ),
            if (projects.isEmpty)
              Padding(
                padding: const EdgeInsets.all(10),
                child: Text(tr('No projects yet. Tap + to create one, e.g. "Weekly lab meeting".'), style: TStyle.caption(context)),
              ),
          ]),
        ),
        nav(Icons.tune_rounded, tr('Settings'), const Section(SectionKind.settings)),
        Padding(
          padding: const EdgeInsets.fromLTRB(10, 6, 10, 0),
          child: Row(children: [
            Dot(syncColor, size: 6),
            const SizedBox(width: 6),
            Expanded(child: Text(syncText, style: TStyle.caption(context).copyWith(color: c.text3))),
          ]),
        ),
      ]),
    );
  }
}

class _MobileShell extends ConsumerWidget {
  const _MobileShell();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.c;
    var section = ref.watch(sectionProvider);
    if (section.kind == SectionKind.home || section.kind == SectionKind.project || section.kind == SectionKind.search) {
      section = const Section(SectionKind.projects);
    }
    final rec = ref.watch(recordingControllerProvider);
    final tabs = [
      (Icons.folder_outlined, tr('Projects'), const Section(SectionKind.projects)),
      (Icons.inbox_outlined, tr('Unfiled'), const Section(SectionKind.unfiled)),
      (Icons.checklist_rounded, tr('To-dos'), const Section(SectionKind.todos)),
      (Icons.tune_rounded, tr('Settings'), const Section(SectionKind.settings)),
    ];
    return Scaffold(
      extendBody: true,
      body: pageFor(section),
      bottomNavigationBar: SafeArea(
        minimum: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        child: Row(children: [
          Expanded(
            child: Glass(
              radius: 999,
              strong: true,
              padding: const EdgeInsets.all(4),
              child: Row(children: [
                for (final (icon, label, s) in tabs)
                  Expanded(
                    child: GestureDetector(
                      onTap: () => ref.read(sectionProvider.notifier).go(s),
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 160),
                        height: 52,
                        decoration: BoxDecoration(
                          color: section == s ? c.selected : Colors.transparent,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                          Icon(icon, size: 20, color: section == s ? c.brand : c.text2),
                          const SizedBox(height: 2),
                          Text(label,
                              style: TextStyle(
                                fontSize: 11,
                                color: section == s ? c.brand : c.text2,
                                fontWeight: section == s ? FontWeight.w600 : FontWeight.w400,
                              )),
                        ]),
                      ),
                    ),
                  ),
              ]),
            ),
          ),
          const SizedBox(width: 12),
          RecordButton(size: 60, recording: rec.active, onPressed: () => startRecording(context, ref)),
        ]),
      ),
    );
  }
}

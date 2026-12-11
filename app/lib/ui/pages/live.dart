import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../ai/translator.dart';
import '../../core/format.dart';
import '../../settings/settings.dart';
import '../../state/recording.dart';
import '../../state/services.dart';
import '../common.dart';
import '../theme.dart';
import '../widgets.dart';

class LivePage extends ConsumerStatefulWidget {
  const LivePage({super.key});

  @override
  ConsumerState<LivePage> createState() => _LivePageState();
}

class _LivePageState extends ConsumerState<LivePage> {
  final scroll = ScrollController();
  bool stopping = false;

  @override
  void dispose() {
    scroll.dispose();
    super.dispose();
  }

  void _autoScroll() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!scroll.hasClients) return;
      final pos = scroll.position;
      if (pos.maxScrollExtent - pos.pixels < 160) {
        scroll.animateTo(pos.maxScrollExtent, duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
      }
    });
  }

  Future<void> _stop() async {
    if (stopping) return;
    setState(() => stopping = true);
    final ctl = ref.read(recordingControllerProvider.notifier);
    final projectId = ref.read(recordingControllerProvider).projectId;
    final id = await ctl.stop();
    if (!mounted || id == null) return;
    await showSaveSheet(context, ref, recordingId: id, defaultProjectId: projectId);
    if (mounted) Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    final c = context.c;
    final s = ref.watch(recordingControllerProvider);
    final settings = ref.watch(settingsProvider);
    ref.listen(recordingControllerProvider.select((s) => (s.segments.length, s.interim.length)), (_, _) => _autoScroll());
    final project = s.projectId == null
        ? null
        : ref.watch(projectsProvider).value?.where((p) => p.id == s.projectId).firstOrNull;
    final started = s.startedAt == 0 ? DateTime.now() : fromMs(s.startedAt);
    final paused = s.status == RecStatus.paused;

    if (s.status == RecStatus.idle && !stopping) {
      return PageFrame(
        child: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(s.problem ?? '没有进行中的录音', style: TStyle.body(context)),
            const SizedBox(height: 12),
            Btn('返回', onPressed: () => Navigator.of(context).maybePop()),
          ]),
        ),
      );
    }

    final langs = settings.languageList;
    return PageFrame(
      child: Stack(children: [
        Positioned.fill(
          child: CustomScrollView(controller: scroll, slivers: [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(context.isDesktop ? 40 : 16, context.isDesktop ? 24 : 8, context.isDesktop ? 40 : 16, 0),
              sliver: SliverToBoxAdapter(
                child: Column(children: [
                  Row(children: [
                    CircleIconBtn(context.isDesktop ? Icons.arrow_back : Icons.expand_more,
                        tooltip: '返回（录音会继续）', onPressed: () => Navigator.of(context).maybePop()),
                    const Spacer(),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                      decoration: BoxDecoration(color: c.recordSoft, borderRadius: BorderRadius.circular(999)),
                      child: Row(mainAxisSize: MainAxisSize.min, children: [
                        Dot(paused ? c.text3 : c.record),
                        const SizedBox(width: 6),
                        Text(paused ? '已暂停' : (stopping ? '正在保存…' : '录音中'),
                            style: TextStyle(color: c.record, fontSize: 13, fontWeight: FontWeight.w600)),
                      ]),
                    ),
                    const Spacer(),
                    const SizedBox(width: 40),
                  ]),
                  const SizedBox(height: 12),
                  Text(clock(s.elapsedMs, forceHours: true),
                      style: TStyle.mono(context, size: 48, color: c.text1).copyWith(fontWeight: FontWeight.w500, height: 1.2)),
                  const SizedBox(height: 4),
                  Text('${project?.name ?? '未归档'} · ${cnDate(started)} ${hm(started)} 开始', style: TStyle.caption(context)),
                  const SizedBox(height: 14),
                  Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.center, children: [
                    Tag(project?.name ?? '停止后选择项目', icon: Icons.folder_outlined),
                    Tag(langs.isEmpty ? '自动识别语言' : langs.join(' + '), icon: Icons.translate),
                    GestureDetector(
                      onTap: () => ref.read(recordingControllerProvider.notifier).setTranslate(!s.translate),
                      child: Tag(
                        s.translate ? '译为 ${languageNames[s.translateTo] ?? s.translateTo}' : '翻译：关',
                        icon: Icons.language,
                        tone: s.translate ? Tone.blue : Tone.neutral,
                      ),
                    ),
                  ]),
                  if (s.problem != null) ...[const SizedBox(height: 12), Note(s.problem!)],
                  const SizedBox(height: 20),
                ]),
              ),
            ),
            SliverPadding(
              padding: EdgeInsets.fromLTRB(context.isDesktop ? 40 : 16, 0, context.isDesktop ? 40 : 16, 220),
              sliver: SliverList.list(children: [
                if (s.segments.isEmpty && s.interim.isEmpty)
                  EmptyHint(settings.hasGemini ? '开始说话，转录会出现在这里' : '没有 API Key，本次只录音', icon: Icons.graphic_eq),
                for (final seg in s.segments) _Line(time: clock(seg.startMs), text: seg.text, translation: seg.translation),
                if (s.interim.isNotEmpty) _Line(time: clock(s.elapsedMs), text: s.interim, interim: true),
              ].map((w) => Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 760), child: w))).toList()),
            ),
          ]),
        ),
        Positioned(
          left: 12,
          right: 12,
          bottom: 12,
          child: SafeArea(
            top: false,
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 560),
                child: Glass(
                  radius: 28,
                  strong: true,
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
                  child: Column(mainAxisSize: MainAxisSize.min, children: [
                    Waveform(s.levels, active: !paused),
                    const SizedBox(height: 12),
                    Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                      _Control(
                        icon: Icons.flag_outlined,
                        color: c.amber,
                        label: '标记',
                        onTap: () {
                          ref.read(recordingControllerProvider.notifier).mark();
                          toast(context, '已在 ${clock(s.elapsedMs)} 处标记');
                        },
                      ),
                      Column(mainAxisSize: MainAxisSize.min, children: [
                        RecordButton(size: 72, recording: true, onPressed: stopping ? null : _stop),
                        const SizedBox(height: 6),
                        Text('停止并保存', style: TStyle.caption(context)),
                      ]),
                      _Control(
                        icon: paused ? Icons.play_arrow_rounded : Icons.pause_rounded,
                        label: paused ? '继续' : '暂停',
                        onTap: () {
                          final ctl = ref.read(recordingControllerProvider.notifier);
                          paused ? ctl.resume() : ctl.pause();
                        },
                      ),
                    ]),
                  ]),
                ),
              ),
            ),
          ),
        ),
      ]),
    );
  }
}

class _Line extends StatelessWidget {
  const _Line({required this.time, required this.text, this.translation, this.interim = false});
  final String time;
  final String text;
  final String? translation;
  final bool interim;

  @override
  Widget build(BuildContext context) {
    final c = context.c;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(width: 64, child: Padding(padding: const EdgeInsets.only(top: 3), child: Text(time, style: TStyle.mono(context)))),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(text, style: TStyle.transcript(context).copyWith(color: interim ? c.text3 : c.text1)),
            if (translation != null && translation!.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: Text(translation!, style: TStyle.body(context).copyWith(color: c.text2)),
              ),
          ]),
        ),
      ]),
    );
  }
}

class _Control extends StatelessWidget {
  const _Control({required this.icon, required this.label, required this.onTap, this.color});
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final Color? color;

  @override
  Widget build(BuildContext context) => Column(mainAxisSize: MainAxisSize.min, children: [
    CircleIconBtn(icon, size: 52, color: color, onPressed: onTap),
    const SizedBox(height: 6),
    Text(label, style: TStyle.caption(context)),
  ]);
}

/// Asks where to save a stopped recording. Returns true if saved, false if discarded.
Future<bool?> showSaveSheet(BuildContext context, WidgetRef ref, {required String recordingId, String? defaultProjectId}) {
  final body = _SaveSheet(recordingId: recordingId, defaultProjectId: defaultProjectId);
  if (context.isDesktop) {
    return showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (_) => Dialog(
        backgroundColor: Colors.transparent,
        child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 460), child: Glass(radius: 26, strong: true, child: body)),
      ),
    );
  }
  return showModalBottomSheet<bool>(
    context: context,
    isDismissible: false,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
      child: Glass(radius: 28, strong: true, child: SafeArea(top: false, child: body)),
    ),
  );
}

class _SaveSheet extends ConsumerStatefulWidget {
  const _SaveSheet({required this.recordingId, this.defaultProjectId});
  final String recordingId;
  final String? defaultProjectId;

  @override
  ConsumerState<_SaveSheet> createState() => _SaveSheetState();
}

class _SaveSheetState extends ConsumerState<_SaveSheet> {
  final title = TextEditingController();
  String? projectId;
  bool loaded = false;

  @override
  void initState() {
    super.initState();
    projectId = widget.defaultProjectId;
    ref.read(repoProvider).recording(widget.recordingId).then((r) {
      if (r != null && mounted) setState(() => title.text = r.title);
      loaded = true;
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.c;
    final projects = ref.watch(projectsProvider).value ?? const [];
    Widget option(String? id, String name, Color color) {
      final sel = projectId == id;
      return InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: () => setState(() => projectId = id),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(color: sel ? c.selected : Colors.transparent, borderRadius: BorderRadius.circular(12)),
          child: Row(children: [
            id == null ? Icon(Icons.inbox_outlined, size: 18, color: c.text2) : Dot(color, size: 10),
            const SizedBox(width: 10),
            Expanded(child: Text(name, style: TStyle.body(context))),
            if (sel) Icon(Icons.check, size: 18, color: c.brand),
          ]),
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('保存录音', style: TStyle.title(context)),
        const SizedBox(height: 16),
        FieldRow(label: '标题', child: TextField(controller: title)),
        Text('保存到', style: TStyle.bodyStrong(context)),
        const SizedBox(height: 6),
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 280),
          child: ListView(shrinkWrap: true, children: [
            for (final p in projects) option(p.id, p.name, c.project(p.color)),
            option(null, '未归档（以后再整理）', c.text3),
            TextButton.icon(
              style: TextButton.styleFrom(alignment: Alignment.centerLeft, foregroundColor: c.brand),
              onPressed: () async {
                final id = await createProjectDialog(context, ref);
                if (id != null) setState(() => projectId = id);
              },
              icon: const Icon(Icons.add, size: 18),
              label: const Text('新建项目'),
            ),
          ]),
        ),
        const SizedBox(height: 16),
        Row(children: [
          Btn('丢弃', kind: BtnKind.danger, onPressed: () async {
            if (!await confirm(context, '丢弃这段录音？', '音频和转录都会删除，无法恢复。', ok: '丢弃')) return;
            await ref.read(repoProvider).deleteRecording(widget.recordingId);
            if (context.mounted) Navigator.pop(context, false);
          }),
          const Spacer(),
          Btn('保存', kind: BtnKind.primary, onPressed: () async {
            await saveRecording(
              ref.read(repoProvider),
              ref.read(jobsProvider),
              widget.recordingId,
              projectId: projectId,
              title: title.text.trim().isEmpty ? '未命名录音' : title.text.trim(),
            );
            if (context.mounted) {
              Navigator.pop(context, true);
              final name = projects.where((p) => p.id == projectId).firstOrNull?.name ?? '未归档';
              toast(context, '已保存到「$name」${ref.read(settingsProvider).autoRefine ? '，正在后台精修转录' : ''}');
            }
          }),
        ]),
      ]),
    );
  }
}

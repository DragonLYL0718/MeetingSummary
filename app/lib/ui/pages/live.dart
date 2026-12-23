import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../ai/system_live.dart';
import '../../core/format.dart';
import '../../core/lang.dart';
import '../../l10n/l10n.dart';
import '../../settings/settings.dart';
import '../../state/recording.dart';
import '../../state/services.dart';
import '../../state/voices.dart';
import '../common.dart';
import '../lang_picker.dart';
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
    final recording = ref.read(recordingControllerProvider);
    final id = await ctl.stop();
    if (!mounted || id == null) return;
    await showSaveSheet(context, ref,
        recordingId: id, defaultProjectId: recording.projectId, defaults: recording.defaults);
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
        : ref.watch(allProjectsProvider).value?.where((p) => p.id == s.projectId).firstOrNull;
    final started = s.startedAt == 0 ? DateTime.now() : fromMs(s.startedAt);
    final paused = s.status == RecStatus.paused;
    final speaker = s.active ? ref.watch(liveVoiceProvider) : null;

    if (s.status == RecStatus.idle && !stopping) {
      return PageFrame(
        child: Center(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(s.problem ?? tr('No recording in progress'), style: TStyle.body(context)),
            const SizedBox(height: 12),
            Btn(tr('Back'), onPressed: () => Navigator.of(context).maybePop()),
          ]),
        ),
      );
    }

    final bilingual = settings.bilingual;
    final showOriginal = bilingual || !s.translate || s.translationProblem != null;
    final target = (Lang.decode(s.translateTo) ?? settings.translateLang).name;
    return PageFrame(
      child: Stack(children: [
        Positioned.fill(
          child: SelectionArea(
            child: CustomScrollView(controller: scroll, slivers: [
              SliverPadding(
                padding: EdgeInsets.fromLTRB(context.isDesktop ? 40 : 16, context.isDesktop ? 28 + contentTopInset : 8, context.isDesktop ? 40 : 16, 0),
                sliver: SliverToBoxAdapter(
                  child: Column(children: [
                    Row(children: [
                      CircleIconBtn(context.isDesktop ? Icons.arrow_back : Icons.expand_more,
                          tooltip: tr('Back (recording continues)'), onPressed: () => Navigator.of(context).maybePop()),
                      const Spacer(),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 5),
                        decoration: BoxDecoration(color: c.recordSoft, borderRadius: BorderRadius.circular(999)),
                        child: Row(mainAxisSize: MainAxisSize.min, children: [
                          Dot(paused ? c.text3 : c.record),
                          const SizedBox(width: 6),
                          Text(paused ? tr('Paused') : (stopping ? tr('Saving…') : tr('Recording')),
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
                    Text(tr('{0} · started {1} {2}', [project?.name ?? tr('Unfiled'), dayDate(started), hm(started)]), style: TStyle.caption(context)),
                    const SizedBox(height: 14),
                    Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.center, children: [
                      Tag(project?.name ?? tr('Pick a project after stopping'), icon: Icons.folder_outlined),
                      Tag(speechLabel(s.languages, system: s.systemTranscription), icon: Icons.translate),
                      if (speaker != null) Tag(tr('Possibly {0}', [speaker]), icon: Icons.record_voice_over_outlined, tone: Tone.blue),
                      GestureDetector(
                        onTap: () => ref.read(recordingControllerProvider.notifier).setTranslate(!s.translate),
                        child: Tag(
                          !s.translate ? tr('Translation: off') : (s.systemTranslation ? tr('{0} → {1}', [systemLiveName, target]) : tr('Into {0}', [target])),
                          icon: Icons.language,
                          tone: s.translate ? Tone.blue : Tone.neutral,
                        ),
                      ),
                    ]),
                    if (s.translate) ...[
                      const SizedBox(height: 12),
                      Segmented<bool>(
                        options: [(true, tr('Original + translation')), (false, tr('Translation only'))],
                        value: bilingual,
                        onChanged: (v) => ref.read(settingsProvider.notifier).update((a) => a.copyWith(bilingual: v)),
                      ),
                    ],
                    if (s.usingLiveFallback && s.problem == null) ...[
                      const SizedBox(height: 8),
                      Text(tr('Live transcription fallback · {0}', [s.liveModel]), style: TStyle.caption(context)),
                    ],
                    if (s.translate && s.translationFallback != null && s.translationProblem == null) ...[
                      const SizedBox(height: 8),
                      Text(tr('Live translation fallback · {0}', [s.translationFallback]), style: TStyle.caption(context)),
                    ],
                    if (s.captureProblem != null) ...[const SizedBox(height: 12), Note(s.captureProblem!)],
                    if (s.problem != null) ...[const SizedBox(height: 12), Note(s.problem!)],
                    if (s.translate && s.translationProblem != null) ...[const SizedBox(height: 12), Note(s.translationProblem!)],
                    const SizedBox(height: 20),
                  ]),
                ),
              ),
              SliverPadding(
                padding: EdgeInsets.fromLTRB(context.isDesktop ? 40 : 16, 0, context.isDesktop ? 40 : 16, 220),
                sliver: SliverList.list(children: [
                  if (s.segments.isEmpty && s.interim.isEmpty && s.problem == null)
                    EmptyHint(tr('Start talking and the transcript appears here'), icon: Icons.graphic_eq),
                  for (final seg in s.segments) _Line(time: clock(seg.startMs), text: seg.text, translation: seg.translation, original: showOriginal),
                  if (s.interim.isNotEmpty) _Line(time: clock(s.elapsedMs), text: s.interim, interim: true),
                ].map((w) => Center(child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 760), child: w))).toList()),
              ),
            ]),
          ),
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
                    FittedBox(fit: BoxFit.scaleDown, child: Waveform(s.levels, active: !paused)),
                    const SizedBox(height: 12),
                    Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
                      _Control(
                        icon: Icons.flag_outlined,
                        color: c.amber,
                        label: tr('Mark'),
                        onTap: () {
                          ref.read(recordingControllerProvider.notifier).mark();
                          toast(context, tr('Marked at {0}', [clock(s.elapsedMs)]));
                        },
                      ),
                      Flexible(
                        child: Column(mainAxisSize: MainAxisSize.min, children: [
                          RecordButton(size: 72, recording: true, onPressed: stopping ? null : _stop),
                          const SizedBox(height: 6),
                          Text(tr('Stop and save'), style: TStyle.caption(context), textAlign: TextAlign.center),
                        ]),
                      ),
                      _Control(
                        icon: paused ? Icons.play_arrow_rounded : Icons.pause_rounded,
                        label: paused ? tr('Resume') : tr('Pause'),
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
  const _Line({required this.time, required this.text, this.translation, this.interim = false, this.original = true});
  final String time;
  final String text;
  final String? translation;
  final bool interim;

  /// False shows only the translation, with the original as a faded stand-in until it arrives.
  final bool original;

  @override
  Widget build(BuildContext context) {
    final c = context.c;
    final hasTranslation = translation != null && translation!.isNotEmpty;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(width: 64, child: Padding(padding: const EdgeInsets.only(top: 3), child: Text(time, style: TStyle.mono(context)))),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            if (!original && hasTranslation)
              Text(translation!, style: TStyle.transcript(context).copyWith(color: c.text1))
            else
              Text(text, style: TStyle.transcript(context).copyWith(color: interim || !original ? c.text3 : c.text1)),
            if (original && hasTranslation)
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
Future<bool?> showSaveSheet(BuildContext context, WidgetRef ref, {
  required String recordingId,
  String? defaultProjectId,
  RecordingDefaults? defaults,
}) {
  final body = PopScope(
    canPop: false,
    child: _SaveSheet(recordingId: recordingId, defaultProjectId: defaultProjectId, defaults: defaults),
  );
  if (context.isDesktop) {
    return showAppDialog<bool>(
      context,
      dismissible: false,
      (_) => Dialog(
        backgroundColor: Colors.transparent,
        elevation: 0,
        shape: const RoundedRectangleBorder(),
        child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 460), child: DialogPanel(child: body)),
      ),
    );
  }
  return showModalBottomSheet<bool>(
    context: context,
    isDismissible: false,
    enableDrag: false,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(ctx).bottom),
      child: DialogPanel(radius: 28, child: SafeArea(top: false, child: body)),
    ),
  );
}

class _SaveSheet extends ConsumerStatefulWidget {
  const _SaveSheet({required this.recordingId, this.defaultProjectId, this.defaults});
  final String recordingId;
  final String? defaultProjectId;
  final RecordingDefaults? defaults;

  @override
  ConsumerState<_SaveSheet> createState() => _SaveSheetState();
}

class _SaveSheetState extends ConsumerState<_SaveSheet> {
  final title = TextEditingController();
  String? projectId;
  bool saving = false;

  @override
  void initState() {
    super.initState();
    projectId = widget.defaultProjectId;
    ref.read(repoProvider).recording(widget.recordingId).then((r) {
      if (r != null && mounted && title.text.isEmpty) title.text = r.title;
    });
  }

  @override
  void dispose() {
    title.dispose();
    super.dispose();
  }

  Future<bool?> _keepAudioIfEmpty() async {
    if (!mounted) return null;
    return showAppDialog<bool>(
      context,
      dismissible: false,
      (ctx) => AlertDialog(
        title: Text(tr('No live transcript'), style: TStyle.title(ctx)),
        content: Text(
          tr('Text-only mode is on, but there is no text to save. Keep the audio on this device until transcription succeeds, or permanently discard the recording.'),
          style: TStyle.body(ctx),
        ),
        actions: [
          Btn(tr('Discard'), kind: BtnKind.danger, onPressed: () => Navigator.pop(ctx, false)),
          Btn(tr('Keep audio for retry'), kind: BtnKind.primary, onPressed: () => Navigator.pop(ctx, true)),
        ],
      ),
    );
  }

  Future<void> _save() async {
    if (saving) return;
    setState(() => saving = true);
    try {
      final result = await ref.read(jobsProvider).saveRecording(
        widget.recordingId,
        projectId: projectId,
        defaults: widget.defaults,
        title: title.text.trim().isEmpty ? tr('Untitled recording') : title.text.trim(),
        keepAudioIfEmpty: _keepAudioIfEmpty,
      );
      if (!mounted || result == null) return;
      final name = ref.read(allProjectsProvider).value?.where((p) => p.id == projectId).firstOrNull?.name ?? tr('Unfiled');
      Navigator.pop(context, result != SaveResult.discarded);
      if (result != SaveResult.discarded) {
        toast(context, tr('Saved to "{0}"{1}', [name, result == SaveResult.refining ? tr('; refining the transcript in the background') : '']));
      }
    } catch (e) {
      if (mounted) toast(context, '$e');
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final c = context.c;
    final projects = ref.watch(projectsProvider);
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
        Text(tr('Save recording'), style: TStyle.title(context)),
        const SizedBox(height: 16),
        FieldRow(label: tr('Title'), child: TextField(controller: title)),
        Text(tr('Save to'), style: TStyle.bodyStrong(context)),
        const SizedBox(height: 6),
        ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 280),
          child: ListView(shrinkWrap: true, children: [
            for (final p in projects) option(p.id, p.name, c.project(p.color)),
            option(null, tr('Unfiled (sort later)'), c.text3),
            TextButton.icon(
              style: TextButton.styleFrom(alignment: Alignment.centerLeft, foregroundColor: c.brand),
              onPressed: () async {
                final id = await createProjectDialog(context, ref);
                if (id != null) setState(() => projectId = id);
              },
              icon: const Icon(Icons.add, size: 18),
              label: Text(tr('New project')),
            ),
          ]),
        ),
        const SizedBox(height: 16),
        Row(children: [
          Btn(tr('Discard'), kind: BtnKind.danger, onPressed: saving ? null : () async {
            if (!await confirm(context, tr('Discard this recording?'), tr('The audio and transcript will be deleted for good.'), ok: tr('Discard'))) return;
            await ref.read(repoProvider).deleteRecording(widget.recordingId);
            if (context.mounted) Navigator.pop(context, false);
          }),
          const Spacer(),
          Btn(tr('Save'), kind: BtnKind.primary, busy: saving, onPressed: _save),
        ]),
      ]),
    );
  }
}

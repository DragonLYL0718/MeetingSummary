import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../ai/system_live.dart';
import '../../core/format.dart';
import '../../core/lang.dart';
import '../../data/recording_notes.dart';
import '../../l10n/l10n.dart';
import '../../local/packs.dart';
import '../../settings/settings.dart';
import '../../state/recording.dart';
import '../../state/services.dart';
import '../../state/voices.dart';
import '../common.dart';
import '../lang_picker.dart';
import '../language_packs.dart';
import '../recording_notes.dart';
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
    final root = Navigator.of(context, rootNavigator: true);
    String? id;
    try {
      id = recording.localTranscription || recording.localTranslation
          ? await _stopLocal(root, ctl)
          : await ctl.stop();
    } catch (error) {
      if (mounted) {
        setState(() => stopping = false);
        toast(context, '$error');
      }
      return;
    }
    if (id == null) {
      if (mounted) setState(() => stopping = false);
      return;
    }
    // Resizing across the sidebar breakpoint can replace the live page.
    final saveContext = mounted ? context : root.overlay?.context;
    if (saveContext == null || !saveContext.mounted) return;
    await showSaveSheet(
      saveContext, mounted ? ref : null,
      recordingId: id,
      defaultProjectId: recording.projectId,
      defaults: recording.defaults,
      incomplete: ctl.lastIncomplete && ctl.lastHasText,
      translationIncomplete: ctl.lastTranslationIncomplete,
    );
    if (mounted) Navigator.of(context).maybePop();
  }

  /// Keep the desktop sidebar and platform back gesture from dismissing the
  /// recording while the last local captions drain. Never block on a download.
  Future<String?> _stopLocal(NavigatorState root, RecordingController ctl) async {
    final progress = DialogRoute<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => PopScope(
        canPop: false,
        child: AlertDialog(
          content: Row(children: [
            const SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2)),
            const SizedBox(width: 16),
            Expanded(child: Text(tr('Saving…'), style: TStyle.body(ctx))),
          ]),
        ),
      ),
    );
    unawaited(root.push(progress));
    void dismiss() {
      if (root.mounted && progress.isActive) root.removeRoute(progress);
    }
    // Caption processing is bounded separately. If device storage stalls,
    // release the modal without interrupting the write or starting a second one.
    final timer = Timer(const Duration(seconds: 25), dismiss);
    try {
      return await ctl.stop();
    } finally {
      timer.cancel();
      dismiss();
    }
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
    final target = Lang.decode(s.translateTo) ?? settings.translateLang;
    final localTranslation = s.translate && s.localTranslation;
    final route = localTranslation ? ref.watch(localPacksProvider)
        .route(s.localSource?.code ?? '', target.code, speech: false, translation: true) : null;
    final showOriginal = bilingual || !s.translate || s.translationProblem != null ||
        (route != null && (!route.translationSupported || route.packs.isEmpty || route.missing.isNotEmpty));
    final translationLabel = s.systemTranslation || s.localTranslation
        ? tr('{0} → {1}', [s.localTranslation ? tr('Local') : systemLiveName, target.name])
        : tr('Into {0}', [target.name]);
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
                      Tag(s.localTranscription
                          ? tr('Local · {0}', [s.localSource?.name ?? tr('No language selected')])
                          : speechLabel(s.languages, system: s.systemTranscription), icon: Icons.translate),
                      if (speaker != null) Tag(tr('Possibly {0}', [speaker]), icon: Icons.record_voice_over_outlined, tone: Tone.blue),
                      GestureDetector(
                        onTap: () => ref.read(recordingControllerProvider.notifier).setTranslate(!s.translate),
                        child: Tag(
                          !s.translate ? tr('Translation: off') : translationLabel,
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
                    if (s.localTranscription && s.translate && !s.systemTranslation && !s.localTranslation && s.translationProblem == null)
                      Note(tr('Gemini receives completed captions for live translation.'), tone: Tone.blue),
                    if (!stopping && (s.localTranscription || localTranslation)) ...[
                      const SizedBox(height: 12),
                      LocalPackRoute(
                        source: s.localSource,
                        target: target,
                        speech: s.localTranscription,
                        translation: localTranslation,
                        recording: true,
                      ),
                    ],
                    if (s.localStartMs != null && s.localStartMs! > 0)
                      Note(tr('No live transcript from {0} to {1}.', [clock(0), clock(s.localStartMs!)])),
                    const SizedBox(height: 20),
                  ]),
                ),
              ),
              SliverPadding(
                padding: EdgeInsets.fromLTRB(context.isDesktop ? 40 : 16, 0, context.isDesktop ? 40 : 16, 220),
                sliver: SliverList.list(children: [
                  if (s.segments.isEmpty && s.interim.isEmpty && s.problem == null && (!s.localTranscription || s.localStartMs != null))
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
                    Row(children: [
                      Expanded(child: FittedBox(fit: BoxFit.scaleDown, child: Waveform(s.levels, active: !paused))),
                      if (s.recordingId != null && !stopping && (s.status == RecStatus.recording || paused)) ...[
                        const SizedBox(width: 8),
                        LiveNotesButton(recordingId: s.recordingId!),
                      ],
                    ]),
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
Future<bool?> showSaveSheet(BuildContext context, WidgetRef? ref, {
  required String recordingId,
  String? defaultProjectId,
  RecordingDefaults? defaults,
  bool incomplete = false,
  bool translationIncomplete = false,
}) {
  final body = PopScope(
    canPop: false,
    child: SingleChildScrollView(
      child: _SaveSheet(
        recordingId: recordingId,
        defaultProjectId: defaultProjectId,
        defaults: defaults,
        incomplete: incomplete,
        translationIncomplete: translationIncomplete,
      ),
    ),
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
  const _SaveSheet({
    required this.recordingId,
    this.defaultProjectId,
    this.defaults,
    required this.incomplete,
    required this.translationIncomplete,
  });
  final String recordingId;
  final String? defaultProjectId;
  final RecordingDefaults? defaults;
  final bool incomplete;
  final bool translationIncomplete;

  @override
  ConsumerState<_SaveSheet> createState() => _SaveSheetState();
}

class _SaveSheetState extends ConsumerState<_SaveSheet> {
  final title = TextEditingController();
  String? projectId;
  int noteCount = 0;
  bool saving = false;

  @override
  void initState() {
    super.initState();
    projectId = widget.defaultProjectId;
    ref.read(repoProvider).recording(widget.recordingId).then((r) {
      if (r != null && mounted && title.text.isEmpty) title.text = r.title;
    });
    ref.read(repoProvider).recordingNoteDrafts(widget.recordingId).then((drafts) {
      if (mounted && drafts.isNotEmpty) setState(() => noteCount = drafts.length);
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
        title: Text(widget.incomplete ? tr('Incomplete live transcript') : tr('No live transcript'), style: TStyle.title(ctx)),
        content: Text(
          widget.incomplete
              ? tr('Some audio was not transcribed. Saving only the text permanently deletes the entire audio recording, including the missing parts.')
              : noteCount > 0
                  ? tr('There is no transcript. Keep the audio and your notes, or permanently discard both.')
                  : tr('Text-only mode is on, but there is no text to save. Keep the audio on this device until transcription succeeds, or permanently discard the recording.'),
          style: TStyle.body(ctx),
        ),
        actions: [
          Btn(widget.incomplete ? tr('Save text only') : tr('Discard'), kind: BtnKind.danger, onPressed: () => Navigator.pop(ctx, false)),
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
        incomplete: widget.incomplete,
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
        if (noteCount > 0) ...[
          const SizedBox(height: 8),
          Text(tr('Personal notes to save with this recording: {0}', [noteCount]), style: TStyle.body(context)),
        ],
        const SizedBox(height: 16),
        if (widget.translationIncomplete) ...[
          Note(tr('Some translations could not be completed. The original text was kept.')),
          const SizedBox(height: 12),
        ],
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
            if (!await confirm(context, tr('Discard this recording?'), tr('The audio, transcript and personal notes will be deleted for good.'), ok: tr('Discard'))) return;
            if (!context.mounted) return;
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

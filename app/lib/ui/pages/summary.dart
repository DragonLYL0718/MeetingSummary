import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../ai/summarizer.dart';
import '../../ai/gemini_retry.dart';
import '../../core/format.dart';
import '../../core/lang.dart';
import '../../core/models.dart';
import '../../data/database.dart';
import '../../data/repo.dart';
import '../../l10n/l10n.dart';
import '../../settings/settings.dart';
import '../../state/services.dart';
import '../../state/summary_jobs.dart';
import '../../state/summary_languages.dart';
import '../common.dart';
import '../lang_picker.dart';
import '../retry_notice.dart';
import '../share_summary.dart';
import '../summary_editor.dart';
import '../summary_updates.dart';
import '../theme.dart';
import '../translation_sync.dart';
import '../widgets.dart';
import 'recording_detail.dart';

/// Returns the summary id when the user waits here. Dismissal leaves the job running.
Future<String?> showSummarySheet(BuildContext context, {
  required String? projectId, required List<String> recordingIds, bool resume = false, String? replacingId,
}) {
  final body = Material(
    type: MaterialType.transparency,
    child: _SummarySheet(projectId: projectId, recordingIds: recordingIds, resume: resume, replacingId: replacingId),
  );
  if (context.isDesktop) {
    return showAppDialog<String>(
      context,
      (_) => Dialog(
        backgroundColor: Colors.transparent,
        elevation: 0,
        shape: const RoundedRectangleBorder(),
        alignment: Alignment.centerRight,
        insetPadding: const EdgeInsets.all(12),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560, maxHeight: 860),
          child: DialogPanel(child: body),
        ),
      ),
    );
  }
  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (ctx) => ConstrainedBox(
      constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(ctx).height * 0.9),
      child: DialogPanel(radius: 28, child: SafeArea(top: false, child: body)),
    ),
  );
}

/// A compact way back to a task, including summaries of multiple unfiled recordings.
class SummaryJobsPanel extends ConsumerWidget {
  const SummaryJobsPanel({super.key, this.include});
  final bool Function(SummaryJob)? include;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final jobs = ref.watch(summaryJobsProvider);
    final c = context.c;
    final cards = <Widget>[];
    for (final MapEntry(:key, value: job) in jobs.entries) {
      if (include?.call(job) == false) continue;
      // The user can delete a finished summary from another page or device.
      if (job.summaryId case final id?) {
        if (ref.watch(summaryProvider(id)).value?.deleted != false) continue;
      }
      final failed = job.error != null;
      final status = switch (job) {
        SummaryJob(summaryId: != null) => tr('Summary ready · View summary'),
        SummaryJob(error: != null) => tr('Summary failed · Review'),
        SummaryJob(saving: true) => tr('Saving…'),
        SummaryJob(wait: != null) => tr('Summary paused · Retry {0} pending', [job.retries + 1]),
        SummaryJob(usingFallback: true) => tr('Using fallback model · {0}', [job.model]),
        _ => tr('Generating summary…'),
      };
      final title = job.recordingIds.length == 1
          ? job.firstTitle
          : tr('{0} recordings · {1}', [job.recordingIds.length, job.firstTitle]);
      cards.add(Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: AppCard(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          onTap: () async {
            final id = job.summaryId ?? await showSummarySheet(
              context, projectId: job.projectId, recordingIds: job.recordingIds, resume: true,
            );
            if (id == null || !context.mounted) return;
            if (job.summaryId != null) ref.read(summaryJobsProvider.notifier).dismiss(key);
            await openPage(context, SummaryDetailPage(summaryId: id));
          },
          child: Row(children: [
            Icon(failed ? Icons.error_outline : job.wait != null ? Icons.schedule : Icons.auto_awesome,
                color: failed ? c.record : job.wait != null ? c.amber : c.brand, size: 18),
            const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(status, style: TStyle.bodyStrong(context)),
              Text(title, style: TStyle.caption(context), maxLines: 1, overflow: TextOverflow.ellipsis),
            ])),
            if (job.running)
              Icon(Icons.chevron_right, color: c.text3)
            else
              IconButton(tooltip: tr('Dismiss'), icon: const Icon(Icons.close, size: 18),
                  onPressed: () => ref.read(summaryJobsProvider.notifier).dismiss(key)),
          ]),
        ),
      ));
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: cards);
  }
}

class _SummarySheet extends ConsumerStatefulWidget {
  const _SummarySheet({required this.projectId, required this.recordingIds, required this.resume, this.replacingId});
  final String? projectId;
  final List<String> recordingIds;
  final bool resume;
  final String? replacingId;

  @override
  ConsumerState<_SummarySheet> createState() => _SummarySheetState();
}

class _SummarySheetState extends ConsumerState<_SummarySheet> {
  String template = 'meeting';
  final extra = TextEditingController();
  late final jobKey = summaryJobKey(widget.projectId, widget.recordingIds);
  bool get busy => ref.read(summaryJobsProvider)[jobKey]?.running == true;
  List<Recording> recs = [];
  // null requires a choice when there are matches. Empty means an explicit
  // independent copy. A disappearing selection must never update another row.
  late String? replacingId = widget.replacingId;

  @override
  void initState() {
    super.initState();
    ref.read(repoProvider).recordingsByIds(widget.recordingIds).then((r) => mounted ? setState(() => recs = r) : null);
    final job = ref.read(summaryJobsProvider)[jobKey];
    if (widget.resume && job?.summaryId != null) {
      // The job finished between tapping its card and building this route.
      WidgetsBinding.instance.addPostFrameCallback((_) => _finish(job!.summaryId!));
    } else if (job != null && job.summaryId == null) {
      replacingId = job.replacing?.id ?? '';
      template = job.templateId;
      extra.text = job.extra;
    } else if (widget.projectId != null) {
      ref.read(repoProvider).project(widget.projectId!).then((p) {
        if (p != null && mounted && !busy) setState(() => template = p.template);
      });
    }
  }

  @override
  void dispose() {
    extra.dispose();
    super.dispose();
  }

  void _finish(String id) {
    // A dismissed sheet can still be mounted during its exit animation.
    if (!mounted || ModalRoute.of(context)?.isCurrent != true) return;
    Navigator.pop(context, id);
    ref.read(summaryJobsProvider.notifier).dismiss(jobKey);
  }

  void _generate(Summary? replacing) {
    if (busy) return;
    FocusScope.of(context).unfocus();
    ref.read(summaryJobsProvider.notifier).start(
      projectId: widget.projectId,
      recordingIds: widget.recordingIds,
      firstTitle: recs.first.title,
      templateId: template,
      extra: extra.text,
      replacing: replacing,
    );
  }

  Future<void> _preview() async {
    final prompt = await ref.read(jobsProvider).buildSummaryPrompt(
      projectId: widget.projectId,
      recordingIds: widget.recordingIds,
      templateId: template,
      extra: extra.text,
    );
    if (mounted && !busy && ModalRoute.isCurrentOf(context) == true) await showPromptDialog(context, prompt);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.c;
    final settings = ref.watch(settingsProvider);
    final selected = summaryJobsProvider.select((all) => all[jobKey]);
    final job = ref.watch(selected);
    ref.listen(selected, (previous, next) {
      if (next?.summaryId case final id?) _finish(id);
    });
    final busy = job?.running == true;
    final summaries = ref.watch(allSummariesProvider).value;
    final matches = (summaries ?? const <Summary>[])
        .where((s) => matchesSummary(s, widget.projectId, widget.recordingIds)).toList();
    final target = matches.where((s) => s.id == replacingId).firstOrNull;
    final needsChoice = target == null && replacingId != '' && (matches.isNotEmpty || replacingId != null);
    final model = busy && job!.usingFallback
        ? tr('Using fallback model · {0}', [job.model])
        : busy ? job!.model : settings.summaryModel;
    final total = recs.fold<int>(0, (a, r) => a + r.durationMs);
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Kicker(matches.isEmpty ? 'NEW SUMMARY' : 'SUMMARY'),
        const SizedBox(height: 8),
        Text(matches.isEmpty ? tr('Summarize') : tr('Summarize again'), style: TStyle.title(context)),
        const SizedBox(height: 4),
        Text(tr('{0} recordings · {1} total · {2}', [recs.length, duration(total), model]), style: TStyle.caption(context)),
        const SizedBox(height: 16),
        Flexible(
          child: ListView(shrinkWrap: true, children: [
            if (job?.error case final error?) ...[Note(error, tone: Tone.red), const SizedBox(height: 10)],
            if (matches.isNotEmpty || needsChoice) ...[
              Text(tr('Choose a summary to update or save a new one.'), style: TStyle.bodyStrong(context)),
              const SizedBox(height: 8),
              RadioGroup<String>(
                groupValue: replacingId,
                onChanged: (id) => setState(() => replacingId = id),
                child: Column(children: [
                  for (final s in matches)
                    RadioListTile<String>(
                      enabled: !busy, value: s.id, dense: true, contentPadding: EdgeInsets.zero,
                      title: Text(s.title, style: TStyle.bodyStrong(context)),
                      subtitle: Text('${dayDate(fromMs(s.createdAt))} · ${hm(fromMs(s.createdAt))} · ${s.model}'),
                      secondary: IconButton(
                        tooltip: tr('View summary'),
                        icon: const Icon(Icons.open_in_new, size: 18),
                        onPressed: busy ? null : () => Navigator.pop(context, s.id),
                      ),
                    ),
                  RadioListTile<String>(
                    enabled: !busy, value: '', dense: true, contentPadding: EdgeInsets.zero,
                    title: Text(tr('Save as a new summary')),
                  ),
                ]),
              ),
              if (target != null) ...[
                Note(tr('This replaces the selected summary. Existing to-dos stay and new suggestions need your approval.')),
                SummaryShareNotice(summaryId: target.id),
              ],
              const SizedBox(height: 14),
            ],
            for (var i = 0; i < recs.length; i++) ...[
              if (i > 0)
                Padding(
                  padding: const EdgeInsets.only(left: 12, bottom: 6),
                  child: Text(
                    tr('{0} gap', [duration((recs[i].startedAt - (recs[i - 1].endedAt ?? recs[i - 1].startedAt)).clamp(0, 1 << 40))]),
                    style: TStyle.caption(context).copyWith(color: c.text3),
                  ),
                ),
              Container(
                margin: const EdgeInsets.only(bottom: 6),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(color: c.canvas, borderRadius: BorderRadius.circular(12), border: Border.all(color: c.border)),
                child: Row(children: [
                  Icon(Icons.mic_none_rounded, size: 16, color: c.text2),
                  const SizedBox(width: 8),
                  Expanded(child: Text(recs[i].title, style: TStyle.body(context), overflow: TextOverflow.ellipsis)),
                  Text('${hm(fromMs(recs[i].startedAt))} · ${duration(recs[i].durationMs)}', style: TStyle.caption(context)),
                ]),
              ),
            ],
            const SizedBox(height: 14),
            Text(tr('Template'), style: TStyle.bodyStrong(context)),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: [
              for (final t in templates)
                ChoiceChip(
                  label: Text(t.label),
                  selected: template == t.id,
                  showCheckmark: false,
                  selectedColor: c.brand,
                  labelStyle: TextStyle(color: template == t.id ? c.onBrand : c.text1, fontSize: 13),
                  backgroundColor: c.canvas,
                  side: BorderSide(color: template == t.id ? Colors.transparent : c.border),
                  shape: const StadiumBorder(),
                  onSelected: busy ? null : (_) => setState(() => template = t.id),
                ),
            ]),
            const SizedBox(height: 8),
            Text(templateById(template).instructions, style: TStyle.caption(context)),
            const SizedBox(height: 14),
            FieldRow(
              label: tr('Extra instructions for this summary (optional)'),
              child: TextField(controller: extra, readOnly: busy, minLines: 2, maxLines: 4, decoration: InputDecoration(hintText: tr('e.g. Focus on the budget'))),
            ),
            Note(
              widget.projectId == null
                  ? tr('These recordings are not in a project, so no project memory is used or updated.')
                  : tr("Sent to the model together: project description, project memory, the project's summary prompt and the transcripts above."),
              tone: Tone.blue,
            ),
          ]),
        ),
        const SizedBox(height: 16),
        if (job?.wait case final next?) ...[
          RetryNotice(reason: next.reason, retryAt: next.retryAt, number: job!.retries + 1),
          const SizedBox(height: 10),
        ],
        if (busy) ...[
          Row(children: [
            if (job!.wait == null) ...[
              SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2, color: c.brand)),
              const SizedBox(width: 8),
            ],
            Expanded(child: Text(
              job.saving ? tr('Saving…') : job.wait != null ? tr('Retrying automatically until you stop.')
                  : job.retries > 0 ? tr('Generating… · Retry {0}', [job.retries]) : tr('Generating…'),
              style: TStyle.caption(context),
            )),
          ]),
          const SizedBox(height: 10),
          Wrap(alignment: WrapAlignment.end, spacing: 8, runSpacing: 8, children: [
            if (!job.saving)
              Btn(tr('Stop generation'), icon: Icons.stop_rounded, kind: BtnKind.danger,
                  onPressed: () => ref.read(summaryJobsProvider.notifier).stop(jobKey)),
            Btn(tr('Run in background'), kind: BtnKind.primary, onPressed: () => Navigator.pop(context)),
          ]),
        ] else
          Wrap(alignment: WrapAlignment.end, spacing: 4, runSpacing: 6, children: [
            Btn(tr('View prompt'), kind: BtnKind.ghost, onPressed: _preview),
            Btn(tr('Cancel'), kind: BtnKind.ghost, onPressed: () => Navigator.pop(context)),
            Btn(target == null ? tr('Generate') : tr('Update summary'), icon: Icons.auto_awesome, kind: BtnKind.primary,
                onPressed: settings.hasGemini && recs.isNotEmpty && summaries != null && !needsChoice
                    ? () => _generate(target) : null),
          ]),
      ]),
    );
  }
}

Future<void> showPromptDialog(BuildContext context, String prompt) => showAppDialog<void>(
  context,
  (ctx) => AlertDialog(
    title: Text(tr('Prompt sent to the model'), style: TStyle.title(ctx)),
    content: SizedBox(
      width: 640,
      height: 480,
      child: SingleChildScrollView(child: SelectableText(prompt, style: TStyle.mono(ctx, size: 12, color: ctx.c.text1))),
    ),
    actions: [
      Btn(tr('Copy'), onPressed: () => Clipboard.setData(ClipboardData(text: prompt))),
      Btn(tr('Off'), kind: BtnKind.primary, onPressed: () => Navigator.pop(ctx)),
    ],
  ),
);

class SummaryDetailPage extends ConsumerStatefulWidget {
  const SummaryDetailPage({super.key, required this.summaryId});
  final String summaryId;

  @override
  ConsumerState<SummaryDetailPage> createState() => _SummaryDetailPageState();
}

class _SummaryDetailPageState extends ConsumerState<SummaryDetailPage> {
  Lang? _selected;
  Lang? _loading;
  Lang? _failed;
  String? _error;
  String get summaryId => widget.summaryId;

  Future<void> _select(Lang? language) async {
    if (_loading != null) return;
    setState(() {
      _failed = null;
      _error = null;
      _loading = language;
      if (language == null) _selected = null;
    });
    if (language == null) return;
    try {
      await ref.read(summaryLanguagesProvider).load(summaryId, language, refresh: false, allowSnapshot: true);
      if (mounted) setState(() => _selected = language);
    } catch (e) {
      if (mounted) {
        setState(() {
          _failed = language;
          _error = switch (e) {
            StateError() => e.message,
            GeminiRateLimit() => e.message,
            _ => tr('Could not translate this summary. Your saved versions are unchanged.'),
          };
        });
      }
    } finally {
      if (mounted) setState(() => _loading = null);
    }
  }

  Future<void> _add(String encoded) async {
    final lang = encoded == otherLang
        ? (await askLanguages(context, ref, speech: false))?.firstOrNull
        : Lang.decode(encoded);
    if (!mounted || lang == null) return;
    await _select(lang == Lang.decode(ref.read(summaryProvider(summaryId)).value?.language) ? null : lang);
  }

  Future<void> _edit(SummaryVersion original) async {
    final saved = await editSummary(context, ref, original);
    if (!mounted || !saved) return;
    setState(() => _selected = null);
    await promptTranslationSync(context, ref, summaryId);
  }

  Future<void> _delete(Summary s) async {
    final confirmed = await showAppDialog<bool>(context, (ctx) => AlertDialog(
      scrollable: true,
      title: Text(tr('Delete this summary?'), style: TStyle.title(ctx)),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(tr('The recordings are not affected.')),
        SummaryShareNotice(summaryId: s.id, deleting: true),
      ]),
      actions: [
        Btn(tr('Cancel'), kind: BtnKind.ghost, onPressed: () => Navigator.pop(ctx, false)),
        Btn(tr('Delete'), kind: BtnKind.danger, onPressed: () => Navigator.pop(ctx, true)),
      ],
    ));
    if (!mounted || confirmed != true) return;
    await ref.read(repoProvider).updateSummary(s.id, const SummariesCompanion(deleted: Value(true)));
    if (mounted) Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(summaryProvider(summaryId)).value;
    if (s == null || s.deleted) return const PageFrame(child: SizedBox());
    final tasks = ref.watch(summaryTodosProvider(summaryId)).value;
    final original = SummaryVersion.original(s, tasks ?? const []);
    final translations = ref.watch(summaryTranslationsProvider(summaryId)).value ?? const <SummaryTranslation>[];
    final copies = {
      for (final row in translations)
        if (Lang.decode(row.language) case final lang?)
          if (lang != original.language) lang: row,
    };
    final row = copies[_selected];
    final saved = row == null || tasks == null ? null : SummaryVersion.saved(s, tasks, row);
    final version = saved ?? (row == null ? null : SummaryVersion.snapshot(s, row)) ?? original;
    final content = version.content;
    final todos = version.todos;
    final pending = pendingSummaryActions(s);
    final ready = tasks != null && original.complete && _loading == null;
    final project = s.projectId == null ? null : ref.watch(projectProvider(s.projectId!)).value;
    final recIds = (jsonDecode(s.recordingIds) as List).cast<String>();
    final c = context.c;

    Widget points(String title, List<SummaryPoint> list) => list.isEmpty
        ? const SizedBox()
        : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const SizedBox(height: 18),
            Text(title, style: TStyle.heading(context)),
            const SizedBox(height: 8),
            for (final p in list)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Padding(padding: const EdgeInsets.only(top: 8, right: 10), child: Dot(c.accent, size: 5)),
                  Expanded(
                    child: Text.rich(TextSpan(children: [
                      TextSpan(text: p.text, style: TStyle.body(context)),
                      if (p.ref.isNotEmpty) ...[
                        const WidgetSpan(child: SizedBox(width: 6)),
                        WidgetSpan(alignment: PlaceholderAlignment.middle, child: TimeRef(p.ref)),
                      ],
                    ])),
                  ),
                ]),
              ),
          ]);

    final main = AppCard(
      padding: const EdgeInsets.all(28),
      child: content.markdown.isNotEmpty ? MarkdownBody(
        markdown: content.markdown, todos: todos, taskIds: version.taskIds,
        onToggle: !ready || version.isSnapshot ? null : (item) => ref.read(repoProvider)
            .updateActionItem(item.id, ActionItemsCompanion(done: Value(!item.done))),
      ) : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (content.tldr.isNotEmpty)
          Container(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            decoration: BoxDecoration(
              color: c.blueSoft,
              borderRadius: BorderRadius.circular(12),
              border: Border(left: BorderSide(color: c.accent, width: 3)),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(version.labels['tldr']!, style: TStyle.caption(context).copyWith(color: c.brand)),
              const SizedBox(height: 4),
              Text(content.tldr, style: TStyle.bodyStrong(context)),
            ]),
          ),
        points(version.labels['points']!, content.points),
        points(version.labels['decisions']!, content.decisions),
        if (todos.isNotEmpty) ...[
          const SizedBox(height: 18),
          Text(version.labels['actions']!, style: TStyle.heading(context)),
          const SizedBox(height: 4),
          for (final t in todos) TodoTile(t, showProject: false, editable: row == null, readOnly: version.isSnapshot),
        ],
        if (content.openQuestions.isNotEmpty) ...[
          const SizedBox(height: 18),
          Text(version.labels['openQuestions']!, style: TStyle.heading(context)),
          const SizedBox(height: 8),
          for (final q in content.openQuestions)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Padding(padding: const EdgeInsets.only(top: 2, right: 8), child: Icon(Icons.help_outline, size: 16, color: c.amber)),
                Expanded(child: Text(q, style: TStyle.body(context))),
              ]),
            ),
        ],
      ]),
    );

    final side = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (pending.isNotEmpty) ...[
        _SuggestedActions(summary: s, actions: pending),
        const SizedBox(height: 16),
      ],
      if (project != null) _MemorySuggestions(summary: s),
      const SizedBox(height: 16),
      AppCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(tr('Sources'), style: TStyle.heading(context)),
          const SizedBox(height: 8),
          for (final r in (ref.watch(allRecordingsProvider).value ?? const <Recording>[]).where((r) => recIds.contains(r.id)))
            ListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              leading: Icon(Icons.mic_none_rounded, color: c.text2, size: 18),
              title: Text(r.title, style: TStyle.bodyStrong(context)),
              subtitle: Text('${hm(fromMs(r.startedAt))} · ${duration(r.durationMs)}', style: TStyle.caption(context)),
              trailing: Icon(Icons.chevron_right, color: c.text3),
              onTap: () => openPage(context, RecordingDetailPage(recordingId: r.id)),
            ),
          const SizedBox(height: 4),
          InkWell(
            onTap: () => showPromptDialog(context, s.prompt),
            child: Row(children: [
              Icon(Icons.description_outlined, size: 16, color: c.brand),
              const SizedBox(width: 6),
              Flexible(child: Text(tr('View the prompt and context used'), style: TStyle.body(context).copyWith(color: c.brand))),
            ]),
          ),
        ]),
      ),
    ]);

    return PageFrame(
      child: PageBody(children: [
        PageHeader(
          back: true,
          kicker: 'SUMMARY · ${s.model}',
          title: content.title,
          subtitle: tr('{0} {1} · {2} recordings{3}', [dayDate(fromMs(s.createdAt)), hm(fromMs(s.createdAt)), recIds.length, project == null ? '' : ' · ${project.name}']),
          actions: [
            Btn(row == null ? tr('Edit summary') : tr('Edit original'), icon: Icons.edit_outlined,
                onPressed: ready ? () => _edit(original) : null),
            Btn(tr('Regenerate'), icon: Icons.refresh, onPressed: () async {
              final id = await showSummarySheet(context, projectId: s.projectId, recordingIds: recIds, replacingId: s.id);
              if (id != null && id != s.id && context.mounted) {
                await Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => SummaryDetailPage(summaryId: id)));
              }
            }),
            Btn(tr('Copy Markdown'), icon: Icons.copy_rounded, onPressed: !ready ? null : () async {
              await Clipboard.setData(ClipboardData(text: version.toMarkdown()));
              if (context.mounted) toast(context, tr('Markdown copied'));
            }),
            Btn(tr('Delete'), icon: Icons.delete_outline, kind: BtnKind.ghost, onPressed: () => _delete(s)),
          ],
        ),
        Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
          if (_loading case final loading?)
            Btn(tr('Translating into {0}…', [loading.name]), busy: true)
          else ...[
            PickerChip(
              icon: Icons.language, label: version.language?.name ?? tr('Original'),
              items: [
                ('', original.language == null ? tr('Original') : tr('{0} · Original', [original.language!.name])),
                for (final e in copies.entries)
                  (e.key.encode(), SummaryVersion.saved(s, original.todos, e.value) != null
                      ? e.key.name : tr('{0} · Needs updating', [e.key.name])),
              ],
              onSelected: (value) => _select(Lang.decode(value)),
            ),
            PickerChip(
              icon: Icons.add, label: tr('Add language'),
              items: [
                for (final lang in commonLangs)
                  if (lang != original.language && !copies.containsKey(lang)) (lang.encode(), lang.name),
                (otherLang, tr('Other language…')),
              ],
              onSelected: _add,
            ),
          ],
          Btn(tr('Share link'), icon: Icons.link, kind: BtnKind.primary, onPressed: !ready
              ? null : () => showSummarySharing(context, s.id, language: row == null ? null : version.language)),
        ]),
        const SizedBox(height: 6),
        Text(tr('Adding or refreshing a language sends the summary and its to-dos to Gemini and uses your API quota.'),
            style: TStyle.caption(context)),
        SummaryPublicationStatus(id: s.id),
        TranslationSyncNotice(summary: s),
        if (tasks != null && !original.complete)
          Note(tr('Waiting for the summary and its to-dos to finish syncing.')),
        if (tasks != null)
          SummaryUpdates(key: ValueKey(summaryId), original: original,
              onSaved: () => setState(() => _selected = null)),
        if (_failed case final failed?) ...[
          const SizedBox(height: 8),
          Note(_error!, tone: Tone.red),
          Align(alignment: Alignment.centerLeft, child: Btn(tr('Retry'), dense: true, onPressed: () => _select(failed))),
        ],
        const SizedBox(height: 16),
        SummaryJobsPanel(include: (job) => job.summaryId != s.id && job.projectId == s.projectId &&
            job.recordingIds.length == recIds.length && job.recordingIds.every(recIds.contains)),
        LayoutBuilder(
          builder: (ctx, box) => box.maxWidth > 860
              ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Expanded(child: main),
                  const SizedBox(width: 20),
                  SizedBox(width: 340, child: side),
                ])
              : Column(children: [main, const SizedBox(height: 16), side]),
        ),
      ]),
    );
  }
}

class _SuggestedActions extends ConsumerWidget {
  const _SuggestedActions({required this.summary, required this.actions});
  final Summary summary;
  final List<SummaryAction> actions;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    Future<void> review(SummaryAction action, bool accept) async {
      final saved = await ref.read(repoProvider).reviewSummaryAction(summary, action, accept: accept);
      if (!saved && context.mounted) toast(context, tr('This suggestion is no longer pending.'));
    }

    return AppCard(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(tr('Suggested to-dos'), style: TStyle.heading(context)),
      Text(tr('Only accepted suggestions are added to your list and shared.'), style: TStyle.caption(context)),
      for (final a in actions) ...[
        const SizedBox(height: 12),
        Text([a.text, a.owner, a.due].where((s) => s.isNotEmpty).join(' · '), style: TStyle.body(context)),
        const SizedBox(height: 6),
        Wrap(spacing: 6, runSpacing: 6, children: [
          Btn(tr('Add'), icon: Icons.add, dense: true, onPressed: () => review(a, true)),
          Btn(tr('Dismiss'), kind: BtnKind.ghost, dense: true, onPressed: () => review(a, false)),
        ]),
      ],
    ]));
  }
}

class _MemorySuggestions extends ConsumerWidget {
  const _MemorySuggestions({required this.summary});
  final Summary summary;

  Future<String?> _edit(BuildContext context, MemorySuggestion suggestion) {
    var text = suggestion.text;
    return showAppDialog<String>(
      context,
      (ctx) => StatefulBuilder(builder: (ctx, setState) => AlertDialog(
        scrollable: true,
        title: Text(tr('Edit memory suggestion'), style: TStyle.title(ctx)),
        content: SizedBox(
          width: 440,
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(suggestion.section, style: TStyle.bodyStrong(ctx)),
            if (suggestion.replaces.isNotEmpty)
              Text(suggestion.replaces, style: TStyle.caption(ctx).copyWith(decoration: TextDecoration.lineThrough)),
            const SizedBox(height: 8),
            TextFormField(
              initialValue: suggestion.text,
              autofocus: true,
              minLines: 3,
              maxLines: 8,
              onChanged: (value) => setState(() => text = value),
            ),
          ]),
        ),
        actions: [
          Btn(tr('Cancel'), kind: BtnKind.ghost, onPressed: () => Navigator.pop(ctx)),
          Btn(tr('Save and accept'), kind: BtnKind.primary,
              onPressed: text.trim().isEmpty ? null : () => Navigator.pop(ctx, text)),
        ],
      )),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.c;
    final list = MemorySuggestion.decodeList(summary.suggestions);
    final pending = [for (var i = 0; i < list.length; i++) if (list[i].status == 'pending') i];
    final repo = ref.read(repoProvider);
    return AppCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Icon(Icons.menu_book_outlined, size: 18, color: c.brand),
          const SizedBox(width: 8),
          Expanded(child: Text(tr('Suggested memory updates'), style: TStyle.heading(context))),
          Text('${list.length}', style: TStyle.caption(context)),
        ]),
        const SizedBox(height: 4),
        Text(list.isEmpty ? tr('Nothing to add to the memory this time.') : tr('The model found {0} things worth adding to the memory.', [list.length]),
            style: TStyle.caption(context)),
        const SizedBox(height: 10),
        for (var i = 0; i < list.length; i++)
          Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: list[i].status == 'accepted' ? c.greenSoft : c.subtle,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(
                '${list[i].kind == 'update' ? tr('~ Update') : tr('+ Add')}  ${list[i].section}',
                style: TStyle.caption(context).copyWith(color: list[i].kind == 'update' ? c.amber : c.green),
              ),
              const SizedBox(height: 4),
              if (list[i].replaces.isNotEmpty)
                Text(list[i].replaces, style: TStyle.caption(context).copyWith(decoration: TextDecoration.lineThrough)),
              Text(list[i].text, style: TStyle.body(context)),
              const SizedBox(height: 6),
              switch (list[i].status) {
                'accepted' => Row(children: [
                    Icon(Icons.check, size: 16, color: c.green),
                    const SizedBox(width: 4),
                    Text(tr('Accepted'), style: TStyle.caption(context).copyWith(color: c.green)),
                  ]),
                'dismissed' => Text(tr('Dismissed'), style: TStyle.caption(context)),
                _ => Wrap(spacing: 6, runSpacing: 6, children: [
                    Btn(tr('Accept'), icon: Icons.check, dense: true, onPressed: () => repo.acceptSuggestions(summary.id, [i])),
                    Btn(tr('Edit'), icon: Icons.edit_outlined, dense: true, onPressed: () async {
                      // Resizing can replace this card while the dialog remains open.
                      final navigator = Navigator.of(context, rootNavigator: true);
                      final text = await _edit(context, list[i]);
                      if (text == null || !navigator.mounted) return;
                      final accepted = await repo.acceptSuggestions(summary.id, [i], editedText: text);
                      if (!accepted && navigator.mounted) toast(navigator.context, tr('This suggestion is no longer pending.'));
                    }),
                    Btn(tr('Dismiss'), kind: BtnKind.ghost, dense: true, onPressed: () => repo.dismissSuggestion(summary.id, i)),
                  ]),
              },
            ]),
          ),
        if (pending.isNotEmpty)
          Row(children: [
            Expanded(child: Text(tr('Accepting writes a new memory version you can restore from'), style: TStyle.caption(context))),
            Btn(tr('Accept all'), kind: BtnKind.primary, dense: true, onPressed: () => repo.acceptSuggestions(summary.id, pending)),
          ]),
      ]),
    );
  }
}

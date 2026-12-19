import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../ai/summarizer.dart';
import '../../core/format.dart';
import '../../core/models.dart';
import '../../data/database.dart';
import '../../l10n/l10n.dart';
import '../../settings/settings.dart';
import '../../state/services.dart';
import '../common.dart';
import '../theme.dart';
import '../widgets.dart';
import 'recording_detail.dart';

/// Picks a template and generates a summary. Returns the new summary id.
Future<String?> showSummarySheet(BuildContext context, {required String? projectId, required List<String> recordingIds}) {
  final body = _SummarySheet(projectId: projectId, recordingIds: recordingIds);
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

class _SummarySheet extends ConsumerStatefulWidget {
  const _SummarySheet({required this.projectId, required this.recordingIds});
  final String? projectId;
  final List<String> recordingIds;

  @override
  ConsumerState<_SummarySheet> createState() => _SummarySheetState();
}

class _SummarySheetState extends ConsumerState<_SummarySheet> {
  String template = 'meeting';
  final extra = TextEditingController();
  bool busy = false;
  String? error;
  List<Recording> recs = [];

  @override
  void initState() {
    super.initState();
    ref.read(repoProvider).recordingsByIds(widget.recordingIds).then((r) => mounted ? setState(() => recs = r) : null);
    if (widget.projectId != null) {
      ref.read(repoProvider).project(widget.projectId!).then((p) {
        if (p != null && mounted) setState(() => template = p.template);
      });
    }
  }

  Future<void> _generate() async {
    setState(() {
      busy = true;
      error = null;
    });
    try {
      final id = await ref.read(jobsProvider).createSummary(
        projectId: widget.projectId,
        recordingIds: widget.recordingIds,
        templateId: template,
        extra: extra.text,
      );
      if (mounted) Navigator.pop(context, id);
    } catch (e) {
      setState(() {
        busy = false;
        error = '$e';
      });
    }
  }

  Future<void> _preview() async {
    final prompt = await ref.read(jobsProvider).buildSummaryPrompt(
      projectId: widget.projectId,
      recordingIds: widget.recordingIds,
      templateId: template,
      extra: extra.text,
    );
    if (mounted) await showPromptDialog(context, prompt);
  }

  @override
  Widget build(BuildContext context) {
    final c = context.c;
    final settings = ref.watch(settingsProvider);
    final total = recs.fold<int>(0, (a, r) => a + r.durationMs);
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Kicker('NEW SUMMARY'),
        const SizedBox(height: 8),
        Text(tr('Summarize'), style: TStyle.title(context)),
        const SizedBox(height: 4),
        Text(tr('{0} recordings · {1} total · {2}', [recs.length, duration(total), settings.summaryModel]), style: TStyle.caption(context)),
        const SizedBox(height: 16),
        Flexible(
          child: ListView(shrinkWrap: true, children: [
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
                  onSelected: (_) => setState(() => template = t.id),
                ),
            ]),
            const SizedBox(height: 8),
            Text(templateById(template).instructions, style: TStyle.caption(context)),
            const SizedBox(height: 14),
            FieldRow(
              label: tr('Extra instructions for this summary (optional)'),
              child: TextField(controller: extra, minLines: 2, maxLines: 4, decoration: InputDecoration(hintText: tr('e.g. Focus on the budget'))),
            ),
            Note(
              widget.projectId == null
                  ? tr('These recordings are not in a project, so no project memory is used or updated.')
                  : tr("Sent to the model together: project description, project memory, the project's summary prompt and the transcripts above."),
              tone: Tone.blue,
            ),
            if (error != null) ...[const SizedBox(height: 10), Note(error!, tone: Tone.red)],
          ]),
        ),
        const SizedBox(height: 16),
        Row(children: [
          Btn(tr('View prompt'), kind: BtnKind.ghost, onPressed: _preview),
          const Spacer(),
          Btn(tr('Cancel'), kind: BtnKind.ghost, onPressed: busy ? null : () => Navigator.pop(context)),
          const SizedBox(width: 8),
          Btn(busy ? tr('Generating…') : tr('Generate'), icon: Icons.auto_awesome, kind: BtnKind.primary, busy: busy,
              onPressed: settings.hasGemini && recs.isNotEmpty ? _generate : null),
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

class SummaryDetailPage extends ConsumerWidget {
  const SummaryDetailPage({super.key, required this.summaryId});
  final String summaryId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(summaryProvider(summaryId)).value;
    if (s == null) return const PageFrame(child: SizedBox());
    final content = SummaryContent.decode(s.content);
    final todos = ref.watch(summaryTodosProvider(summaryId)).value;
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
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (content.tldr.isNotEmpty)
          Container(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            decoration: BoxDecoration(
              color: c.blueSoft,
              borderRadius: BorderRadius.circular(12),
              border: Border(left: BorderSide(color: c.accent, width: 3)),
            ),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(tr('In one sentence'), style: TStyle.caption(context).copyWith(color: c.brand)),
              const SizedBox(height: 4),
              Text(content.tldr, style: TStyle.bodyStrong(context)),
            ]),
          ),
        points(tr('Key points'), content.points),
        points(tr('Decisions'), content.decisions),
        if (todos != null && todos.isNotEmpty) ...[
          const SizedBox(height: 18),
          Text(tr('To-dos'), style: TStyle.heading(context)),
          const SizedBox(height: 4),
          for (final t in todos) TodoTile(t, showProject: false),
        ],
        if (content.openQuestions.isNotEmpty) ...[
          const SizedBox(height: 18),
          Text(tr('Open questions'), style: TStyle.heading(context)),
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
          title: s.title,
          subtitle: tr('{0} {1} · {2} recordings{3}', [dayDate(fromMs(s.createdAt)), hm(fromMs(s.createdAt)), recIds.length, project == null ? '' : ' · ${project.name}']),
          actions: [
            Btn(tr('Regenerate'), icon: Icons.refresh, onPressed: () async {
              final id = await showSummarySheet(context, projectId: s.projectId, recordingIds: recIds);
              if (id != null && context.mounted) {
                await Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => SummaryDetailPage(summaryId: id)));
              }
            }),
            Btn(tr('Copy Markdown'), icon: Icons.copy_rounded, onPressed: todos == null ? null : () async {
              final actions = todos.map((t) => SummaryAction(t.body, owner: t.owner, due: t.due));
              await Clipboard.setData(ClipboardData(text: content.toMarkdown(currentActions: actions)));
              if (context.mounted) toast(context, tr('Markdown copied'));
            }),
            Btn(tr('Delete'), icon: Icons.delete_outline, kind: BtnKind.ghost, onPressed: () async {
              if (!await confirm(context, tr('Delete this summary?'), tr('The recordings are not affected.'))) return;
              await ref.read(repoProvider).updateSummary(s.id, const SummariesCompanion(deleted: Value(true)));
              if (context.mounted) Navigator.of(context).maybePop();
            }),
          ],
        ),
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

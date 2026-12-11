import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../ai/summarizer.dart';
import '../../core/format.dart';
import '../../core/models.dart';
import '../../data/database.dart';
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
    return showDialog<String>(
      context: context,
      builder: (_) => Dialog(
        backgroundColor: Colors.transparent,
        alignment: Alignment.centerRight,
        insetPadding: const EdgeInsets.all(12),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 560, maxHeight: 860),
          child: Glass(radius: 26, strong: true, child: body),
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
      child: Glass(radius: 28, strong: true, child: SafeArea(top: false, child: body)),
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
        Text('生成总结', style: TStyle.title(context)),
        const SizedBox(height: 4),
        Text('${recs.length} 段录音 · 共 ${duration(total)} · ${settings.summaryModel}', style: TStyle.caption(context)),
        const SizedBox(height: 16),
        Flexible(
          child: ListView(shrinkWrap: true, children: [
            for (var i = 0; i < recs.length; i++) ...[
              if (i > 0)
                Padding(
                  padding: const EdgeInsets.only(left: 12, bottom: 6),
                  child: Text(
                    '间隔 ${duration((recs[i].startedAt - (recs[i - 1].endedAt ?? recs[i - 1].startedAt)).clamp(0, 1 << 40))}',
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
            Text('模板', style: TStyle.bodyStrong(context)),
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
              label: '这次的额外要求（可选）',
              child: TextField(controller: extra, minLines: 2, maxLines: 4, decoration: const InputDecoration(hintText: '例如：重点写预算部分')),
            ),
            Note(
              widget.projectId == null
                  ? '这些录音不属于任何项目，所以不会使用或更新项目记忆。'
                  : '会一起发给模型：项目简介、项目记忆、项目的总结 Prompt 和以上转录。',
              tone: Tone.blue,
            ),
            if (error != null) ...[const SizedBox(height: 10), Note(error!, tone: Tone.red)],
          ]),
        ),
        const SizedBox(height: 16),
        Row(children: [
          Btn('查看 Prompt', kind: BtnKind.ghost, onPressed: _preview),
          const Spacer(),
          Btn('取消', kind: BtnKind.ghost, onPressed: busy ? null : () => Navigator.pop(context)),
          const SizedBox(width: 8),
          Btn(busy ? '生成中…' : '生成', icon: Icons.auto_awesome, kind: BtnKind.primary, busy: busy,
              onPressed: settings.hasGemini && recs.isNotEmpty ? _generate : null),
        ]),
      ]),
    );
  }
}

Future<void> showPromptDialog(BuildContext context, String prompt) => showDialog<void>(
  context: context,
  builder: (ctx) => AlertDialog(
    title: Text('发给模型的 Prompt', style: TStyle.title(ctx)),
    content: SizedBox(
      width: 640,
      height: 480,
      child: SingleChildScrollView(child: SelectableText(prompt, style: TStyle.mono(ctx, size: 12, color: ctx.c.text1))),
    ),
    actions: [
      Btn('复制', onPressed: () => Clipboard.setData(ClipboardData(text: prompt))),
      Btn('关闭', kind: BtnKind.primary, onPressed: () => Navigator.pop(ctx)),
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
    final todos = ref.watch(summaryTodosProvider(summaryId)).value ?? const [];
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
              Text('一句话结论', style: TStyle.caption(context).copyWith(color: c.brand)),
              const SizedBox(height: 4),
              Text(content.tldr, style: TStyle.bodyStrong(context)),
            ]),
          ),
        points('讨论要点', content.points),
        points('决定', content.decisions),
        if (todos.isNotEmpty) ...[
          const SizedBox(height: 18),
          Text('待办', style: TStyle.heading(context)),
          const SizedBox(height: 4),
          for (final t in todos) TodoTile(t, showProject: false),
        ],
        if (content.openQuestions.isNotEmpty) ...[
          const SizedBox(height: 18),
          Text('还没定的问题', style: TStyle.heading(context)),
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
          Text('来源', style: TStyle.heading(context)),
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
              Text('查看这次用的 Prompt 和上下文', style: TStyle.body(context).copyWith(color: c.brand)),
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
          subtitle: '${cnDate(fromMs(s.createdAt))} ${hm(fromMs(s.createdAt))} · ${recIds.length} 段录音${project == null ? '' : ' · ${project.name}'}',
          actions: [
            Btn('重新生成', icon: Icons.refresh, onPressed: () async {
              final id = await showSummarySheet(context, projectId: s.projectId, recordingIds: recIds);
              if (id != null && context.mounted) {
                await Navigator.of(context).pushReplacement(MaterialPageRoute(builder: (_) => SummaryDetailPage(summaryId: id)));
              }
            }),
            Btn('复制 Markdown', icon: Icons.copy_rounded, onPressed: () async {
              await Clipboard.setData(ClipboardData(text: content.toMarkdown()));
              if (context.mounted) toast(context, '已复制 Markdown');
            }),
            Btn('删除', icon: Icons.delete_outline, kind: BtnKind.ghost, onPressed: () async {
              if (!await confirm(context, '删除这份总结？', '录音不会受影响。')) return;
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

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.c;
    final list = MemorySuggestion.decodeList(summary.suggestions);
    final pending = [for (var i = 0; i < list.length; i++) if (list[i].status == 'pending') i];
    final jobs = ref.read(jobsProvider);
    return AppCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Icon(Icons.menu_book_outlined, size: 18, color: c.brand),
          const SizedBox(width: 8),
          Expanded(child: Text('建议更新项目记忆', style: TStyle.heading(context))),
          Text('${list.length}', style: TStyle.caption(context)),
        ]),
        const SizedBox(height: 4),
        Text(list.isEmpty ? '这次没有需要写进记忆的内容。' : '模型从这次总结里找到 ${list.length} 处可以写进记忆的内容。',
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
                '${list[i].kind == 'update' ? '~ 修改' : '+ 新增'}  ${list[i].section}',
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
                    Text('已接受', style: TStyle.caption(context).copyWith(color: c.green)),
                  ]),
                'dismissed' => Text('已忽略', style: TStyle.caption(context)),
                _ => Row(children: [
                    Btn('接受', icon: Icons.check, dense: true, onPressed: () => jobs.acceptSuggestions(summary, [i])),
                    const SizedBox(width: 8),
                    Btn('忽略', kind: BtnKind.ghost, dense: true, onPressed: () => jobs.dismissSuggestion(summary, i)),
                  ]),
              },
            ]),
          ),
        if (pending.isNotEmpty)
          Row(children: [
            Expanded(child: Text('接受后写入新的记忆版本，可以回滚', style: TStyle.caption(context))),
            Btn('全部接受', kind: BtnKind.primary, dense: true, onPressed: () => jobs.acceptSuggestions(summary, pending)),
          ]),
      ]),
    );
  }
}

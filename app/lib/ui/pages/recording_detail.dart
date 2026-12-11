import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../ai/refiner.dart';
import '../../core/format.dart';
import '../../core/models.dart';
import '../../data/database.dart';
import '../../state/services.dart';
import '../common.dart';
import '../theme.dart';
import '../widgets.dart';
import 'summary.dart';

class RecordingDetailPage extends ConsumerStatefulWidget {
  const RecordingDetailPage({super.key, required this.recordingId});
  final String recordingId;

  @override
  ConsumerState<RecordingDetailPage> createState() => _RecordingDetailPageState();
}

class _RecordingDetailPageState extends ConsumerState<RecordingDetailPage> {
  String? version; // transcript id

  Future<void> _refine() async {
    try {
      await ref.read(jobsProvider).refine(widget.recordingId);
      if (mounted) toast(context, '精修完成');
    } catch (e) {
      if (mounted) toast(context, '精修失败：$e');
    }
  }

  Future<void> _renameSpeaker(Project project, String raw, String current) async {
    final name = await promptText(context, title: '给说话人改名', initial: current, hint: '例如：王老师');
    if (name == null) return;
    final map = speakerNames(project).map((k, v) => MapEntry(k, v));
    name.trim().isEmpty ? map.remove(raw) : map[raw] = name.trim();
    await ref.read(repoProvider).updateProject(project.id, ProjectsCompanion(speakers: Value(jsonEncode(map))));
  }

  @override
  Widget build(BuildContext context) {
    final c = context.c;
    final rec = ref.watch(recordingProvider(widget.recordingId)).value;
    if (rec == null) return const PageFrame(child: SizedBox());
    final transcripts = ref.watch(transcriptsProvider(widget.recordingId)).value ?? const [];
    final project = rec.projectId == null ? null : ref.watch(projectProvider(rec.projectId!)).value;
    final names = speakerNames(project);
    final current = transcripts.where((t) => t.id == version).firstOrNull ??
        transcripts.where((t) => t.kind == 'refined').firstOrNull ??
        transcripts.firstOrNull;
    final segs = current == null ? const <Segment>[] : Segment.decodeList(current.segments);
    final marks = Mark.decodeList(rec.marks);
    final start = fromMs(rec.startedAt);
    final hasAudio = rec.audioPath != null && File(rec.audioPath!).existsSync();
    final refining = rec.refineStatus == 'running';

    return PageFrame(
      child: PageBody(maxWidth: 900, children: [
        PageHeader(
          back: true,
          kicker: 'RECORDING · ${kickerDate(start)}',
          title: rec.title,
          subtitle: [
            project?.name ?? '未归档',
            '${cnDate(start)} ${hm(start)}',
            duration(rec.durationMs),
            hasAudio ? '音频在本机' : (rec.audioStatus == 'deleted' ? '音频已删除' : '音频不在这台设备'),
          ].join(' · '),
          actions: [
            Btn(
              rec.refineStatus == 'done' ? '重新精修' : '精修转录',
              icon: Icons.auto_fix_high,
              busy: refining,
              onPressed: hasAudio ? _refine : null,
            ),
            Btn('移动到…', icon: Icons.drive_file_move_outline, onPressed: () async {
              final t = await pickProject(context, ref, title: '移动到…', current: rec.projectId);
              if (t != null) await ref.read(repoProvider).moveRecordings([rec.id], t.id);
            }),
            Btn('生成总结', icon: Icons.auto_awesome, kind: BtnKind.primary, onPressed: () async {
              final sid = await showSummarySheet(context, projectId: rec.projectId, recordingIds: [rec.id]);
              if (sid != null && context.mounted) await openPage(context, SummaryDetailPage(summaryId: sid));
            }),
            PopupMenuButton<String>(
              icon: Icon(Icons.more_horiz, color: c.text2),
              itemBuilder: (_) => [
                const PopupMenuItem(value: 'rename', child: Text('重命名')),
                const PopupMenuItem(value: 'copy', child: Text('复制转录文本')),
                if (hasAudio && Platform.isMacOS) const PopupMenuItem(value: 'reveal', child: Text('在 Finder 中显示音频')),
                if (hasAudio) const PopupMenuItem(value: 'deleteAudio', child: Text('只删除音频')),
                const PopupMenuItem(value: 'delete', child: Text('删除录音')),
              ],
              onSelected: (v) async {
                final repo = ref.read(repoProvider);
                switch (v) {
                  case 'rename':
                    final t = await promptText(context, title: '重命名', initial: rec.title);
                    if (t != null && t.trim().isNotEmpty) {
                      await repo.updateRecording(rec.id, RecordingsCompanion(title: Value(t.trim())));
                    }
                  case 'copy':
                    await Clipboard.setData(ClipboardData(
                      text: segs.map((s) => '[${clock(s.startMs)}] ${speakerLabel(s.speaker, names)} ${s.text}'.trim()).join('\n'),
                    ));
                    if (context.mounted) toast(context, '已复制');
                  case 'reveal':
                    await Process.run('open', ['-R', rec.audioPath!]);
                  case 'deleteAudio':
                    if (context.mounted && await confirm(context, '删除这段音频？', '转录会保留，但之后无法回放或重新精修。')) {
                      await repo.deleteAudio(rec);
                    }
                  case 'delete':
                    if (context.mounted && await confirm(context, '删除「${rec.title}」？', '转录和本机音频都会删除。')) {
                      await repo.deleteRecording(rec.id);
                      if (context.mounted) Navigator.of(context).maybePop();
                    }
                }
              },
            ),
          ],
        ),
        if (rec.refineStatus == 'failed') ...[
          const Note('上次精修没有成功。可以检查网络和 API Key 后点「精修转录」重试。', tone: Tone.red),
          const SizedBox(height: 16),
        ],
        if (refining) ...[
          const Note('正在用 Gemini Transcribe 精修：补上说话人和时间戳。长录音需要几分钟。', tone: Tone.blue),
          const SizedBox(height: 16),
        ],
        Row(children: [
          if (transcripts.length > 1)
            Segmented<String>(
              options: [for (final t in transcripts) (t.id, t.kind == 'refined' ? '精修版' : '实时版')],
              value: current!.id,
              onChanged: (v) => setState(() => version = v),
            )
          else
            Text(current == null ? '没有转录' : (current.kind == 'refined' ? '精修版转录' : '实时转录'), style: TStyle.heading(context)),
          const Spacer(),
          if (current != null) Text(current.model, style: TStyle.mono(context, size: 11)),
        ]),
        const SizedBox(height: 12),
        if (marks.isNotEmpty) ...[
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final m in marks) Tag('${clock(m.ms)}${m.note.isEmpty ? '' : ' ${m.note}'}', icon: Icons.flag_outlined, tone: Tone.amber),
          ]),
          const SizedBox(height: 12),
        ],
        AppCard(
          padding: const EdgeInsets.fromLTRB(20, 20, 20, 4),
          child: segs.isEmpty
              ? const EmptyHint('这段录音没有转录内容', icon: Icons.notes)
              : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  for (final s in segs)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 16),
                      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                        SizedBox(
                          width: 64,
                          child: Padding(
                            padding: const EdgeInsets.only(top: 3),
                            child: Text(clock(s.startMs), style: TStyle.mono(context)),
                          ),
                        ),
                        Expanded(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            if (s.speaker.isNotEmpty)
                              InkWell(
                                onTap: project == null ? null : () => _renameSpeaker(project, s.speaker, names[s.speaker] ?? ''),
                                child: Text(
                                  speakerLabel(s.speaker, names),
                                  style: TStyle.caption(context).copyWith(color: c.brand, fontWeight: FontWeight.w600),
                                ),
                              ),
                            SelectableText(s.text, style: TStyle.transcript(context)),
                            if (s.translation != null && s.translation!.isNotEmpty)
                              Text(s.translation!, style: TStyle.body(context).copyWith(color: c.text2)),
                          ]),
                        ),
                      ]),
                    ),
                ]),
        ),
        if (project != null && segs.any((s) => s.speaker.isNotEmpty)) ...[
          const SizedBox(height: 10),
          Text('点说话人名字可以改名，项目会记住。', style: TStyle.caption(context)),
        ],
      ]),
    );
  }
}

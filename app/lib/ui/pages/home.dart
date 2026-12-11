import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../ai/translator.dart';
import '../../core/format.dart';
import '../../core/models.dart';
import '../../settings/settings.dart';
import '../../state/services.dart';
import '../common.dart';
import '../shell.dart';
import '../theme.dart';
import '../widgets.dart';
import 'recording_detail.dart';
import 'summary.dart';

class HomePage extends ConsumerWidget {
  const HomePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final unfiled = ref.watch(unfiledProvider).value ?? const [];
    final recent = ref.watch(allRecordingsProvider).value ?? const [];
    final todos = ref.watch(openTodosProvider).value ?? const [];
    final summaries = ref.watch(recentSummariesProvider).value ?? const [];
    final used = summarizedIds(ref.watch(allSummariesProvider).value ?? const []);
    final filedRecent = recent.where((r) => r.projectId != null).take(6).toList();

    final left = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      SectionHeader('未归档', count: unfiled.length, trailing: Btn('逐条整理', icon: Icons.folder_open_outlined, kind: BtnKind.ghost, dense: true,
          onPressed: () => ref.read(sectionProvider.notifier).go(const Section(SectionKind.unfiled)))),
      if (unfiled.isEmpty) const EmptyHint('没有未归档的录音'),
      for (final r in unfiled.take(4))
        RecordingRow(rec: r, menu: recordingMenu, onTap: () => openPage(context, RecordingDetailPage(recordingId: r.id))),
      const SizedBox(height: 24),
      SectionHeader('最近录音', trailing: Btn('查看全部', kind: BtnKind.ghost, dense: true,
          onPressed: () => ref.read(sectionProvider.notifier).go(const Section(SectionKind.search, '')))),
      if (filedRecent.isEmpty) const EmptyHint('还没有录音。点左上角「开始录音」试试。', icon: Icons.mic_none_rounded),
      for (final r in filedRecent)
        RecordingRow(
          rec: r,
          showProject: true,
          summarized: used.contains(r.id),
          menu: recordingMenu,
          onTap: () => openPage(context, RecordingDetailPage(recordingId: r.id)),
        ),
    ]);

    final right = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      AppCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          SectionHeader('待办', count: todos.length),
          if (todos.isEmpty) Text('总结里提取的待办会出现在这里。', style: TStyle.caption(context)),
          for (final t in todos.take(5)) TodoTile(t),
        ]),
      ),
      const SizedBox(height: 16),
      for (final s in summaries.take(3)) ...[
        AppCard(
          onTap: () => openPage(context, SummaryDetailPage(summaryId: s.id)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(s.title, style: TStyle.heading(context)),
            const SizedBox(height: 4),
            Text(cnDate(fromMs(s.createdAt)), style: TStyle.caption(context)),
            const SizedBox(height: 8),
            Text(SummaryContent.decode(s.content).tldr, maxLines: 3, overflow: TextOverflow.ellipsis, style: TStyle.body(context)),
          ]),
        ),
        const SizedBox(height: 12),
      ],
    ]);

    return PageFrame(
      child: PageBody(children: [
        PageHeader(kicker: kickerDate(DateTime.now()), title: '首页'),
        const NewRecordingCard(),
        const SizedBox(height: 28),
        LayoutBuilder(
          builder: (ctx, box) => box.maxWidth > 820
              ? Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Expanded(child: left),
                  const SizedBox(width: 24),
                  SizedBox(width: 340, child: right),
                ])
              : Column(children: [left, const SizedBox(height: 24), right]),
        ),
      ]),
    );
  }
}

/// "Start a new recording" card with the source / language / translation pickers.
class NewRecordingCard extends ConsumerWidget {
  const NewRecordingCard({super.key, this.projectId});
  final String? projectId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(settingsProvider);
    final c = context.c;
    final langLabel = s.languageList.isEmpty ? '自动识别语言' : s.languageList.join(' + ');
    final trLabel = s.liveTranslate ? '实时翻译：${languageNames[s.translateTo] ?? s.translateTo}' : '实时翻译：关';
    return AppCard(
      padding: const EdgeInsets.all(24),
      child: Row(children: [
        RecordButton(onPressed: () => startRecording(context, ref, projectId: projectId)),
        const SizedBox(width: 24),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('开始一段新录音', style: TStyle.title(context)),
            const SizedBox(height: 4),
            Text(
              projectId == null
                  ? '停止后再选择保存到哪个项目。在项目页里开始录音，会直接存进那个项目。'
                  : '停止后默认保存到这个项目，也可以改选别的项目。',
              style: TStyle.caption(context).copyWith(fontSize: 13),
            ),
            const SizedBox(height: 12),
            Wrap(spacing: 8, runSpacing: 8, children: [
              _Picker(
                icon: Icons.desktop_windows_outlined,
                label: '麦克风',
                items: const [('mic', '麦克风'), ('sys', '系统声音（开发中）')],
                onSelected: (_) {},
              ),
              _Picker(
                icon: Icons.translate,
                label: langLabel,
                items: const [
                  ('', '自动识别语言'),
                  ('cmn-Hans-CN,en-US', '中文 + 英语'),
                  ('cmn-Hans-CN', '只有中文'),
                  ('en-US', '只有英语'),
                  ('yue-Hant-HK', '粤语'),
                  ('ja-JP', '日语'),
                ],
                onSelected: (v) => ref.read(settingsProvider.notifier).update((a) => a.copyWith(languageCodes: v)),
              ),
              _Picker(
                icon: Icons.language,
                label: trLabel,
                highlight: s.liveTranslate,
                items: [
                  ('off', '关闭'),
                  for (final e in languageNames.entries) (e.key, '译为 ${e.value}'),
                ],
                onSelected: (v) => ref.read(settingsProvider.notifier).update(
                  (a) => v == 'off' ? a.copyWith(liveTranslate: false) : a.copyWith(liveTranslate: true, translateTo: v),
                ),
              ),
            ]),
            if (!s.hasGemini) ...[
              const SizedBox(height: 12),
              Text('还没有填写 Gemini API Key，录音时只会保存音频。', style: TStyle.caption(context).copyWith(color: c.amber)),
            ],
          ]),
        ),
      ]),
    );
  }
}

class _Picker extends StatelessWidget {
  const _Picker({required this.icon, required this.label, required this.items, required this.onSelected, this.highlight = false});
  final IconData icon;
  final String label;
  final List<(String, String)> items;
  final ValueChanged<String> onSelected;
  final bool highlight;

  @override
  Widget build(BuildContext context) {
    final c = context.c;
    return PopupMenuButton<String>(
      tooltip: '',
      onSelected: onSelected,
      itemBuilder: (_) => [for (final (v, l) in items) PopupMenuItem(value: v, enabled: v != 'sys', child: Text(l))],
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: highlight ? c.brand : c.glassStrong,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: highlight ? Colors.transparent : c.glassEdge),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Icon(icon, size: 15, color: highlight ? c.onBrand : c.text2),
          const SizedBox(width: 6),
          Text(label, style: TextStyle(fontSize: 13, color: highlight ? c.onBrand : c.text1)),
          const SizedBox(width: 4),
          Icon(Icons.expand_more, size: 16, color: highlight ? c.onBrand : c.text3),
        ]),
      ),
    );
  }
}

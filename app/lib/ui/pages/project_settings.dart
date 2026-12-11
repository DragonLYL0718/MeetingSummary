import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../ai/summarizer.dart';
import '../../ai/translator.dart';
import '../../core/format.dart';
import '../../data/database.dart';
import '../../settings/settings.dart';
import '../../state/services.dart';
import '../common.dart';
import '../shell.dart';
import '../theme.dart';
import '../widgets.dart';

const _tabs = [
  ('memory', '记忆', Icons.menu_book_outlined),
  ('prompt', '总结 Prompt', Icons.auto_awesome_outlined),
  ('vocab', '词汇和说话人', Icons.record_voice_over_outlined),
  ('lang', '语言和翻译', Icons.translate),
  ('audio', '音频保留', Icons.graphic_eq),
  ('info', '项目信息', Icons.folder_outlined),
];

class ProjectSettingsPage extends ConsumerStatefulWidget {
  const ProjectSettingsPage({super.key, required this.projectId});
  final String projectId;

  @override
  ConsumerState<ProjectSettingsPage> createState() => _ProjectSettingsPageState();
}

class _ProjectSettingsPageState extends ConsumerState<ProjectSettingsPage> {
  String tab = 'memory';

  @override
  Widget build(BuildContext context) {
    final p = ref.watch(projectProvider(widget.projectId)).value;
    if (p == null) return const PageFrame(child: SizedBox());
    final c = context.c;
    final nav = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final (id, label, icon) in _tabs)
        Padding(
          padding: const EdgeInsets.only(bottom: 2),
          child: Material(
            color: tab == id ? c.selected : Colors.transparent,
            borderRadius: BorderRadius.circular(10),
            child: InkWell(
              borderRadius: BorderRadius.circular(10),
              onTap: () => setState(() => tab = id),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                child: Row(children: [
                  Icon(icon, size: 18, color: tab == id ? c.brand : c.text2),
                  const SizedBox(width: 10),
                  Text(label, style: TStyle.body(context).copyWith(color: tab == id ? c.brand : c.text1)),
                ]),
              ),
            ),
          ),
        ),
    ]);
    final body = switch (tab) {
      'memory' => _MemoryTab(project: p),
      'prompt' => _PromptTab(project: p),
      'vocab' => _VocabTab(project: p),
      'lang' => _LangTab(project: p),
      'audio' => _AudioTab(project: p),
      _ => _InfoTab(project: p),
    };
    return PageFrame(
      child: PageBody(children: [
        PageHeader(back: true, kicker: 'PROJECT SETTINGS', title: p.name),
        if (context.isDesktop)
          Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(width: 210, child: nav),
            const SizedBox(width: 24),
            Expanded(child: body),
          ])
        else ...[
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Segmented<String>(
              options: [for (final (id, label, _) in _tabs) (id, label)],
              value: tab,
              onChanged: (v) => setState(() => tab = v),
            ),
          ),
          const SizedBox(height: 16),
          body,
        ],
      ]),
    );
  }
}

class _MemoryTab extends ConsumerStatefulWidget {
  const _MemoryTab({required this.project});
  final Project project;
  @override
  ConsumerState<_MemoryTab> createState() => _MemoryTabState();
}

class _MemoryTabState extends ConsumerState<_MemoryTab> {
  final ctl = TextEditingController();
  String? loadedId;

  @override
  Widget build(BuildContext context) {
    final revs = ref.watch(memoryProvider(widget.project.id)).value ?? const [];
    final latest = revs.firstOrNull;
    if (latest != null && loadedId != latest.id) {
      loadedId = latest.id;
      ctl.text = latest.content;
    }
    final dirty = latest != null && ctl.text != latest.content;
    final repo = ref.read(repoProvider);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      AppCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Row(children: [
            Expanded(child: Text('项目记忆 · v${revs.length}', style: TStyle.heading(context))),
            Btn('保存为新版本', kind: BtnKind.primary, dense: true, onPressed: dirty
                ? () async {
                    await repo.addMemoryRevision(widget.project.id, ctl.text, 'user');
                    if (context.mounted) toast(context, '已保存记忆 v${revs.length + 1}');
                  }
                : null),
          ]),
          const SizedBox(height: 4),
          Text('每次生成总结都会带上这份记忆。用 ## 标题分节；总结后模型会建议补充，由你确认。', style: TStyle.caption(context)),
          const SizedBox(height: 12),
          TextField(
            controller: ctl,
            minLines: 14,
            maxLines: 30,
            onChanged: (_) => setState(() {}),
            style: TStyle.mono(context, size: 13, color: context.c.text1),
          ),
        ]),
      ),
      const SizedBox(height: 16),
      AppCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('版本历史', style: TStyle.heading(context)),
          const SizedBox(height: 8),
          for (var i = 0; i < revs.length && i < 12; i++)
            ListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: Text('v${revs.length - i} · ${cnDate(fromMs(revs[i].createdAt))} ${hm(fromMs(revs[i].createdAt))}',
                  style: TStyle.body(context)),
              subtitle: Text(
                switch (revs[i].source) {
                  'user' => '手动编辑',
                  'template' => '初始模板',
                  _ => '来自总结的建议',
                },
                style: TStyle.caption(context),
              ),
              trailing: i == 0
                  ? const Tag('当前', tone: Tone.green)
                  : Btn('回滚', dense: true, onPressed: () async {
                      await repo.addMemoryRevision(widget.project.id, revs[i].content, 'user');
                      if (context.mounted) toast(context, '已回滚到 v${revs.length - i}');
                    }),
            ),
        ]),
      ),
    ]);
  }
}

class _PromptTab extends ConsumerStatefulWidget {
  const _PromptTab({required this.project});
  final Project project;
  @override
  ConsumerState<_PromptTab> createState() => _PromptTabState();
}

class _PromptTabState extends ConsumerState<_PromptTab> {
  late final ctl = TextEditingController(text: widget.project.summaryPrompt);

  @override
  Widget build(BuildContext context) {
    final p = widget.project;
    final repo = ref.read(repoProvider);
    final c = context.c;
    return AppCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('默认模板', style: TStyle.heading(context)),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 8, children: [
          for (final t in templates)
            ChoiceChip(
              label: Text(t.label),
              selected: p.template == t.id,
              showCheckmark: false,
              selectedColor: c.brand,
              labelStyle: TextStyle(color: p.template == t.id ? c.onBrand : c.text1, fontSize: 13),
              backgroundColor: c.canvas,
              shape: const StadiumBorder(),
              side: BorderSide(color: p.template == t.id ? Colors.transparent : c.border),
              onSelected: (_) => repo.updateProject(p.id, ProjectsCompanion(template: Value(t.id))),
            ),
        ]),
        const SizedBox(height: 6),
        Text(templateById(p.template).instructions, style: TStyle.caption(context)),
        const SizedBox(height: 20),
        FieldRow(
          label: '这个项目的总结要求',
          hint: '会加在模板说明后面，例如「每次都单独列出预算变化」「用英文写」。',
          child: TextField(controller: ctl, minLines: 5, maxLines: 12),
        ),
        Align(
          alignment: Alignment.centerRight,
          child: Btn('保存', kind: BtnKind.primary, onPressed: () async {
            await repo.updateProject(p.id, ProjectsCompanion(summaryPrompt: Value(ctl.text.trim())));
            if (context.mounted) toast(context, '已保存');
          }),
        ),
      ]),
    );
  }
}

class _VocabTab extends ConsumerStatefulWidget {
  const _VocabTab({required this.project});
  final Project project;
  @override
  ConsumerState<_VocabTab> createState() => _VocabTabState();
}

class _VocabTabState extends ConsumerState<_VocabTab> {
  late final ctl = TextEditingController(text: widget.project.vocabulary);

  @override
  Widget build(BuildContext context) {
    final p = widget.project;
    final repo = ref.read(repoProvider);
    final names = speakerNames(p);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      AppCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          FieldRow(
            label: '自定义词汇',
            hint: '人名、术语、缩写，用逗号或换行分隔，最多 1000 个。转录时会优先识别这些词。',
            child: TextField(controller: ctl, minLines: 4, maxLines: 10, decoration: const InputDecoration(hintText: 'Fitts, bimanual, 张老师')),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: Btn('保存', kind: BtnKind.primary, onPressed: () async {
              await repo.updateProject(p.id, ProjectsCompanion(vocabulary: Value(ctl.text.trim())));
              if (context.mounted) toast(context, '已保存');
            }),
          ),
        ]),
      ),
      const SizedBox(height: 16),
      AppCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('说话人', style: TStyle.heading(context)),
          const SizedBox(height: 4),
          Text('在录音详情里点说话人名字即可改名。这里列出已命名的说话人。', style: TStyle.caption(context)),
          const SizedBox(height: 8),
          if (names.isEmpty) Text('还没有命名的说话人', style: TStyle.caption(context)),
          for (final e in names.entries)
            ListTile(
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(e.value, style: TStyle.body(context)),
              subtitle: Text(e.key, style: TStyle.mono(context, size: 11)),
              trailing: IconButton(
                icon: const Icon(Icons.close, size: 18),
                onPressed: () {
                  final m = Map.of(names)..remove(e.key);
                  repo.updateProject(p.id, ProjectsCompanion(speakers: Value(jsonEncode(m))));
                },
              ),
            ),
        ]),
      ),
    ]);
  }
}

class _LangTab extends ConsumerWidget {
  const _LangTab({required this.project});
  final Project project;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = project;
    final repo = ref.read(repoProvider);
    const options = [
      ('', '跟随全局设置'),
      ('cmn-Hans-CN,en-US', '中文 + 英语'),
      ('cmn-Hans-CN', '只有中文'),
      ('en-US', '只有英语'),
      ('yue-Hant-HK', '粤语'),
    ];
    return AppCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        FieldRow(
          label: '转录语言',
          hint: '指定语言能提高准确率；留空则自动识别 88 种语言，也能处理中英混说。',
          child: DropdownButtonFormField<String>(
            initialValue: options.any((o) => o.$1 == p.languageCodes) ? p.languageCodes : '',
            items: [for (final (v, l) in options) DropdownMenuItem(value: v, child: Text(l))],
            onChanged: (v) => repo.updateProject(p.id, ProjectsCompanion(languageCodes: Value(v ?? ''))),
          ),
        ),
        FieldRow(
          label: '实时翻译的目标语言',
          child: DropdownButtonFormField<String>(
            initialValue: p.translateTo ?? '',
            items: [
              const DropdownMenuItem(value: '', child: Text('跟随全局设置')),
              for (final e in languageNames.entries) DropdownMenuItem(value: e.key, child: Text(e.value)),
            ],
            onChanged: (v) => repo.updateProject(p.id, ProjectsCompanion(translateTo: Value(v == null || v.isEmpty ? null : v))),
          ),
        ),
      ]),
    );
  }
}

class _AudioTab extends ConsumerWidget {
  const _AudioTab({required this.project});
  final Project project;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final global = ref.watch(settingsProvider).audioPolicy;
    final repo = ref.read(repoProvider);
    final current = project.audioPolicy;
    Widget opt(String? v, String label, String desc) => RadioListTile<String?>(
      value: v,
      contentPadding: EdgeInsets.zero,
      title: Text(label, style: TStyle.body(context)),
      subtitle: Text(desc, style: TStyle.caption(context)),
    );
    return AppCard(
      child: RadioGroup<String?>(
        groupValue: current,
        onChanged: (v) => repo.updateProject(project.id, ProjectsCompanion(audioPolicy: Value(v))),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('这个项目的录音怎么处理音频', style: TStyle.heading(context)),
          const SizedBox(height: 8),
          opt(null, '跟随全局设置', '当前全局：${audioPolicyLabels[global]}'),
          opt(AudioPolicy.keep.name, audioPolicyLabels[AudioPolicy.keep]!, '能回放、能重新精修。约 115 MB/小时（WAV）。'),
          opt(AudioPolicy.afterRefine.name, audioPolicyLabels[AudioPolicy.afterRefine]!, '精修出说话人和时间戳后删除音频。'),
          opt(AudioPolicy.none.name, audioPolicyLabels[AudioPolicy.none]!, '停止后立即删除音频，只保留实时转录，不做精修。'),
          const SizedBox(height: 8),
          const Note('同步音频到云端需要 Firebase Blaze 按量付费方案，目前还没有开放。', tone: Tone.blue),
        ]),
      ),
    );
  }
}

class _InfoTab extends ConsumerStatefulWidget {
  const _InfoTab({required this.project});
  final Project project;
  @override
  ConsumerState<_InfoTab> createState() => _InfoTabState();
}

class _InfoTabState extends ConsumerState<_InfoTab> {
  late final name = TextEditingController(text: widget.project.name);
  late final desc = TextEditingController(text: widget.project.description);

  @override
  Widget build(BuildContext context) {
    final p = widget.project;
    final c = context.c;
    final repo = ref.read(repoProvider);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      AppCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          FieldRow(label: '名称', child: TextField(controller: name)),
          FieldRow(
            label: '简介',
            hint: '一两句话说明项目是什么，会放进总结的 Prompt。',
            child: TextField(controller: desc, minLines: 2, maxLines: 4),
          ),
          Text('颜色', style: TStyle.bodyStrong(context)),
          const SizedBox(height: 8),
          Row(children: [
            for (var i = 0; i < c.projectColors.length; i++)
              GestureDetector(
                onTap: () => repo.updateProject(p.id, ProjectsCompanion(color: Value(i))),
                child: Container(
                  margin: const EdgeInsets.only(right: 10),
                  padding: const EdgeInsets.all(3),
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    border: Border.all(color: p.color == i ? c.text1 : Colors.transparent, width: 2),
                  ),
                  child: Dot(c.projectColors[i], size: 20),
                ),
              ),
          ]),
          const SizedBox(height: 16),
          Align(
            alignment: Alignment.centerRight,
            child: Btn('保存', kind: BtnKind.primary, onPressed: () async {
              await repo.updateProject(p.id, ProjectsCompanion(name: Value(name.text.trim()), description: Value(desc.text.trim())));
              if (context.mounted) toast(context, '已保存');
            }),
          ),
        ]),
      ),
      const SizedBox(height: 16),
      AppCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('归档或删除', style: TStyle.heading(context)),
          const SizedBox(height: 8),
          Text('归档后项目从侧栏隐藏，数据保留。删除项目后，它的录音会移到「未归档」，总结和记忆会删除。', style: TStyle.caption(context)),
          const SizedBox(height: 12),
          Wrap(spacing: 8, children: [
            Btn('归档项目', icon: Icons.archive_outlined, onPressed: () async {
              await repo.updateProject(p.id, const ProjectsCompanion(archived: Value(true)));
              ref.read(sectionProvider.notifier).go(const Section(SectionKind.home));
            }),
            Btn('删除项目', icon: Icons.delete_outline, kind: BtnKind.danger, onPressed: () async {
              if (!await confirm(context, '删除「${p.name}」？', '录音会移到「未归档」。')) return;
              await repo.deleteProject(p.id);
              ref.read(sectionProvider.notifier).go(const Section(SectionKind.home));
              if (context.mounted) Navigator.of(context).popUntil((r) => r.isFirst);
            }),
          ]),
        ]),
      ),
    ]);
  }
}

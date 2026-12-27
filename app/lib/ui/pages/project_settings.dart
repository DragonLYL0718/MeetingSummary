import 'dart:convert';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../ai/summarizer.dart';
import '../../core/format.dart';
import '../../core/lang.dart';
import '../../data/database.dart';
import '../../l10n/l10n.dart';
import '../../local/packs.dart';
import '../../settings/settings.dart';
import '../../state/services.dart';
import '../common.dart';
import '../lang_picker.dart';
import '../language_packs.dart';
import '../shell.dart';
import '../theme.dart';
import '../voice_settings.dart';
import '../widgets.dart';

List<(String, String, IconData)> get _tabs => [
  ('memory', tr('Memory'), Icons.menu_book_outlined),
  ('prompt', tr('Summary prompt'), Icons.auto_awesome_outlined),
  ('vocab', tr('Vocabulary and speakers'), Icons.record_voice_over_outlined),
  ('lang', tr('Language and translation'), Icons.translate),
  ('audio', tr('Audio retention'), Icons.graphic_eq),
  ('info', tr('Project info'), Icons.folder_outlined),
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
                  Expanded(child: Text(label, style: TStyle.body(context).copyWith(color: tab == id ? c.brand : c.text1))),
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
            Expanded(child: Text(tr('Project memory · v{0}', [revs.length]), style: TStyle.heading(context))),
            Btn(tr('Save as new version'), kind: BtnKind.primary, dense: true, onPressed: dirty
                ? () async {
                    await repo.addMemoryRevision(widget.project.id, ctl.text, 'user');
                    if (context.mounted) toast(context, tr('Saved memory v{0}', [revs.length + 1]));
                  }
                : null),
          ]),
          const SizedBox(height: 4),
          Text(tr('Every summary includes this memory. Use ## headings for sections; after each summary the model suggests additions for you to confirm.'), style: TStyle.caption(context)),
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
          Text(tr('Version history'), style: TStyle.heading(context)),
          const SizedBox(height: 8),
          for (var i = 0; i < revs.length && i < 12; i++)
            ListTile(
              contentPadding: EdgeInsets.zero,
              dense: true,
              title: Text('v${revs.length - i} · ${dayDate(fromMs(revs[i].createdAt))} ${hm(fromMs(revs[i].createdAt))}',
                  style: TStyle.body(context)),
              subtitle: Text(
                switch (revs[i].source) {
                  'user' => tr('Edited by you'),
                  'template' => tr('Initial template'),
                  _ => tr('From a summary suggestion'),
                },
                style: TStyle.caption(context),
              ),
              trailing: i == 0
                  ? Tag(tr('Current'), tone: Tone.green)
                  : Btn(tr('Restore'), dense: true, onPressed: () async {
                      await repo.addMemoryRevision(widget.project.id, revs[i].content, 'user');
                      if (context.mounted) toast(context, tr('Restored v{0}', [revs.length - i]));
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
        Text(tr('Default template'), style: TStyle.heading(context)),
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
          label: tr('Summary instructions for this project'),
          hint: tr('Added after the template instructions, e.g. "Always list budget changes separately".'),
          child: TextField(controller: ctl, minLines: 5, maxLines: 12),
        ),
        Align(
          alignment: Alignment.centerRight,
          child: Btn(tr('Save'), kind: BtnKind.primary, onPressed: () async {
            await repo.updateProject(p.id, ProjectsCompanion(summaryPrompt: Value(ctl.text.trim())));
            if (context.mounted) toast(context, tr('Saved'));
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
            label: tr('Custom vocabulary'),
            hint: tr('Names, terms and acronyms, separated by commas or new lines, up to 1000. Transcription will favour these words.'),
            child: TextField(controller: ctl, minLines: 4, maxLines: 10, decoration: InputDecoration(hintText: tr('Fitts, bimanual, Dr. Zhang'))),
          ),
          Align(
            alignment: Alignment.centerRight,
            child: Btn(tr('Save'), kind: BtnKind.primary, onPressed: () async {
              await repo.updateProject(p.id, ProjectsCompanion(vocabulary: Value(ctl.text.trim())));
              if (context.mounted) toast(context, tr('Saved'));
            }),
          ),
        ]),
      ),
      const SizedBox(height: 16),
      AppCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(tr('Speakers'), style: TStyle.heading(context)),
          const SizedBox(height: 4),
          Text(tr('Voice matching checks these people first. Tap a speaker in a transcript to add their voice.'), style: TStyle.caption(context)),
          const SizedBox(height: 12),
          VoiceRoster(projectId: p.id),
          if (names.isNotEmpty) ...[
            const Divider(height: 24),
            Text(tr('Legacy speaker labels'), style: TStyle.bodyStrong(context)),
            Text(tr('These labels belong to older transcripts and have no voiceprints.'), style: TStyle.caption(context)),
          ],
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
    final global = ref.watch(settingsProvider);
    final langs = decodeLangs(p.languageCodes);
    final system = global.systemTranscription;
    final target = Lang.decode(p.translateTo);
    final source = global.localSource(p.id, langs.isEmpty ? global.languages : langs, hasProjectLanguage: langs.isNotEmpty);
    final targets = global.localTranslation ? localTargets(ref.watch(localPacksProvider), source) : targetPresets;
    return AppCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (global.canChooseLocalSource)
          FieldRow(
            label: tr('Local source language'),
            hint: tr('This choice stays on this device. Gemini keeps its language settings.'),
            child: LocalSourcePicker(projectId: p.id, projectLanguages: langs),
          ),
        FieldRow(
          label: global.localTranscription ? tr('Languages for Gemini refinement') : tr('Transcription languages'),
          hint: speechHint(system: system),
          child: Align(
            alignment: Alignment.centerLeft,
            child: PickerChip(
              icon: Icons.translate,
              label: langs.isEmpty ? tr('Use global setting ({0})', [speechLabel(global.languages, system: system)]) : speechLabel(langs, system: system),
              items: [('', tr('Use global setting')), ...speechPresets(system: system).where((e) => e.$1.isNotEmpty)],
              onSelected: (v) async {
                final picked = v == otherLang ? await askLanguages(context, ref, speech: true) : decodeLangs(v);
                if (picked != null) await repo.updateProject(p.id, ProjectsCompanion(languageCodes: Value(encodeLangs(picked))));
              },
            ),
          ),
        ),
        FieldRow(
          label: tr('Live translation language'),
          child: Align(
            alignment: Alignment.centerLeft,
            child: PickerChip(
              icon: Icons.language,
              label: target == null ? tr('Use global setting ({0})', [global.translateLang.name]) : target.name,
              items: [('', tr('Use global setting')), ...targets],
              onSelected: (v) async {
                if (v.isEmpty) return repo.updateProject(p.id, const ProjectsCompanion(translateTo: Value(null)));
                final lang = v == otherLang ? (await askLanguages(context, ref, speech: false))?.firstOrNull : Lang.decode(v);
                if (lang != null) await repo.updateProject(p.id, ProjectsCompanion(translateTo: Value(lang.encode())));
              },
            ),
          ),
        ),
        if (global.localTranscription || global.localTranslation)
          LocalPackRoute(
            source: source,
            target: target ?? global.translateLang,
            speech: global.localTranscription,
            translation: global.localTranslation,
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
          Text(tr('What happens to audio in this project'), style: TStyle.heading(context)),
          const SizedBox(height: 8),
          opt(null, tr('Use global setting'), tr('Global setting: {0}', [audioPolicyLabels[global]])),
          opt(AudioPolicy.keep.name, audioPolicyLabels[AudioPolicy.keep]!, tr('Playback and re-refining stay possible. About 115 MB per hour (WAV).')),
          opt(AudioPolicy.afterRefine.name, audioPolicyLabels[AudioPolicy.afterRefine]!, tr('Audio is deleted once speakers and timestamps are refined.')),
          opt(AudioPolicy.none.name, audioPolicyLabels[AudioPolicy.none]!, tr('Audio is deleted when you stop; only the live transcript is kept, no refining.')),
          const SizedBox(height: 8),
          Note(tr('Syncing audio to the cloud needs the Firebase Blaze plan and is not available yet.'), tone: Tone.blue),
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
  void didUpdateWidget(_InfoTab oldWidget) {
    super.didUpdateWidget(oldWidget);
    // Follow sidebar and sync edits without replacing an unsaved draft.
    final old = oldWidget.project;
    final p = widget.project;
    if (old.name != p.name && name.text == old.name) name.text = p.name;
    if (old.description != p.description && desc.text == old.description) desc.text = p.description;
  }

  @override
  void dispose() {
    name.dispose();
    desc.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final p = widget.project;
    final c = context.c;
    final repo = ref.read(repoProvider);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      AppCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          FieldRow(label: tr('Name'), child: TextField(controller: name)),
          FieldRow(
            label: tr('Description'),
            hint: tr('A sentence or two about the project; it goes into the summary prompt.'),
            child: TextField(controller: desc, minLines: 2, maxLines: 4),
          ),
          Text(tr('Colour'), style: TStyle.bodyStrong(context)),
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
            child: Btn(tr('Save'), kind: BtnKind.primary, onPressed: () async {
              await repo.updateProject(p.id, ProjectsCompanion(name: Value(name.text.trim()), description: Value(desc.text.trim())));
              if (context.mounted) toast(context, tr('Saved'));
            }),
          ),
        ]),
      ),
      const SizedBox(height: 16),
      AppCard(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(tr('Archive or delete'), style: TStyle.heading(context)),
          const SizedBox(height: 8),
          Text(tr('Archiving hides the project from the sidebar and keeps its data. Deleting moves its recordings to Unfiled and deletes its summaries and memory.'), style: TStyle.caption(context)),
          const SizedBox(height: 12),
          Wrap(spacing: 8, children: [
            Btn(tr('Archive project'), icon: Icons.archive_outlined, onPressed: () async {
              await repo.updateProject(p.id, const ProjectsCompanion(archived: Value(true)));
              if (!context.mounted) return;
              // A page opened in compact mode stays on the root navigator after widening.
              final root = Navigator.of(context, rootNavigator: true);
              final onRoot = Navigator.of(context) == root;
              ref.read(sectionProvider.notifier).go(Section(context.isDesktop ? SectionKind.home : SectionKind.projects));
              if (onRoot) root.popUntil((route) => route.isFirst);
            }),
            Btn(tr('Delete project'), icon: Icons.delete_outline, kind: BtnKind.danger, onPressed: () async {
              if (!await confirm(context, tr('Delete "{0}"?', [p.name]), tr('Its recordings move to Unfiled.'))) return;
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

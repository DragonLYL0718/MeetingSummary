import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../ai/system_live.dart';
import '../../audio/mic.dart';
import '../../audio/system_audio.dart';
import '../../core/format.dart';
import '../../core/lang.dart';
import '../../core/models.dart';
import '../../l10n/l10n.dart';
import '../../local/packs.dart';
import '../../settings/settings.dart';
import '../../state/services.dart';
import '../../state/summary_sharing.dart';
import '../add_todo.dart';
import '../common.dart';
import '../import_audio.dart';
import '../lang_picker.dart';
import '../language_packs.dart';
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
    final shareIssues = ref.watch(shareIssuesProvider).value ?? const {};
    final used = summarizedIds(ref.watch(allSummariesProvider).value ?? const []);
    final filedRecent = recent.where((r) => r.projectId != null).take(6).toList();

    final left = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (shareIssues.isNotEmpty) ...[
        Note(tr('Shared links need attention. {0}', [shareIssues.values.first])),
        const SizedBox(height: 12),
      ],
      SectionHeader(tr('Unfiled'), count: unfiled.length, trailing: Btn(tr('Sort them'), icon: Icons.folder_open_outlined, kind: BtnKind.ghost, dense: true,
          onPressed: () => ref.read(sectionProvider.notifier).go(const Section(SectionKind.unfiled)))),
      if (unfiled.isEmpty) EmptyHint(tr('No unfiled recordings')),
      for (final r in unfiled.take(4))
        RecordingRow(rec: r, menu: recordingMenu, onTap: () => openPage(context, RecordingDetailPage(recordingId: r.id))),
      const SizedBox(height: 24),
      SectionHeader(tr('Recent recordings'), trailing: Btn(tr('View all'), kind: BtnKind.ghost, dense: true,
          onPressed: () => ref.read(sectionProvider.notifier).go(const Section(SectionKind.search, '')))),
      if (filedRecent.isEmpty) EmptyHint(tr('No recordings yet. Try "Start recording" at the top left.'), icon: Icons.mic_none_rounded),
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
          SectionHeader(tr('To-dos'), count: todos.length, trailing: const AddTodoButton(iconOnly: true)),
          if (todos.isEmpty) Text(tr('Add a to-do here or get one from a meeting summary.'), style: TStyle.caption(context)),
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
            Text(dayDate(fromMs(s.createdAt)), style: TStyle.caption(context)),
            const SizedBox(height: 8),
            Text(SummaryContent.decode(s.content).tldr, maxLines: 3, overflow: TextOverflow.ellipsis, style: TStyle.body(context)),
          ]),
        ),
        const SizedBox(height: 12),
      ],
    ]);

    return PageFrame(
      child: PageBody(children: [
        PageHeader(kicker: kickerDate(DateTime.now()), title: tr('Home'), actions: [
          Btn(tr('Import audio file'), icon: Icons.upload_outlined, onPressed: () => importAudio(context, ref)),
        ]),
        const SummaryJobsPanel(),
        const SharedAudioInbox(),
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
    final project = projectId == null ? null : ref.watch(projectProvider(projectId!)).value;
    final projectLangs = decodeLangs(project?.languageCodes ?? '');
    final projectTarget = Lang.decode(project?.translateTo);
    final target = projectTarget ?? s.translateLang;
    final source = s.localSource(projectId, projectLangs.isEmpty ? s.languages : projectLangs,
        hasProjectLanguage: projectLangs.isNotEmpty);
    final targets = s.localTranslation ? localTargets(ref.watch(localPacksProvider), source) : targetPresets;
    final trLabel = !s.liveTranslate
        ? tr('Live translation: off')
        : switch (s.translationEngine) {
            LiveEngine.system => tr('{0} → {1}', [systemLiveName, target.name]),
            LiveEngine.local => tr('{0} → {1}', [tr('Local'), target.name]),
            LiveEngine.gemini => tr('Live translation: {0}', [target.name]),
          };
    String? warning;
    if (!s.hasGemini && s.transcriptionEngine == LiveEngine.gemini) {
      warning = ref.watch(systemLiveCapabilitiesProvider).value?.transcription == true
          ? tr('Choose {0} in Settings → Live services or add a Gemini API key for live transcription.', [systemLiveName])
          : tr('No Gemini API key yet, so recordings will only save audio.');
    } else if (!s.hasGemini && s.liveTranslate && s.translationEngine == LiveEngine.gemini) {
      warning = ref.watch(systemLiveCapabilitiesProvider).value?.translation == true
          ? tr('Gemini live translation needs an API key. You can switch to {0} in Settings → Live services.', [systemLiveName])
          : tr('Live translation with Gemini needs an API key.');
    } else if (s.localTranscription && s.liveTranslate && s.translationEngine == LiveEngine.gemini) {
      warning = tr('Gemini receives completed captions for live translation.');
    }
    final settings = ref.read(settingsProvider.notifier);
    final controls = Row(
      children: [
        RecordButton(onPressed: () => startRecording(context, ref, projectId: projectId)),
        const SizedBox(width: 24),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(tr('Start a new recording'), style: TStyle.title(context)),
            const SizedBox(height: 4),
            Text(
              projectId == null
                  ? tr('Choose a project after you stop. Recordings started on a project page go straight into that project.')
                  : tr('Saved to this project when you stop; you can pick another one.'),
              style: TStyle.caption(context).copyWith(fontSize: 13),
            ),
            const SizedBox(height: 12),
            Wrap(spacing: 8, runSpacing: 8, children: [
              PickerChip(
                icon: s.audioSource == AudioSource.mic ? Icons.mic_none : Icons.desktop_windows_outlined,
                label: sourceLabels[s.audioSource]!,
                items: [
                  for (final e in sourceLabels.entries)
                    (e.key.name, e.key == AudioSource.mic || SystemAudio.supported ? e.value : tr('{0} (desktop app only)', [e.value])),
                ],
                disabled: {if (!SystemAudio.supported) ...['system', 'both']},
                onSelected: (v) => settings.update((a) => a.copyWith(audioSource: AudioSource.values.byName(v))),
              ),
              if (s.canChooseLocalSource)
                LocalSourcePicker(projectId: projectId, projectLanguages: projectLangs),
              if (!s.localTranscription && projectLangs.isNotEmpty)
                Tag(speechLabel(projectLangs, system: s.systemTranscription), icon: Icons.translate)
              else if (!s.localTranscription)
                PickerChip(
                  icon: Icons.translate,
                  label: speechLabel(s.languages, system: s.systemTranscription),
                  items: speechPresets(system: s.systemTranscription),
                  onSelected: (v) async {
                    final langs = v == otherLang ? await askLanguages(context, ref, speech: true) : decodeLangs(v);
                    if (langs != null) settings.update((a) => a.copyWith(languageCodes: encodeLangs(langs)));
                  },
                ),
              PickerChip(
                icon: Icons.language,
                label: trLabel,
                highlight: s.liveTranslate,
                items: [
                  ('off', tr('Off')),
                  if (projectTarget != null)
                    ('project', tr('Into {0}', [projectTarget.name]))
                  else
                    for (final (v, l) in targets) (v, v == otherLang ? l : tr('Into {0}', [l])),
                ],
                onSelected: (v) async {
                  if (v == 'off') return settings.update((a) => a.copyWith(liveTranslate: false));
                  if (v == 'project') return settings.update((a) => a.copyWith(liveTranslate: true));
                  final lang = v == otherLang ? (await askLanguages(context, ref, speech: false))?.firstOrNull : Lang.decode(v);
                  if (lang != null) settings.update((a) => a.copyWith(liveTranslate: true, translateTo: lang.encode()));
                },
              ),
            ]),
            if (warning != null) ...[
              const SizedBox(height: 12),
              Text(warning, style: TStyle.caption(context).copyWith(color: c.amber)),
            ],
          ]),
        ),
      ],
    );
    return AppCard(
      color: context.isDark ? c.subtle : null,
      padding: const EdgeInsets.all(24),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        controls,
        if (s.localTranscription || (s.localTranslation && s.liveTranslate)) ...[
          const SizedBox(height: 12),
          LocalPackRoute(
            source: source,
            target: target,
            speech: s.localTranscription,
            translation: s.localTranslation && s.liveTranslate,
          ),
        ],
      ]),
    );
  }
}

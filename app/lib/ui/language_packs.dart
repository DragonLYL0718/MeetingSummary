import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/format.dart';
import '../core/lang.dart';
import '../l10n/l10n.dart';
import '../local/packs.dart';
import '../settings/settings.dart';
import 'common.dart';
import 'theme.dart';
import 'widgets.dart';

/// Use the catalog directly, including when there is no key for language lookup.
class LocalSourcePicker extends ConsumerWidget {
  const LocalSourcePicker({super.key, this.projectId, this.projectLanguages = const []});

  final String? projectId;
  final List<Lang> projectLanguages;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(settingsProvider);
    final packs = ref.watch(localPacksProvider);
    final source = settings.localSource(
      projectId,
      projectLanguages.isEmpty ? settings.languages : projectLanguages,
      hasProjectLanguage: projectLanguages.isNotEmpty,
    );
    final inherited = projectLanguages.firstOrNull ??
        (projectId == null ? null : Lang.decode(settings.localLanguage)) ??
        settings.languages.firstOrNull;
    final sources = settings.localTranscription
        ? packs.sources
        : {for (final p in packs.packs) if (!p.isSpeech) Lang(p.source, p.sourceName)};
    return PickerChip(
      icon: Icons.translate,
      label: source == null ? tr('Choose language') : tr('Local · {0}', [source.name]),
      items: [
        ('', inherited == null ? tr('Use default') : tr('Use default ({0})', [inherited.name])),
        for (final lang in sources) (lang.encode(), lang.name),
      ],
      onSelected: (value) => ref.read(settingsProvider.notifier).update((s) => s.withLocalSource(projectId, value)),
    );
  }
}

List<(String, String)> localTargets(PackState packs, Lang? source) => [
  if (source != null)
    for (final target in packs.targets(source.code)) (target.encode(), target.name),
];

Future<void> manageLanguagePacks(BuildContext context) =>
    showAppDialog<void>(context, (_) => const _LanguagePacksDialog());

enum _PackTab { speech, translation, installed }

class _LanguagePacksDialog extends ConsumerStatefulWidget {
  const _LanguagePacksDialog();

  @override
  ConsumerState<_LanguagePacksDialog> createState() => _LanguagePacksDialogState();
}

class _LanguagePacksDialogState extends ConsumerState<_LanguagePacksDialog> {
  _PackTab tab = _PackTab.speech;
  String search = '';

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(localPacksProvider);
    final visible = state.packs.where((pack) {
      final matches = switch (tab) {
        _PackTab.speech => pack.isSpeech,
        _PackTab.translation => !pack.isSpeech,
        _PackTab.installed => state.status(pack.id).installed,
      };
      return matches && (search.isEmpty ||
          [pack.name, pack.sourceName, ?pack.targetName, pack.source, ?pack.target, pack.publisher]
              .join(' ').toLowerCase().contains(search));
    }).toList();
    final installed = state.packs.where((p) => state.status(p.id).installed);
    final total = installed.fold<int>(0, (bytes, pack) => bytes + pack.bytes);
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 20),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 580, maxHeight: 680),
        child: DialogPanel(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Row(children: [
                Expanded(child: Text(tr('Manage language packs'), style: TStyle.title(context))),
                IconButton(
                  icon: const Icon(Icons.close),
                  tooltip: tr('Close'),
                  onPressed: () => Navigator.pop(context),
                ),
              ]),
              Expanded(child: CustomScrollView(slivers: [
                SliverToBoxAdapter(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  Text(tr('{0} installed · {1} on this device', [installed.length, storageSize(total)]),
                      style: TStyle.caption(context)),
                  const SizedBox(height: 12),
                  Segmented<_PackTab>(
                    options: [
                      (_PackTab.speech, tr('Transcription')),
                      (_PackTab.translation, tr('Translation')),
                      (_PackTab.installed, tr('Installed')),
                    ],
                    value: tab,
                    onChanged: (value) => setState(() => tab = value),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    onChanged: (value) => setState(() => search = value.trim().toLowerCase()),
                    decoration: InputDecoration(hintText: tr('Search languages'), prefixIcon: const Icon(Icons.search)),
                  ),
                  const SizedBox(height: 8),
                  if (state.loading || state.error != null)
                    const _CatalogStatus()
                  else if (visible.isEmpty)
                    EmptyHint(tab == _PackTab.installed && search.isEmpty ? tr('No packs installed') : tr('No matching packs')),
                ])),
                SliverList.builder(
                  itemCount: visible.length,
                  itemBuilder: (_, index) => _PackRow(pack: visible[index]),
                ),
              ])),
            ]),
          ),
        ),
      ),
    );
  }
}

class _CatalogStatus extends ConsumerWidget {
  const _CatalogStatus();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(localPacksProvider);
    if (state.loading) return const LinearProgressIndicator();
    return Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
      Text(state.error ?? tr('Could not open language packs.'), style: TStyle.caption(context)),
      Btn(tr('Retry'), dense: true, onPressed: ref.read(localPacksProvider.notifier).reload),
    ]);
  }
}

/// The same action and progress appear in Settings and during recording.
class _PackRow extends ConsumerWidget {
  const _PackRow({required this.pack, this.compact = false});

  final ModelPack pack;
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(localPacksProvider).status(pack.id);
    final manager = ref.read(localPacksProvider.notifier);
    final details = [
      storageSize(pack.bytes),
      if (!compact) ...[pack.publisher, pack.version, pack.license],
    ].where((s) => s.isNotEmpty).join(' · ');
    final Widget action;
    if (status.downloading) {
      action = Btn(tr('Cancel'), dense: true, onPressed: () => manager.cancel(pack.id));
    } else if (status.inUse) {
      action = Tag(tr('In use'), tone: Tone.green, icon: Icons.check);
    } else if (status.installed) {
      action = IconButton(
        tooltip: tr('Delete'),
        icon: const Icon(Icons.delete_outline),
        onPressed: () async {
          final shared = pack.source == 'en' && pack.target != null
              ? tr('This also affects translations into {0} through English.', [pack.targetName ?? pack.target!])
              : pack.target == 'en'
                  ? tr('This also affects translations from {0} through English.', [pack.sourceName])
                  : null;
          if (await confirm(context, tr('Delete "{0}"?', [pack.name]),
              [?shared, tr('Your recordings are unaffected. To use this pack again, download it first.')].join(' '),
              ok: tr('Delete')) && context.mounted) {
            await manager.remove(pack);
          }
        },
      );
    } else {
      action = Btn(status.error == null ? tr('Download') : tr('Retry'),
          dense: true, kind: context.isDark ? BtnKind.tonal : BtnKind.primary, onPressed: () => manager.download(pack));
    }
    return Padding(
      padding: EdgeInsets.symmetric(vertical: compact ? 6 : 12),
      child: Row(children: [
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(pack.name, style: TStyle.bodyStrong(context)),
          if (status.downloading) ...[
            const SizedBox(height: 5),
            LinearProgressIndicator(value: status.progress),
            Text('${(status.progress * 100).floor()}% · ${storageSize(pack.bytes)}', style: TStyle.caption(context)),
          ] else
            Text(status.installed ? tr('Installed · {0}', [details]) : details, style: TStyle.caption(context)),
          if (status.error != null) Text(status.error!, style: TStyle.caption(context).copyWith(color: context.c.record)),
        ])),
        const SizedBox(width: 8),
        action,
      ]),
    );
  }
}

/// Show the actual route, including any installed packs reused for a pivot.
class LocalPackRoute extends ConsumerWidget {
  const LocalPackRoute({
    super.key,
    required this.source,
    required this.target,
    required this.speech,
    required this.translation,
    this.recording = false,
  });

  final Lang? source;
  final Lang target;
  final bool speech;
  final bool translation;
  final bool recording;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(localPacksProvider);
    if (state.loading || state.error != null) return const _CatalogStatus();
    final from = source;
    if (from == null) {
      return Note(recording
          ? tr('Recording continues. Choose a language before the next recording to use local packs.')
          : tr('Choose a source language to see available packs.'));
    }
    final route = state.route(from.code, target.code, speech: speech, translation: translation);
    if (recording && speech && !route.speechSupported) {
      return Note(tr('No local transcription pack for {0}. Audio recording continues.', [from.name]));
    }
    final missing = route.missing;
    final notices = [
      if (speech && !route.speechSupported) tr('No local transcription pack for {0}.', [from.name]),
      if (translation && !route.translationSupported)
        tr('No local translation from {0} to {1}.', [from.name, target.name]),
    ];
    final direction = translation && route.translationSupported
        ? modelLanguage(from.code) == modelLanguage(target.code)
            ? tr('Source and target match. The original text is shown.')
            : [from.name, if (route.pivot) tr('English'), target.name].join(' → ')
        : null;
    if (recording && missing.isEmpty && notices.isEmpty && direction == null) return const SizedBox.shrink();
    final body = Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (direction != null) Text(direction, style: TStyle.bodyStrong(context)),
      if (!speech && translation && route.translationSupported)
        Text(tr('Local translation treats every caption as {0}.', [from.name]), style: TStyle.caption(context)),
      for (final note in notices)
        Text(note, style: TStyle.caption(context).copyWith(color: context.c.amber)),
      if (missing.isNotEmpty) ...[
        if (recording)
          Text(missing.any((p) => p.isSpeech)
              ? tr('Recording continues. Captions start when the transcription pack is ready.')
              : tr('The original stays visible. Translation starts when the packs are ready.'),
              style: TStyle.caption(context))
        else
          Text(tr('Download needed · {0}', [storageSize(route.downloadBytes)]), style: TStyle.caption(context)),
        for (final pack in missing) _PackRow(pack: pack, compact: true),
      ] else if (!recording && route.packs.isNotEmpty && notices.isEmpty)
        Tag(tr('Local packs ready'), tone: Tone.green, icon: Icons.check),
    ]);
    if (!recording || missing.isEmpty) return body;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 580),
      child: AppCard(padding: const EdgeInsets.all(14), child: body),
    );
  }
}

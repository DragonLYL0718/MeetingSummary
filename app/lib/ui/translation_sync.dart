import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/lang.dart';
import '../data/database.dart';
import '../data/summary_translations.dart';
import '../l10n/l10n.dart';
import '../state/services.dart';
import '../state/summary_languages.dart';
import '../state/summary_sharing.dart';
import 'theme.dart';
import 'widgets.dart';

List<Lang> _pending(Summary summary, List<ActionItem> tasks, List<SummaryTranslation> rows) {
  final original = Lang.decode(summary.language);
  return [
    for (final row in rows)
      if (Lang.decode(row.language) case final lang?)
        if (lang != original && SummaryVersion.saved(summary, tasks, row) == null) lang,
  ];
}

/// Re-read the committed source after saving instead of depending on the next
/// stream emission. If the user defers, the old language rows remain unchanged.
Future<void> promptTranslationSync(BuildContext context, WidgetRef ref, String summaryId) async {
  final repo = ref.read(repoProvider);
  final rows = await repo.savedTranslations(summaryId);
  if (!context.mounted || rows.isEmpty || ref.read(repoProvider) != repo) return;
  final source = await repo.originalSummary(summaryId);
  final languages = _pending(source.summary, source.todos, rows);
  if (!context.mounted || languages.isEmpty || ref.read(repoProvider) != repo) return;
  await showAppDialog<void>(context, (_) => _SyncDialog(summaryId, languages), dismissible: false);
}

class TranslationSyncNotice extends ConsumerWidget {
  const TranslationSyncNotice({super.key, required this.summary});
  final Summary summary;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final rows = ref.watch(summaryTranslationsProvider(summary.id)).value;
    final tasks = ref.watch(summaryTodosProvider(summary.id)).value;
    if (rows == null || tasks == null) return const SizedBox.shrink();
    final languages = _pending(summary, tasks, rows);
    if (languages.isEmpty) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Note(tr('Pending sync · {0}. Saved translations and their links may still show deleted content.',
            [languages.map((l) => l.name).join(', ')])),
        const SizedBox(height: 6),
        Btn(tr('Sync translations'), icon: Icons.translate, dense: true,
            onPressed: () => promptTranslationSync(context, ref, summary.id)),
      ]),
    );
  }
}

class _SyncDialog extends ConsumerStatefulWidget {
  const _SyncDialog(this.summaryId, this.languages);
  final String summaryId;
  final List<Lang> languages;

  @override
  ConsumerState<_SyncDialog> createState() => _SyncDialogState();
}

class _SyncDialogState extends ConsumerState<_SyncDialog> {
  late final selected = widget.languages.toSet();
  final success = <Lang>{};
  final failures = <Lang, String>{};
  Lang? running;

  Future<void> _sync() async {
    final repo = ref.read(repoProvider);
    for (final lang in selected.toList()) {
      if (!mounted || repo != ref.read(repoProvider)) return;
      setState(() {
        failures.remove(lang);
        running = lang;
      });
      try {
        await ref.read(summaryLanguagesProvider).load(widget.summaryId, lang, create: false);
        if (!mounted) return;
        success.add(lang);
        selected.remove(lang);
      } catch (e) {
        if (!mounted) return;
        failures[lang] = e is StateError ? e.message : tr('Could not sync this translation. Try again.');
      } finally {
        if (mounted) setState(() => running = null);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final links = ref.watch(summarySharesProvider(widget.summaryId)).value ?? const [];
    final shared = {
      for (final link in links)
        if (!expiredShare(link) && !link.revoking && link.revision > 0) Lang.decode(link.language),
    };
    final busy = running != null;
    final attempted = success.isNotEmpty || failures.isNotEmpty;
    return PopScope(
      canPop: !busy,
      child: AlertDialog(
        title: Text(tr('Sync translations'), style: TStyle.title(context)),
        content: SizedBox(width: 420, child: SingleChildScrollView(child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(tr('Gemini will translate the saved summary and its to-dos using your API quota.'),
                style: TStyle.body(context)),
            const SizedBox(height: 10),
            if (success.length != widget.languages.length)
              Note(tr('Until you sync, translations and their links may still show deleted content.')),
            for (final lang in widget.languages)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                value: selected.contains(lang) || success.contains(lang),
                onChanged: busy || success.contains(lang) ? null : (checked) => setState(() {
                  if (checked == true) {
                    selected.add(lang);
                  } else {
                    selected.remove(lang);
                  }
                }),
                title: Text(shared.contains(lang) ? tr('{0} · Shared link', [lang.name]) : lang.name),
                subtitle: Text(running == lang ? tr('Syncing…') : success.contains(lang) ? tr('Synced')
                    : failures[lang] ?? tr('Pending sync'), style: TStyle.caption(context).copyWith(
                      color: failures.containsKey(lang) ? context.c.record : null,
                    )),
              ),
          ],
        ))),
        actions: [
          Btn(attempted ? tr('Close') : tr('Sync later'), kind: BtnKind.ghost,
              onPressed: busy ? null : () => Navigator.pop(context)),
          if (success.length < widget.languages.length)
            Btn(selected.isNotEmpty && selected.every(failures.containsKey) ? tr('Retry') : tr('Sync now'),
                kind: BtnKind.primary, busy: busy, onPressed: busy || selected.isEmpty ? null : _sync),
        ],
      ),
    );
  }
}

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../ai/languages.dart';
import '../ai/system_live.dart';
import '../core/lang.dart';
import '../l10n/l10n.dart';
import '../settings/settings.dart';
import '../state/services.dart';
import 'theme.dart';
import 'widgets.dart';

/// Menu value that opens the free-text language dialog.
const otherLang = '__other__';

/// Quick choices for transcription; the value is an encoded language list.
List<(String, String)> speechPresets({required bool system}) => [
  ('', system ? systemLanguageLabel : tr('Detect language')),
  if (!system) ('cmn-Hans-CN|中文,en-US|English', tr('Chinese + English')),
  ('cmn-Hans-CN|中文', tr('Chinese only')),
  ('en-US|English', tr('English only')),
  ('yue-Hant-HK|粵語', tr('Cantonese')),
  ('ja-JP|日本語', tr('Japanese')),
  if (system)
    for (final l in const [
      Lang('zh-Hant-TW', '繁體中文'),
      Lang('ko-KR', '한국어'),
      Lang('fr-FR', 'Français'),
      Lang('de-DE', 'Deutsch'),
      Lang('es-ES', 'Español'),
      Lang('it-IT', 'Italiano'),
      Lang('pt-BR', 'Português'),
    ]) (l.encode(), l.name),
  (otherLang, tr('Other languages…')),
];

/// Quick choices for translation targets.
List<(String, String)> get targetPresets => [
  for (final l in commonLangs) (l.encode(), l.name),
  (otherLang, tr('Other language…')),
];

String speechLabel(List<Lang> langs, {bool system = false}) {
  if (system) return langs.isEmpty ? systemLanguageLabel : tr('{0} · {1}', [systemLiveName, langs.first.name]);
  return langs.isEmpty ? tr('Detect language') : langs.map((l) => l.name).join(' + ');
}

String speechHint({required bool system}) => system
    ? tr('{0} uses the first selected language, or the device language if none is selected.', [systemLiveName])
    : tr('Naming the languages improves accuracy; leave empty to detect 88 languages automatically, including mixed speech.');

/// Lets the user type languages in any language; the model turns them into codes.
/// Returns null when cancelled.
Future<List<Lang>?> askLanguages(BuildContext context, WidgetRef ref, {required bool speech}) {
  final ctl = TextEditingController();
  var found = <Lang>[];
  String? error;
  var busy = false;
  return showAppDialog<List<Lang>>(
    context,
    (ctx) => StatefulBuilder(builder: (ctx, setState) {
      final client = ref.read(geminiProvider);
      Future<void> resolve() async {
        if (busy || ctl.text.trim().isEmpty || client == null) return;
        final settings = ref.read(settingsProvider);
        setState(() => busy = true);
        try {
          found = await resolveLanguages(client, ctl.text.trim(),
              model: settings.translateModel,
              fallbackModel: settings.translateFallbackModel,
              speech: speech,
              isCurrent: () => ctx.mounted && ModalRoute.isCurrentOf(ctx) == true && context.mounted && ref.read(geminiProvider) == client);
          error = found.isEmpty ? tr('No language recognised. Try another wording.') : null;
        } catch (e) {
          error = '$e';
        }
        if (ctx.mounted) setState(() => busy = false);
      }

      return AlertDialog(
        title: Text(speech ? tr('Transcription languages') : tr('Translate into'), style: TStyle.title(ctx)),
        content: SizedBox(
          width: 400,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(
              speech
                  ? tr('Type one or more languages, written in any language, e.g. "日本語和英语", "Spanish and Catalan".')
                  : tr('Type a language, written in any language, e.g. "日本語", "Spanish", "西班牙语".'),
              style: TStyle.caption(ctx),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: ctl,
              autofocus: true,
              enabled: client != null && !busy,
              decoration: InputDecoration(hintText: tr('Language'), suffixIcon: busy ? const Padding(padding: EdgeInsets.all(12), child: SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))) : null),
              onSubmitted: (_) => resolve(),
            ),
            const SizedBox(height: 12),
            if (client == null)
              Text(tr('Recognising a typed language needs a Gemini API key.'), style: TStyle.caption(ctx).copyWith(color: ctx.c.amber))
            else if (error != null)
              Text(error!, style: TStyle.caption(ctx).copyWith(color: ctx.c.record))
            else if (found.isNotEmpty)
              Wrap(spacing: 8, runSpacing: 8, children: [for (final l in found) Tag('${l.name} · ${l.code}', tone: Tone.blue)]),
          ]),
        ),
        actions: [
          Btn(tr('Cancel'), kind: BtnKind.ghost, onPressed: () => Navigator.pop(ctx)),
          if (found.isEmpty)
            Btn(tr('Recognise'), kind: BtnKind.primary, busy: busy, onPressed: client == null ? null : resolve)
          else
            Btn(tr('Use'), kind: BtnKind.primary, onPressed: () => Navigator.pop(ctx, speech ? found : found.take(1).toList())),
        ],
      );
    }),
  );
}

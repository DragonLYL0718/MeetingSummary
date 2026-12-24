import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/lang.dart';
import '../l10n/l10n.dart';
import '../l10n/zh.dart';
import '../settings/settings.dart';
import '../state/ui_language.dart';
import 'common.dart';
import 'firestore_rules.dart';
import 'theme.dart';
import 'widgets.dart';

class _Step {
  const _Step(this.heading, this.body, {this.args = const [], this.link, this.rules = false});

  final String heading;
  final String body;
  final List<String> args;
  final (String, String)? link;
  final bool rules;
}

enum SetupGuide {
  gemini(
    'How to get an API key',
    'One Gemini API key can be used for transcription, translation and summaries. You can record audio without a key or a Firebase account.',
    [
      _Step(
        'Sign in to Google AI Studio',
        'Open the API Keys page. Sign in with Google or choose Create account if needed. Review the terms. If a default project and key are already listed, skip to step 3.',
        link: ('Open Google AI Studio', 'https://aistudio.google.com/apikey'),
      ),
      _Step(
        'Create a key for your project',
        'Choose Create API key, name your key, select or create a project and confirm. If an existing Google Cloud project is missing, open Dashboard → Projects → Import projects, then return to API Keys.',
      ),
      _Step(
        'Copy and verify the key',
        'Copy the full key in AI Studio. Back in MeetingSummary, paste it into Gemini API Key and choose Save and verify. Look for Verified and the model count. Keep the key private.',
      ),
      _Step(
        'Choose a model for each task',
        'Start with the recommended models. Choose Transcribe Live for live captions and Transcribe for speaker labels after recording. Translation and summaries use text models. Select a model name to change it.',
      ),
      _Step(
        'Troubleshoot verification and quotas',
        'If verification fails, check your connection and copy the Gemini key again. The Firebase Web API Key belongs in Account and sync. If a model hits its quota, check the project limits in AI Studio.',
        link: ('View rate limits', 'https://aistudio.google.com/rate-limit'),
      ),
      _Step(
        'Read the guides in your language',
        'Choose Interface language under Settings → Language. If you already chose a language, translation starts after verification. If it fails, go back to Language and choose Retry.',
      ),
    ],
  ),
  firebase(
    'How to set up sync',
    'Firebase sync is optional and works without a Gemini key. If you already signed in on another device, skip to the last step.',
    [
      _Step(
        'Create a Firebase project',
        'Sign in to the Firebase console with Google. Choose Create a project and give it a name. Use a separate project for MeetingSummary. You can start on the free Spark plan and skip Google Analytics.',
        link: ('Open Firebase console', 'https://console.firebase.google.com/'),
      ),
      _Step(
        'Enable sign-in',
        'Open Authentication → Get started → Sign-in method. Select Email/Password, enable it and save. For Google sign-in, enable Google, select a support email and save.',
      ),
      _Step(
        'Authorize Google sign-in (optional)',
        'In Authentication → Settings → Authorized domains, add the hostname of your web app (for example, {0}) or {1} for the installed app. Allow browser pop-ups when signing in.',
        args: ['meeting.rayleigh-lin.top', 'localhost'],
      ),
      _Step(
        'Create the Firestore database',
        'Open Firestore Database → Create database. Choose Standard edition, keep the database ID as {0}, select a location and start in production mode.',
        args: ['(default)'],
      ),
      _Step('Publish the access rules', FirestoreRulesActions.instructions, rules: true),
      _Step(
        'Find the Web API Key and Project ID',
        'Open the gear menu → Project settings → General. Copy the Web API Key and Project ID from the same project. The project ID is different from the project number.',
      ),
      _Step(
        'If the key is missing',
        'Under Your apps, select the Web icon (</>), enter a nickname and register the app. In the web configuration, copy {0} for Web API Key and {1} for Project ID. You can skip the SDK installation.',
        args: ['apiKey', 'projectId'],
      ),
      _Step(
        'Sign in and check sync',
        'In Account and sync, paste both values. Enter your email and a new password, then choose Create account. You can also choose Sign in for an existing account or Sign in with Google. Choose Sync now and check the last sync time. If access is denied, check the project ID and published rules.',
      ),
      _Step(
        'Connect another device',
        'Choose Add a device on the signed-in device. On the new device, choose Sign in with QR code and scan or paste the code. Compare the digits. You can send the Gemini API key and authorize voiceprint sync separately. To authorize voiceprints, publish the latest rules and enable encrypted sync under People and voiceprints first.',
      ),
    ],
  );

  const SetupGuide(this.title, this.intro, this._steps);
  final String title;
  final String intro;
  final List<_Step> _steps;

  Iterable<String> get _sources sync* {
    yield title;
    yield intro;
    yield 'Close';
    yield 'Could not open the browser';
    for (final step in _steps) {
      yield step.heading;
      yield step.body;
      if (step.link != null) yield step.link!.$1;
      if (step.rules) yield* FirestoreRulesActions.sources;
    }
  }

  // Keep the whole guide readable while translations are pending or incomplete.
  Lang _language(WidgetRef ref) {
    final (lang, _) = ref.watch(uiLangProvider.select((s) => (s.lang, s.busy)));
    final hasKey = ref.watch(settingsProvider.select((s) => s.hasGemini));
    final builtIn = builtInUiLanguage(lang);
    if (builtIn != null) return builtIn;
    if (hasKey && _sources.every(L10n.hasTranslation)) return lang;
    return lang.code.split('-').first == 'zh' ? uiChinese : uiEnglish;
  }
}

Map<String, String>? _table(Lang lang) => switch (lang.code) {
  'en' => const {},
  'zh-Hans' => zh,
  _ => null,
};

class SetupGuideButton extends ConsumerWidget {
  const SetupGuideButton(this.guide, {super.key, this.projectId});
  final SetupGuide guide;
  final String Function()? projectId;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Btn(
    tr(guide.title, const [], _table(guide._language(ref))),
    dense: true,
    icon: Icons.help_outline,
    onPressed: () {
      final project = guide == SetupGuide.firebase ? projectId?.call() : null;
      showAppDialog(context, (_) => _GuideDialog(guide, project));
    },
  );
}

class _GuideDialog extends ConsumerStatefulWidget {
  const _GuideDialog(this.guide, this.projectId);
  final SetupGuide guide;
  final String? projectId;

  @override
  ConsumerState<_GuideDialog> createState() => _GuideDialogState();
}

class _GuideDialogState extends ConsumerState<_GuideDialog> {
  Lang? selected;
  String? failedLink;

  Future<void> _open(String url) async {
    try {
      if (await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication)) return;
    } catch (_) {
      // Keep the address available to copy if the platform cannot launch a browser.
    }
    if (mounted) setState(() => failedLink = url);
  }

  @override
  Widget build(BuildContext context) {
    final guide = widget.guide;
    final preferred = guide._language(ref);
    final languages = {uiEnglish, uiChinese, preferred};
    final lang = languages.contains(selected) ? selected! : preferred;
    String text(String en, [List<String> args = const []]) => tr(en, args, _table(lang));

    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      title: Text(text(guide.title), style: TStyle.title(context)),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: SelectionArea(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(text(guide.intro), style: TStyle.body(context).copyWith(color: context.c.text2)),
                for (final (index, step) in guide._steps.indexed) ...[
                  const SizedBox(height: 20),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      CircleAvatar(
                        radius: 12,
                        backgroundColor: context.c.blueSoft,
                        child: Text('${index + 1}', style: TStyle.bodyStrong(context).copyWith(color: context.c.brand)),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(text(step.heading), style: TStyle.heading(context)),
                            const SizedBox(height: 4),
                            Text(text(step.body, step.args), style: TStyle.body(context)),
                            if (step.rules) ...[
                              const SizedBox(height: 8),
                              FirestoreRulesActions(projectId: widget.projectId, table: _table(lang)),
                            ],
                            if (step.link case (final label, final url)) ...[
                              const SizedBox(height: 8),
                              Btn(text(label), icon: Icons.open_in_new, dense: true, onPressed: () => _open(url)),
                              if (failedLink == url) ...[
                                const SizedBox(height: 6),
                                Text(text('Could not open the browser'), style: TStyle.caption(context).copyWith(color: context.c.record)),
                                Text(url, style: TStyle.body(context)),
                              ],
                            ],
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
      actionsAlignment: MainAxisAlignment.spaceBetween,
      actions: [
        PickerChip(
          icon: Icons.language,
          label: lang.name,
          items: [for (final l in languages) (l.code, l.name)],
          onSelected: (code) => setState(() => selected = languages.firstWhere((l) => l.code == code)),
        ),
        Btn(text('Close'), kind: BtnKind.primary, onPressed: () => Navigator.pop(context)),
      ],
    );
  }
}

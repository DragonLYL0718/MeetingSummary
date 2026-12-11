import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../ai/gemini_client.dart';
import '../../core/format.dart';
import '../../core/lang.dart';
import '../../l10n/l10n.dart';
import '../../settings/settings.dart';
import '../../state/sync.dart';
import '../../state/ui_language.dart';
import '../common.dart';
import '../lang_picker.dart';
import '../theme.dart';
import '../widgets.dart';

class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  late final s0 = ref.read(settingsProvider);
  late final key = TextEditingController(text: s0.geminiKey);
  late final live = TextEditingController(text: s0.liveModel);
  late final refine = TextEditingController(text: s0.refineModel);
  late final translate = TextEditingController(text: s0.translateModel);
  late final summary = TextEditingController(text: s0.summaryModel);
  late final fbKey = TextEditingController(text: s0.firebaseApiKey);
  late final fbProject = TextEditingController(text: s0.firebaseProjectId);
  final email = TextEditingController();
  final password = TextEditingController();
  bool showKey = false;
  bool checking = false;
  bool signingIn = false;
  String? keyStatus;

  SettingsNotifier get _n => ref.read(settingsProvider.notifier);

  Future<void> _saveModels() async {
    await _n.update((a) => a.copyWith(
      geminiKey: key.text.trim(),
      liveModel: live.text.trim().isEmpty ? Models.live : live.text.trim(),
      refineModel: refine.text.trim().isEmpty ? Models.refine : refine.text.trim(),
      translateModel: translate.text.trim().isEmpty ? Models.translate : translate.text.trim(),
      summaryModel: summary.text.trim().isEmpty ? Models.summary : summary.text.trim(),
    ));
  }

  Future<void> _checkKey() async {
    setState(() {
      checking = true;
      keyStatus = null;
    });
    await _saveModels();
    try {
      await GeminiClient(key.text.trim()).ping();
      keyStatus = 'ok';
    } catch (e) {
      keyStatus = '$e';
    }
    if (mounted) setState(() => checking = false);
  }

  Future<void> _signIn({required bool create}) async {
    setState(() => signingIn = true);
    try {
      await _n.update((a) => a.copyWith(firebaseApiKey: fbKey.text.trim(), firebaseProjectId: fbProject.text.trim()));
      await ref.read(syncProvider.notifier).signIn(email.text, password.text, create: create);
      password.clear();
    } catch (e) {
      if (mounted) toast(context, '$e');
    }
    if (mounted) setState(() => signingIn = false);
  }

  Widget _section(String title, List<Widget> children, {String? kicker}) => Padding(
    padding: const EdgeInsets.only(bottom: 20),
    child: AppCard(
      padding: const EdgeInsets.all(24),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (kicker != null) ...[Kicker(kicker), const SizedBox(height: 6)],
        Text(title, style: TStyle.title(context)),
        const SizedBox(height: 16),
        ...children,
      ]),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final s = ref.watch(settingsProvider);
    final sync = ref.watch(syncProvider);
    final ui = ref.watch(uiLangProvider);
    final c = context.c;

    Widget modelRow(String label, String hint, TextEditingController ctl) => FieldRow(
      label: label,
      hint: hint,
      child: TextField(controller: ctl, style: TStyle.mono(context, size: 13, color: c.text1), onSubmitted: (_) => _saveModels()),
    );

    return PageFrame(
      child: PageBody(maxWidth: 820, bottom: 120, children: [
        PageHeader(kicker: 'SETTINGS', title: tr('Settings')),
        _section(tr('Language'), kicker: 'LANGUAGE', [
          FieldRow(
            label: tr('Interface language'),
            hint: tr('Chinese and English are built in. Other languages are translated once with your Gemini API key and kept on this device.'),
            child: Align(
              alignment: Alignment.centerLeft,
              child: PickerChip(
                icon: Icons.language,
                label: s.uiLanguage.isEmpty ? tr('System ({0})', [systemLang().name]) : ui.lang.name,
                items: [('', tr('System ({0})', [systemLang().name])), ...targetPresets],
                onSelected: (v) async {
                  final lang = v == otherLang ? (await askLanguages(context, ref, speech: false))?.firstOrNull : Lang.decode(v);
                  if (v.isEmpty || lang != null) await ref.read(uiLangProvider.notifier).select(lang);
                },
              ),
            ),
          ),
          if (ui.busy) ...[
            LinearProgressIndicator(value: ui.total == 0 ? null : ui.done / ui.total),
            const SizedBox(height: 6),
            Text(tr('Translating the interface into {0}: {1}/{2}', [ui.lang.name, ui.done, ui.total]), style: TStyle.caption(context)),
          ] else if (ui.error != null)
            Row(children: [
              Expanded(child: Text(ui.error!, style: TStyle.caption(context).copyWith(color: c.record))),
              Btn(tr('Retry'), dense: true, onPressed: () => ref.read(uiLangProvider.notifier).translateMissing()),
            ]),
        ]),
        _section(tr('Models and API key'), kicker: 'GEMINI', [
          FieldRow(
            label: 'Gemini API Key',
            hint: tr('Stored only in this device\'s keychain and never synced. Get one free under "Get API key" at aistudio.google.com.'),
            child: Row(children: [
              Expanded(
                child: TextField(
                  controller: key,
                  obscureText: !showKey,
                  decoration: InputDecoration(
                    hintText: 'AIza…',
                    suffixIcon: IconButton(
                      icon: Icon(showKey ? Icons.visibility_off : Icons.visibility, size: 18),
                      onPressed: () => setState(() => showKey = !showKey),
                    ),
                  ),
                  onSubmitted: (_) => _checkKey(),
                ),
              ),
              const SizedBox(width: 8),
              Btn(tr('Save and verify'), kind: BtnKind.primary, busy: checking, onPressed: _checkKey),
            ]),
          ),
          if (keyStatus == 'ok') Tag(tr('Verified'), tone: Tone.green, icon: Icons.check),
          if (keyStatus != null && keyStatus != 'ok') Note(tr('Verification failed: {0}', [keyStatus]), tone: Tone.red),
          const SizedBox(height: 12),
          Note(
            tr('The Gemini API free tier costs nothing, but Google may use free-tier data to improve its products. For sensitive meetings, enable the paid tier in Google AI Studio (paid-tier data is not used for training).'),
          ),
          const SizedBox(height: 20),
          Text(tr('Model for each step'), style: TStyle.heading(context)),
          const SizedBox(height: 12),
          modelRow(tr('Live transcript'), tr('Detects the language; each connection lasts 10 minutes and the app reconnects automatically'), live),
          modelRow(tr('Refine transcript'), tr('Processes the whole audio after you stop: speakers and timestamps'), refine),
          modelRow(tr('Live translation'), tr('Line by line, with the previous lines as context'), translate),
          modelRow(tr('Summary'), tr('Recordings + project memory + template'), summary),
          Align(alignment: Alignment.centerRight, child: Btn(tr('Save model settings'), onPressed: () async {
            await _saveModels();
            if (context.mounted) toast(context, tr('Saved'));
          })),
        ]),
        _section(tr('Transcription and audio'), kicker: 'RECORDING', [
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: s.autoRefine,
            onChanged: (v) => _n.update((a) => a.copyWith(autoRefine: v)),
            title: Text(tr('Refine automatically after saving'), style: TStyle.body(context)),
            subtitle: Text(tr('Adds speakers and timestamps with Gemini Transcribe'), style: TStyle.caption(context)),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: s.liveTranslate,
            onChanged: (v) => _n.update((a) => a.copyWith(liveTranslate: v)),
            title: Text(tr('Turn on live translation by default'), style: TStyle.body(context)),
          ),
          FieldRow(
            label: tr('Transcription languages'),
            hint: tr('Naming the languages improves accuracy; leave empty to detect 88 languages automatically, including mixed speech.'),
            child: Align(
              alignment: Alignment.centerLeft,
              child: PickerChip(
                icon: Icons.translate,
                label: speechLabel(s.languages),
                items: speechPresets,
                onSelected: (v) async {
                  final langs = v == otherLang ? await askLanguages(context, ref, speech: true) : decodeLangs(v);
                  if (langs != null) await _n.update((a) => a.copyWith(languageCodes: encodeLangs(langs)));
                },
              ),
            ),
          ),
          FieldRow(
            label: tr('Translate into'),
            child: Align(
              alignment: Alignment.centerLeft,
              child: PickerChip(
                icon: Icons.language,
                label: s.translateLang.name,
                items: targetPresets,
                onSelected: (v) async {
                  final lang = v == otherLang ? (await askLanguages(context, ref, speech: false))?.firstOrNull : Lang.decode(v);
                  if (lang != null) await _n.update((a) => a.copyWith(translateTo: lang.encode()));
                },
              ),
            ),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: s.bilingual,
            onChanged: (v) => _n.update((a) => a.copyWith(bilingual: v)),
            title: Text(tr('Show the original next to the translation'), style: TStyle.body(context)),
            subtitle: Text(tr('Off shows only the translation. You can also switch while recording.'), style: TStyle.caption(context)),
          ),
          FieldRow(
            label: tr('Default audio retention'),
            hint: tr('Each project can override this.'),
            child: DropdownButtonFormField<AudioPolicy>(
              initialValue: s.audioPolicy,
              items: [for (final e in audioPolicyLabels.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
              onChanged: (v) => _n.update((a) => a.copyWith(audioPolicy: v)),
            ),
          ),
        ]),
        _section(tr('Account and sync'), kicker: 'FIREBASE', [
          Text(
            tr('Sync projects, transcripts, summaries and memory across devices with your own Firebase project (the free Spark plan is enough): create a project in the Firebase console, enable Email/Password in Authentication, create a Firestore database, and paste the rules from firebase/firestore.rules in the repository. The Web API key and project ID are under Project settings → General.'),
            style: TStyle.caption(context),
          ),
          const SizedBox(height: 14),
          FieldRow(label: 'Web API Key', child: TextField(controller: fbKey, enabled: !sync.signedIn)),
          FieldRow(label: tr('Project ID'), child: TextField(controller: fbProject, enabled: !sync.signedIn, decoration: const InputDecoration(hintText: 'my-meetings-1234'))),
          if (sync.signedIn) ...[
            Row(children: [
              Icon(Icons.cloud_done_outlined, color: c.green, size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  tr('Signed in as {0}{1}', [sync.email, sync.lastSync == null ? '' : tr(' · last synced {0}', [ago(sync.lastSync!.millisecondsSinceEpoch)])]),
                  style: TStyle.body(context),
                ),
              ),
              Btn(tr('Sync now'), busy: sync.syncing, onPressed: () => ref.read(syncProvider.notifier).syncNow()),
              const SizedBox(width: 8),
              Btn(tr('Sign out'), kind: BtnKind.ghost, onPressed: () => ref.read(syncProvider.notifier).signOut()),
            ]),
            if (sync.error != null) ...[const SizedBox(height: 10), Note(sync.error!, tone: Tone.red)],
          ] else ...[
            FieldRow(label: tr('Email'), child: TextField(controller: email, keyboardType: TextInputType.emailAddress)),
            FieldRow(label: tr('Password'), child: TextField(controller: password, obscureText: true)),
            Row(children: [
              Btn(tr('Sign in'), kind: BtnKind.primary, busy: signingIn, onPressed: () => _signIn(create: false)),
              const SizedBox(width: 8),
              Btn(tr('Create account'), onPressed: signingIn ? null : () => _signIn(create: true)),
            ]),
          ],
          const SizedBox(height: 12),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            value: false,
            onChanged: null,
            title: Text(tr('Sync audio files'), style: TStyle.body(context)),
            subtitle: Text(tr('Needs the Firebase Blaze plan; coming in a later version'), style: TStyle.caption(context)),
          ),
        ]),
        _section(tr('Appearance'), kicker: 'APPEARANCE', [
          Segmented<ThemeMode>(
            options: [(ThemeMode.system, tr('System')), (ThemeMode.light, tr('Light')), (ThemeMode.dark, tr('Dark'))],
            value: s.themeMode,
            onChanged: (v) => _n.update((a) => a.copyWith(themeMode: v)),
          ),
        ]),
        Text('MeetingSummary · MIT · github.com/DragonLYL0718/MeetingSummary', style: TStyle.caption(context), textAlign: TextAlign.center),
      ]),
    );
  }
}

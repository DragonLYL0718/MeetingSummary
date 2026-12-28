import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../ai/model_catalog.dart';
import '../../ai/system_live.dart';
import '../../core/format.dart';
import '../../core/lang.dart';
import '../../l10n/l10n.dart';
import '../../local/packs.dart';
import '../../settings/settings.dart';
import '../../state/app_updates.dart';
import '../../state/sync.dart';
import '../../state/ui_language.dart';
import '../../sync/firestore_rules.dart';
import '../../sync/google_sign_in.dart';
import '../app_updates.dart';
import '../common.dart';
import '../device_login_dialogs.dart';
import '../firestore_rules_status.dart';
import '../lang_picker.dart';
import '../language_packs.dart';
import '../model_picker.dart';
import '../setup_guide.dart';
import '../share_authorization.dart';
import '../theme.dart';
import '../voice_settings.dart';
import '../widgets.dart';

class SettingsPage extends ConsumerStatefulWidget {
  const SettingsPage({super.key});

  @override
  ConsumerState<SettingsPage> createState() => _SettingsPageState();
}

class _SettingsPageState extends ConsumerState<SettingsPage> {
  late final s0 = ref.read(settingsProvider);
  late final key = TextEditingController(text: s0.geminiKey);
  late final fbKey = TextEditingController(text: s0.firebaseApiKey);
  late final fbProject = TextEditingController(text: s0.firebaseProjectId);
  final email = TextEditingController();
  final password = TextEditingController();
  bool showKey = false;
  bool checking = false;
  bool signingIn = false;
  String? keyStatus;

  SettingsNotifier get _n => ref.read(settingsProvider.notifier);

  @override
  void initState() {
    super.initState();
    // Read the models this key can use once per app run.
    if (s0.hasGemini && ref.read(availableModelsProvider) == null) {
      Future.microtask(() => ref.read(availableModelsProvider.notifier).load(s0.geminiKey.trim()));
    }
    if (kIsWeb) preloadGoogle();
  }

  Future<void> _checkKey() async {
    setState(() {
      checking = true;
      keyStatus = null;
    });
    final k = key.text.trim();
    await _n.update((a) => a.copyWith(geminiKey: k));
    if (!mounted) return;
    await ref.read(availableModelsProvider.notifier).load(k);
    if (!mounted) return;
    final r = ref.read(availableModelsProvider);
    keyStatus = r == null ? null : (r.hasError ? '${r.error}' : 'ok');
    if (r is AsyncData) unawaited(ref.read(uiLangProvider.notifier).translateMissing());
    if (mounted) setState(() => checking = false);
  }

  Future<void> _authenticate(Future<void> Function() action) async {
    if (signingIn) return;
    setState(() => signingIn = true);
    try {
      await _saveFirebase();
      if (!mounted) return;
      await action();
    } catch (e) {
      if (mounted) toast(context, '$e');
    } finally {
      if (mounted) setState(() => signingIn = false);
    }
  }

  Future<void> _signIn({required bool create}) => _authenticate(() async {
    await ref.read(syncProvider.notifier).signIn(email.text, password.text, create: create);
    if (mounted) password.clear();
  });

  Future<void> _saveFirebase() async {
    await _n.update((a) => a.copyWith(firebaseApiKey: fbKey.text.trim(), firebaseProjectId: fbProject.text.trim()));
  }

  Future<void> _google() async {
    final cancel = Completer<void>();
    BuildContext? waiting;
    // Native builds finish in the system browser; web opens the pop-up directly.
    if (!kIsWeb) {
      unawaited(showAppDialog(context, dismissible: false, (ctx) {
        waiting = ctx;
        return AlertDialog(
          title: Text(tr('Continue in the browser'), style: TStyle.title(ctx)),
          content: SizedBox(width: 380, child: Text(tr('Finish signing in with Google in the browser page that just opened, then come back here.'), style: TStyle.body(ctx))),
          actions: [
            Btn(tr('Cancel'), kind: BtnKind.ghost, onPressed: () {
              cancel.complete();
              Navigator.pop(ctx);
            }),
          ],
        );
      }).then((_) => waiting = null));
    }
    try {
      await ref.read(syncProvider.notifier).signInWithGoogle(cancel: cancel.future);
    } finally {
      final w = waiting;
      if (w != null && w.mounted) Navigator.pop(w);
    }
  }

  Future<void> _signOut() async {
    try {
      await ref.read(syncProvider.notifier).signOut();
    } catch (e) {
      if (mounted) toast(context, '$e');
    }
  }

  @override
  void dispose() {
    for (final controller in [key, fbKey, fbProject, email, password]) {
      controller.dispose();
    }
    super.dispose();
  }

  Widget _section(String title, List<Widget> children, {String? kicker, SetupGuide? guide}) => Padding(
    padding: const EdgeInsets.only(bottom: 20),
    child: AppCard(
      padding: const EdgeInsets.all(24),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (kicker != null) ...[Kicker(kicker), const SizedBox(height: 6)],
        if (guide == null)
          Text(title, style: TStyle.title(context))
        else
          Wrap(
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 12,
            runSpacing: 8,
            children: [Text(title, style: TStyle.title(context)), SetupGuideButton(guide, projectId: () => fbProject.text)],
          ),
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
    final live = systemLivePlatform ? ref.watch(systemLiveCapabilitiesProvider).value : null;
    final source = s.localSource(null, s.languages);
    final targets = s.localTranslation ? localTargets(ref.watch(localPacksProvider), source) : targetPresets;

    final models = ref.watch(availableModelsProvider);
    final modelStatus = switch (models) {
      null => tr('Built-in list. Add your API key to see the models it can use.'),
      AsyncLoading() => tr('Loading models…'),
      AsyncError() => tr('Could not load the model list'),
      AsyncData(:final value) => tr('{0} models available to this key', [value.length]),
    };
    final divider = Divider(height: 1, color: c.border);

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
        _section(tr('Live services'), kicker: 'LIVE', [
          FieldRow(
            label: tr('Transcription engine'),
            hint: s.localTranscription
                ? tr('Local packs transcribe one language at a time without an API key.')
                : live?.transcription == true || s.systemTranscription
                    ? tr('{0} transcribes on this device in one language. The first use may download a speech model.', [systemLiveName])
                    : null,
            child: Segmented<LiveEngine>(
              options: [
                (LiveEngine.gemini, tr('Gemini')),
                if (live?.transcription == true || s.systemTranscription) (LiveEngine.system, systemLiveName),
                (LiveEngine.local, tr('Local')),
              ],
              value: s.transcriptionEngine,
              onChanged: (v) => _n.update((a) => a.copyWith(transcriptionEngine: v)),
            ),
          ),
          FieldRow(
            label: tr('Translation engine'),
            hint: s.localTranslation
                ? tr('Local translation uses a direct pack when available. Otherwise it can translate through English.')
                : live?.translation == true || s.systemTranslation ? translationDownloadHint : null,
            child: Segmented<LiveEngine>(
              options: [
                (LiveEngine.gemini, tr('Gemini')),
                if (live?.translation == true || s.systemTranslation) (LiveEngine.system, systemLiveName),
                (LiveEngine.local, tr('Local')),
              ],
              value: s.translationEngine,
              onChanged: (v) => _n.update((a) => a.copyWith(translationEngine: v)),
            ),
          ),
          if (live != null && (!live.transcription || !live.translation))
            Text(tr('System services require {0} 26 or later and a supported device.', [systemLiveName]), style: TStyle.caption(context)),
          if (s.canChooseLocalSource)
            FieldRow(
              label: tr('Local source language'),
              hint: s.localTranscription
                  ? tr('This choice stays on this device. Gemini keeps its language settings.')
                  : tr('Choose one source language for local translation, even when Gemini transcribes multiple languages.'),
              child: const LocalSourcePicker(),
            ),
          if (s.systemTranscription && s.localTranslation)
            Note(tr('Local translation uses the first transcription language. Select it explicitly instead of the device language.')),
          Align(
            alignment: Alignment.centerLeft,
            child: Btn(tr('Manage language packs'), icon: Icons.download_outlined, onPressed: () => manageLanguagePacks(context)),
          ),
          const SizedBox(height: 12),
          if (s.localTranscription && s.translationEngine == LiveEngine.gemini && s.liveTranslate)
            Note(tr('Gemini receives completed captions for live translation.')),
          Note(tr('Changes apply to your next recording. Automatic refinement still sends audio to Gemini when enabled with an API key.'), tone: Tone.blue),
        ]),
        _section(tr('Models and API key'), kicker: 'GEMINI', guide: SetupGuide.gemini, [
          FieldRow(
            label: 'Gemini API Key',
            hint: tr('Your key is saved locally. You can transfer it to another device when approving QR sign-in.'),
            child: Row(children: [
              Expanded(
                child: TextField(
                  controller: key,
                  obscureText: !showKey,
                  decoration: InputDecoration(
                    hintText: tr('Paste key'),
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
          Row(children: [
            Expanded(child: Text(tr('Model for each step'), style: TStyle.heading(context))),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                modelStatus,
                textAlign: TextAlign.end,
                style: TStyle.caption(context).copyWith(color: models is AsyncError ? c.record : null),
              ),
            ),
            const SizedBox(width: 8),
            if (models is AsyncLoading)
              const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2))
            else
              CircleIconBtn(
                Icons.refresh,
                size: 30,
                tooltip: tr('Refresh the model list'),
                onPressed: s.hasGemini ? () => ref.read(availableModelsProvider.notifier).load(s.geminiKey.trim()) : null,
              ),
          ]),
          const SizedBox(height: 4),
          Text(
            tr('When the primary model reaches a rate limit (429), the app switches to the fallback for this task. If the fallback is off or also rate limited, the app stops retrying.'),
            style: TStyle.caption(context),
          ),
          if (s.transcriptionEngine == LiveEngine.gemini) ...[
            ModelRow(
              slot: ModelSlot.live,
              label: tr('Live transcript'),
              hint: tr('Detects the language; each connection lasts 10 minutes and the app reconnects automatically'),
              value: s.liveModel,
              fallback: s.liveFallbackModel,
              onChanged: (v) => _n.update((a) => a.copyWith(liveModel: v)),
              onFallbackChanged: (v) => _n.update((a) => a.copyWith(liveFallbackModel: v)),
            ),
            divider,
          ],
          ModelRow(
            slot: ModelSlot.refine,
            label: tr('Refine transcript'),
            hint: tr('Processes the whole audio after you stop: speakers and timestamps'),
            value: s.refineModel,
            fallback: s.refineFallbackModel,
            onChanged: (v) => _n.update((a) => a.copyWith(refineModel: v)),
            onFallbackChanged: (v) => _n.update((a) => a.copyWith(refineFallbackModel: v)),
          ),
          divider,
          ModelRow(
            slot: ModelSlot.translate,
            label: s.translationEngine != LiveEngine.gemini ? tr('Interface translation') : tr('Live translation'),
            hint: s.translationEngine != LiveEngine.gemini
                ? tr('Translates the interface and recognizes language names. Live translation stays on this device.')
                : tr('Translates each line in context. Also translates the interface and recognizes language names.'),
            value: s.translateModel,
            fallback: s.translateFallbackModel,
            onChanged: (v) => _n.update((a) => a.copyWith(translateModel: v)),
            onFallbackChanged: (v) => _n.update((a) => a.copyWith(translateFallbackModel: v)),
          ),
          divider,
          ModelRow(
            slot: ModelSlot.summary,
            label: tr('Summary'),
            hint: tr('Recordings + project memory + template'),
            value: s.summaryModel,
            fallback: s.summaryFallbackModel,
            onChanged: (v) => _n.update((a) => a.copyWith(summaryModel: v)),
            onFallbackChanged: (v) => _n.update((a) => a.copyWith(summaryFallbackModel: v)),
          ),
          const SizedBox(height: 8),
          Note(
            tr('Free-tier limits are per Google Cloud project, and the daily count resets at midnight Pacific time. Google does not publish the figures marked "approx."; they come from AI Studio readings in November 2026. Your project\'s actual limits are at aistudio.google.com/rate-limit.'),
            tone: Tone.blue,
          ),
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
            label: s.localTranscription ? tr('Languages for Gemini refinement') : tr('Transcription languages'),
            hint: speechHint(system: s.systemTranscription),
            child: Align(
              alignment: Alignment.centerLeft,
              child: PickerChip(
                icon: Icons.translate,
                label: speechLabel(s.languages, system: s.systemTranscription),
                items: speechPresets(system: s.systemTranscription),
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
              child: targets.isEmpty ? Text(s.translateLang.name, style: TStyle.body(context)) : PickerChip(
                icon: Icons.language,
                label: s.translateLang.name,
                items: targets,
                onSelected: (v) async {
                  final lang = v == otherLang ? (await askLanguages(context, ref, speech: false))?.firstOrNull : Lang.decode(v);
                  if (lang != null) await _n.update((a) => a.copyWith(translateTo: lang.encode()));
                },
              ),
            ),
          ),
          if (s.localTranscription || (s.localTranslation && s.liveTranslate))
            LocalPackRoute(
              source: source,
              target: s.translateLang,
              speech: s.localTranscription,
              translation: s.localTranslation && s.liveTranslate,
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
              isExpanded: true,
              initialValue: s.audioPolicy,
              items: [for (final e in audioPolicyLabels.entries) DropdownMenuItem(value: e.key, child: Text(e.value))],
              onChanged: (v) => _n.update((a) => a.copyWith(audioPolicy: v)),
            ),
          ),
        ]),
        _section(tr('People and voiceprints'), kicker: tr('Speakers').toUpperCase(), [
          Text(tr('Recognize familiar speakers, review voiceprints and delete individual samples.'), style: TStyle.caption(context)),
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerLeft,
            child: Btn(tr('Manage voiceprints'), icon: Icons.record_voice_over_outlined, onPressed: () => openPage(context, const VoiceSettingsPage())),
          ),
        ]),
        _section(tr('Account and sync'), kicker: 'FIREBASE', guide: SetupGuide.firebase, [
          Text(
            tr('When you sign in, projects, transcripts, summaries, memory and to-dos sync automatically. Your model choices, languages, theme, live translation defaults and bilingual display settings sync too.'),
            style: TStyle.caption(context),
          ),
          const SizedBox(height: 10),
          Text(
            tr('Changes to automatic refinement and default audio retention affect future recordings across devices. Sync excludes audio files, API keys, Firebase configuration, the audio source, live service choices and cached interface translations.'),
            style: TStyle.caption(context),
          ),
          const SizedBox(height: 10),
          Note(tr('Each account has its own library and Gemini key. Sign out to return to the separate local library. Local meetings are never uploaded automatically.'), tone: Tone.blue),
          const SizedBox(height: 14),
          FieldRow(label: 'Web API Key', child: TextField(controller: fbKey, enabled: !sync.signedIn && !signingIn)),
          FieldRow(
            label: tr('Project ID'),
            child: ValueListenableBuilder(
              valueListenable: fbProject,
              builder: (context, input, _) => TextField(
                controller: fbProject,
                enabled: !sync.signedIn && !signingIn,
                autocorrect: false,
                enableSuggestions: false,
                decoration: InputDecoration(
                  hintText: 'my-meetings-1234',
                  errorMaxLines: 3,
                  errorText: !sync.signedIn && input.text.trim().isNotEmpty && !validFirebaseProjectId(input.text)
                      ? tr('Copy the project ID from Firebase project settings, for example {0}.', ['my-meetings-1234'])
                      : null,
                ),
              ),
            ),
          ),
          if (!sync.signedIn) ...[
            FirestoreRulesStatusRow(projectId: () => fbProject.text),
            const SizedBox(height: 12),
          ],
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
            ]),
            const SizedBox(height: 12),
            Wrap(spacing: 8, runSpacing: 8, children: [
              Btn(tr('Sync now'), busy: sync.syncing, onPressed: () => ref.read(syncProvider.notifier).syncNow()),
              Btn(tr('Add a device'), icon: Icons.qr_code_2, onPressed: () => showAddDevice(context)),
              Btn(tr('Authorize link management'), icon: Icons.phonelink_lock, onPressed: () => showShareAuthorization(context)),
              Btn(tr('Sign out'), kind: BtnKind.ghost, onPressed: _signOut),
            ]),
            if (sync.error != null && !sync.rulesDenied) ...[const SizedBox(height: 10), Note(sync.error!, tone: Tone.red)],
            const SizedBox(height: 12),
            FirestoreRulesStatusRow(denied: sync.rulesDenied),
            const SizedBox(height: 16),
            const _FirestoreStorage(),
          ] else ...[
            FieldRow(label: tr('Email'), child: TextField(controller: email, keyboardType: TextInputType.emailAddress)),
            FieldRow(label: tr('Password'), child: TextField(controller: password, obscureText: true)),
            Wrap(spacing: 8, runSpacing: 8, children: [
              Btn(tr('Sign in'), kind: BtnKind.primary, busy: signingIn, onPressed: () => _signIn(create: false)),
              Btn(tr('Create account'), onPressed: signingIn ? null : () => _signIn(create: true)),
            ]),
            const SizedBox(height: 14),
            Text(tr('Or sign in without a password'), style: TStyle.caption(context)),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 8, children: [
              Btn(tr('Sign in with Google'), icon: Icons.account_circle_outlined, onPressed: signingIn ? null : () => _authenticate(_google)),
              Btn(tr('Sign in with QR code'), icon: Icons.qr_code_scanner, onPressed: signingIn ? null : () => _authenticate(() => showDeviceSignIn(context))),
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
        if (ref.watch(updatesSupportedProvider))
          const Padding(padding: EdgeInsets.only(bottom: 20), child: AppUpdatesCard()),
        Text('MeetingSummary · MIT · github.com/DragonLYL0718/MeetingSummary', style: TStyle.caption(context), textAlign: TextAlign.center),
      ]),
    );
  }
}

class _FirestoreStorage extends ConsumerWidget {
  const _FirestoreStorage();

  Future<void> _openUsage(BuildContext context, String projectId) async {
    final url = Uri.https('console.firebase.google.com', '/project/$projectId/usage');
    try {
      if (await launchUrl(url, mode: LaunchMode.externalApplication)) return;
    } catch (_) {
      // A platform can report a missing browser by throwing or returning false.
    }
    if (context.mounted) toast(context, tr('Could not open the browser'));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final projectId = ref.watch(sessionAuthProvider)!.projectId;
    final estimate = ref.watch(firestoreUsageProvider);
    final usage = estimate.value;
    final detail = switch (usage) {
      null when estimate.hasError => tr('Could not estimate storage. Try syncing again.'),
      null when estimate.isLoading => tr('Estimating storage…'),
      null => tr('Storage use will appear after sync completes.'),
      (:final documentBytes, :final indexBytes) => tr('Synced documents {0} · Default indexes {1} · Audio excluded', [
        storageSize(documentBytes),
        storageSize(indexBytes),
      ]),
    };
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(color: context.c.subtle, borderRadius: BorderRadius.circular(12)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 8,
          runSpacing: 4,
          children: [
            Text(tr('Firestore storage for this account'), style: TStyle.bodyStrong(context)),
            if (usage != null)
              Text(
                tr('About {0}', [storageSize(usage.documentBytes + usage.indexBytes)]),
                style: TStyle.heading(context).copyWith(color: context.c.brand),
              ),
          ],
        ),
        const SizedBox(height: 4),
        Text(detail, style: TStyle.caption(context)),
        const SizedBox(height: 10),
        Align(
          alignment: Alignment.centerLeft,
          child: Btn(
            tr('View project usage in Firebase'),
            icon: Icons.open_in_new,
            dense: true,
            onPressed: () => _openUsage(context, projectId),
          ),
        ),
      ]),
    );
  }
}

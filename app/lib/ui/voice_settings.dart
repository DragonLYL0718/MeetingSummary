import 'dart:async';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart' show AudioPlayer;
import 'package:flutter/foundation.dart' show defaultTargetPlatform, kIsWeb;
import 'package:flutter/services.dart' show HardwareKeyboard, KeyEvent, LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../audio/audio_store.dart';
import '../audio/mic.dart';
import '../audio/wav.dart';
import '../core/format.dart';
import '../core/voice.dart';
import '../data/repo.dart';
import '../data/voice_store.dart';
import '../l10n/l10n.dart';
import '../state/recording.dart';
import '../state/services.dart';
import '../state/sync.dart';
import '../state/voices.dart';
import 'common.dart';
import 'theme.dart';
import 'widgets.dart';

Future<bool> confirmVoiceLearning(BuildContext context, {required bool once}) => confirm(
  context,
  once ? tr('Learn voiceprints from this recording?') : tr('Learn voiceprints after each refinement?'),
  [
    tr('Only proceed with permission from everyone whose voice will be saved.'),
    once
        ? tr('This runs once on this device, without another transcription request. Your settings stay the same.')
        : tr('This applies to future refinements on this device. Turning it off keeps previously saved voiceprints.'),
    tr('The app uses clear speech to create unnamed profiles or add voiceprints to closely matched profiles. You can name or merge profiles later.'),
    tr('Profiles sync with your account. Voiceprints only sync if you set up encrypted sync.'),
  ].join('\n\n'),
  ok: once ? tr('Learn once') : tr('Enable learning'),
);

class VoiceSettingsPage extends ConsumerStatefulWidget {
  const VoiceSettingsPage({super.key, this.recordingReview});
  final Widget? recordingReview;

  @override
  ConsumerState<VoiceSettingsPage> createState() => _VoiceSettingsPageState();
}

class _VoiceSettingsPageState extends ConsumerState<VoiceSettingsPage> {
  bool review = true;

  @override
  Widget build(BuildContext context) {
    final recording = widget.recordingReview;
    return PageFrame(
      child: PageBody(maxWidth: 820, bottom: 100, children: [
        PageHeader(back: true, kicker: tr('Speakers').toUpperCase(), title: tr('People and voiceprints')),
        if (recording != null) ...[
          Segmented<bool>(
            options: [(true, tr('This recording')), (false, tr('People and settings'))],
            value: review,
            onChanged: (v) => setState(() => review = v),
          ),
          const SizedBox(height: 16),
        ],
        if (recording != null && review) recording else _settings(context),
      ]),
    );
  }

  Widget _settings(BuildContext context) {
    final library = ref.watch(voiceLibraryProvider).value;
    final options = ref.watch(voiceOptionsProvider).value;
    final service = ref.read(voiceServiceProvider);

    Widget toggle(String label, String hint, bool value, ValueChanged<bool> change) => SwitchListTile(
      contentPadding: EdgeInsets.zero,
      title: Text(label, style: TStyle.bodyStrong(context)),
      subtitle: Text(hint, style: TStyle.caption(context)),
      value: value,
      onChanged: change,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        AppCard(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(tr('Speaker recognition'), style: TStyle.title(context)),
            const SizedBox(height: 8),
            if (options != null) ...[
              toggle(
                tr('Recognize speakers on this device'),
                tr('After refinement, check project members first, then people who allow recognition in other projects. Get permission before using someone’s voice.'),
                options.enabled,
                (v) => service.saveOptions(options.copyWith(enabled: v)),
              ),
              if (options.enabled) ...[
                toggle(
                  tr('Show live speaker names'),
                  tr('Live matches are provisional. Short or overlapping speech may be hard to identify.'),
                  options.live,
                  (v) => service.saveOptions(options.copyWith(live: v)),
                ),
                toggle(
                  tr('Automatically name strong matches'),
                  tr('You can correct the speaker in the transcript. Less certain matches need confirmation.'),
                  options.autoName,
                  (v) => service.saveOptions(options.copyWith(autoName: v)),
                ),
                toggle(
                  tr('Learn from confirmations'),
                  tr('Use clear examples from confirmed speakers to improve future matches.'),
                  options.learn,
                  (v) => service.saveOptions(options.copyWith(learn: v)),
                ),
                toggle(
                  tr('Automatically learn voiceprints after refinement'),
                  tr('Create unnamed profiles and add up to 3 clear samples per person per recording. Automatic learning stops at 10 samples per person.'),
                  options.autoLearn,
                  (v) async {
                    if (v && !await confirmVoiceLearning(context, once: false)) return;
                    if (!context.mounted) return;
                    final current = await service.options();
                    if (context.mounted && current.enabled) await service.saveOptions(current.copyWith(autoLearn: v));
                  },
                ),
                if (options.autoLearn && library?.hasLockedVault == true)
                  Note(tr('Unlock all voiceprints in People and voiceprints to resume learning.'), icon: Icons.lock_outline),
              ],
            ],
          ]),
        ),
        const SizedBox(height: 16),
        AppCard(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(tr('People'), style: TStyle.title(context)),
            const SizedBox(height: 4),
            Text(tr('Select a person to listen to available excerpts or delete voiceprints. You can also add a voice from a transcript.'), style: TStyle.caption(context)),
            const SizedBox(height: 12),
            const VoiceRoster(),
          ]),
        ),
        if (library != null) ...[
          const SizedBox(height: 16),
          _VoiceSync(library),
        ],
      ],
    );
  }
}

class _VoiceSync extends ConsumerWidget {
  const _VoiceSync(this.library);
  final VoiceLibrary library;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sync = ref.watch(syncProvider);
    final action = library.unlocked ? tr('Lock on this device') : library.hasVault ? tr('Unlock voiceprints') : tr('Set up encrypted sync');
    return AppCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(tr('Encrypted voiceprint sync'), style: TStyle.title(context)),
        const SizedBox(height: 8),
        Text(tr('Names and project memberships sync with your account. Voiceprints stay on this device unless you enable encrypted sync. Audio is never synced.'),
            style: TStyle.caption(context)),
        const SizedBox(height: 12),
        if (!sync.signedIn)
          Text(tr('Sign in under Account and sync to share encrypted voiceprints across your devices.'), style: TStyle.body(context))
        else ...[
          if (library.hasVault) ...[
            Text(
              library.unlocked
                  ? tr('Unlocked for this session. New voiceprints will sync with this account.')
                  : tr('Locked. Only local samples are available until you unlock this session.'),
              style: TStyle.bodyStrong(context),
            ),
            const SizedBox(height: 8),
          ],
          Wrap(spacing: 8, runSpacing: 8, children: [
            Btn(action, icon: library.unlocked ? Icons.lock_outline : Icons.lock_open_outlined, onPressed: () async {
              if (library.unlocked) {
                await ref.read(repoProvider).lockVoices();
              } else {
                await showAppDialog<void>(context, (_) => _UnlockDialog(setup: !library.hasVault));
              }
            }),
            if (library.unlocked && library.hasLockedVault)
              Btn(tr('Unlock with another passphrase'), onPressed: () => showAppDialog<void>(context, (_) => const _UnlockDialog(setup: false))),
          ]),
        ],
      ]),
    );
  }
}

// On macOS, delete committed text without waiting for the input method's
// deleteBackward: callback. Let the IME edit its own marked text.
class _PassphraseBackspace extends SingleActivator {
  const _PassphraseBackspace(this.controller) : super(LogicalKeyboardKey.backspace);
  final TextEditingController controller;

  @override
  bool accepts(KeyEvent event, HardwareKeyboard state) =>
      super.accepts(event, state) && controller.value.composing.isCollapsed;
}

class _UnlockDialog extends ConsumerStatefulWidget {
  const _UnlockDialog({required this.setup});
  final bool setup;

  @override
  ConsumerState<_UnlockDialog> createState() => _UnlockDialogState();
}

class _UnlockDialogState extends ConsumerState<_UnlockDialog> {
  final password = TextEditingController();
  final repeat = TextEditingController();
  bool busy = false;
  String? error;

  @override
  void dispose() {
    password.dispose();
    repeat.dispose();
    super.dispose();
  }

  Future<void> _unlock() async {
    if (busy) return;
    if (password.text.trim().length < 12) {
      setState(() => error = tr('Use at least 12 characters.'));
      return;
    }
    if (widget.setup && password.text != repeat.text) {
      setState(() => error = tr('The passphrases do not match.'));
      return;
    }
    setState(() {
      busy = true;
      error = null;
    });
    try {
      // First check for an existing vault created by another device.
      if (widget.setup) {
        await ref.read(syncProvider.notifier).syncNow();
        if (!mounted) return;
        final sync = ref.read(syncProvider);
        if (sync.syncing || sync.error != null || sync.lastSync == null) {
          setState(() => error = tr('Finish account sync before setting up encrypted voiceprints.'));
          return;
        }
      }
      await ref.read(repoProvider).unlockVoices(password.text);
      if (!mounted) return;
      Navigator.pop(context);
      unawaited(ref.read(syncProvider.notifier).syncNow());
    } catch (e) {
      if (mounted) setState(() => error = e is StateError ? e.message : tr('Cannot unlock voiceprints. Check the passphrase used on your other device.'));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget _passphraseField(TextEditingController controller, InputDecoration decoration, {bool autofocus = false}) {
    final field = TextField(
      controller: controller, autofocus: autofocus, obscureText: true, enabled: !busy,
      decoration: decoration,
    );
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.macOS) return field;
    return Shortcuts(
      shortcuts: {_PassphraseBackspace(controller): const DeleteCharacterIntent(forward: false)},
      child: field,
    );
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.setup ? tr('Set up encrypted sync') : tr('Unlock voiceprints');
    return PopScope(
      canPop: !busy,
      child: AlertDialog(
        title: Text(title, style: TStyle.title(context)),
        scrollable: true,
        content: SizedBox(
          width: 420,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(tr('All voiceprints on this device will be encrypted and synced. Use the same passphrase on each device. It cannot be recovered.'), style: TStyle.body(context)),
            const SizedBox(height: 16),
            _passphraseField(
              password,
              InputDecoration(labelText: tr('Voiceprint passphrase'), helperText: tr('Use at least 12 characters.'), helperMaxLines: 3),
              autofocus: true,
            ),
            if (widget.setup) ...[
              const SizedBox(height: 12),
              _passphraseField(repeat, InputDecoration(labelText: tr('Confirm passphrase'))),
            ],
            if (error != null) ...[const SizedBox(height: 8), Text(error!, style: TStyle.caption(context).copyWith(color: context.c.record))],
          ]),
        ),
        actions: [
          Btn(tr('Cancel'), kind: BtnKind.ghost, onPressed: busy ? null : () => Navigator.pop(context)),
          Btn(title, kind: BtnKind.primary, busy: busy, onPressed: _unlock),
        ],
      ),
    );
  }
}

/// Names can repeat, so show a short, stable identifier when needed.
String _label(VoicePerson person, List<VoicePerson> people) {
  if (people.any((p) => p.id != person.id && p.name == person.name)) {
    return '${person.name} · ${person.id.substring(0, person.id.length.clamp(0, 6))}';
  }
  return person.name;
}

Future<VoicePerson?> _choosePerson(BuildContext context, String title, List<VoicePerson> people, List<VoicePerson> choices) =>
    showAppDialog<VoicePerson>(context, (ctx) => AlertDialog(
      title: Text(title, style: TStyle.title(ctx)),
      content: SizedBox(
        width: 400,
        child: ListView(shrinkWrap: true, children: [
          for (final person in choices)
            ListTile(title: Text(_label(person, people)), onTap: () => Navigator.pop(ctx, person)),
        ]),
      ),
      actions: [Btn(tr('Cancel'), kind: BtnKind.ghost, onPressed: () => Navigator.pop(ctx))],
    ));

class VoiceRoster extends ConsumerWidget {
  const VoiceRoster({super.key, this.projectId});
  final String? projectId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final voices = ref.watch(voiceLibraryProvider);
    final library = voices.value;
    if (library == null) {
      return voices.hasError ? Text(tr('Could not load voiceprints.')) : const LinearProgressIndicator();
    }
    final projects = ref.watch(allProjectsProvider).value ?? const [];
    final people = library.people;
    final listed = people.where((p) => projectId == null || p.projects.contains(projectId)).toList();
    final others = people.where((p) => !p.projects.contains(projectId)).toList();
    final counts = <String, int>{};
    for (final s in library.samples) {
      counts[s.personId] = (counts[s.personId] ?? 0) + 1;
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (library.hasLockedVault)
        Note(tr('Encrypted voiceprints are hidden until unlocked in People and voiceprints.'), icon: Icons.lock_outline),
      if (listed.isEmpty) Text(tr('No named speakers yet'), style: TStyle.caption(context)),
      for (final p in listed)
        ListTile(
          contentPadding: EdgeInsets.zero,
          title: Text(_label(p, people), style: TStyle.bodyStrong(context)),
          subtitle: Text([
            if (p.provisional) tr('Needs a name'),
            tr('{0} voiceprints', [counts[p.id] ?? 0]),
            if (p.global) tr('Across projects'),
            if (projectId == null) for (final project in projects) if (p.projects.contains(project.id)) project.name,
          ].join(' · '), style: TStyle.caption(context)),
          trailing: p.provisional
              ? IconButton(
                  tooltip: tr('Name this person'),
                  icon: const Icon(Icons.edit_outlined),
                  onPressed: () => showAppDialog<String>(context, (_) => _EditPerson(person: p)),
                )
              : const Icon(Icons.chevron_right),
          onTap: () => openPage(context, VoicePersonPage(p.id)),
        ),
      const SizedBox(height: 8),
      Wrap(spacing: 8, runSpacing: 8, children: [
        Btn(tr('Add person'), icon: Icons.person_add_alt, onPressed: () async {
          final id = await showAppDialog<String>(context, (_) => _EditPerson(projectId: projectId));
          if (context.mounted && id != null) await openPage(context, VoicePersonPage(id));
        }),
        if (projectId != null && others.isNotEmpty)
          Btn(tr('Add existing person'), onPressed: () async {
            final chosen = await _choosePerson(context, tr('Add existing person'), people, others);
            if (!context.mounted || chosen == null) return;
            final person = ref.read(voiceLibraryProvider).value?.people.where((p) => p.id == chosen.id).firstOrNull;
            if (person == null) return;
            try {
              await ref.read(repoProvider).savePerson(person.copyWith(projects: {...person.projects, projectId!}));
            } catch (_) {
              if (context.mounted) toast(context, tr('Could not save changes.'));
            }
          }),
      ]),
    ]);
  }
}

class _EditPerson extends ConsumerStatefulWidget {
  const _EditPerson({this.person, this.projectId});
  final VoicePerson? person;
  final String? projectId;

  @override
  ConsumerState<_EditPerson> createState() => _EditPersonState();
}

class _EditPersonState extends ConsumerState<_EditPerson> {
  late final person = widget.person ?? VoicePerson(id: newId(), name: '', projects: {?widget.projectId});
  late final name = TextEditingController(text: person.provisional ? '' : person.name);
  late final projects = {...person.projects};
  late bool global = person.global;
  bool saving = false;

  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final all = ref.watch(allProjectsProvider).value ?? const [];
    return AlertDialog(
      title: Text(person.provisional ? tr('Name this person') : widget.person == null ? tr('Add person') : tr('Edit person'), style: TStyle.title(context)),
      scrollable: true,
      content: SizedBox(
        width: 420,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          TextField(
            controller: name, autofocus: true, onChanged: (_) => setState(() {}),
            decoration: InputDecoration(labelText: tr('Name'), hintText: person.provisional ? person.name : tr('e.g. Prof. Wang')),
          ),
          if (all.isNotEmpty) ...[
            const SizedBox(height: 16),
            Text(tr('Projects'), style: TStyle.bodyStrong(context)),
            for (final p in all)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero, dense: true, title: Text(p.name), value: projects.contains(p.id),
                onChanged: (v) => setState(() => v == true ? projects.add(p.id) : projects.remove(p.id)),
              ),
          ],
          SwitchListTile(
            contentPadding: EdgeInsets.zero, value: global, onChanged: (v) => setState(() => global = v),
            title: Text(tr('Allow recognition in other projects'), style: TStyle.body(context)),
            subtitle: Text(tr('Includes unfiled recordings in this library.'), style: TStyle.caption(context)),
          ),
          if (!global && projects.isEmpty)
            Note(tr('Choose a project or allow recognition in other projects to use this voice for matching.')),
        ]),
      ),
      actions: [
        Btn(tr('Cancel'), kind: BtnKind.ghost, onPressed: () => Navigator.pop(context)),
        Btn(tr('Save'), kind: BtnKind.primary, busy: saving, onPressed: name.text.trim().isEmpty ? null : () async {
          setState(() => saving = true);
          try {
            await ref.read(repoProvider).savePerson(person.copyWith(name: name.text.trim(), projects: projects, global: global));
            if (context.mounted) Navigator.pop(context, person.id);
          } catch (_) {
            if (context.mounted) {
              setState(() => saving = false);
              toast(context, tr('Could not save changes.'));
            }
          }
        }),
      ],
    );
  }
}

class VoicePersonPage extends ConsumerStatefulWidget {
  const VoicePersonPage(this.id, {super.key});
  final String id;

  @override
  ConsumerState<VoicePersonPage> createState() => _PersonPageState();
}

class _PersonPageState extends ConsumerState<VoicePersonPage> {
  final selected = <String>{};
  bool busy = false;

  Future<void> _change(Future<void> Function(Repo) action, {bool close = false}) async {
    if (busy) return;
    setState(() => busy = true);
    try {
      await action(ref.read(repoProvider));
      if (!mounted) return;
      selected.clear();
      if (close) Navigator.of(context).pop();
    } catch (e) {
      if (mounted) toast(context, e is StateError ? e.message : tr('Could not save changes.'));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _deleteSamples(VoicePerson person, Set<String> ids) async {
    final people = ref.read(voiceLibraryProvider).value?.people ?? const [];
    final ok = await confirm(
      context,
      tr('Delete {0} voiceprints for {1}?', [ids.length, _label(person, people)]),
      tr('This also removes any synced copies. The person, original recordings and confirmed transcript names will stay.'),
    );
    if (!ok || !mounted) return;
    // A sync while the dialog was open may have moved a sample to another person.
    final current = ref.read(voiceLibraryProvider).value;
    final remaining = current?.samples.where((s) => s.personId == person.id && ids.contains(s.id)).map((s) => s.id).toSet();
    if (remaining != null && remaining.isNotEmpty) await _change((repo) => repo.deleteVoiceSamples(remaining));
  }

  Future<void> _merge(VoicePerson person, List<VoicePerson> people) async {
    final others = people.where((p) => p.id != person.id).toList();
    final target = await _choosePerson(context, tr('Merge into…'), people, others);
    if (!mounted || target == null) return;
    final ok = await confirm(
      context,
      tr('Merge {0} into {1}?', [_label(person, people), _label(target, people)]),
      tr('Their voiceprints and projects will be combined under {0}. Recognition in other projects stays on only if both people allowed it. This cannot be undone.', [target.name]),
      ok: tr('Merge'),
    );
    if (ok && mounted) await _change((repo) => repo.mergePeople(person.id, target.id), close: true);
  }

  Future<void> _deletePerson(VoicePerson person) async {
    final people = ref.read(voiceLibraryProvider).value?.people ?? const [];
    final ok = await confirm(
      context,
      tr('Delete person {0}?', [_label(person, people)]),
      tr('This removes the person and all their voiceprints from this library, including synced copies. Recordings will stay.'),
    );
    if (ok && mounted) await _change((repo) => repo.deletePerson(person.id), close: true);
  }

  @override
  Widget build(BuildContext context) {
    final library = ref.watch(voiceLibraryProvider).value;
    final person = library?.people.where((p) => p.id == widget.id).firstOrNull;
    final recording = ref.watch(recordingControllerProvider.select((s) => s.active));
    final projects = ref.watch(allProjectsProvider).value ?? const [];
    if (library == null || person == null) {
      return PageFrame(child: PageBody(children: [
        PageHeader(back: true, kicker: tr('Speakers').toUpperCase(), title: tr('People and voiceprints')),
        if (library != null) Text(tr('This person is no longer in the library.')),
      ]));
    }
    final locked = library.hasLockedVault;
    final samples = library.samples.where((s) => s.personId == person.id).toList()
      ..sort((a, b) => b.createdAt.compareTo(a.createdAt));
    final ids = samples.map((s) => s.id).toSet();
    final chosen = ids.intersection(selected);
    final allSelected = ids.length == chosen.length;
    final scope = [
      if (person.global) tr('Across projects'),
      for (final p in projects) if (person.projects.contains(p.id)) p.name,
    ].join(' · ');
    return PageFrame(
      child: PageBody(maxWidth: 820, bottom: 100, children: [
        PageHeader(
          back: true, kicker: tr('Speakers').toUpperCase(), title: _label(person, library.people),
          subtitle: scope.isEmpty ? tr('Not used for matching') : scope,
          actions: [
            Btn(person.provisional ? tr('Name this person') : tr('Edit person'), icon: Icons.edit_outlined,
                onPressed: busy ? null : () => showAppDialog<String>(context, (_) => _EditPerson(person: person))),
          ],
        ),
        if (locked) ...[
          Note(tr('Encrypted voiceprints are hidden until unlocked in People and voiceprints.'), icon: Icons.lock_outline),
          const SizedBox(height: 12),
        ],
        AppCard(
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(tr('{0} voiceprints', [samples.length]), style: TStyle.title(context)),
            const SizedBox(height: 8),
            Text(tr('Preview uses the original recording when it is still on this device. Standalone samples save only the voiceprint.'), style: TStyle.caption(context)),
            const SizedBox(height: 12),
            Wrap(spacing: 8, runSpacing: 8, children: [
              Btn(tr('Record a voiceprint'), icon: Icons.mic_none, kind: BtnKind.primary, onPressed: busy || recording ? null : () {
                ref.read(_previewProvider).stop?.call();
                showAppDialog<void>(context, dismissible: false, (_) => _RecordVoice(person));
              }),
              if (ids.isNotEmpty) ...[
                Btn(allSelected ? tr('Clear selection') : tr('Select all'), onPressed: busy ? null : () => setState(() {
                  selected.clear();
                  if (!allSelected) selected.addAll(ids);
                })),
                Btn(
                  tr('Delete selected ({0})', [chosen.length]),
                  icon: Icons.delete_outline, kind: BtnKind.danger,
                  onPressed: busy || chosen.isEmpty ? null : () => _deleteSamples(person, chosen),
                ),
              ],
            ]),
            if (recording)
              Text(tr('Finish the meeting before recording a voiceprint.'), style: TStyle.caption(context)),
            for (final sample in samples)
              _SampleRow(
                key: ValueKey(sample.id), sample: sample,
                checked: chosen.contains(sample.id),
                onChanged: busy ? null : (v) => setState(() => v == true ? selected.add(sample.id) : selected.remove(sample.id)),
              ),
          ]),
        ),
        const SizedBox(height: 16),
        Wrap(spacing: 8, runSpacing: 8, children: [
          if (library.people.length > 1)
            Btn(tr('Merge into…'), onPressed: busy || locked ? null : () => _merge(person, library.people)),
          Btn(tr('Delete person'), kind: BtnKind.danger, onPressed: busy || locked ? null : () => _deletePerson(person)),
        ]),
      ]),
    );
  }
}

class _SampleRow extends ConsumerWidget {
  const _SampleRow({super.key, required this.sample, required this.checked, required this.onChanged});
  final VoiceSample sample;
  final bool checked;
  final ValueChanged<bool?>? onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final id = sample.recordingId;
    final rec = id == null ? null : ref.watch(recordingProvider(id)).value;
    final title = id == null ? tr('Microphone') : rec == null || rec.deleted ? tr('Recording unavailable') : rec.title;
    final added = fromMs(sample.createdAt);
    return Row(children: [
      Expanded(
        child: CheckboxListTile(
          contentPadding: EdgeInsets.zero,
          controlAffinity: ListTileControlAffinity.leading,
          value: checked, onChanged: onChanged,
          title: Text(title, style: TStyle.bodyStrong(context)),
          subtitle: Text([
            if (sample.learned) tr('Learned automatically'),
            '${dateAndTime(added)}:${two(added.second)}',
            if (id != null) '${clock(sample.startMs)}–${clock(sample.endMs)}',
            if (id == null && sample.endMs > 0) duration(sample.endMs),
          ].join(' · '), style: TStyle.caption(context)),
        ),
      ),
      if (id != null) VoicePreview(recordingId: id, startMs: sample.startMs, endMs: sample.endMs),
    ]);
  }
}

/// Keep samples in memory only. A modal blocks starting a meeting while capturing.
class _RecordVoice extends ConsumerStatefulWidget {
  const _RecordVoice(this.person);
  final VoicePerson person;

  @override
  ConsumerState<_RecordVoice> createState() => _RecordVoiceState();
}

class _RecordVoiceState extends ConsumerState<_RecordVoice> {
  final audio = BytesBuilder(copy: false);
  Mic? mic;
  bool busy = false;
  String? error;
  int get seconds => audio.length ~/ (bytesPerMs * 1000);

  @override
  void dispose() {
    unawaited(mic?.dispose());
    super.dispose();
  }

  Future<void> _start() async {
    if (busy || mic != null || ref.read(recordingControllerProvider).active) return;
    setState(() {
      error = null;
      busy = true;
      audio.clear();
    });
    final input = Mic(AudioSource.mic);
    try {
      if (!await input.hasPermission()) {
        throw StateError(tr('No microphone access. Allow MeetingSummary to use the microphone in system settings.'));
      }
      if (!mounted || ref.read(recordingControllerProvider).active) return;
      await input.start(
        onLevel: (_) {},
        onCaptureChange: ({required paused, required disconnected}) async {
          if (!mounted || mic != input || !paused) return;
          // Never enrol a partial voice sample after a call or lost input.
          mic = null;
          setState(() {
            audio.clear();
            error = tr('Could not save the voiceprint. Try recording again.');
          });
          await input.dispose();
        },
        onFrame: (frame) {
          if (!mounted || mic != input || busy) return;
          final previous = seconds;
          audio.add(frame);
          if (previous != seconds) setState(() {});
          if (seconds >= 30) unawaited(_finish(save: true));
        },
      );
      if (mounted && !ref.read(recordingControllerProvider).active) mic = input;
    } catch (e) {
      error = e is StateError ? e.message : tr('Could not start the microphone.');
    } finally {
      if (mic != input) await input.dispose();
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _finish({required bool save}) async {
    if (busy) return;
    final dialog = ModalRoute.of(context);
    setState(() => busy = true);
    final input = mic;
    mic = null;
    try {
      try {
        await input?.stop();
      } finally {
        await input?.dispose();
      }
      if (!mounted) return;
      if (save) await ref.read(voiceServiceProvider).enroll(widget.person.id, audio.takeBytes());
      // A shortcut may already have pushed the live recording page above us.
      if (mounted && dialog != null && dialog.isActive) {
        if (dialog.isCurrent) {
          Navigator.pop(context);
        } else {
          Navigator.of(context).removeRoute(dialog);
        }
      }
    } catch (e) {
      error = e is StateError ? e.message : tr('Could not save the voiceprint. Try recording again.');
    } finally {
      audio.clear();
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(recordingControllerProvider.select((s) => s.active), (_, active) {
      if (active && mic != null) unawaited(_finish(save: false));
    });
    final recording = mic != null;
    return PopScope(
      canPop: !busy && !recording,
      child: AlertDialog(
        scrollable: true,
        title: Text(tr('Record a voiceprint'), style: TStyle.title(context)),
        content: SizedBox(
          width: 400,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(tr('With permission, record {0} speaking alone for 10–30 seconds. The audio will be discarded after the voiceprint is extracted.', [widget.person.name]), style: TStyle.body(context)),
            if (recording) ...[
              const SizedBox(height: 16),
              LinearProgressIndicator(value: seconds / 30, color: context.c.record),
              const SizedBox(height: 6),
              Text('${clock(seconds * 1000)} / 00:30', style: TStyle.mono(context)),
            ],
            if (error != null) ...[const SizedBox(height: 12), Note(error!, tone: Tone.red)],
          ]),
        ),
        actions: [
          Btn(tr('Cancel'), kind: BtnKind.ghost, onPressed: busy ? null : () => _finish(save: false)),
          if (recording)
            Btn(tr('Stop and save'), kind: BtnKind.primary, onPressed: seconds < 10 ? null : () => _finish(save: true))
          else
            Btn(tr('Start recording'), kind: BtnKind.record, busy: busy, onPressed: _start),
        ],
      ),
    );
  }
}

class _PreviewSlot {
  VoidCallback? stop;
}

final _previewProvider = Provider.autoDispose((ref) => _PreviewSlot());

/// Uses the recording's existing audio. No excerpt is retained with the voiceprint.
class VoicePreview extends ConsumerStatefulWidget {
  const VoicePreview({super.key, required this.recordingId, required this.startMs, required this.endMs});
  final String recordingId;
  final int startMs, endMs;

  static void stop(WidgetRef ref) => ref.read(_previewProvider).stop?.call();

  @override
  ConsumerState<VoicePreview> createState() => _VoicePreviewState();
}

class _VoicePreviewState extends ConsumerState<VoicePreview> {
  AudioPlayer? player;
  Timer? timer;
  _PreviewSlot? slot;

  void _release() {
    timer?.cancel();
    if (slot?.stop == _stop) slot?.stop = null;
    unawaited(player?.dispose());
    player = null;
  }

  void _stop() {
    _release();
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _release();
    super.dispose();
  }

  @override
  void didUpdateWidget(VoicePreview oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.recordingId != widget.recordingId || oldWidget.startMs != widget.startMs || oldWidget.endMs != widget.endMs) {
      _release();
    }
  }

  Future<void> _play(String path) async {
    final store = ref.read(audioStoreProvider);
    slot = ref.read(_previewProvider);
    slot?.stop?.call();
    slot?.stop = _stop;
    final p = AudioPlayer();
    setState(() => player = p);
    try {
      final start = widget.startMs;
      final length = (widget.endMs - start).clamp(1, 30000);
      final file = store.filePath(path);
      if (file != null) {
        await p.setSourceDeviceFile(file, mimeType: 'audio/wav');
        if (!mounted || player != p) return;
        await p.seek(Duration(milliseconds: start));
      } else {
        final pcm = await store.readPcm(path);
        if (!mounted || player != p) return;
        final from = start * bytesPerMs;
        if (from >= pcm.length) throw const FormatException('Excerpt outside recording');
        final end = (from + length * bytesPerMs).clamp(0, pcm.length);
        final sample = BytesBuilder(copy: false)
          ..add(wavHeader(end - from))
          ..add(Uint8List.sublistView(pcm, from, end));
        await p.setSourceBytes(sample.takeBytes(), mimeType: 'audio/wav');
      }
      if (!mounted || player != p) return;
      await p.resume();
      if (mounted && player == p) timer = Timer(Duration(milliseconds: length), _stop);
    } catch (_) {
      if (mounted && player == p) {
        _stop();
        toast(context, tr('Recording unavailable'));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(_previewProvider);
    final rec = ref.watch(recordingProvider(widget.recordingId)).value;
    final path = rec == null || rec.deleted ? null : rec.audioPath;
    final recording = ref.watch(recordingControllerProvider.select((s) => s.active));
    if (path == null || recording || widget.startMs < 0 || widget.endMs <= widget.startMs ||
        ref.watch(audioExistsProvider(path)).value != true) {
      if (player != null) _release();
      return const SizedBox.shrink();
    }
    return IconButton(
      tooltip: player == null ? tr('Play sample') : tr('Stop sample'),
      icon: Icon(player == null ? Icons.play_circle_outline : Icons.stop_circle_outlined),
      onPressed: player == null ? () => _play(path) : _stop,
    );
  }
}

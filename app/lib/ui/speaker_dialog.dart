import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../audio/voice_matching.dart';
import '../core/format.dart';
import '../core/models.dart';
import '../core/voice.dart';
import '../data/database.dart';
import '../data/repo.dart';
import '../data/voice_assignments.dart';
import '../l10n/l10n.dart';
import '../state/services.dart';
import '../state/voices.dart';
import 'theme.dart';
import 'voice_settings.dart';
import 'widgets.dart';

class SpeakerDialog extends ConsumerStatefulWidget {
  const SpeakerDialog({
    super.key,
    required this.recording,
    required this.transcript,
    required this.index,
    required this.hasAudio,
    required this.initial,
    required this.suggestion,
    required this.legacyName,
  });
  final Recording recording;
  final Transcript transcript;
  final int index;
  final bool hasAudio;
  final VoicePerson? initial;
  final bool suggestion;
  final String? legacyName;

  @override
  ConsumerState<SpeakerDialog> createState() => _SpeakerDialogState();
}

class _SpeakerDialogState extends ConsumerState<SpeakerDialog> {
  late final List<Segment> segments;
  late final int group;
  late final List<VoiceClip> clips;
  late final TextEditingController name;
  String? personId, error;
  bool busy = false, remember = false, join = true, global = false;
  int clipIndex = 0;

  @override
  void initState() {
    super.initState();
    segments = Segment.decodeList(widget.transcript.segments);
    final selected = segments[widget.index];
    scopeLegacySpeaker(segments, selected);
    group = selected.speakerGroup!;
    clips = widget.hasAudio ? voiceClips(segments, group, widget.recording.durationMs) : [];
    final index = clips.indexWhere((clip) => clip.startMs == selected.startMs + 100);
    if (index >= 0) clipIndex = index;
    personId = widget.initial?.id;
    name = TextEditingController(text: widget.legacyName ?? '');
    final options = ref.read(voiceOptionsProvider).value ?? const VoiceOptions();
    remember = options.enabled && options.learn && clips.isNotEmpty && personId != null;
  }

  @override
  void dispose() {
    name.dispose();
    super.dispose();
  }

  Future<void> _save({bool clear = false}) async {
    if (busy) return;
    final library = ref.read(voiceLibraryProvider).value;
    final repo = ref.read(repoProvider);
    final service = ref.read(voiceServiceProvider);
    setState(() {
      error = null;
      busy = true;
    });
    try {
      VoicePerson? person;
      VoiceSample? sample;
      if (!clear) {
        if (personId == null && name.text.trim().isEmpty) throw StateError(tr('Enter a name for this person.'));
        person = personId == null
            ? VoicePerson(id: newId(), name: name.text.trim(), global: global)
            : library?.person(personId);
        if (person == null) throw StateError(tr('This person was removed or merged. Open the list again.'));
        if (remember && clips.isNotEmpty) {
          sample = await service.sampleFromRecording(person.id, widget.recording.id, clips[clipIndex]);
          if (!mounted) return;
        }
      }
      await repo.assignVoice(
        transcript: widget.transcript,
        segments: segments,
        group: group,
        projectId: widget.recording.projectId,
        person: person,
        newPerson: personId == null,
        join: join,
        sample: sample,
      );
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) setState(() => error = e is StateError ? e.message : tr('Could not save changes.'));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final library = ref.watch(voiceLibraryProvider).value ?? const VoiceLibrary();
    final options = ref.watch(voiceOptionsProvider).value ?? const VoiceOptions();
    final projectId = widget.recording.projectId;
    final chosen = library.person(personId);
    final members = library.people.where((p) => p.projects.contains(projectId));
    final others = library.people.where((p) => !p.projects.contains(projectId));
    final clip = clips.isEmpty ? null : clips[clipIndex];
    final turns = segments.where((s) => s.speakerGroup == group).toList();
    final learned = learnedFromTurns(library, widget.recording.id, turns).isNotEmpty;
    final isNew = personId == null;
    return PopScope(
      canPop: !busy,
      child: AlertDialog(
        scrollable: true,
        title: Text(tr('Identify speaker'), style: TStyle.title(context)),
        content: SizedBox(
          width: 440,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(tr('Applies to {0} turns in this recording.', [turns.length]), style: TStyle.caption(context)),
              if (learned)
                Text(tr('Changing the speaker or marking them unknown removes voiceprints learned from these turns.'),
                    style: TStyle.caption(context)),
              if (clip != null) ...[
                const SizedBox(height: 8),
                Row(
                  children: [
                    VoicePreview(recordingId: widget.recording.id, startMs: clip.startMs, endMs: clip.endMs),
                    Expanded(child: Text('${clock(clip.startMs)} – ${clock(clip.endMs)}', style: TStyle.mono(context))),
                    if (clips.length > 1)
                      IconButton(
                        tooltip: tr('Next sample'),
                        icon: const Icon(Icons.skip_next_outlined),
                        onPressed: busy ? null : () => setState(() => clipIndex = (clipIndex + 1) % clips.length),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 12),
              if (widget.suggestion && widget.initial != null)
                Text(tr('Possibly {0}', [widget.initial!.name]), style: TStyle.bodyStrong(context)),
              if (library.people.isNotEmpty)
                DropdownButton<String>(
                  isExpanded: true,
                  value: chosen?.id ?? '',
                  items: [
                    DropdownMenuItem(value: '', child: Text(tr('Add person'))),
                    for (final p in [...members, ...others])
                      DropdownMenuItem(
                        value: p.id,
                        child: Text(
                          [
                            p.name,
                            if (library.people.any((q) => q.id != p.id && q.name == p.name))
                              p.id.substring(0, p.id.length.clamp(0, 6)),
                            if (p.projects.contains(projectId)) tr('In this project'),
                          ].join(' · '),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: busy
                      ? null
                      : (id) => setState(() {
                          personId = id == '' ? null : id;
                          remember = options.enabled && options.learn && clip != null && personId != null;
                        }),
                ),
              if (chosen != null && chosen.provisional)
                Align(
                  alignment: Alignment.centerLeft,
                  child: Btn(tr('Name or merge this person'), icon: Icons.edit_outlined,
                      onPressed: busy ? null : () => Navigator.pop(context, chosen.id)),
                ),
              if (isNew)
                TextField(
                  controller: name,
                  enabled: !busy,
                  autofocus: true,
                  decoration: InputDecoration(labelText: tr('Name'), hintText: tr('e.g. Prof. Wang')),
                ),
              if (projectId != null && chosen?.projects.contains(projectId) != true)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(tr('Add to this project')),
                  value: join,
                  onChanged: busy ? null : (v) => setState(() => join = v == true),
                ),
              if (isNew)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(tr('Allow recognition in other projects')),
                  value: global,
                  onChanged: busy ? null : (v) => setState(() => global = v == true),
                ),
              if (clip != null)
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: Text(tr('Save this voiceprint')),
                  subtitle: Text(
                    tr('Only save a clear single voice with the speaker’s permission.'),
                    style: TStyle.caption(context),
                  ),
                  value: remember,
                  onChanged: busy ? null : (v) => setState(() => remember = v == true),
                )
              else
                Text(tr('No clear sample available. You can still assign a name.'), style: TStyle.caption(context)),
              if (remember && !options.enabled)
                Text(
                  tr('Turn on recognition under Settings → People and voiceprints to match future recordings.'),
                  style: TStyle.caption(context),
                ),
              if (error != null) Note(error!, tone: Tone.red),
            ],
          ),
        ),
        actions: [
          if (widget.initial != null || widget.legacyName != null)
            Btn(tr('Mark unknown'), kind: BtnKind.ghost, onPressed: busy ? null : () => _save(clear: true)),
          Btn(tr('Cancel'), kind: BtnKind.ghost, onPressed: busy ? null : () => Navigator.pop(context)),
          Btn(tr('Save'), kind: BtnKind.primary, busy: busy, onPressed: _save),
        ],
      ),
    );
  }
}

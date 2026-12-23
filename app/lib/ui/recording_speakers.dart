import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../ai/refiner.dart';
import '../audio/audio_store.dart';
import '../audio/voice_matching.dart';
import '../core/format.dart';
import '../core/models.dart';
import '../core/voice.dart';
import '../data/database.dart';
import '../l10n/l10n.dart';
import '../state/services.dart';
import '../state/voices.dart';
import 'common.dart';
import 'speaker_dialog.dart';
import 'theme.dart';
import 'voice_settings.dart';
import 'widgets.dart';

/// Both the transcript and the review list use the same speaker decisions.
class RecordingSpeakers {
  RecordingSpeakers(WidgetRef ref, this.recording, Transcript? transcript)
      : _transcript = transcript,
        segments = transcript == null ? const [] : Segment.decodeList(transcript.segments),
        project = recording.projectId == null ? null : ref.watch(projectProvider(recording.projectId!)).value,
        library = ref.watch(voiceLibraryProvider).value ?? const VoiceLibrary(),
        enabled = ref.watch(voiceOptionsProvider).value?.enabled == true,
        hasAudio = ref.watch(audioExistsProvider(recording.audioPath)).value == true {
    final hints = ref.watch(voiceHintsProvider(recording.id)).value;
    if (!enabled || transcript == null || hints == null || !hints.applies(transcript, recording)) return;
    failed = hints.failed;
    final samples = {for (final sample in library.samples) sample.id: sample.personId};
    for (final entry in hints.samples.entries) {
      final person = library.person(samples[entry.value]);
      if (person != null && (person.global || person.projects.contains(recording.projectId))) {
        suggestions[entry.key] = person;
      }
    }
  }

  final Recording recording;
  final Transcript? _transcript;
  final List<Segment> segments;
  final Project? project;
  final VoiceLibrary library;
  final bool enabled, hasAudio;
  final suggestions = <int, VoicePerson>{};
  bool failed = false;
  late final _legacy = speakerNames(project);
  late final _people = library.names;
  late final pending = _pendingGroups();

  String name(Segment s) => segmentSpeaker(s, _legacy, _people);

  String? matchLabel(Segment s) {
    final suggestion = suggestions[s.speakerGroup];
    if (suggestion != null) return tr('Possibly {0}', [suggestion.name]);
    if (s.automatic && library.person(s.personId) != null) return tr('{0} · automatic', [name(s)]);
    return null;
  }

  // Preserve transcript order and indices. Only the dialog assigns a permanent
  // group to a legacy label. Untagged live captions are not speaker groups.
  List<List<int>> _pendingGroups() {
    final groups = <Object, List<int>>{};
    for (final (i, s) in segments.indexed) {
      if (s.speakerGroup == null && (s.speaker.isEmpty || (_legacy[s.speaker] ?? '').isNotEmpty)) continue;
      final key = s.speakerGroup ?? legacySpeakerKey(s);
      (groups[key] ??= []).add(i);
    }
    return groups.values.where((indices) => indices.every((i) {
      final s = segments[i];
      return !s.rejected && (s.personId == null || s.automatic);
    })).toList();
  }

  Future<void> identify(BuildContext context, int index) async {
    if (_transcript == null) return;
    final s = segments[index];
    final suggestion = suggestions[s.speakerGroup];
    final id = await showAppDialog<String>(context, (_) => SpeakerDialog(
      recording: recording, transcript: _transcript, index: index, hasAudio: hasAudio,
      initial: library.person(s.personId) ?? suggestion, suggestion: suggestion != null,
      legacyName: s.speakerGroup == null ? _legacy[s.speaker] : null,
    ), dismissible: false);
    if (context.mounted && id != null) await openPage(context, VoicePersonPage(id));
  }
}

class RecordingSpeakerReview extends ConsumerWidget {
  const RecordingSpeakerReview({super.key, required this.recordingId, required this.transcriptId});
  final String recordingId, transcriptId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final rec = ref.watch(recordingProvider(recordingId)).value;
    final versions = ref.watch(transcriptsProvider(recordingId)).value;
    final current = versions?.where((t) => t.id == transcriptId).firstOrNull;
    if (rec == null || rec.deleted || current == null) return EmptyHint(tr('Recording unavailable'));
    final speakers = RecordingSpeakers(ref, rec, current);
    final version = current.kind == 'refined' ? tr('Refined version') : tr('Live version');
    return AppCard(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(rec.title, style: TStyle.title(context), maxLines: 2, overflow: TextOverflow.ellipsis),
        const SizedBox(height: 4),
        Text([
          version,
          if (speakers.pending.isNotEmpty) tr('Groups to review ({0})', [speakers.pending.length]),
          if (!speakers.hasAudio) tr('Audio not on this device'),
        ].join(' · '), style: TStyle.caption(context)),
        if (speakers.pending.isEmpty)
          EmptyHint(tr('No speakers left to review.'), icon: Icons.check_circle_outline),
        for (final indices in speakers.pending) ...[
          const Divider(height: 28),
          _SpeakerGroup(key: ValueKey(indices.first), speakers: speakers, indices: indices),
        ],
      ]),
    );
  }
}

class _SpeakerGroup extends ConsumerStatefulWidget {
  const _SpeakerGroup({super.key, required this.speakers, required this.indices});
  final RecordingSpeakers speakers;
  final List<int> indices;

  @override
  ConsumerState<_SpeakerGroup> createState() => _SpeakerGroupState();
}

class _SpeakerGroupState extends ConsumerState<_SpeakerGroup> {
  bool expanded = false;

  void _identify(int index) {
    VoicePreview.stop(ref);
    widget.speakers.identify(context, index);
  }

  Widget _turn(int index) {
    final speakers = widget.speakers;
    final s = speakers.segments[index];
    final start = s.startMs;
    final end = s.endMs;
    final preview = !expanded && widget.indices.length > 1;
    return InkWell(
      onTap: () => _identify(index),
      borderRadius: BorderRadius.circular(10),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(children: [
          if (speakers.hasAudio && start >= 0 && end > start)
            VoicePreview(recordingId: speakers.recording.id, startMs: start, endMs: end),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            TimeRef(end > start ? '${clock(start)} – ${clock(end)}' : clock(start)),
            const SizedBox(height: 4),
            Text(s.text, style: TStyle.body(context), maxLines: preview ? 3 : null, overflow: preview ? TextOverflow.ellipsis : null),
          ])),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final speakers = widget.speakers;
    final indices = widget.indices;
    final index = indices.first;
    final s = speakers.segments[index];
    final match = speakers.matchLabel(s);
    final label = segmentSpeaker(s, const {}, const {});
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Row(children: [
        Expanded(child: Wrap(spacing: 8, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
          Text(label, style: TStyle.bodyStrong(context)),
          if (match != null) Tag(match, tone: Tone.amber),
          if (indices.length > 1)
            Btn(
              expanded ? tr('Show less') : tr('Show all {0} turns', [indices.length]),
              kind: BtnKind.ghost,
              icon: expanded ? Icons.expand_less : Icons.expand_more,
              dense: true,
              onPressed: () => setState(() => expanded = !expanded),
            ),
        ])),
        const SizedBox(width: 8),
        Btn(match == null ? tr('Assign speaker') : tr('Review'), dense: true, onPressed: () => _identify(index)),
      ]),
      for (final i in expanded ? indices : indices.take(1)) _turn(i),
    ]);
  }
}

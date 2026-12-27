import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../ai/gemini_retry.dart';
import '../ai/summary_update.dart';
import '../data/database.dart';
import '../data/summary_editor.dart';
import '../data/summary_translations.dart';
import '../l10n/l10n.dart';
import '../state/services.dart';
import 'retry_notice.dart';
import 'summary_editor.dart';
import 'theme.dart';
import 'translation_sync.dart';
import 'widgets.dart';

final _sourceNotes = StreamProvider.autoDispose.family<List<RecordingNote>, String>((ref, encoded) =>
    ref.watch(repoProvider).watchSourceNotes((jsonDecode(encoded) as List).cast<String>()));

final _edits = StreamProvider.autoDispose.family<List<SummaryEdit>, String>(
    (ref, id) => ref.watch(repoProvider).watchSummaryEdits(id));

/// Only unmerged heads need attention. A device receiving a newer summary
/// before its history should wait for the matching revision.
List<SummaryEdit> conflictingEdits(Summary summary, List<SummaryEdit> edits) {
  final current = jsonDecode(summary.content)['editId'] as String?;
  if (current != null && !edits.any((e) => e.id == current)) return const [];
  final parents = {
    for (final edit in edits) ...(jsonDecode(edit.parents) as List).cast<String>(),
  };
  return [for (final e in edits) if (e.id != current && !parents.contains(e.id)) e];
}

class SummaryUpdates extends ConsumerStatefulWidget {
  const SummaryUpdates({super.key, required this.original, required this.onSaved});
  final SummaryVersion original;
  final VoidCallback onSaved;

  @override
  ConsumerState<SummaryUpdates> createState() => _SummaryUpdatesState();
}

class _SummaryUpdatesState extends ConsumerState<SummaryUpdates> {
  GeminiControl? _control;
  RetryWait? _wait;
  int _retries = 0;
  String? _error;
  String? _deferred;

  @override
  void dispose() {
    _control?.stop();
    super.dispose();
  }

  Future<void> _review(SummaryVersion original, String proposed, Map<String, dynamic> extra,
      {Future<void> Function()? validate}) async {
    final saved = await editSummary(context, ref, original,
        proposedMarkdown: proposed, extra: extra, validate: validate);
    if (!mounted || !saved) return;
    widget.onSaved();
    if (mounted) await promptTranslationSync(context, ref, original.summary.id);
  }

  Future<void> _update() async {
    if (_control != null) return;
    final original = widget.original;
    final control = GeminiControl();
    setState(() {
      _control = control;
      _error = null;
      _wait = null;
      _deferred = null;
    });
    try {
      final jobs = ref.read(jobsProvider);
      final proposal = await jobs.previewNoteUpdate(
        original.summary, editableMarkdown(original), control,
        onProgress: (count, wait, _) {
          if (mounted) {
            setState(() {
              _retries = count;
              _wait = wait;
            });
          }
        },
      );
      control.check();
      if (!mounted) return;
      // The model is done. Do not animate the progress indicator behind
      // the review dialog or leave a stop action for an already finished job.
      setState(() => _control = null);
      await _review(original, proposal.markdown, {'noteVersions': proposal.input.versions},
          validate: () => jobs.validateNoteUpdate(original.summary, proposal.input));
    } on GeminiStopped {
      // No persistent changes until the preview is confirmed.
    } catch (e) {
      _error = switch (e) {
        StateError() => e.message,
        GeminiRateLimit() => e.message,
        _ => tr('Could not update the summary. Your saved version is unchanged.'),
      };
    } finally {
      if (mounted) setState(() => _control = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final original = widget.original;
    final s = original.summary;
    final history = ref.watch(_edits(s.id)).value ?? const [];
    final conflict = conflictingEdits(s, history).firstOrNull;
    final notes = ref.watch(_sourceNotes(s.recordingIds)).value;
    final changed = notes != null && notesChanged(s, notes);
    final control = _control;
    if (!changed && conflict == null && control == null) return const SizedBox.shrink();
    final signature = jsonEncode([for (final n in notes ?? const <RecordingNote>[]) [n.id, n.updatedAt]]);
    final later = signature == _deferred && control == null;
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (conflict != null) ...[
          Note(tr('Another version of this summary was saved. Compare both versions before choosing which to keep.')),
          Wrap(spacing: 8, runSpacing: 6, children: [
            Btn(tr('Compare versions'), dense: true, onPressed: !original.complete ? null : () =>
              _review(original, conflict.markdown, {'resolvedEdits': [conflict.id]})),
            Btn(tr('Keep current version'), dense: true, kind: BtnKind.ghost,
                onPressed: !original.complete ? null : () async {
              try {
                await ref.read(repoProvider).saveSummaryEdit(MarkdownEdit(original, editableMarkdown(original)),
                    extra: {'resolvedEdits': [conflict.id]});
              } catch (_) {
                if (mounted) setState(() => _error = tr('Could not save changes.'));
              }
            }),
          ]),
        ],
        if (changed || control != null) ...[
          if (!later) ...[
            Text(tr('Recording notes changed'), style: TStyle.heading(context)),
            const SizedBox(height: 4),
            Text(tr('Review suggested changes based on your saved summary, notes and transcript.'),
                style: TStyle.body(context)),
            const SizedBox(height: 8),
          ],
          if (_wait case final wait? when control != null)
            RetryNotice(reason: wait.reason, retryAt: wait.retryAt, number: _retries + 1),
          Wrap(spacing: 8, runSpacing: 6, children: [
            if (control != null) ...[
              Btn(tr('Preparing preview…'), busy: true, dense: true),
              Btn(tr('Stop generation'), dense: true, kind: BtnKind.danger, onPressed: control.stop),
            ] else ...[
              Btn(later ? tr('Update from notes') : tr('Update now'), icon: Icons.auto_awesome_outlined,
                  kind: later ? BtnKind.secondary : BtnKind.primary, dense: true,
                  onPressed: original.complete && conflict == null ? _update : null),
              if (!later)
                Btn(tr('Update later'), dense: true, kind: BtnKind.ghost,
                    onPressed: () => setState(() => _deferred = signature)),
            ],
          ]),
        ],
        if (_error case final message?) Note(message, tone: Tone.red),
      ]),
    );
  }
}

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/format.dart';
import '../data/database.dart';
import '../data/recording_notes.dart';
import '../data/repo.dart';
import '../l10n/l10n.dart';
import '../state/recording.dart';
import '../state/services.dart';
import 'common.dart';
import 'theme.dart';
import 'widgets.dart';

final recordingNoteDraftsProvider = StreamProvider.autoDispose.family<List<RecordingNote>, String>(
  (ref, id) => ref.watch(repoProvider).watchRecordingNoteDrafts(id),
);
final recordingNotesProvider = StreamProvider.autoDispose.family<List<RecordingNote>, String>(
  (ref, id) => ref.watch(repoProvider).watchRecordingNotes(id),
);

class LiveNotesButton extends ConsumerWidget {
  const LiveNotesButton({super.key, required this.recordingId});
  final String recordingId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final count = ref.watch(recordingNoteDraftsProvider(recordingId)).value?.length ?? 0;
    return Btn(
      count == 0 ? tr('Take notes') : tr('Notes · {0}', [count]),
      icon: Icons.edit_note_outlined,
      dense: true,
      onPressed: () => showAppDialog<void>(context, (_) => _LiveNotes(recordingId), dismissible: false),
    );
  }
}

class _LiveNotes extends ConsumerStatefulWidget {
  const _LiveNotes(this.recordingId);
  final String recordingId;

  @override
  ConsumerState<_LiveNotes> createState() => _LiveNotesState();
}

class _LiveNotesState extends ConsumerState<_LiveNotes> {
  final _input = TextEditingController();
  final _focus = FocusNode();
  RecordingNote? _line;
  RecordingNote? _retry;
  Future<void> _writes = Future.value();
  bool _busy = false;

  @override
  void dispose() {
    _input.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _changed(String text) {
    final previous = _line;
    if (previous == null && text.trim().isEmpty) return;
    final now = nowMs();
    final draft = previous?.copyWith(body: text) ?? RecordingNote(
      id: newId(), recordingId: widget.recordingId,
      ms: ref.read(recordingControllerProvider).elapsedMs,
      body: text, createdAt: now, updatedAt: now, dirty: false, deleted: false,
    );
    setState(() => _line = text.trim().isEmpty ? null : draft);
    _persist(draft);
  }

  void _persist(RecordingNote draft) {
    // Keep the first input's time even when the recorder pauses or the IME
    // replaces its composing text. Never send unfinished text to the sync table.
    final repo = ref.read(repoProvider);
    _writes = _writes.then((_) async {
      try {
        await repo.writeRecordingNoteDraft(draft);
        if (mounted && _retry != null) setState(() => _retry = null);
      } catch (_) {
        if (mounted) setState(() => _retry = draft);
      }
    });
  }

  Future<void> _finish({required bool close}) async {
    if (_busy) return;
    setState(() => _busy = true);
    if (_retry != null) _persist(_retry!);
    await _writes;
    if (!mounted) return;
    setState(() => _busy = false);
    if (_retry != null) return;
    if (close) {
      Navigator.pop(context);
    } else {
      setState(() => _line = null);
      _input.clear();
      _focus.requestFocus();
    }
  }

  @override
  Widget build(BuildContext context) {
    final drafts = ref.watch(recordingNoteDraftsProvider(widget.recordingId)).value ?? const <RecordingNote>[];
    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _finish(close: true);
      },
      child: AlertDialog(
        scrollable: true,
        insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        title: Text(tr('Personal notes'), style: TStyle.title(context)),
        content: SizedBox(
          width: 460,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(tr('Notes stay on this device until you save the recording.'), style: TStyle.caption(context)),
            const SizedBox(height: 14),
            TextField(
              controller: _input,
              focusNode: _focus,
              autofocus: true,
              readOnly: _busy,
              minLines: 2,
              maxLines: 5,
              decoration: InputDecoration(
                hintText: tr('Write a note…'),
                labelText: _line == null ? null : clock(_line!.ms),
                errorText: _retry != null ? tr('Could not save the draft. Try again.') : null,
              ),
              onChanged: _changed,
            ),
            for (final note in drafts.reversed)
              if (note.id != _line?.id) _NoteLine(note: note, draft: true),
          ]),
        ),
        actions: [
          if (_retry != null) Btn(tr('Cancel'), kind: BtnKind.ghost, onPressed: () => Navigator.pop(context)),
          Btn(tr('Done'), kind: BtnKind.ghost, onPressed: _busy ? null : () => _finish(close: true)),
          Btn(tr('Add note'), kind: BtnKind.primary, onPressed: _line == null || _busy ? null : () => _finish(close: false)),
        ],
      ),
    );
  }
}

class RecordingNotesPanel extends ConsumerWidget {
  const RecordingNotesPanel({super.key, required this.recording, this.position});
  final Recording recording;
  final int Function()? position;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final id = recording.id;
    final repo = ref.watch(repoProvider);
    final notes = ref.watch(recordingNotesProvider(id));
    final drafts = ref.watch(recordingNoteDraftsProvider(id));
    final recovered = drafts.value ?? const <RecordingNote>[];

    Future<void> recover(bool keep) async {
      try {
        if (keep) {
          await repo.saveRecordingNoteDrafts(id);
        } else if (await confirm(context, tr('Discard these drafts?'), tr('These notes will be permanently deleted from this device.'), ok: tr('Discard'))) {
          await repo.discardRecordingNoteDrafts(id);
        }
      } catch (error) {
        if (context.mounted) toast(context, '$error');
      }
    }

    return AppCard(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, runSpacing: 6, children: [
          Text(tr('Personal notes'), style: TStyle.heading(context)),
          Btn(tr('Add note'), dense: true, icon: Icons.add,
              onPressed: () => showAppDialog<void>(context, (_) => _NoteEditor(recording: recording, position: position))),
        ]),
        if (drafts.hasError || notes.hasError) Note(tr('Some notes could not be loaded.')),
        if (recovered.isNotEmpty) ...[
          const SizedBox(height: 10),
          Note(tr('Recovered notes are only on this device. Save them to include them in summaries.'), tone: Tone.amber),
          for (final draft in recovered) _NoteLine(note: draft, recovered: true),
          Wrap(spacing: 8, runSpacing: 6, children: [
            Btn(tr('Save notes'), kind: BtnKind.primary, dense: true, onPressed: () => recover(true)),
            Btn(tr('Discard'), kind: BtnKind.ghost, dense: true, onPressed: () => recover(false)),
          ]),
        ],
        for (final note in notes.value ?? const <RecordingNote>[]) _NoteLine(note: note),
      ]),
    );
  }
}

class _NoteLine extends ConsumerWidget {
  const _NoteLine({required this.note, this.draft = false, this.recovered = false});
  final RecordingNote note;
  final bool draft;
  final bool recovered;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    Future<void> remove() async {
      final repo = ref.read(repoProvider);
      if (!await confirm(context, tr('Delete this note?'), note.body)) return;
      try {
        if (draft) {
          await repo.writeRecordingNoteDraft(note.copyWith(body: ''));
        } else {
          await repo.deleteRecordingNote(note);
        }
      } catch (error) {
        if (context.mounted) toast(context, '$error');
      }
    }

    return Padding(
      padding: const EdgeInsets.only(top: 10, bottom: 4),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(padding: const EdgeInsets.only(top: 3), child: Text(clock(note.ms), style: TStyle.mono(context))),
        const SizedBox(width: 10),
        Expanded(child: Text(note.body, style: TStyle.body(context))),
        if (!recovered) ...[
          IconButton(
            icon: const Icon(Icons.edit_outlined, size: 18),
            tooltip: tr('Edit note'),
            visualDensity: VisualDensity.compact,
            onPressed: () => showAppDialog<void>(context, (_) => _NoteEditor(note: note, draft: draft)),
          ),
          IconButton(
            icon: const Icon(Icons.delete_outline, size: 18),
            tooltip: tr('Delete note'),
            visualDensity: VisualDensity.compact,
            onPressed: remove,
          ),
        ],
      ]),
    );
  }
}

class _NoteEditor extends ConsumerStatefulWidget {
  const _NoteEditor({this.recording, this.position, this.note, this.draft = false});
  final Recording? recording;
  final int Function()? position;
  final RecordingNote? note;
  final bool draft;

  @override
  ConsumerState<_NoteEditor> createState() => _NoteEditorState();
}

class _NoteEditorState extends ConsumerState<_NoteEditor> {
  late String _body = widget.note?.body ?? '';
  late int? _ms = widget.note?.ms ?? (widget.position == null ? widget.recording?.durationMs : null);
  bool _saving = false;
  String? _error;

  void _time(String input) {
    final parts = input.trim().split(':');
    final valid = RegExp(r'^(?:[0-9]{1,5}:)?[0-5]?[0-9]:[0-5][0-9]$').hasMatch(input.trim());
    final ms = valid ? parts.fold<int>(0, (value, part) => value * 60 + int.parse(part)) * 1000 : null;
    setState(() => _ms = ms != null && ms <= widget.recording!.durationMs ? ms : null);
  }

  Future<void> _save() async {
    if (_saving || _ms == null || _body.trim().isEmpty) return;
    setState(() => _saving = true);
    try {
      final repo = ref.read(repoProvider);
      final note = widget.note;
      if (note == null) {
        await repo.addRecordingNote(widget.recording!.id, ms: _ms!, body: _body);
      } else if (widget.draft) {
        await repo.writeRecordingNoteDraft(note.copyWith(body: _body));
      } else {
        await repo.editRecordingNote(note, _body);
      }
      if (mounted) Navigator.pop(context);
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _error = error is StateError ? error.message : tr('Could not save the note.');
        _saving = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final manual = widget.note == null && widget.position == null;
    return AlertDialog(
      scrollable: true,
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      title: Text(widget.note == null ? tr('Add note') : tr('Edit note'), style: TStyle.title(context)),
      content: SizedBox(width: 420, child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (manual)
          TextFormField(
            initialValue: clock(widget.recording!.durationMs),
            decoration: InputDecoration(
              labelText: tr('Recording time'),
              errorText: _ms != null ? null : tr('Enter a time from 00:00 to {0}.', [clock(widget.recording!.durationMs)]),
            ),
            onChanged: _time,
          )
        else
          Text(_ms != null ? clock(_ms!) : tr('Time is set when you start typing.'), style: TStyle.caption(context)),
        const SizedBox(height: 12),
        TextFormField(
          initialValue: _body,
          autofocus: true,
          minLines: 3,
          maxLines: 8,
          decoration: InputDecoration(hintText: tr('Write a note…')),
          onChanged: (text) => setState(() {
            _body = text;
            if (widget.note == null && widget.position != null) {
              _ms = text.trim().isEmpty ? null : _ms ?? widget.position!();
            }
          }),
        ),
        if (_error != null) Note(_error!),
      ])),
      actions: [
        Btn(tr('Cancel'), kind: BtnKind.ghost, onPressed: _saving ? null : () => Navigator.pop(context)),
        Btn(tr('Save'), kind: BtnKind.primary, busy: _saving, onPressed: _body.trim().isEmpty || _ms == null ? null : _save),
      ],
    );
  }
}

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/summary_markdown.dart';
import '../data/database.dart';
import '../data/repo.dart';
import '../data/summary_editor.dart';
import '../data/summary_translations.dart';
import '../l10n/l10n.dart';
import '../state/services.dart';
import 'theme.dart';
import 'widgets.dart';

Future<bool> editSummary(
  BuildContext context,
  WidgetRef ref,
  SummaryVersion original, {
  String? proposedMarkdown,
  Future<void> Function()? validate,
  Map<String, dynamic>? extra,
}) async {
  final repo = ref.read(repoProvider);
  return await showAppDialog<bool>(
    context,
    (_) => _Editor(original, repo, proposedMarkdown, validate, extra),
    dismissible: false,
  ) ?? false;
}

class _Editor extends StatefulWidget {
  const _Editor(this.original, this.repo, this.proposed, this.validate, this.extra);
  final SummaryVersion original;
  final Repo repo;
  final String? proposed;
  final Future<void> Function()? validate;
  final Map<String, dynamic>? extra;

  @override
  State<_Editor> createState() => _EditorState();
}

class _EditorState extends State<_Editor> {
  late final base = editableMarkdown(widget.original);
  late final controller = TextEditingController(text: widget.proposed ?? base);
  bool preview = false, saving = false;
  String? error;

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (saving || controller.text.trim().isEmpty) return;
    try {
      final edit = MarkdownEdit(widget.original, controller.text);
      if (edit.needsReview) {
        final confirmed = await showAppDialog<bool>(context, (_) => _ReviewTasks(edit));
        if (!mounted || confirmed != true) return;
      }
      setState(() {
        saving = true;
        error = null;
      });
      await widget.repo.saveSummaryEdit(edit, validate: widget.validate, extra: widget.extra);
      if (mounted) Navigator.pop(context, true);
    } on StateError catch (e) {
      error = e.message;
    } catch (_) {
      error = tr('Could not save changes.');
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final review = widget.proposed != null;
    final narrow = MediaQuery.sizeOf(context).width < 500;
    return PopScope(
      canPop: !saving,
      child: Dialog(
        elevation: 0,
        backgroundColor: Colors.transparent,
        insetPadding: EdgeInsets.all(narrow ? 8 : 24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 800, maxHeight: 820),
          child: DialogPanel(child: Padding(
            padding: EdgeInsets.all(narrow ? 14 : 22),
            child: LayoutBuilder(builder: (context, size) {
              final compact = size.maxHeight < 350;
              final content = Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                if (!compact)
                  Text(review ? tr('Review summary update') : tr('Edit summary'), style: TStyle.title(context)),
                if (!review) ...[
                  if (!compact) const SizedBox(height: 12),
                  Row(children: [
                    Btn(tr('Markdown'), icon: Icons.edit_outlined, dense: true,
                        kind: preview ? BtnKind.ghost : BtnKind.secondary, onPressed: () => setState(() => preview = false)),
                    Btn(tr('Preview'), icon: Icons.visibility_outlined, dense: true,
                        kind: preview ? BtnKind.secondary : BtnKind.ghost, onPressed: () => setState(() => preview = true)),
                  ]),
                  if (!compact && !preview) ...[
                    const SizedBox(height: 8),
                    Text(tr('To-do syntax: - [ ] Task @Owner 📅 Due date · Mark complete with [x].'), style: TStyle.caption(context)),
                  ],
                ],
                const SizedBox(height: 10),
                Expanded(
                  child: review
                      ? _Diff(base, controller.text)
                      : preview
                          ? SingleChildScrollView(child: MarkdownBody(markdown: controller.text))
                          : TextField(
                              controller: controller,
                              readOnly: saving,
                              expands: true,
                              minLines: null,
                              maxLines: null,
                              keyboardType: TextInputType.multiline,
                              textAlignVertical: TextAlignVertical.top,
                              autocorrect: false,
                              smartDashesType: SmartDashesType.disabled,
                              smartQuotesType: SmartQuotesType.disabled,
                              style: TStyle.mono(context, size: 14, color: context.c.text1),
                              decoration: InputDecoration(hintText: tr('Write your summary in Markdown')),
                            ),
                ),
                if (error != null) ...[
                  const SizedBox(height: 8),
                  ConstrainedBox(constraints: BoxConstraints(maxHeight: size.maxHeight * .25),
                    child: SingleChildScrollView(child: Note(error!, tone: Tone.red))),
                ],
                const SizedBox(height: 12),
                Wrap(alignment: WrapAlignment.end, spacing: 8, children: [
                  Btn(tr('Cancel'), kind: BtnKind.ghost, dense: compact,
                      onPressed: saving ? null : () => Navigator.pop(context, false)),
                  ValueListenableBuilder(
                    valueListenable: controller,
                    builder: (_, value, _) => Btn(review ? tr('Apply update') : tr('Save'),
                        kind: BtnKind.primary, busy: saving, dense: compact,
                        onPressed: value.text.trim().isEmpty || !review && value.text == base ? null : _save),
                  ),
                ]),
              ]);
              // A landscape keyboard can leave less than two toolbar heights.
              if (size.maxHeight < 200) {
                return SingleChildScrollView(child: SizedBox(height: 230, child: content));
              }
              return content;
            }),
          )),
        ),
      ),
    );
  }
}

class _ReviewTasks extends StatefulWidget {
  const _ReviewTasks(this.edit);
  final MarkdownEdit edit;
  @override
  State<_ReviewTasks> createState() => _ReviewTasksState();
}

class _ReviewTasksState extends State<_ReviewTasks> {
  String _label(ActionItem item) => MarkdownTask.format(item.body, item.owner, item.due, item.done);

  @override
  Widget build(BuildContext context) {
    final edit = widget.edit;
    final c = context.c;
    return AlertDialog(
      title: Text(tr('Review to-do changes'), style: TStyle.title(context)),
      scrollable: true,
      content: SizedBox(width: 480, child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        for (final change in edit.tasks.where((t) => t.changed || t.selectable)) ...[
          const SizedBox(height: 12),
          Text(change.previous == null ? tr('Add to-do') : tr('Update to-do'), style: TStyle.bodyStrong(context)),
          if (change.previous case final item?)
            Text(_label(item), style: TStyle.caption(context).copyWith(decoration: TextDecoration.lineThrough)),
          Text(change.task.raw, style: TStyle.body(context).copyWith(color: c.brand)),
          if (change.selectable)
            DropdownButton<String>(
              isExpanded: true,
              value: change.resolved ? change.previous?.id ?? '' : null,
              hint: Text(tr('Match to a to-do'), overflow: TextOverflow.ellipsis),
              items: [
                DropdownMenuItem(value: '', child: Text(tr('Create a new to-do'))),
                for (final (i, item) in edit.candidates.indexed)
                  if (change.previous == item || !edit.tasks.any((other) => other.previous == item))
                    DropdownMenuItem(value: item.id, child: Text('${i + 1}. ${_label(item)}', overflow: TextOverflow.ellipsis)),
              ],
              onChanged: (id) => setState(() {
                change.previous = edit.candidates.where((a) => a.id == id).firstOrNull;
                change.resolved = true;
                edit.deleteGlobally.remove(id);
              }),
            ),
        ],
        if (edit.removed.isNotEmpty && edit.resolved) ...[
          const SizedBox(height: 16),
          Text(tr('Remove from this summary'), style: TStyle.bodyStrong(context)),
          Text(tr('Keep these to-dos in your list unless you select them below.'), style: TStyle.caption(context)),
          for (final task in edit.removed)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(_label(task), style: TStyle.body(context)),
              subtitle: Text(tr('Also delete from all to-dos'), style: TStyle.caption(context).copyWith(color: c.record)),
              value: edit.deleteGlobally.contains(task.id),
              onChanged: (remove) => setState(() {
                if (remove == true) {
                  edit.deleteGlobally.add(task.id);
                } else {
                  edit.deleteGlobally.remove(task.id);
                }
              }),
            ),
        ],
      ])),
      actions: [
        Btn(tr('Cancel'), kind: BtnKind.ghost, onPressed: () => Navigator.pop(context, false)),
        Btn(tr('Confirm changes'), kind: BtnKind.primary, onPressed: edit.resolved ? () => Navigator.pop(context, true) : null),
      ],
    );
  }
}

/// Show only changed ranges. Shared unique lines anchor separate edits without
/// allocating a quadratic diff matrix for a long combined summary.
class _Diff extends StatelessWidget {
  const _Diff(this.before, this.after);
  final String before, after;

  @override
  Widget build(BuildContext context) {
    final a = before.split('\n'), b = after.split('\n');
    final anchors = <String, int>{};
    for (final (i, line) in b.indexed) {
      anchors[line] = anchors.containsKey(line) ? -1 : i;
    }
    final changes = <Widget>[];
    void add(String label, List<String> lines, Color background) {
      if (lines.isEmpty) return;
      changes.add(Container(
        margin: const EdgeInsets.only(bottom: 10),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(color: background, borderRadius: BorderRadius.circular(12)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(label, style: TStyle.bodyStrong(context)),
          const SizedBox(height: 6),
          SelectableText(lines.join('\n'), style: TStyle.mono(context, size: 14, color: context.c.text1)),
        ]),
      ));
    }
    var i = 0, j = 0;
    while (i < a.length || j < b.length) {
      if (i < a.length && j < b.length && a[i] == b[j]) {
        i++;
        j++;
        continue;
      }
      final start = i;
      while (i < a.length && (anchors[a[i]] ?? -1) < j) {
        i++;
      }
      final end = i == a.length ? b.length : anchors[a[i]]!;
      add(tr('Before · line {0}', [start + 1]), a.sublist(start, i), context.c.recordSoft);
      add(tr('After · line {0}', [j + 1]), b.sublist(j, end), context.c.greenSoft);
      j = end;
    }
    if (changes.isEmpty) return Note(tr('The notes were reviewed. No text changes are needed.'));
    return ListView(children: changes);
  }
}

/// Render a safe Markdown subset. Text never becomes HTML, an image request, or
/// an executable link. The original source is kept intact by the editor.
class MarkdownBody extends StatelessWidget {
  const MarkdownBody({
    super.key, required this.markdown, this.todos = const [], this.taskIds = const [], this.onToggle,
  });
  final String markdown;
  final List<ActionItem> todos;
  final List<String> taskIds;
  final ValueChanged<ActionItem>? onToggle;

  static final _marks = RegExp(r'(`[^`]+`|\*\*[^*]+\*\*|__[^_]+__|~~[^~]+~~|\*[^*]+\*)');

  Widget _text(BuildContext context, String source, TextStyle style) {
    final spans = <TextSpan>[];
    var start = 0;
    for (final match in _marks.allMatches(source)) {
      spans.add(TextSpan(text: source.substring(start, match.start)));
      final mark = match[0]!;
      final count = mark.startsWith('`') || mark.startsWith('*') && !mark.startsWith('**') ? 1 : 2;
      final format = switch (mark.substring(0, count)) {
        '`' => TStyle.mono(context, size: 14, color: context.c.brand).copyWith(backgroundColor: context.c.subtle),
        '*' => const TextStyle(fontStyle: FontStyle.italic),
        '~~' => const TextStyle(decoration: TextDecoration.lineThrough),
        _ => const TextStyle(fontWeight: FontWeight.w700),
      };
      spans.add(TextSpan(text: mark.substring(count, mark.length - count), style: format));
      start = match.end;
    }
    if (start == 0) return Text(source, style: style);
    spans.add(TextSpan(text: source.substring(start)));
    return Text.rich(TextSpan(children: spans), style: style);
  }

  @override
  Widget build(BuildContext context) {
    final map = {for (final t in todos) t.id: t};
    final c = context.c;
    final body = TStyle.body(context);
    var taskIndex = 0;
    Widget render(MarkdownLine line) {
      switch (line.kind) {
        case MarkdownKind.task:
          final task = line.task!;
          final item = taskIndex < taskIds.length ? map[taskIds[taskIndex]] : null;
          taskIndex++;
          final meta = [task.owner, task.due].where((s) => s.isNotEmpty).join(' · ');
          return Row(children: [
            Checkbox(value: task.done, onChanged: item == null || onToggle == null ? null : (_) => onToggle!(item)),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              _text(context, task.body, task.done ? body.copyWith(color: c.text3, decoration: TextDecoration.lineThrough) : body),
              if (meta.isNotEmpty) Text(meta, style: TStyle.caption(context)),
            ])),
          ]);
        case MarkdownKind.heading:
          return Padding(
            padding: const EdgeInsets.only(top: 10, bottom: 6),
            child: _text(context, line.text, switch (line.level) {
              1 => TStyle.title(context),
              2 => TStyle.heading(context),
              _ => TStyle.bodyStrong(context),
            }),
          );
        case MarkdownKind.code:
          return ColoredBox(color: c.subtle, child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
            child: Text(line.text, style: TStyle.mono(context, size: 13, color: c.text1)),
          ));
        case MarkdownKind.fence:
          return const SizedBox(height: 6);
        case MarkdownKind.list:
          return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${line.marker}  ', style: body.copyWith(color: c.brand)),
            Expanded(child: _text(context, line.text, body)),
          ]);
        case MarkdownKind.quote:
          return Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(color: c.blueSoft, border: Border(left: BorderSide(color: c.accent, width: 3))),
            child: _text(context, line.text, body),
          );
        case MarkdownKind.rule:
          return Divider(color: c.border);
        case MarkdownKind.text:
          return line.text.isEmpty ? const SizedBox(height: 10) : _text(context, line.text, body);
      }
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final line in markdownLines(markdown)) render(line),
    ]);
  }
}

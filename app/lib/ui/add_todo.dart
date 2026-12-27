import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../data/database.dart';
import '../data/summary_editor.dart';
import '../l10n/l10n.dart';
import '../state/services.dart';
import 'common.dart';
import 'theme.dart';
import 'widgets.dart';

class AddTodoButton extends StatelessWidget {
  const AddTodoButton({super.key, this.projectId, this.iconOnly = false});

  final String? projectId;
  final bool iconOnly;

  @override
  Widget build(BuildContext context) {
    Future<void> add() async {
      final added = await showAppDialog<bool>(context, (_) => _AddTodoDialog(projectId: projectId));
      if (added == true && context.mounted) toast(context, tr('To-do added'));
    }

    return iconOnly
        ? CircleIconBtn(Icons.add, tooltip: tr('Add to-do'), onPressed: add)
        : Btn(tr('Add to-do'), icon: Icons.add, kind: BtnKind.primary, dense: projectId != null, onPressed: add);
  }
}

Future<void> editTodo(BuildContext context, ActionItem item) =>
    showAppDialog<void>(context, (_) => _AddTodoDialog(projectId: item.projectId, item: item));

class _AddTodoDialog extends ConsumerStatefulWidget {
  const _AddTodoDialog({this.projectId, this.item});
  final String? projectId;
  final ActionItem? item;

  @override
  ConsumerState<_AddTodoDialog> createState() => _AddTodoDialogState();
}

class _AddTodoDialogState extends ConsumerState<_AddTodoDialog> {
  late String? projectId = widget.projectId;
  late String body = widget.item?.body ?? '';
  late String owner = widget.item?.owner ?? '';
  late String due = widget.item?.due ?? '';
  bool saving = false;
  String? error;

  Future<void> _save() async {
    if (saving || body.trim().isEmpty) return;
    setState(() => saving = true);
    try {
      final repo = ref.read(repoProvider);
      if (widget.item case final item?) {
        await repo.editActionDetails(item, body, owner, due);
        if (mounted) Navigator.pop(context);
        return;
      }
      final id = await repo.createActionItem(body, projectId: projectId, owner: owner, due: due);
      if (!mounted) return;
      if (id != null) {
        Navigator.pop(context, true);
        return;
      }
      error = tr('This project is no longer available.');
    } catch (_) {
      error = tr('Could not save changes.');
    }
    if (mounted) setState(() => saving = false);
  }

  Future<void> _chooseProject() async {
    final choice = await pickProject(context, ref, current: projectId);
    if (choice == null || !mounted) return;
    setState(() {
      projectId = choice.id;
      error = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final projects = ref.watch(allProjectsProvider).value;
    final name = projects?.where((p) => p.id == projectId).firstOrNull?.name;
    return PopScope(
      canPop: !saving,
      child: AlertDialog(
        scrollable: true,
        title: Text(widget.item == null ? tr('New to-do') : tr('Edit to-do'), style: TStyle.title(context)),
        content: SizedBox(
          width: 420,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            TextFormField(
              initialValue: widget.item?.body,
              autofocus: true,
              maxLines: widget.item?.summaryId == null ? 4 : 1,
              minLines: 1,
              decoration: InputDecoration(labelText: tr('What needs to be done?')),
              onChanged: (value) => setState(() => body = value),
              textInputAction: TextInputAction.done,
              onFieldSubmitted: (_) => _save(),
            ),
            const SizedBox(height: 16),
            TextFormField(
              initialValue: widget.item?.owner,
              decoration: InputDecoration(labelText: tr('Owner (optional)')),
              onChanged: (value) => owner = value,
              textInputAction: TextInputAction.next,
            ),
            const SizedBox(height: 16),
            TextFormField(
              initialValue: widget.item?.due,
              decoration: InputDecoration(labelText: tr('Due date (optional)')),
              onChanged: (value) => due = value,
              onFieldSubmitted: (_) => _save(),
            ),
            if (widget.projectId == null && widget.item == null) ...[
              const SizedBox(height: 16),
              InkWell(
                onTap: saving ? null : _chooseProject,
                child: InputDecorator(
                  decoration: InputDecoration(labelText: tr('Save to'), suffixIcon: const Icon(Icons.expand_more)),
                  child: Text(projectId == null ? tr('Unfiled') : name ?? tr('This project is no longer available.'),
                      maxLines: 1, overflow: TextOverflow.ellipsis),
                ),
              ),
            ],
            if (error != null) ...[const SizedBox(height: 12), Note(error!, tone: Tone.red)],
          ]),
        ),
        actions: [
          Btn(tr('Cancel'), kind: BtnKind.ghost, onPressed: saving ? null : () => Navigator.pop(context)),
          Btn(widget.item == null ? tr('Add') : tr('Save'), kind: BtnKind.primary,
              busy: saving, onPressed: body.trim().isEmpty ? null : _save),
        ],
      ),
    );
  }
}

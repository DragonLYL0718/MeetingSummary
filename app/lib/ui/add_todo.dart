import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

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

class _AddTodoDialog extends ConsumerStatefulWidget {
  const _AddTodoDialog({this.projectId});
  final String? projectId;

  @override
  ConsumerState<_AddTodoDialog> createState() => _AddTodoDialogState();
}

class _AddTodoDialogState extends ConsumerState<_AddTodoDialog> {
  late String? projectId = widget.projectId;
  String body = '';
  String owner = '';
  String due = '';
  bool saving = false;
  String? error;

  Future<void> _save() async {
    if (saving || body.trim().isEmpty) return;
    setState(() => saving = true);
    try {
      final id = await ref.read(repoProvider).createActionItem(body, projectId: projectId, owner: owner, due: due);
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
        title: Text(tr('New to-do'), style: TStyle.title(context)),
        content: SizedBox(
          width: 420,
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            TextField(
              autofocus: true,
              maxLines: 4,
              minLines: 1,
              decoration: InputDecoration(labelText: tr('What needs to be done?')),
              onChanged: (value) => setState(() => body = value),
              textInputAction: TextInputAction.done,
              onSubmitted: (_) => _save(),
            ),
            const SizedBox(height: 16),
            TextField(
              decoration: InputDecoration(labelText: tr('Owner (optional)')),
              onChanged: (value) => owner = value,
              textInputAction: TextInputAction.next,
            ),
            const SizedBox(height: 16),
            TextField(
              decoration: InputDecoration(labelText: tr('Due date (optional)')),
              onChanged: (value) => due = value,
              onSubmitted: (_) => _save(),
            ),
            if (widget.projectId == null) ...[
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
          Btn(tr('Add'), kind: BtnKind.primary, busy: saving, onPressed: body.trim().isEmpty ? null : _save),
        ],
      ),
    );
  }
}

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:url_launcher/url_launcher.dart';

import '../l10n/l10n.dart';
import '../settings/settings.dart';
import '../state/firestore_rules.dart';
import '../state/sync.dart';
import '../sync/firestore_rules.dart';
import 'theme.dart';
import 'widgets.dart';

Future<void> showFirestoreRules(BuildContext context, {String? projectId}) =>
    showAppDialog<void>(context, (_) => _RulesDialog(projectId));

String _projectId(WidgetRef ref, String? draft) =>
    draft?.trim() ?? ref.watch(settingsProvider.select((s) => s.firebaseProjectId.trim()));

class _RulesDialog extends ConsumerWidget {
  const _RulesDialog(this.projectId);

  final String? projectId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final project = _projectId(ref, projectId);
    final session = ref.watch(sessionAuthProvider);
    final canCheck = session?.user != null && session?.projectId == project && validFirebaseProjectId(project);
    final status = canCheck ? ref.watch(firestoreRulesProvider) : FirestoreRulesStatus.signedOut;
    return AlertDialog(
      insetPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
      title: Text(tr('Firestore rules'), style: TStyle.title(context)),
      content: SizedBox(
        width: 520,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                tr('Publish once per Firebase project. If you upgraded MeetingSummary, check access again.'),
                style: TStyle.bodyStrong(context),
              ),
              const SizedBox(height: 8),
              Text(tr(FirestoreRulesActions.instructions), style: TStyle.body(context)),
              const SizedBox(height: 12),
              FirestoreRulesActions(projectId: project),
              const Divider(height: 32),
              if (canCheck) ...[
                Semantics(liveRegion: true, child: Text(status.message, style: TStyle.bodyStrong(context))),
                const SizedBox(height: 6),
                Text(
                  tr('This checks read access only. Review the full rules and write permissions in Firebase.'),
                  style: TStyle.caption(context),
                ),
                const SizedBox(height: 10),
                Btn(
                  tr('Check access again'),
                  dense: true,
                  icon: Icons.refresh,
                  busy: status == FirestoreRulesStatus.checking,
                  onPressed: () => ref.read(firestoreRulesProvider.notifier).check(),
                ),
              ] else
                Text(tr('Sign in to this Firebase project to check access.'), style: TStyle.caption(context)),
            ],
          ),
        ),
      ),
      actions: [Btn(tr('Close'), onPressed: () => Navigator.pop(context))],
    );
  }
}

/// Also used directly in the offline guide, which has its own language selector.
class FirestoreRulesActions extends ConsumerStatefulWidget {
  const FirestoreRulesActions({super.key, this.projectId, this.table});

  final String? projectId;
  final Map<String, String>? table;

  static const instructions =
      'Copy the rules and open Firestore Database → Rules. In a new project, replace the starter rules. In a shared project, merge the changes and keep existing permissions for other apps. Choose Publish.';
  static const sources = [
    'Included rules v{0}',
    'Project ID',
    'Copy all rules',
    'Copied',
    'Open rules editor',
    'Choose a Firebase project',
    'Show rules',
    'Hide rules',
    'Could not copy. Select the text below to copy it manually.',
    'Could not load the included rules.',
    'Retry',
  ];

  @override
  ConsumerState<FirestoreRulesActions> createState() => _FirestoreRulesActionsState();
}

class _FirestoreRulesActionsState extends ConsumerState<FirestoreRulesActions> {
  late Future<String> rules = loadFirestoreRules();
  bool expanded = false;
  bool? copied;
  Uri? failedLink;

  String text(String en, [List<String> args = const []]) => tr(en, args, widget.table);

  Future<void> _copy(String content) async {
    try {
      await Clipboard.setData(ClipboardData(text: content));
      if (mounted) setState(() => copied = true);
    } catch (_) {
      if (mounted) {
        setState(() {
          copied = false;
          expanded = true;
        });
      }
    }
  }

  Future<void> _open(Uri uri) async {
    var opened = false;
    try {
      opened = await launchUrl(uri, mode: LaunchMode.externalApplication);
    } catch (_) {
      // Display a selectable link when the browser cannot open.
    }
    if (mounted) setState(() => failedLink = opened ? null : uri);
  }

  @override
  Widget build(BuildContext context) {
    final project = _projectId(ref, widget.projectId);
    final valid = validFirebaseProjectId(project);
    final uri = firestoreRulesUri(project);
    final error = TStyle.caption(context).copyWith(color: context.c.record);
    return FutureBuilder<String>(
      future: rules,
      builder: (context, snapshot) {
        final content = snapshot.data;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              [
                text('Included rules v{0}', [firestoreRulesVersion]),
                if (valid) '${text('Project ID')} · $project',
              ].join('   •   '),
              style: TStyle.caption(context),
            ),
            const SizedBox(height: 8),
            if (snapshot.hasError) ...[
              Text(text('Could not load the included rules.'), style: error),
              const SizedBox(height: 6),
            ],
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                if (snapshot.hasError)
                  Btn(text('Retry'), dense: true, onPressed: () => setState(() => rules = loadFirestoreRules()))
                else
                  Btn(
                    text(copied == true ? 'Copied' : 'Copy all rules'),
                    dense: true,
                    kind: BtnKind.primary,
                    busy: content == null,
                    icon: copied == true ? Icons.check : Icons.copy_outlined,
                    onPressed: content == null ? null : () => _copy(content),
                  ),
                Btn(
                  text(valid ? 'Open rules editor' : 'Choose a Firebase project'),
                  dense: true,
                  icon: Icons.open_in_new,
                  onPressed: () => _open(uri),
                ),
                if (content != null)
                  Btn(
                    text(expanded ? 'Hide rules' : 'Show rules'),
                    dense: true,
                    kind: BtnKind.ghost,
                    icon: expanded ? Icons.expand_less : Icons.expand_more,
                    onPressed: () => setState(() => expanded = !expanded),
                  ),
              ],
            ),
            if (failedLink == uri) ...[
              const SizedBox(height: 8),
              Text(text('Could not open the browser'), style: error),
              SelectableText('$uri', style: TStyle.body(context)),
            ],
            if (expanded && content != null) ...[
              const SizedBox(height: 8),
              if (copied == false)
                Text(text('Could not copy. Select the text below to copy it manually.'), style: error),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(color: context.c.subtle, borderRadius: BorderRadius.circular(12)),
                child: SelectableText(
                  content,
                  maxLines: 12,
                  style: TStyle.mono(context, color: context.c.text1),
                  textDirection: TextDirection.ltr,
                ),
              ),
            ],
          ],
        );
      },
    );
  }
}

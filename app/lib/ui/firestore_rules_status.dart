import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../l10n/l10n.dart';
import '../state/firestore_rules.dart';
import '../sync/firestore_rules.dart';
import 'firestore_rules.dart';
import 'theme.dart';
import 'widgets.dart';

/// Keep setup reachable without credentials. On the voiceprint page only
/// show a notice when a check or an actual request needs attention.
class FirestoreRulesStatusRow extends ConsumerWidget {
  const FirestoreRulesStatusRow({super.key, this.projectId, this.denied = false, this.warningsOnly = false});

  final String Function()? projectId;
  final bool denied, warningsOnly;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(firestoreRulesProvider);
    final problem = status.needsAttention || denied;
    if (warningsOnly && !problem) return const SizedBox.shrink();
    // Passing the read checks does not override an actual write denial.
    final message = denied && !status.needsAttention ? FirestoreRulesException().message : status.message;
    final button = Btn(
      tr('Firestore rules'),
      icon: Icons.policy_outlined,
      dense: true,
      onPressed: () => showFirestoreRules(context, projectId: projectId?.call()),
    );
    if (problem) {
      return Padding(
        padding: EdgeInsets.only(bottom: warningsOnly ? 12 : 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Note(message, tone: status == FirestoreRulesStatus.voiceDenied ? Tone.amber : Tone.red),
            const SizedBox(height: 8),
            button,
          ],
        ),
      );
    }
    return Wrap(
      spacing: 12,
      runSpacing: 6,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        button,
        Text(message, style: TStyle.caption(context)),
      ],
    );
  }
}

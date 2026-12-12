import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../audio/audio_import.dart';
import '../l10n/l10n.dart';
import '../settings/settings.dart';
import '../state/services.dart';
import 'common.dart';
import 'pages/recording_detail.dart';
import 'theme.dart';
import 'widgets.dart';

/// Lets the user pick an audio or video file, imports it into [projectId] and opens it.
Future<void> importAudio(BuildContext context, WidgetRef ref, {String? projectId}) async {
  final file = await pickAudioFile();
  if (file == null || !context.mounted) return;
  final nav = Navigator.of(context);
  showAppDialog<void>(
    context,
    dismissible: false,
    (ctx) => AlertDialog(
      content: Row(mainAxisSize: MainAxisSize.min, children: [
        SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: ctx.c.brand)),
        const SizedBox(width: 14),
        Flexible(child: Text(tr('Importing "{0}"…', [file.name]), style: TStyle.body(ctx))),
      ]),
    ),
  );
  try {
    final id = await ref.read(jobsProvider).importAudio(file, projectId: projectId);
    nav.pop();
    if (!context.mounted) return;
    toast(context, ref.read(settingsProvider).hasGemini
        ? tr('Imported. Transcribing in the background; you can summarize it when that is done.')
        : tr('Imported. Add a Gemini API key in Settings to transcribe it.'));
    await openPage(context, RecordingDetailPage(recordingId: id));
  } catch (e) {
    nav.pop();
    if (context.mounted) toast(context, e is StateError ? e.message : '$e');
  }
}

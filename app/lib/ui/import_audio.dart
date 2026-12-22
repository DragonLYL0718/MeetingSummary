import 'package:file_selector/file_selector.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../audio/audio_import.dart';
import '../audio/audio_import_inbox.dart';
import '../l10n/l10n.dart';
import '../settings/settings.dart';
import '../state/services.dart';
import '../state/sync.dart';
import 'common.dart';
import 'pages/recording_detail.dart';
import 'theme.dart';
import 'widgets.dart';

/// Lets the user pick an audio or video file, imports it into [projectId] and opens it.
Future<void> importAudio(BuildContext context, WidgetRef ref, {String? projectId}) async {
  final file = await pickAudioFile();
  if (file == null || !context.mounted) return;
  await _importFile(context, ref, file, projectId: projectId);
}

Future<void> _importFile(BuildContext context, WidgetRef ref, XFile file, {String? projectId, SharedAudio? shared}) async {
  // The iPad layout has a nested content navigator. Only close our own root dialog.
  final nav = Navigator.of(context, rootNavigator: true);
  final progress = DialogRoute<void>(
    context: context,
    barrierDismissible: false,
    builder: (ctx) => PopScope(
      canPop: false,
      child: AlertDialog(
        content: Row(mainAxisSize: MainAxisSize.min, children: [
          SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: ctx.c.brand)),
          const SizedBox(width: 14),
          Flexible(child: Text(tr('Importing "{0}"…', [file.name]), style: TStyle.body(ctx))),
        ]),
      ),
    ),
  );
  nav.push(progress);
  final String id;
  try {
    id = await ref.read(jobsProvider).importAudio(file, projectId: projectId);
  } catch (e) {
    if (context.mounted) toast(context, e is StateError ? e.message : '$e');
    return;
  } finally {
    if (progress.isActive) nav.removeRoute(progress);
  }
  if (shared != null) {
    final removed = await _removeShared(shared);
    if (!context.mounted) return;
    ref.invalidate(sharedAudioProvider);
    if (!removed) toast(context, tr('Could not update shared files.'));
  }
  if (!context.mounted) return;
  toast(context, ref.read(settingsProvider).hasGemini
      ? tr('Imported. Transcribing in the background; you can summarize it when that is done.')
      : tr('Imported. Add a Gemini API key in Settings to transcribe it.'));
  await openPage(context, RecordingDetailPage(recordingId: id));
}

Future<bool> _removeShared(SharedAudio item) async {
  try {
    await item.remove();
    return true;
  } catch (_) {
    return false;
  }
}

/// A shared file isn't tied to whoever happens to be signed in when the app resumes.
class SharedAudioInbox extends ConsumerWidget {
  const SharedAudioInbox({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final inbox = ref.watch(sharedAudioProvider);
    final items = inbox.value ?? const [];
    if (items.isEmpty && !inbox.hasError) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: AppCard(
        padding: const EdgeInsets.all(16),
        onTap: () {
          if (inbox.hasError) {
            ref.invalidate(sharedAudioProvider);
          } else {
            _choose(context, ref, items);
          }
        },
        child: Row(children: [
          Icon(Icons.file_download_outlined, color: context.c.brand),
          const SizedBox(width: 12),
          Expanded(child: Text(
            inbox.hasError ? tr('Could not update shared files.') : tr('Shared files ({0})', [items.length]),
            style: TStyle.bodyStrong(context),
          )),
          Icon(inbox.hasError ? Icons.refresh : Icons.chevron_right, color: context.c.text3),
        ]),
      ),
    );
  }

  Future<void> _choose(BuildContext context, WidgetRef ref, List<SharedAudio> items) async {
    final email = ref.read(syncProvider).email;
    final transcribe = ref.read(settingsProvider).hasGemini;
    final selection = await showAppDialog<({SharedAudio item, bool discard})>(
      context,
      (ctx) => AlertDialog(
        title: Text(tr('Shared files'), style: TStyle.title(ctx)),
        content: SizedBox(
          width: 360,
          child: ListView(shrinkWrap: true, children: [
            Text(tr('Choose a file to import'), style: TStyle.body(ctx)),
            if (transcribe) Text(tr('After import, audio is sent to Gemini for transcription.'), style: TStyle.caption(ctx)),
            for (final item in items)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(item.file.name, style: TStyle.bodyStrong(ctx)),
                onTap: () => Navigator.pop(ctx, (item: item, discard: false)),
                trailing: IconButton(
                  icon: const Icon(Icons.delete_outline),
                  tooltip: tr('Discard'),
                  onPressed: () => Navigator.pop(ctx, (item: item, discard: true)),
                ),
              ),
          ]),
        ),
        actions: [Btn(tr('Cancel'), kind: BtnKind.ghost, onPressed: () => Navigator.pop(ctx))],
      ),
    );
    if (selection == null || !context.mounted) return;
    final item = selection.item;
    if (selection.discard) {
      final discard = await confirm(context, tr('Discard the shared copy?'), tr('The original file stays in the source app.'), ok: tr('Discard'));
      if (discard) {
        final removed = await _removeShared(item);
        if (!context.mounted) return;
        ref.invalidate(sharedAudioProvider);
        if (!removed) toast(context, tr('Could not update shared files.'));
      }
      return;
    }
    final target = await pickProject(context, ref, title: email == null ? tr('Import into the local library') : tr('Import into {0}', [email]));
    if (target == null || !context.mounted) return;
    await _importFile(context, ref, item.file, projectId: target.id, shared: item);
  }
}

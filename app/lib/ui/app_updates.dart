import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/format.dart';
import '../l10n/l10n.dart';
import '../state/app_updates.dart';
import 'theme.dart';
import 'widgets.dart';

/// Shared by Settings and the optional startup reminder.
class AppUpdatesCard extends ConsumerWidget {
  const AppUpdatesCard({super.key, this.onLater});

  final VoidCallback? onLater;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final update = ref.watch(appUpdatesProvider);
    final actions = ref.read(appUpdatesProvider.notifier);
    final phase = update.phase;
    final checking = phase == UpdatePhase.checking;
    final release = update.release;
    final showCheck = release == null || phase == UpdatePhase.failed;

    Future<void> check() async {
      await actions.check();
      await WidgetsBinding.instance.endOfFrame;
      if (!context.mounted || onLater != null) return;
      // The expanded release notes and controls can fall below the viewport.
      await Scrollable.ensureVisible(context, alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd);
    }

    return AppCard(
      padding: const EdgeInsets.all(24),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Kicker('MeetingSummary'),
        const SizedBox(height: 6),
        Text(tr('Software updates'), style: TStyle.title(context)),
        const SizedBox(height: 16),
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 12,
          runSpacing: 8,
          children: [
            if (update.version.isNotEmpty)
              Text(tr('Current version {0}', [update.version]), style: TStyle.bodyStrong(context)),
            if (phase == UpdatePhase.current)
              Tag(tr('Up to date'), tone: Tone.green, icon: Icons.check),
            if (showCheck)
              Btn(
                checking ? tr('Checking for updates…') : phase == UpdatePhase.failed ? tr('Retry') : tr('Check for updates'),
                icon: Icons.refresh,
                busy: checking,
                onPressed: check,
              ),
          ],
        ),
        const SizedBox(height: 8),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: update.automatic,
          onChanged: actions.setAutomatic,
          title: Text(tr('Automatically check for updates'), style: TStyle.body(context)),
          subtitle: Text(tr('Notify me on this device when a new version is available.'), style: TStyle.caption(context)),
        ),
        if (update.error.isNotEmpty) ...[
          const SizedBox(height: 8),
          Note(update.error, tone: Tone.red, icon: Icons.error_outline),
        ],
        if (!showCheck) ...[
          const Divider(height: 28),
          Wrap(spacing: 10, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
            Tag(tr('Version {0} available', [release.version]), tone: Tone.green, icon: Icons.new_releases_outlined),
            Text(storageSize(release.bytes), style: TStyle.caption(context)),
          ]),
          if (release.notes.trim().isNotEmpty) ...[
            const SizedBox(height: 10),
            Text(release.notes.trim(), style: TStyle.body(context)),
          ],
          const SizedBox(height: 12),
          if (phase == UpdatePhase.downloading)
            _DownloadProgress(received: update.received, total: release.bytes, cancel: actions.cancel)
          else ...[
            switch (phase) {
              UpdatePhase.permission => Note(tr('Allow MeetingSummary to install apps in Android settings, then return here and tap Install update.')),
              UpdatePhase.busy => Note(tr('Wait for recording and processing to finish, then tap Install update.')),
              UpdatePhase.started => Note(tr('Follow the installer prompts to finish updating.'), tone: Tone.blue),
              _ => Text(tr('MeetingSummary will close during installation.'), style: TStyle.caption(context)),
            },
            const SizedBox(height: 12),
            Wrap(spacing: 8, runSpacing: 8, children: [
              if (phase == UpdatePhase.available)
                Btn(tr('Download and install'), icon: Icons.download_outlined, kind: BtnKind.primary, onPressed: actions.download)
              else
                Btn(
                  phase == UpdatePhase.installing ? tr('Starting installer…') : tr('Install update'),
                  icon: Icons.system_update_alt,
                  kind: BtnKind.primary,
                  busy: phase == UpdatePhase.installing,
                  onPressed: actions.install,
                ),
              if (phase != UpdatePhase.installing)
                Btn(tr('Update later'), kind: BtnKind.ghost, onPressed: () {
                  actions.later();
                  onLater?.call();
                }),
            ]),
          ],
        ],
      ]),
    );
  }
}

class _DownloadProgress extends StatelessWidget {
  const _DownloadProgress({required this.received, required this.total, required this.cancel});
  final int received, total;
  final VoidCallback cancel;

  @override
  Widget build(BuildContext context) {
    final progress = (received / total).clamp(0.0, 1.0);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      LinearProgressIndicator(value: progress, minHeight: 6, borderRadius: BorderRadius.circular(3)),
      const SizedBox(height: 8),
      Wrap(
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: 8,
        runSpacing: 4,
        children: [
          Text(
            tr('Downloading {0}% · {1} / {2}', [(progress * 100).floor(), storageSize(received), storageSize(total)]),
            style: TStyle.caption(context),
          ),
          Btn(tr('Cancel'), dense: true, onPressed: cancel),
        ],
      ),
    ]);
  }
}

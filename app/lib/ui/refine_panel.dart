import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../ai/refiner.dart';
import '../core/format.dart';
import '../data/database.dart';
import '../l10n/l10n.dart';
import '../settings/settings.dart';
import '../state/services.dart';
import 'theme.dart';
import 'widgets.dart';

/// Keep per-attempt updates and the countdown out of the transcript list.
class RefinePanel extends ConsumerWidget {
  const RefinePanel({super.key, required this.recording, required this.project, required this.onResume});

  final Recording recording;
  final Project? project;
  final VoidCallback? onResume;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = context.c;
    final id = recording.id;
    final live = ref.watch(refinementsProvider.select((all) => all[id]));
    final checkpoint = live == null && recording.audioPath != null ? ref.watch(refineCheckpointProvider(id)) : null;
    final saved = checkpoint?.value;
    final loading = checkpoint?.isLoading == true ||
        (recording.projectId != null && project == null && ref.watch(projectProvider(recording.projectId!)).isLoading);
    final settings = ref.watch(settingsProvider);
    final changed = saved != null && saved.completed > 0 && !saved.matches(
      audioPath: recording.audioPath!,
      pcmBytes: saved.pcmBytes,
      chunkMs: Refiner.chunkSize(kIsWeb).inMilliseconds,
      model: settings.refineModel,
      languageCodes: refineLanguages(project, settings),
      vocabulary: vocabularyOf(project),
    );
    final failed = live == null && recording.refineStatus == 'failed';
    final waiting = live?.retryAt != null;
    final total = live?.total ?? saved?.total ?? 0;
    final done = live?.completed ?? saved?.completed ?? 0;
    final start = live?.startMs ?? done * (saved?.chunkMs ?? 0);
    final end = live?.endMs ?? math.min(start + (saved?.chunkMs ?? 0), saved?.durationMs ?? 0);
    final title = switch (live?.stage) {
      RefineStage.preparing => tr('Preparing audio…'),
      RefineStage.saving => tr('Saving transcript…'),
      RefineStage.uploading when waiting => tr('Upload paused · Segment {0} of {1}', [done + 1, total]),
      RefineStage.transcribing when waiting => tr('Transcription paused · Segment {0} of {1}', [done + 1, total]),
      RefineStage.uploading => tr('Uploading segment {0} of {1}', [done + 1, total]),
      RefineStage.transcribing => tr('Transcribing segment {0} of {1}', [done + 1, total]),
      null when failed => tr('Refine failed'),
      null => tr('Refinement stopped'),
    };
    final action = live != null
        ? Btn(tr('Stop refinement'), icon: Icons.stop_rounded, dense: true, kind: BtnKind.danger,
            onPressed: () => ref.read(jobsProvider).stopRefinement(id))
        : Btn(changed ? tr('Restart refinement') : done > 0 ? tr('Resume refinement') : tr('Retry'),
            icon: changed || done == 0 ? Icons.refresh : Icons.play_arrow_rounded, dense: true, busy: loading, onPressed: onResume);
    return AppCard(
      padding: const EdgeInsets.all(16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Wrap(
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 12,
          runSpacing: 8,
          children: [
            Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, runSpacing: 4, children: [
              if (live != null && !waiting)
                SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 2, color: c.brand))
              else
                Icon(failed ? Icons.error_outline : waiting ? Icons.schedule : Icons.stop_circle_outlined,
                    size: 19, color: failed ? c.record : waiting ? c.amber : c.brand),
              Text(title, style: TStyle.bodyStrong(context)),
              if (done < total) TimeRef('${clock(start)} – ${clock(end)}'),
            ]),
            if (live?.stage != RefineStage.saving && (live != null || onResume != null)) action,
          ],
        ),
        if (total > 0) ...[
          const SizedBox(height: 12),
          LinearProgressIndicator(
            value: done / total, color: c.brand, backgroundColor: c.subtle,
            borderRadius: BorderRadius.circular(4), minHeight: 6,
          ),
          const SizedBox(height: 6),
          Wrap(alignment: WrapAlignment.spaceBetween, spacing: 10, runSpacing: 4, children: [
            Text(tr('Completed {0} of {1} segments', [done, total]), style: TStyle.caption(context)),
            if (live != null && done < total)
              Text(tr('Retries this segment: {0} · Total: {1}', [live.retries, live.totalRetries]), style: TStyle.caption(context)),
            if (live == null)
              Text(tr('Stopped at segment {0} of {1}', [done + 1, total]), style: TStyle.caption(context)),
          ]),
        ],
        if (live != null && waiting) ...[
          const SizedBox(height: 10),
          DecoratedBox(
            decoration: BoxDecoration(color: c.amberSoft, borderRadius: BorderRadius.circular(10)),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Wrap(spacing: 6, children: [
                Text(live.reason!, style: TStyle.body(context)),
                _RetryCountdown(live.retryAt!, live.retries + 1),
              ]),
            ),
          ),
        ],
        if (failed) ...[
          const SizedBox(height: 8),
          Text(recording.refineError.isEmpty
              ? tr('Check your connection and Gemini API key, then try again.')
              : recording.refineError, style: TStyle.body(context)),
        ],
        if (live?.stage != RefineStage.saving && (live != null || (!loading && onResume != null))) ...[
          const SizedBox(height: 8),
          Text(
            changed
                ? tr('Transcription settings changed. Restarting will process all segments again.')
                : live != null
                    ? tr('Temporary errors retry automatically until you stop. Completed segments are saved on this device.')
                    : done > 0
                        ? tr('Resume from segment {0}. Completed segments will be skipped.', [done + 1])
                        : tr('No segments were saved. Retrying will start from the beginning.'),
            style: TStyle.caption(context),
          ),
        ],
      ]),
    );
  }
}

class _RetryCountdown extends StatefulWidget {
  const _RetryCountdown(this.retryAt, this.number);
  final DateTime retryAt;
  final int number;

  @override
  State<_RetryCountdown> createState() => _RetryCountdownState();
}

class _RetryCountdownState extends State<_RetryCountdown> {
  late final Timer timer;

  @override
  void initState() {
    super.initState();
    timer = Timer.periodic(const Duration(seconds: 1), (_) => setState(() {}));
  }

  @override
  void dispose() {
    timer.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final seconds = math.max(0, (widget.retryAt.difference(DateTime.now()).inMilliseconds / 1000).ceil());
    return Text(tr('Retry {0} in {1} s', [widget.number, seconds]), style: TStyle.bodyStrong(context));
  }
}

import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../ai/gemini_retry.dart';
import '../data/database.dart';
import '../settings/settings.dart';
import 'services.dart';

// Selection order can differ between the recording list and a previous summary.
String summaryJobKey(String? projectId, List<String> recordingIds) =>
    jsonEncode([projectId, ...(recordingIds.toSet().toList()..sort())]);

class SummaryJob {
  const SummaryJob._({
    required this.projectId,
    required this.recordingIds,
    required this.firstTitle,
    required this.templateId,
    required this.replacing,
    required this.extra,
    required this.model,
    required this.usingFallback,
    required this.retries,
    required this.wait,
    required this.saving,
    required this.summaryId,
    required this.error,
    required this._control,
  });

  final String? projectId;
  final List<String> recordingIds;
  final String firstTitle;
  final String templateId;
  final Summary? replacing;
  final String extra;
  final String model;
  final bool usingFallback;
  final int retries;
  final RetryWait? wait;
  final bool saving;
  final String? summaryId;
  final String? error;
  final GeminiControl? _control;

  bool get running => summaryId == null && error == null;
}

/// One task per selection in the open library. Sheets only observe these tasks.
class SummaryJobs extends Notifier<Map<String, SummaryJob>> {
  @override
  Map<String, SummaryJob> build() => const {};

  Future<void> start({
    required String? projectId,
    required List<String> recordingIds,
    required String firstTitle,
    required String templateId,
    required String extra,
    Summary? replacing,
  }) async {
    final key = summaryJobKey(projectId, recordingIds);
    if (state[key]?.running == true) return;
    final ids = List<String>.unmodifiable(recordingIds.toSet());
    final primary = ref.read(settingsProvider).summaryModel;
    var model = primary;
    final control = GeminiControl();
    final unregister = ref.onDispose(control.stop);

    void publish({int retries = 0, RetryWait? wait, bool saving = false, String? summaryId, String? error}) {
      if (!ref.mounted) return;
      state = {
        ...state,
        key: SummaryJob._(
          projectId: projectId, recordingIds: ids, firstTitle: firstTitle,
          templateId: templateId, extra: extra, model: model, replacing: replacing,
          usingFallback: model != primary,
          retries: retries, wait: wait, saving: saving, summaryId: summaryId, error: error,
          control: saving || summaryId != null || error != null ? null : control,
        ),
      };
    }

    publish();
    try {
      final id = await ref.read(jobsProvider).createSummary(
        projectId: projectId,
        recordingIds: ids,
        templateId: templateId,
        replacing: replacing,
        extra: extra,
        control: control,
        onProgress: (count, next, active) {
          model = active;
          publish(retries: count, wait: next);
        },
        onSaving: () => publish(saving: true),
      );
      publish(summaryId: id);
    } on GeminiStopped {
      if (ref.mounted) state = {...state}..remove(key);
    } catch (e) {
      publish(error: e is StateError ? e.message : '$e');
    } finally {
      unregister();
    }
  }

  void stop(String key) => state[key]?._control?.stop();

  void dismiss(String key) {
    if (state[key]?.running == false) state = {...state}..remove(key);
  }
}

final summaryJobsProvider = NotifierProvider<SummaryJobs, Map<String, SummaryJob>>(SummaryJobs.new);

import 'dart:async';

import 'package:http/http.dart' as http;

import '../l10n/l10n.dart';
import 'gemini_client.dart';

class GeminiStopped implements Exception {
  const GeminiStopped();
}

typedef RetryWait = ({DateTime retryAt, String reason});

/// Counts retries already started. A null wait means the request is in flight.
typedef RetryProgress = void Function(int retries, RetryWait? wait);

/// One stop signal per job. Rotate it on each attempt so a long outage does
/// not keep old requests and their audio or prompt buffers alive.
class GeminiControl {
  static const _delays = [2, 5, 10, 20, 40, 60];
  var _abort = Completer<void>();

  bool get stopped => _abort.isCompleted;

  void stop() {
    if (!stopped) _abort.complete();
  }

  void check() {
    if (stopped) throw const GeminiStopped();
  }

  /// Retry transient failures until stopped. Keep local writes outside this
  /// loop. A caller can also request a bounded retry for an unusable result.
  Future<T> run<T>(
    Future<T> Function(Future<void> abortTrigger) request, {
    Future<void> Function()? beforeAttempt,
    String? Function(T result)? retryResult,
    RetryProgress? onProgress,
    Future<void> Function(Duration)? waitToRetry,
  }) async {
    var invalidResults = 0;
    for (var retries = 0; ; retries++) {
      check();
      await beforeAttempt?.call();
      check();
      _abort = Completer<void>();
      if (retries > 0) onProgress?.call(retries, null);
      var seconds = _delays[retries.clamp(0, _delays.length - 1)];
      String reason;
      try {
        final result = await request(_abort.future);
        check();
        final retry = retryResult?.call(result);
        if (retry == null) return result;
        reason = retry;
      } on GeminiException catch (e) {
        final status = e.status;
        if (status == null) {
          if (++invalidResults >= 3) rethrow;
        } else if (status < 500 && status != 408 && status != 429) {
          rethrow;
        }
        if ((e.retryAfterSeconds ?? 0) > seconds) seconds = e.retryAfterSeconds!;
        reason = switch (status) {
          503 => tr('Gemini is busy (503).'),
          429 => tr('Gemini rate limit reached (429).'),
          _ => e.toString(),
        };
      } on TimeoutException {
        reason = tr('The request timed out.');
      } on http.ClientException {
        check();
        reason = tr('Could not reach Gemini.');
      } on FormatException {
        if (++invalidResults >= 3) rethrow;
        reason = tr('Could not read the response from Gemini.');
      }
      check();
      final delay = Duration(seconds: seconds);
      onProgress?.call(retries, (retryAt: DateTime.now().add(delay), reason: reason));
      await _wait(delay, waitToRetry);
    }
  }

  Future<void> _wait(Duration delay, Future<void> Function(Duration)? waitToRetry) async {
    check();
    final elapsed = Completer<void>();
    final timer = waitToRetry == null ? Timer(delay, elapsed.complete) : null;
    try {
      await Future.any([waitToRetry?.call(delay) ?? elapsed.future, _abort.future]);
    } finally {
      timer?.cancel();
    }
  }
}

import 'dart:async';

import 'package:http/http.dart' as http;

import '../l10n/l10n.dart';
import 'gemini_client.dart';

class GeminiStopped implements Exception {
  const GeminiStopped();
}

/// A terminal quota error. Never pass the server response or request URL to the UI.
class GeminiRateLimit implements Exception {
  const GeminiRateLimit(this.message);
  final String message;

  @override
  String toString() => message;
}

/// One selection per job, shared by its chunks, captions or translation batches.
class GeminiModels {
  GeminiModels(String primary, String fallback)
      : primary = primary.trim(), _fallback = fallback.trim();

  final String primary;
  final String _fallback;
  bool _switched = false;
  bool _exhausted = false;

  String get current => _switched ? _fallback : primary;
  bool get usingFallback => _switched;
  bool get exhausted => _exhausted;

  GeminiRateLimit get _limit => GeminiRateLimit(_switched
      ? tr('Both {0} and {1} reached their rate limits (429). Retries stopped.', [primary, _fallback])
      : tr('{0} reached its rate limit (429). No fallback model is set. Retries stopped.', [primary]));

  void switchOrThrow() {
    if (!_switched && _fallback.isNotEmpty && _fallback != primary) {
      _switched = true;
      return;
    }
    _exhausted = true;
    throw _limit;
  }

  Future<T> run<T>(Future<T> Function(String model) request) async {
    if (_exhausted) throw _limit;
    while (true) {
      try {
        return await request(current);
      } on GeminiException catch (e) {
        if (e.status != 429) rethrow;
        switchOrThrow();
      }
    }
  }
}

typedef RetryWait = ({DateTime retryAt, String reason});

/// Counts retries already started. A null wait means the request is in flight.
typedef RetryProgress = void Function(int retries, RetryWait? wait, String model);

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

  /// Retry transient failures until stopped. A rate limit switches models
  /// immediately and runs the same cancellation and source checks again.
  Future<T> run<T>(
    Future<T> Function(String model, Future<void> abortTrigger) request, {
    required GeminiModels models,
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
      if (retries > 0) onProgress?.call(retries, null, models.current);
      var seconds = _delays[retries.clamp(0, _delays.length - 1)];
      String reason;
      try {
        final result = await request(models.current, _abort.future);
        check();
        final retry = retryResult?.call(result);
        if (retry == null) return result;
        reason = retry;
      } on GeminiException catch (e) {
        final status = e.status;
        if (status == 429) {
          check();
          models.switchOrThrow();
          continue;
        }
        if (status == null) {
          if (++invalidResults >= 3) rethrow;
        } else if (status < 500 && status != 408) {
          rethrow;
        }
        if ((e.retryAfterSeconds ?? 0) > seconds) seconds = e.retryAfterSeconds!;
        reason = switch (status) {
          503 => tr('Gemini is busy (503).'),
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
      onProgress?.call(retries, (retryAt: DateTime.now().add(delay), reason: reason), models.current);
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

import 'dart:async';

import '../core/lang.dart';
import '../l10n/l10n.dart';
import 'gemini_client.dart';
import 'gemini_retry.dart';

/// Translates final utterances one by one in order of submission.
class LiveTranslator {
  LiveTranslator(this._translate, {this.onStatus, this.reportBacklog = false});

  LiveTranslator.gemini(
    GeminiClient client, {
    required String model,
    String fallbackModel = '',
    void Function(String model)? onModelChanged,
    this.onStatus,
    this.reportBacklog = false,
  }) {
    final models = GeminiModels(model, fallbackModel);
    final history = <String>[];
    _translate = (text, lang) {
      final context = history.join('\n');
      history.add(text);
      if (history.length > 3) history.removeAt(0);
      final initialModel = models.current;
      return models.run((active) {
        // finish() may have timed out while the primary was responding.
        if (_closed) throw const GeminiStopped();
        if (active != initialModel) onModelChanged?.call(active);
        return client.generate(
          model: active,
          temperature: 0.2,
          timeout: const Duration(seconds: 30),
          system: 'You translate live meeting captions. Reply with the translation of the LAST '
              'line only, into ${lang.name} (${lang.code}). Keep names and technical terms. '
              'If the line is already in the target language, return it unchanged. No quotes, no notes.',
          prompt: [
            if (context.isNotEmpty) 'Earlier lines (context only):\n$context\n',
            'Line to translate:\n$text',
          ].join('\n'),
        );
      });
    };
  }

  late final Future<String> Function(String, Lang) _translate;
  final void Function(String?)? onStatus;
  final bool reportBacklog;
  Future<void> _queue = Future.value();
  bool _closed = false;
  int _pending = 0;
  bool _failed = false;
  bool get incomplete => _failed || _pending > 0;

  void translate(String text, String target, void Function(String translation) onDone) {
    if (_closed) return;
    _pending++;
    if (reportBacklog && _pending == 2) onStatus?.call(tr('Translating live captions…'));
    final lang = Lang.decode(target) ?? const Lang('en', 'English');
    _queue = _queue.then((_) async {
      if (_closed) return;
      try {
        final out = await _translate(text, lang);
        if (_closed) return;
        if (!reportBacklog || _pending <= 2) onStatus?.call(null);
        onDone(out.trim());
        if (out.trim().isEmpty) _failed = true;
      } on GeminiRateLimit catch (e) {
        _failed = true;
        if (_closed) return;
        _closed = true;
        onStatus?.call(tr('Live translation: {0}', [e.message]));
      } catch (e) {
        _failed = true;
        if (!_closed && e is StateError) onStatus?.call(e.message);
      } finally {
        _pending--;
      }
    });
  }

  /// Give the last caption a chance to finish without blocking the save dialog.
  Future<void> finish({Duration wait = const Duration(seconds: 2)}) async {
    await _queue.timeout(wait, onTimeout: () {});
    _closed = true;
  }
}

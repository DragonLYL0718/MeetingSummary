import 'dart:async';

import '../core/lang.dart';
import '../l10n/l10n.dart';
import 'gemini_client.dart';
import 'gemini_retry.dart';

/// Translates final utterances one by one in order of submission.
class LiveTranslator {
  LiveTranslator(this._translate, {this.onStatus});

  LiveTranslator.gemini(
    GeminiClient client, {
    required String model,
    String fallbackModel = '',
    void Function(String model)? onModelChanged,
    this.onStatus,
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
  Future<void> _queue = Future.value();
  bool _closed = false;

  void translate(String text, String target, void Function(String translation) onDone) {
    if (_closed) return;
    final lang = Lang.decode(target) ?? const Lang('en', 'English');
    _queue = _queue.then((_) async {
      if (_closed) return;
      try {
        final out = await _translate(text, lang);
        if (_closed) return;
        onStatus?.call(null);
        onDone(out.trim());
      } on GeminiRateLimit catch (e) {
        if (_closed) return;
        _closed = true;
        onStatus?.call(tr('Live translation: {0}', [e.message]));
      } catch (e) {
        if (!_closed && e is StateError) onStatus?.call(e.message);
      }
    });
  }

  /// Give the last caption a chance to finish without blocking the save dialog.
  Future<void> finish() async {
    await _queue.timeout(const Duration(seconds: 2), onTimeout: () {});
    _closed = true;
  }
}

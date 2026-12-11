import 'dart:async';

import 'gemini_client.dart';

const languageNames = {
  'en': 'English',
  'zh': '中文',
  'ja': '日本語',
  'ko': '한국어',
  'fr': 'Français',
  'de': 'Deutsch',
  'es': 'Español',
};

/// Translates final utterances one by one, with the previous few as context.
class LiveTranslator {
  LiveTranslator(this.client, {required this.model, required this.target});

  final GeminiClient client;
  final String model;
  String target;
  final _history = <String>[];
  Future<void> _queue = Future.value();

  /// Calls [onDone] with the translation, in order of submission.
  void translate(String text, void Function(String translation) onDone) {
    final context = _history.length > 3 ? _history.sublist(_history.length - 3) : List.of(_history);
    _history.add(text);
    _queue = _queue.then((_) async {
      try {
        final out = await client.generate(
          model: model,
          temperature: 0.2,
          timeout: const Duration(seconds: 30),
          system: 'You translate live meeting captions. Reply with the translation of the LAST '
              'line only, in ${languageNames[target] ?? target}. Keep names and technical terms. '
              'If the line is already in the target language, return it unchanged. No quotes, no notes.',
          prompt: [
            if (context.isNotEmpty) 'Earlier lines (context only):\n${context.join('\n')}\n',
            'Line to translate:\n$text',
          ].join('\n'),
        );
        onDone(out.trim());
      } catch (_) {
        // A missed caption translation is not worth interrupting the recording.
      }
    });
  }
}

import 'dart:convert';

import '../core/lang.dart';
import 'gemini_client.dart';
import 'gemini_retry.dart';

const _langSchema = {
  'type': 'ARRAY',
  'items': {
    'type': 'OBJECT',
    'properties': {'code': {'type': 'STRING'}, 'name': {'type': 'STRING'}},
    'required': ['code', 'name'],
  },
};

/// Turns what the user typed ("日本語", "Spanish", "西班牙语和英语") into languages.
/// [speech] asks for regional speech codes such as `en-US` or `cmn-Hans-CN`.
Future<List<Lang>> resolveLanguages(
  GeminiClient client,
  String input, {
  required String model,
  String fallbackModel = '',
  bool speech = false,
  bool Function()? isCurrent,
}) async {
  final models = GeminiModels(model, fallbackModel);
  final raw = await models.run<String?>((active) async {
    if (isCurrent?.call() == false) return null;
    return client.generate(
      model: active,
      temperature: 0,
      timeout: const Duration(seconds: 30),
      schema: _langSchema,
      system: 'The user names one or more human languages, in any language or script. '
          'Return each as a BCP-47 code and the name of that language written in itself (e.g. "日本語", "Español"). '
          '${speech ? 'Use speech recognition codes with a region, e.g. en-US, cmn-Hans-CN, yue-Hant-HK, ja-JP. ' : 'Use the shortest common code, e.g. en, es, ja, zh-Hans, zh-Hant, pt-BR. '}'
          'Return an empty array if no language is named.',
      prompt: input,
    );
  });
  if (raw == null || isCurrent?.call() == false) return const [];
  return (jsonDecode(raw) as List)
      .map((e) => Lang((e as Map)['code'] as String, e['name'] as String))
      .where((l) => l.code.isNotEmpty)
      .toList();
}

/// Translates UI strings in batches. Placeholders like `{0}` must survive, or the English is kept.
Future<Map<String, String>> translateStrings(
  GeminiClient client,
  List<String> sources, {
  required String model,
  String fallbackModel = '',
  required Lang target,
  bool Function()? isCurrent,
  void Function(int done)? onProgress,
}) async {
  final out = <String, String>{};
  final models = GeminiModels(model, fallbackModel);
  const batch = 60;
  for (var i = 0; i < sources.length; i += batch) {
    final part = sources.sublist(i, (i + batch).clamp(0, sources.length));
    final raw = await models.run<String?>((active) async {
      if (isCurrent?.call() == false) return null;
      return client.generate(
        model: active,
        temperature: 0.2,
        timeout: const Duration(minutes: 2),
        schema: const {'type': 'ARRAY', 'items': {'type': 'STRING'}},
        system: 'You translate the interface of MeetingSummary, an app that records meetings, transcribes them and writes AI summaries. '
            'Translate each English string in the JSON array into ${target.name} (${target.code}). '
            'Return a JSON array of the same length and order. Keep placeholders such as {0} exactly, keep product names '
            '(Gemini, Firebase, Google AI Studio, Markdown, Prompt, API key names) and file paths unchanged. Use short, natural UI wording.',
        prompt: jsonEncode(part),
      );
    });
    if (raw == null || isCurrent?.call() == false) break;
    final list = (jsonDecode(raw) as List).cast<String>();
    if (list.length == part.length) {
      for (var k = 0; k < part.length; k++) {
        if (_placeholders(part[k]) == _placeholders(list[k])) out[part[k]] = list[k];
      }
    }
    onProgress?.call(i + part.length);
  }
  return out;
}

String _placeholders(String s) => (RegExp(r'\{\d+\}').allMatches(s).map((m) => m[0]).toList()..sort()).join();

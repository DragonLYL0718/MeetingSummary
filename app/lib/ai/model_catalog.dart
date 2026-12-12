/// Which models suit each pipeline step, ranked, with their free-tier limits.
library;

/// Pipeline steps that each use one model.
enum ModelSlot { live, refine, translate, summary }

/// Free-tier limits per Google Cloud project. A null field means Google sets no limit.
class FreeLimits {
  const FreeLimits({this.rpm, this.tpm, this.rpd, this.approx = false});
  final int? rpm, tpm, rpd;

  /// Google does not publish these; they are AI Studio readings from November 2026.
  final bool approx;
}

/// A model the API key can call, as returned by models.list.
class RemoteModel {
  const RemoteModel(this.id, this.displayName, this.methods);
  final String id;
  final String displayName;
  final List<String> methods;
}

class ModelOption {
  const ModelOption(this.id, this.name, this.limits, {this.recommended = false});
  final String id;
  final String name;
  final FreeLimits? limits;
  final bool recommended;
}

// Official: Gemini API rate-limits page, read 2026-12-12.
const _transcribe1 = FreeLimits(rpm: 30, tpm: 100000, rpd: 300);
const _transcribeLive1 = FreeLimits(tpm: 50000);
// Approximate: published AI Studio readings of free projects, November 2026.
const _flash = FreeLimits(rpm: 5, tpm: 250000, rpd: 20, approx: true);
const _flashLite = FreeLimits(rpm: 15, tpm: 250000, rpd: 500, approx: true);

/// Best pick first: quality balanced against free quota for how often each step calls the model.
const _ranked = <ModelSlot, List<String>>{
  ModelSlot.live: ['gemini-transcribe-live-1', 'gemini-3.5-transcribe-live'],
  ModelSlot.refine: ['gemini-transcribe-1', 'gemini-3.5-transcribe'],
  ModelSlot.translate: ['gemini-3.5-flash-lite', 'gemini-3.1-flash-lite', 'gemini-3.6-flash', 'gemini-3.8-flash'],
  ModelSlot.summary: ['gemini-3.8-flash', 'gemini-4-hydrogen', 'gemini-3.6-flash', 'gemini-3.5-flash-lite'],
};

const _names = {
  'gemini-transcribe-live-1': 'Gemini Transcribe Live 1',
  'gemini-3.5-transcribe-live': 'Gemini 3.5 Transcribe Live',
  'gemini-transcribe-1': 'Gemini Transcribe 1',
  'gemini-3.5-transcribe': 'Gemini 3.5 Transcribe',
  'gemini-3.5-flash-lite': 'Gemini 3.5 Flash-Lite',
  'gemini-3.1-flash-lite': 'Gemini 3.1 Flash-Lite',
  'gemini-3.6-flash': 'Gemini 3.6 Flash',
  'gemini-3.8-flash': 'Gemini 3.8 Flash',
  'gemini-4-hydrogen': 'Gemini 4 Hydrogen',
};

/// Words in model ids that mean the model does not return plain text.
const _notText = [
  'tts', 'image', 'embedding', 'banana', 'robotics', 'decision', 'omni', 'genie', 'lyria',
  'research', 'antigravity', 'aqa', 'imagen', 'veo', 'computer-use', 'customtools', 'audio',
];

String modelName(String id) => _names[id] ?? id;

FreeLimits? freeLimits(String id) {
  if (id == 'gemini-transcribe-1') return _transcribe1;
  if (id == 'gemini-transcribe-live-1') return _transcribeLive1;
  if (RegExp(r'^gemini-3\.\d+-flash-lite$').hasMatch(id)) return _flashLite;
  if (RegExp(r'^gemini-3\.\d+-flash$').hasMatch(id)) return _flash;
  return null;
}

bool _fits(ModelSlot slot, RemoteModel m) {
  final id = m.id;
  if (!id.startsWith('gemini-')) return false;
  final transcribe = id.contains('transcribe');
  final live = id.contains('live');
  return switch (slot) {
    ModelSlot.live => transcribe && live,
    ModelSlot.refine => transcribe && !live,
    _ => !transcribe && !live && m.methods.contains('generateContent') && !_notText.any(id.contains),
  };
}

/// Models for [slot], best first. Without a list from the API, the built-in ranking is used.
List<ModelOption> modelOptions(ModelSlot slot, List<RemoteModel>? remote) {
  final ranked = _ranked[slot]!;
  var fit = remote?.where((m) => _fits(slot, m)).toList() ?? const <RemoteModel>[];
  if (fit.isEmpty) fit = [for (final id in ranked) RemoteModel(id, '', const [])];
  int rank(String id) => ranked.contains(id) ? ranked.indexOf(id) : ranked.length;
  fit.sort((a, b) {
    final r = rank(a.id).compareTo(rank(b.id));
    return r != 0 ? r : b.id.compareTo(a.id);
  });
  return [
    for (final (i, m) in fit.indexed)
      ModelOption(
        m.id,
        _names[m.id] ?? (m.displayName.isEmpty ? m.id : m.displayName),
        freeLimits(m.id),
        recommended: i == 0 && ranked.contains(m.id),
      ),
  ];
}

import 'dart:convert';

import '../core/format.dart';
import '../core/models.dart';
import '../data/database.dart';
import '../l10n/l10n.dart';
import 'gemini_client.dart';
import 'refiner.dart';

class Template {
  const Template(this.id, this.label, this.instructions);
  final String id;
  final String label;
  final String instructions;
}

List<Template> get templates => [
  Template('meeting', tr('Team meeting'), tr('This is a team meeting. Make clear how far each topic got, what was decided, who owns what, deadlines, and what is still open.')),
  Template('interview', tr('Interview'), tr("This is a user or research interview. Pull out the interviewee's views, motives, pain points and direct quotes (in quotation marks); do not draw conclusions for them.")),
  Template('lecture', tr('Lecture'), tr('This is a class or lecture. Organise points by topic with definitions, examples and what the lecturer stressed, and list assignments and deadlines.')),
  Template('general', tr('General'), tr('Group the content by topic and list conclusions and next steps.')),
];

Template templateById(String id) => templates.firstWhere((t) => t.id == id, orElse: () => templates.first);

class SummaryResult {
  SummaryResult(this.content, this.suggestions, this.prompt);
  final SummaryContent content;
  final List<MemorySuggestion> suggestions;
  final String prompt;
}

class SourceRecording {
  SourceRecording(this.recording, this.segments);
  final Recording recording;
  final List<Segment> segments;
}

String _system(String language) => '''You are a meeting notes assistant. From the project context, project memory and the transcripts of one or more recordings, write an accurate, concise summary in $language, unless the summary instructions ask for another language.
Rules:
- Only write what the transcripts support; do not invent anything. Put anything uncertain in openQuestions.
- Give every item in points and decisions a ref: "mm:ss" when there is one recording, "#N mm:ss" when there are several.
- actions.owner uses a name that appears in the transcript or memory; leave it empty otherwise. due uses "MM/DD", or empty.
- Several recordings are, in time order, parts of the same session that was interrupted: merge them into one summary instead of repeating per part.
- memorySuggestions: only long-lived facts that future summaries will need (people and roles, terms, progress, agreements).
  kind is add (a new line) or update (change a sentence already in the memory; put the original in replaces). section is an existing ## heading of the memory.
  Do not repeat what the memory already says. Return an empty array when nothing is worth keeping.''';

const _schema = {
  'type': 'OBJECT',
  'properties': {
    'title': {'type': 'STRING'},
    'tldr': {'type': 'STRING'},
    'points': {
      'type': 'ARRAY',
      'items': {
        'type': 'OBJECT',
        'properties': {'text': {'type': 'STRING'}, 'ref': {'type': 'STRING'}},
        'required': ['text'],
      },
    },
    'decisions': {
      'type': 'ARRAY',
      'items': {
        'type': 'OBJECT',
        'properties': {'text': {'type': 'STRING'}, 'ref': {'type': 'STRING'}},
        'required': ['text'],
      },
    },
    'actions': {
      'type': 'ARRAY',
      'items': {
        'type': 'OBJECT',
        'properties': {
          'text': {'type': 'STRING'},
          'owner': {'type': 'STRING'},
          'due': {'type': 'STRING'},
        },
        'required': ['text'],
      },
    },
    'openQuestions': {'type': 'ARRAY', 'items': {'type': 'STRING'}},
    'memorySuggestions': {
      'type': 'ARRAY',
      'items': {
        'type': 'OBJECT',
        'properties': {
          'kind': {'type': 'STRING', 'enum': ['add', 'update']},
          'section': {'type': 'STRING'},
          'text': {'type': 'STRING'},
          'replaces': {'type': 'STRING'},
        },
        'required': ['kind', 'section', 'text'],
      },
    },
  },
  'required': ['title', 'tldr', 'points', 'decisions', 'actions', 'openQuestions', 'memorySuggestions'],
};

/// Builds the layered prompt: project → memory → instructions → recordings.
String buildPrompt({
  required Project? project,
  required String memory,
  required String instructions,
  required List<SourceRecording> sources,
  Map<String, String> speakerNames = const {},
  Map<String, String> people = const {},
}) {
  final b = StringBuffer();
  if (project != null) {
    b.writeln('# Project\n${project.name}${project.description.isEmpty ? '' : ': ${project.description}'}\n');
    b.writeln('# Project memory (Markdown)\n$memory\n');
  }
  b.writeln('# Summary instructions\n$instructions\n');
  b.writeln('# Recordings (${sources.length})');
  int? prevEnd;
  for (var i = 0; i < sources.length; i++) {
    final r = sources[i].recording;
    final start = fromMs(r.startedAt);
    final gap = prevEnd == null ? '' : ', ${clock((r.startedAt - prevEnd).clamp(0, 1 << 40), forceHours: true)} after the previous one ended';
    b.writeln('\n## #${i + 1}: ${r.title}');
    b.writeln('Started ${start.year}-${two(start.month)}-${two(start.day)} ${hm(start)}, length ${clock(r.durationMs, forceHours: true)}$gap');
    final marks = Mark.decodeList(r.marks);
    if (marks.isNotEmpty) {
      b.writeln('Moments the user marked: ${marks.map((m) => '${clock(m.ms)}${m.note.isEmpty ? '' : ' ${m.note}'}').join('; ')}');
    }
    b.writeln('Transcript:');
    for (final s in sources[i].segments) {
      final spk = segmentSpeaker(s, speakerNames, people);
      b.writeln('[${clock(s.startMs)}] ${spk.isEmpty ? '' : '$spk: '}${s.text}');
    }
    prevEnd = r.endedAt ?? (r.startedAt + r.durationMs);
  }
  return b.toString();
}

Future<SummaryResult> summarize(
  GeminiClient client, {
  required String model,
  required String prompt,
  required String language,
  Future<void>? abortTrigger,
}) async {
  final raw = await client.generate(
    model: model,
    system: _system(language),
    prompt: prompt,
    schema: _schema,
    temperature: 0.3,
    timeout: const Duration(minutes: 5),
    abortTrigger: abortTrigger,
  );
  final j = jsonDecode(raw) as Map<String, dynamic>;
  final suggestions = ((j['memorySuggestions'] as List?) ?? const [])
      .map((e) => MemorySuggestion.fromJson(e as Map<String, dynamic>))
      .where((s) => s.text.trim().isNotEmpty)
      .toList();
  return SummaryResult(SummaryContent.fromJson(j), suggestions, prompt);
}

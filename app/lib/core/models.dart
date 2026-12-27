import 'dart:convert';

import '../l10n/l10n.dart';

/// One utterance of a transcript, with times relative to the recording start.
class Segment {
  Segment({
    required this.startMs,
    required this.endMs,
    required this.text,
    this.speaker = '',
    this.speakerGroup,
    this.personId,
    this.automatic = false,
    this.rejected = false,
    this.lang = '',
    this.translation,
  });

  final int startMs;
  final int endMs;
  final String text;
  final String speaker;
  // Group numbers are unique within one transcript. A null group on a
  // diarized segment means it predates per-chunk speaker tracking.
  int? speakerGroup;
  String? personId;
  bool automatic;
  bool rejected;
  final String lang;
  String? translation;

  Map<String, dynamic> toJson() => {
    's': startMs,
    'e': endMs,
    't': text,
    if (speaker.isNotEmpty) 'sp': speaker,
    'sg': ?speakerGroup,
    'pid': ?personId,
    if (automatic) 'auto': true,
    if (rejected) 'unknown': true,
    if (lang.isNotEmpty) 'l': lang,
    if (translation != null) 'tr': translation,
  };

  factory Segment.fromJson(Map<String, dynamic> j) => Segment(
    startMs: (j['s'] as num?)?.toInt() ?? 0,
    endMs: (j['e'] as num?)?.toInt() ?? 0,
    text: j['t'] as String? ?? '',
    speaker: j['sp'] as String? ?? '',
    speakerGroup: j['sg'] as int?,
    personId: j['pid'] as String?,
    automatic: j['auto'] == true,
    rejected: j['unknown'] == true,
    lang: j['l'] as String? ?? '',
    translation: j['tr'] as String?,
  );

  static List<Segment> decodeList(String raw) {
    final list = jsonDecode(raw.isEmpty ? '[]' : raw) as List;
    return list.map((e) => Segment.fromJson(e as Map<String, dynamic>)).toList();
  }

  static String encodeList(List<Segment> segs) =>
      jsonEncode(segs.map((s) => s.toJson()).toList());
}

/// A moment the user flagged while recording.
class Mark {
  Mark(this.ms, [this.note = '']);
  final int ms;
  final String note;

  Map<String, dynamic> toJson() => {'ms': ms, if (note.isNotEmpty) 'n': note};
  factory Mark.fromJson(Map<String, dynamic> j) =>
      Mark((j['ms'] as num).toInt(), j['n'] as String? ?? '');

  static List<Mark> decodeList(String raw) => (jsonDecode(raw.isEmpty ? '[]' : raw) as List)
      .map((e) => Mark.fromJson(e as Map<String, dynamic>))
      .toList();
  static String encodeList(List<Mark> marks) =>
      jsonEncode(marks.map((m) => m.toJson()).toList());
}

/// A bullet that points back into the source recordings.
class SummaryPoint {
  SummaryPoint(this.text, {this.ref = ''});
  final String text;
  final String ref; // e.g. "08:09" or "#2 18:05"

  Map<String, dynamic> toJson() => {'text': text, if (ref.isNotEmpty) 'ref': ref};
  factory SummaryPoint.fromJson(Map<String, dynamic> j) =>
      SummaryPoint(j['text'] as String? ?? '', ref: j['ref'] as String? ?? '');
}

class SummaryAction {
  SummaryAction(this.text, {this.owner = '', this.due = ''});
  final String text;
  final String owner;
  final String due;

  Map<String, dynamic> toJson() => {'text': text, 'owner': owner, 'due': due};
  factory SummaryAction.fromJson(Map<String, dynamic> j) => SummaryAction(
    j['text'] as String? ?? '',
    owner: j['owner'] as String? ?? '',
    due: j['due'] as String? ?? '',
  );
}

/// Structured summary as returned by the model.
class SummaryContent {
  SummaryContent({
    this.markdown = '',
    this.title = '',
    this.tldr = '',
    this.points = const [],
    this.decisions = const [],
    this.actions = const [],
    this.openQuestions = const [],
  });

  final String markdown;
  final String title;
  final String tldr;
  final List<SummaryPoint> points;
  final List<SummaryPoint> decisions;
  final List<SummaryAction> actions;
  final List<String> openQuestions;

  Map<String, dynamic> toJson() => {
    if (markdown.isNotEmpty) 'markdown': markdown,
    'title': title,
    'tldr': tldr,
    'points': points.map((p) => p.toJson()).toList(),
    'decisions': decisions.map((p) => p.toJson()).toList(),
    'actions': actions.map((a) => a.toJson()).toList(),
    'openQuestions': openQuestions,
  };

  factory SummaryContent.fromJson(Map<String, dynamic> j) {
    List<SummaryPoint> pts(String k) => ((j[k] as List?) ?? const [])
        .map((e) => SummaryPoint.fromJson(e as Map<String, dynamic>))
        .toList();
    return SummaryContent(
      markdown: j['markdown'] as String? ?? '',
      title: j['title'] as String? ?? '',
      tldr: j['tldr'] as String? ?? '',
      points: pts('points'),
      decisions: pts('decisions'),
      actions: ((j['actions'] as List?) ?? const [])
          .map((e) => SummaryAction.fromJson(e as Map<String, dynamic>))
          .toList(),
      openQuestions: ((j['openQuestions'] as List?) ?? const []).cast<String>(),
    );
  }

  static SummaryContent decode(String raw) =>
      SummaryContent.fromJson(jsonDecode(raw.isEmpty ? '{}' : raw) as Map<String, dynamic>);

  String toMarkdown({Iterable<SummaryAction>? currentActions, Map<String, String>? labels}) {
    if (markdown.isNotEmpty) return markdown;
    final b = StringBuffer('# $title\n\n');
    if (tldr.isNotEmpty) b.writeln('> $tldr\n');
    void section(String h, Iterable<String> lines) {
      if (lines.isEmpty) return;
      b.writeln('## $h\n');
      for (final l in lines) {
        b.writeln('- $l');
      }
      b.writeln();
    }

    String pt(SummaryPoint p) => p.ref.isEmpty ? p.text : '${p.text} (${p.ref})';
    section(labels?['points'] ?? tr('Key points'), points.map(pt));
    section(labels?['decisions'] ?? tr('Decisions'), decisions.map(pt));
    section(labels?['actions'] ?? tr('To-dos'), (currentActions ?? actions).map((a) =>
        [a.text, if (a.owner.isNotEmpty) '@${a.owner}', if (a.due.isNotEmpty) a.due].join(' ')));
    section(labels?['openQuestions'] ?? tr('Open questions'), openQuestions);
    return b.toString();
  }
}

/// A change the model proposes to the project memory.
class MemorySuggestion {
  MemorySuggestion({
    required this.kind,
    required this.section,
    required this.text,
    this.replaces = '',
    this.status = 'pending',
  });

  final String kind; // add | update
  final String section;
  final String text;
  final String replaces;
  final String status; // pending | accepted | dismissed

  Map<String, dynamic> toJson() => {
    'kind': kind,
    'section': section,
    'text': text,
    if (replaces.isNotEmpty) 'replaces': replaces,
    'status': status,
  };

  factory MemorySuggestion.fromJson(Map<String, dynamic> j) => MemorySuggestion(
    kind: j['kind'] as String? ?? 'add',
    section: j['section'] as String? ?? tr('Other'),
    text: j['text'] as String? ?? '',
    replaces: j['replaces'] as String? ?? '',
    status: j['status'] as String? ?? 'pending',
  );

  static List<MemorySuggestion> decodeList(String raw) =>
      (jsonDecode(raw.isEmpty ? '[]' : raw) as List)
          .map((e) => MemorySuggestion.fromJson(e as Map<String, dynamic>))
          .toList();
  static String encodeList(List<MemorySuggestion> list) =>
      jsonEncode(list.map((s) => s.toJson()).toList());
}

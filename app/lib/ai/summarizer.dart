import 'dart:convert';

import '../core/format.dart';
import '../core/models.dart';
import '../data/database.dart';
import 'gemini_client.dart';
import 'refiner.dart';

class Template {
  const Template(this.id, this.label, this.instructions);
  final String id;
  final String label;
  final String instructions;
}

const templates = [
  Template('meeting', '组会/例会', '这是一次团队会议。重点写清楚：每个议题讨论到哪一步、做了什么决定、谁负责什么、截止时间，以及还没定下来的问题。'),
  Template('interview', '访谈', '这是一次用户访谈或研究访谈。重点提炼受访者的观点、动机、痛点和原话（用引号标出），不要替受访者下结论。'),
  Template('lecture', '课程/讲座', '这是一次课程或讲座。按知识点组织要点，写出定义、例子和老师强调的重点，列出布置的作业和截止时间。'),
  Template('general', '通用', '按主题归纳主要内容，列出结论和后续行动。'),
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

const _system = '''你是会议记录助手。根据用户给出的项目背景、项目记忆和一段或几段录音的转录，写一份准确、简洁的中文总结。
规则：
- 只写转录里有依据的内容，不要编造。不确定的写进 openQuestions。
- points 和 decisions 的每一条都给出 ref：只有一段录音时写 "mm:ss"；多段时写 "第N段 mm:ss"。
- actions 的 owner 用转录或记忆里出现的名字；没有就留空。due 用 "MM/DD" 格式，没有就留空。
- 多段录音按时间顺序是同一场活动被打断后的几部分，请合并成一份总结，不要分段重复。
- memorySuggestions：只提出今后的总结也用得上的长期信息（人物与分工、术语、进度、约定）。
  kind 为 add（新增一条）或 update（修改记忆里已有的一句，replaces 填原句）。section 用记忆里已有的二级标题名。
  记忆里已经写过的不要重复提。没有值得记的就返回空数组。''';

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
}) {
  final b = StringBuffer();
  if (project != null) {
    b.writeln('# 项目\n${project.name}${project.description.isEmpty ? '' : '：${project.description}'}\n');
    b.writeln('# 项目记忆（Markdown）\n$memory\n');
  }
  b.writeln('# 总结要求\n$instructions\n');
  b.writeln('# 录音（共 ${sources.length} 段）');
  int? prevEnd;
  for (var i = 0; i < sources.length; i++) {
    final r = sources[i].recording;
    final start = fromMs(r.startedAt);
    final gap = prevEnd == null ? '' : '，距上一段结束 ${duration((r.startedAt - prevEnd).clamp(0, 1 << 40))}';
    b.writeln('\n## 第${i + 1}段：${r.title}');
    b.writeln('开始于 ${start.year}-${two(start.month)}-${two(start.day)} ${hm(start)}，时长 ${duration(r.durationMs)}$gap');
    final marks = Mark.decodeList(r.marks);
    if (marks.isNotEmpty) {
      b.writeln('用户标记的重点：${marks.map((m) => '${clock(m.ms)}${m.note.isEmpty ? '' : ' ${m.note}'}').join('；')}');
    }
    b.writeln('转录：');
    for (final s in sources[i].segments) {
      final spk = speakerLabel(s.speaker, speakerNames);
      b.writeln('[${clock(s.startMs)}] ${spk.isEmpty ? '' : '$spk：'}${s.text}');
    }
    prevEnd = r.endedAt ?? (r.startedAt + r.durationMs);
  }
  return b.toString();
}

Future<SummaryResult> summarize(
  GeminiClient client, {
  required String model,
  required String prompt,
}) async {
  final raw = await client.generate(
    model: model,
    system: _system,
    prompt: prompt,
    schema: _schema,
    temperature: 0.3,
    timeout: const Duration(minutes: 5),
  );
  final j = jsonDecode(raw) as Map<String, dynamic>;
  final suggestions = ((j['memorySuggestions'] as List?) ?? const [])
      .map((e) => MemorySuggestion.fromJson(e as Map<String, dynamic>))
      .where((s) => s.text.trim().isNotEmpty)
      .toList();
  return SummaryResult(SummaryContent.fromJson(j), suggestions, prompt);
}

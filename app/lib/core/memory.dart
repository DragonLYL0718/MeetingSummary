import '../l10n/l10n.dart';
import 'models.dart';

/// Empty memory with section headings in the UI language.
String defaultMemory() =>
    [tr('Background'), tr('People'), tr('Terms'), tr('Progress'), tr('Agreements')].map((h) => '## $h\n').join('\n');

/// Applies one suggestion to a Markdown memory document organised by `## ` headings.
String applySuggestion(String memory, MemorySuggestion s) {
  final text = s.text.trim();
  if (text.isEmpty) return memory;

  if (s.kind == 'update' && s.replaces.trim().isNotEmpty && memory.contains(s.replaces.trim())) {
    return memory.replaceFirst(s.replaces.trim(), text);
  }

  final bullet = text.startsWith('- ') ? text : '- $text';
  final lines = memory.split('\n');
  final heading = '## ${s.section.trim()}';
  final start = lines.indexWhere((l) => l.trim() == heading);
  if (start < 0) {
    final trimmed = memory.trimRight();
    return '${trimmed.isEmpty ? '' : '$trimmed\n\n'}$heading\n\n$bullet\n';
  }
  // Insert after the last non-empty line of this section.
  var end = lines.length;
  for (var i = start + 1; i < lines.length; i++) {
    if (lines[i].startsWith('## ')) {
      end = i;
      break;
    }
  }
  var insertAt = end;
  while (insertAt > start + 1 && lines[insertAt - 1].trim().isEmpty) {
    insertAt--;
  }
  final needsGap = insertAt == start + 1;
  lines.insertAll(insertAt, [if (needsGap) '', bullet]);
  return lines.join('\n');
}

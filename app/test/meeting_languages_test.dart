import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_summary/ai/refiner.dart';
import 'package:meeting_summary/core/lang.dart';
import 'package:meeting_summary/core/models.dart';
import 'package:meeting_summary/data/database.dart';
import 'package:meeting_summary/state/services.dart';
import 'package:meeting_summary/ui/common.dart';
import 'package:meeting_summary/ui/theme.dart';

void main() {
  setUpAll(initializeDateFormatting);

  Segment speech(String code, int ms, [String text = 'Example']) =>
      Segment(startMs: 0, endMs: ms, lang: code, text: text);

  test('utterances use all word tags, merging regional variants and ignoring unknowns', () {
    final segments = parseInteraction({
      'steps': [
        {
          'content': [
            {
              'type': 'text',
              'annotations': [
                for (final code in ['so', 'und', 'EN-us', '', 'en-GB'])
                  {'type': 'word_info', 'text': 'word', 'language_code': code},
              ],
            },
          ],
        },
      ],
    });
    expect(segments.single.lang, 'en');
    expect(segments.single.text, 'word word word word word');
  });

  test('speech time outranks first appearance, segment count and brief mistakes', () {
    expect(meetingLanguages([
      speech('ja-JP', 100), speech('ko', 100), speech('ko', 100),
      speech('en-US', 1600), speech('cmn-Hans-CN', 4100), speech('zh_Hant', 4000),
      speech('und', 60000), speech('th', 60000, '  '),
    ]), ['zh', 'en']);
    expect(meetingLanguages([speech('pt', 0, 'a'), speech('en', 0, 'The next topic')]), ['en']);
    expect(meetingLanguages([speech('und', 500), speech('', 100)]), isEmpty);
    expect(speechLangLabel('th-TH'), 'ไทย');
  });

  testWidgets('legacy labels follow local refined speech even when the transcript arrives later', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(overrides: [dbProvider.overrideWithValue(db)]);
    addTearDown(container.dispose);
    final repo = container.read(repoProvider);
    await repo.insertRecording(RecordingsCompanion.insert(
      id: 'r', title: 'Weekly meeting', startedAt: 1, createdAt: 1, updatedAt: 1,
      languages: const Value('ko,pt,ja,so,th,hy,km,ms,lo,en-US'), dirty: const Value(false),
    ));
    final recording = (await repo.recording('r'))!;
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Scaffold(body: RecordingRow(rec: recording)),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.textContaining(' / '), findsNothing);
    final segments = [
      for (final code in ['ko', 'pt', 'ja', 'so', 'th', 'hy', 'km', 'ms', 'lo']) speech(code, 100),
      speech('en-GB', 20000),
    ];
    await repo.saveTranscript(
      id: 't', recordingId: 'r', kind: 'refined', model: 'test',
      segments: Segment.encodeList(segments), plainText: 'Example',
    );
    await tester.pumpAndSettle();
    expect(find.textContaining(' · English'), findsOneWidget);
    expect(find.textContaining(' / '), findsNothing);
    expect(await repo.recording('r'), recording);
    await tester.pumpWidget(const SizedBox());
  });
}

import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_summary/data/database.dart';
import 'package:meeting_summary/state/services.dart';
import 'package:meeting_summary/ui/common.dart';
import 'package:meeting_summary/ui/theme.dart';

void main() {
  setUpAll(initializeDateFormatting);

  testWidgets('recording actions take precedence over Copy only on the row', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final container = ProviderContainer(overrides: [dbProvider.overrideWithValue(db)]);
    addTearDown(container.dispose);
    final repo = container.read(repoProvider);
    await repo.insertRecording(RecordingsCompanion.insert(
      id: 'r', title: 'Weekly meeting', startedAt: 1, durationMs: const Value(120000), createdAt: 1, updatedAt: 1,
    ));
    final recording = (await repo.recording('r'))!;
    var opened = 0, toggled = 0;
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildTheme(Brightness.light),
        home: Scaffold(body: PageBody(children: [
          const Text('Project description'),
          const SizedBox(height: 120), // Keep the Copy menu clear of the recording.
          RecordingRow(
            rec: recording,
            menu: recordingMenu,
            onTap: () => opened++,
            onToggle: (_) => toggled++,
          ),
        ])),
      ),
    ));

    void expectActions() {
      for (final label in ['Rename', 'Move to…', 'Delete']) {
        expect(find.text(label), findsOneWidget);
      }
      expect(find.byType(AdaptiveTextSelectionToolbar), findsNothing);
      expect(opened, 0);
      expect(toggled, 0);
    }

    Offset firstWord(Finder text) => tester.getRect(text).centerLeft + const Offset(8, 0);
    Future<void> rightClick(Finder text) async {
      await tester.tapAt(firstWord(text), kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
      await tester.pumpAndSettle();
    }

    final title = find.text('Weekly meeting');
    final point = firstWord(title);
    final pan = await tester.startGesture(point, kind: PointerDeviceKind.trackpad);
    final click = await tester.startGesture(point, kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
    // A held secondary press can trigger SelectionArea before the button is released.
    await tester.pump(kLongPressTimeout);
    await tester.pumpAndSettle();
    expect(find.byType(AdaptiveTextSelectionToolbar), findsNothing);
    await click.up();
    await tester.pumpAndSettle();
    await pan.moveBy(const Offset(0, -3));
    await pan.up();
    await tester.pumpAndSettle();
    expectActions();
    await tester.tap(find.text('Rename'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Weekly review');
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    expect((await repo.recording('r'))!.title, 'Weekly review');

    await rightClick(find.text('Project description'));
    expect(find.text('Copy'), findsOneWidget);
    expect(find.text('Rename'), findsNothing);
    await rightClick(find.textContaining('2 min'));
    expectActions();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.more_horiz));
    await tester.pumpAndSettle();
    expectActions();
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();

    await tester.tap(title, kind: PointerDeviceKind.mouse);
    await tester.tap(find.byType(Checkbox));
    await tester.pumpAndSettle();
    expect(opened, 1);
    expect(toggled, 1);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));
}

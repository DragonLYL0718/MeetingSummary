import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_summary/ui/theme.dart';
import 'package:meeting_summary/ui/widgets.dart';

double _contrast(Color foreground, Color background) {
  final a = Color.alphaBlend(foreground, background).computeLuminance();
  final b = background.computeLuminance();
  return (math.max(a, b) + 0.05) / (math.min(a, b) + 0.05);
}

void main() {
  for (final mode in Brightness.values) {
    final dark = mode == Brightness.dark;
    final c = dark ? AppColors.dark : AppColors.light;

    Widget host(Widget child) => MaterialApp(
      theme: buildTheme(mode),
      home: Scaffold(backgroundColor: c.canvas, body: child),
    );

    testWidgets('${mode.name} recording controls pair the label and microphone with the record fill', (tester) async {
      await tester.pumpWidget(host(Column(children: [
        Btn('Record', kind: BtnKind.record, icon: Icons.add, onPressed: () {}),
        RecordButton(onPressed: () {}),
      ])));

      final foreground = dark ? c.onBrand : Colors.white;
      expect(tester.widget<Text>(find.text('Record')).style!.color, foreground);
      expect(tester.widget<Icon>(find.byIcon(Icons.add)).color, foreground);
      expect(tester.widget<Icon>(find.byIcon(Icons.mic_none_rounded)).color, foreground);
      for (final control in [Btn, RecordButton]) {
        final box = find.descendant(of: find.byType(control), matching: find.byType(DecoratedBox)).first;
        final fill = tester.widget<DecoratedBox>(box).decoration as BoxDecoration;
        expect(fill.color, c.record);
      }
      if (dark) expect(_contrast(foreground, c.record), greaterThanOrEqualTo(4.5));
    });

    testWidgets('${mode.name} tonal action text contrasts with the button fill', (tester) async {
      await tester.pumpWidget(host(Btn('Manage', kind: BtnKind.tonal, onPressed: () {})));
      final label = tester.widget<Text>(find.text('Manage')).style!.color!;
      final box = find.descendant(of: find.byType(Btn), matching: find.byType(DecoratedBox)).first;
      final fill = tester.widget<DecoratedBox>(box).decoration as BoxDecoration;
      expect(_contrast(label, fill.color!), greaterThanOrEqualTo(4.5));
    });

    testWidgets('${mode.name} segmented control moves the selected emphasis on tap', (tester) async {
      var selected = 0;
      await tester.pumpWidget(host(StatefulBuilder(
        builder: (context, setState) => Segmented<int>(
          options: const [(0, 'Speech'), (1, 'Translation')],
          value: selected,
          onChanged: (v) => setState(() => selected = v),
        ),
      )));
      Color? label(String text) => tester.widget<Text>(find.text(text)).style!.color;
      final active = dark ? c.brand : c.text1;
      expect(label('Speech'), active);
      expect(label('Translation'), c.text2);
      await tester.tap(find.text('Translation'));
      await tester.pumpAndSettle();
      expect(label('Speech'), c.text2);
      expect(label('Translation'), active);

      final option = find.ancestor(of: find.text('Translation'), matching: find.byType(AnimatedContainer));
      final segment = tester.widget<AnimatedContainer>(option);
      final fill = (segment.decoration as BoxDecoration).color!;
      expect(_contrast(active, fill), greaterThanOrEqualTo(4.5));
      if (dark) {
        final track = find.descendant(of: find.byType(Segmented<int>), matching: find.byType(Material));
        final background = tester.widget<Material>(track).color!;
        final outline = (segment.foregroundDecoration as ShapeDecoration).shape as StadiumBorder;
        // The translucent stroke is drawn over the selected fill, adjacent to the track.
        final stroke = Color.alphaBlend(outline.side.color, fill);
        expect(_contrast(stroke, background), greaterThanOrEqualTo(3));
      } else {
        expect(fill, c.canvas);
        expect(segment.foregroundDecoration, isNull);
      }
    });

    testWidgets('${mode.name} idle form controls have visible boundaries on cards', (tester) async {
      await tester.pumpWidget(host(Column(children: [
        const TextField(),
        Checkbox(value: false, onChanged: (_) {}),
        Switch(value: false, onChanged: (_) {}),
      ])));
      final input = tester.widget<InputDecorator>(find.byType(InputDecorator)).decoration;
      final checkbox = find.byType(Checkbox);
      final toggle = find.byType(Switch);
      final outline = CheckboxTheme.of(tester.element(checkbox)).side!.color;
      final track = SwitchTheme.of(tester.element(toggle)).trackColor!.resolve({})!;
      expect(tester.renderObject(checkbox), paints..drrect(color: outline));
      expect(tester.renderObject(toggle), paints..rrect(color: track));
      for (final edge in [input.enabledBorder!.borderSide.color, outline, track]) {
        if (dark) {
          expect(_contrast(edge, c.canvas), greaterThanOrEqualTo(3));
        } else {
          expect(edge, const Color(0xFFB1C1C8));
        }
      }
    });
  }
}

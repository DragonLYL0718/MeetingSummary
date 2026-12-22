import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_summary/data/database.dart';
import 'package:meeting_summary/main.dart';
import 'package:meeting_summary/settings/settings.dart';
import 'package:meeting_summary/ui/pages/lists.dart';
import 'package:meeting_summary/ui/pages/settings_page.dart';
import 'package:meeting_summary/ui/shell.dart';
import 'package:meeting_summary/ui/widgets.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  testWidgets('iPhones stay compact and an iPad can resize around the sidebar breakpoint', (tester) async {
    await initializeDateFormatting();
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    void size(Size bounds, FakeViewPadding insets) {
      tester.view.physicalSize = bounds;
      tester.view.viewPadding = insets;
      tester.view.padding = insets;
    }

    size(const Size(375, 667), const FakeViewPadding(top: 20));
    await tester.pumpWidget(LibraryHost(
      store: await SettingsStore.open(),
      openDatabase: (name) => AppDatabase(NativeDatabase.memory(), name),
    ));
    await tester.pumpAndSettle();
    expect(find.byType(ProjectsPage), findsOneWidget);
    expect(find.byType(RecordButton), findsOneWidget);
    await tester.tap(find.byIcon(Icons.tune_rounded));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsPage), findsOneWidget);

    size(const Size(932, 430), const FakeViewPadding(left: 59, right: 59, bottom: 21));
    await tester.pumpAndSettle();
    expect(find.byType(Sidebar), findsNothing);
    expect(tester.getRect(find.byType(RecordButton)).right, lessThanOrEqualTo(932 - 59));

    for (final width in [1194.0, 860.0, 859.0, 390.0]) {
      size(Size(width, 834), const FakeViewPadding(top: 28, bottom: 20));
      await tester.pumpAndSettle();
      expect(find.byType(SettingsPage), findsOneWidget);
      if (width >= 860) {
        final sidebar = tester.getRect(find.byType(Sidebar));
        expect(sidebar.top, greaterThanOrEqualTo(28));
        expect(sidebar.bottom, lessThanOrEqualTo(814));
      } else {
        expect(find.byType(Sidebar), findsNothing);
        expect(find.byType(RecordButton), findsOneWidget);
      }
    }
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));
}

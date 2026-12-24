import 'package:drift/native.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_summary/data/database.dart';
import 'package:meeting_summary/settings/settings.dart';
import 'package:meeting_summary/state/services.dart';
import 'package:meeting_summary/ui/pages/home.dart';
import 'package:meeting_summary/ui/pages/project_settings.dart';
import 'package:meeting_summary/ui/shell.dart';
import 'package:meeting_summary/ui/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  late AppDatabase db;
  late ProviderContainer container;

  setUpAll(initializeDateFormatting);
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
    db = AppDatabase(NativeDatabase.memory());
    await db.customStatement('''
      INSERT INTO projects (id, name, created_at, updated_at, dirty) VALUES
        ('a', 'Alpha', 1, 1, 0), ('b', 'Beta', 2, 2, 0), ('c', 'Gamma', 3, 3, 0)
    ''');
    await db.customStatement('''
      INSERT INTO recordings (id, project_id, title, started_at, ended_at, duration_ms, created_at, updated_at)
      VALUES ('r', 'b', 'Weekly meeting', 4, 120004, 120000, 4, 120004)
    ''');
  });
  tearDown(() => db.close());

  Future<void> showShell(WidgetTester tester, {bool phone = false}) async {
    addTearDown(tester.view.reset);
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = phone ? const Size(390, 844) : const Size(1440, 900);
    container = ProviderContainer(overrides: [
      dbProvider.overrideWithValue(db),
      initialSettingsProvider.overrideWithValue(const AppSettings()),
      settingsStoreProvider.overrideWithValue(await SettingsStore.open()),
    ]);
    addTearDown(container.dispose);
    await tester.pumpWidget(UncontrolledProviderScope(
      container: container,
      child: MaterialApp(theme: buildTheme(Brightness.light), home: const Shell()),
    ));
    await tester.pumpAndSettle();
  }

  Finder project(String name) => find.descendant(of: find.byType(SliverReorderableList), matching: find.text(name));

  void expectOrder(WidgetTester tester, List<String> names) {
    final positions = [for (final name in names) tester.getCenter(project(name)).dy];
    expect(positions, orderedEquals([...positions]..sort()));
  }

  Future<void> tap(WidgetTester tester, Finder finder) async {
    await tester.tap(finder);
    await tester.pumpAndSettle();
  }

  Future<void> sort(WidgetTester tester, String option) async {
    await tap(tester, find.byTooltip('Sort projects'));
    await tap(tester, find.widgetWithText(CheckedPopupMenuItem<ProjectSort>, option));
  }

  Future<void> move(WidgetTester tester, String from, String to, PointerDeviceKind kind) async {
    final start = tester.getCenter(project(from));
    final targetId = container.read(projectsProvider).singleWhere((p) => p.name == to).id;
    final target = tester.getRect(find.byKey(ValueKey(targetId)));
    final gesture = await tester.startGesture(start, kind: kind);
    if (kind == PointerDeviceKind.touch) await tester.pump(kLongPressTimeout + kPressTimeout);
    await gesture.moveBy(Offset(0, target.center.dy > start.dy ? 4 : -4));
    await tester.pump();
    // Downward moves must cross the last row before the item can drop after it.
    await gesture.moveTo(target.center + Offset(0, target.center.dy > start.dy ? target.height + 4 : 2));
    await tester.pumpAndSettle();
    await gesture.up();
    await tester.pumpAndSettle();
  }

  Future<void> action(WidgetTester tester, String name, String option) async {
    await tester.tap(project(name), kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
    await tester.pumpAndSettle();
    await tap(tester, find.text(option));
  }

  testWidgets('dragging a time-sorted sidebar saves the visible order without editing projects', (tester) async {
    await showShell(tester);
    expectOrder(tester, ['Alpha', 'Beta', 'Gamma']);
    await sort(tester, 'Created (newest first)');
    expectOrder(tester, ['Gamma', 'Beta', 'Alpha']);
    await sort(tester, 'Created (oldest first)');
    expectOrder(tester, ['Alpha', 'Beta', 'Gamma']);
    await sort(tester, 'Recently updated');
    expectOrder(tester, ['Beta', 'Gamma', 'Alpha']);
    await move(tester, 'Beta', 'Alpha', PointerDeviceKind.mouse);
    expectOrder(tester, ['Gamma', 'Alpha', 'Beta']);
    expect(container.read(sectionProvider), const Section(SectionKind.home));
    final saved = await container.read(settingsStoreProvider).load();
    expect(saved.projectSort, ProjectSort.manual);
    expect(saved.projectOrder, ['c', 'a', 'b']);
    expect((await db.select(db.projects).get()).every((p) => !p.dirty), isTrue);
    await sort(tester, 'Created (oldest first)');
    await sort(tester, 'Manual order');
    expectOrder(tester, ['Gamma', 'Alpha', 'Beta']);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('starred projects keep their own order across sorts, activity and drags', (tester) async {
    await showShell(tester);
    await move(tester, 'Beta', 'Alpha', PointerDeviceKind.mouse);
    await action(tester, 'Alpha', 'Star project');
    await action(tester, 'Gamma', 'Star project');
    expectOrder(tester, ['Alpha', 'Gamma', 'Beta']);
    final repo = container.read(repoProvider);
    await repo.createProject('Delta');
    await sort(tester, 'Created (newest first)');
    expectOrder(tester, ['Alpha', 'Gamma', 'Delta', 'Beta']);
    await sort(tester, 'Created (oldest first)');
    expectOrder(tester, ['Alpha', 'Gamma', 'Beta', 'Delta']);
    await sort(tester, 'Recently updated');
    await repo.updateProject('c', const ProjectsCompanion());
    await tester.pumpAndSettle();
    expectOrder(tester, ['Alpha', 'Gamma', 'Delta', 'Beta']);

    await move(tester, 'Gamma', 'Alpha', PointerDeviceKind.mouse);
    expectOrder(tester, ['Gamma', 'Alpha', 'Delta', 'Beta']);
    final saved = await container.read(settingsStoreProvider).load();
    expect(saved.starredProjectIds, ['c', 'a']);
    expect(saved.projectSort, ProjectSort.updated);
    expect(saved.projectOrder, ['b', 'a', 'c']);
    await action(tester, 'Alpha', 'Unstar project');
    expectOrder(tester, ['Gamma', 'Delta', 'Beta', 'Alpha']);
    await move(tester, 'Beta', 'Delta', PointerDeviceKind.mouse);
    expectOrder(tester, ['Gamma', 'Beta', 'Delta', 'Alpha']);
    expect(container.read(settingsProvider).projectSort, ProjectSort.manual);
    expect(container.read(settingsProvider).starredProjectIds, ['c']);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('the sidebar star button pins without opening and archived stars retain their slots', (tester) async {
    await showShell(tester);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(project('Gamma')));
    await tester.pumpAndSettle();
    await mouse.down(tester.getCenter(find.byTooltip('Star project')));
    await mouse.up();
    await mouse.removePointer();
    await tester.pumpAndSettle();
    expect(container.read(sectionProvider), const Section(SectionKind.home));
    expectOrder(tester, ['Gamma', 'Alpha', 'Beta']);
    expect(find.byTooltip('Unstar project'), findsOneWidget);
    await action(tester, 'Alpha', 'Star project');
    await action(tester, 'Beta', 'Star project');
    await action(tester, 'Alpha', 'Archive project');
    expect(project('Alpha'), findsNothing);
    await move(tester, 'Beta', 'Gamma', PointerDeviceKind.mouse);
    await tap(tester, find.byTooltip('Archived projects'));
    await tap(tester, find.byTooltip('Unarchive project'));
    expectOrder(tester, ['Beta', 'Alpha', 'Gamma']);
    expect(container.read(settingsProvider).starredProjectIds, ['b', 'a', 'c']);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('phone stars support touch reordering and unstar without changing the sort', (tester) async {
    await showShell(tester, phone: true);
    await sort(tester, 'Created (newest first)');
    await tap(tester, find.byTooltip('Star project').last);
    await tap(tester, find.byTooltip('Project actions').last);
    await tap(tester, find.text('Star project'));
    expectOrder(tester, ['Alpha', 'Beta', 'Gamma']);
    await move(tester, 'Beta', 'Alpha', PointerDeviceKind.touch);
    expectOrder(tester, ['Beta', 'Alpha', 'Gamma']);
    await tap(tester, find.byTooltip('Unstar project').last);
    expectOrder(tester, ['Beta', 'Gamma', 'Alpha']);
    expect(container.read(settingsProvider).projectSort, ProjectSort.newest);
    expect(container.read(settingsProvider).starredProjectIds, ['b']);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('a drag past the divider stays in its group and keeps pending synced stars', (tester) async {
    await showShell(tester);
    await container.read(settingsProvider.notifier).update(
      (s) => s.copyWith(projectSort: ProjectSort.newest, starredProjectIds: ['a', 'pending', 'b']),
    );
    await tester.pumpAndSettle();
    expectOrder(tester, ['Alpha', 'Beta', 'Gamma']);
    await move(tester, 'Alpha', 'Gamma', PointerDeviceKind.mouse);
    expectOrder(tester, ['Beta', 'Alpha', 'Gamma']);
    expect(container.read(settingsProvider).starredProjectIds, ['b', 'pending', 'a']);
    expect(container.read(settingsProvider).projectSort, ProjectSort.newest);
    expect((await db.select(db.projects).get()).every((p) => !p.dirty), isTrue);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('a two-finger click keeps the menu open as the trackpad pan finishes', (tester) async {
    await showShell(tester);
    final point = tester.getCenter(project('Beta'));
    // macOS delivers the secondary click and trackpad pan on separate devices.
    final pan = await tester.startGesture(point, kind: PointerDeviceKind.trackpad);
    final click = await tester.startGesture(point, kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
    await tester.pump(kPressTimeout);
    await click.up();
    await tester.pumpAndSettle();
    expect(find.text('Project info'), findsOneWidget);
    await pan.moveBy(const Offset(0, -3));
    await pan.up();
    await tester.pumpAndSettle();
    expect(find.text('Project info'), findsOneWidget);
    await click.moveTo(tester.getCenter(find.text('Project info')));
    await tester.pumpAndSettle();
    await tap(tester, find.text('Project info'));
    expect(find.text('2 min'), findsOneWidget);
    await tap(tester, find.text('Close'));
    expect(container.read(sectionProvider), const Section(SectionKind.home));
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('a secondary press waits for release and allows dismissal without selecting a project', (tester) async {
    await showShell(tester);
    final point = tester.getCenter(project('Alpha'));
    final click = await tester.startGesture(point, kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
    await tester.pump(kLongPressTimeout);
    await tester.pumpAndSettle();
    expect(find.text('Project info'), findsNothing);
    await click.up();
    await tester.pumpAndSettle();
    expect(find.text('Project info'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(find.text('Project info'), findsNothing);
    await tester.tapAt(point, kind: PointerDeviceKind.mouse, buttons: kSecondaryMouseButton);
    await tester.pumpAndSettle();
    expect(find.text('Project info'), findsOneWidget);
    await tester.tapAt(tester.getTopLeft(project('Gamma')));
    await tester.pumpAndSettle();
    expect(find.text('Project info'), findsNothing);
    expect(container.read(sectionProvider), const Section(SectionKind.home));
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('the sidebar overflow menu keeps its project when hover ends and sorting changes', (tester) async {
    await showShell(tester);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: tester.getCenter(project('Alpha')));
    await tester.pumpAndSettle();
    await mouse.down(tester.getCenter(find.byTooltip('Project actions')));
    await mouse.up();
    await tester.pumpAndSettle();
    await mouse.moveTo(tester.getCenter(find.text('Project settings')));
    await container.read(settingsProvider.notifier).update((s) => s.copyWith(projectSort: ProjectSort.newest));
    await tester.pumpAndSettle();
    expectOrder(tester, ['Gamma', 'Beta', 'Alpha']);
    await tap(tester, find.text('Project settings'));
    expect(tester.widget<ProjectSettingsPage>(find.byType(ProjectSettingsPage)).projectId, 'a');
    await mouse.removePointer();
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('right-click actions target the clicked project and preserve the open project', (tester) async {
    await showShell(tester);
    await tap(tester, project('Alpha'));
    const selected = Section(SectionKind.project, 'a');
    expect(container.read(sectionProvider), selected);
    await action(tester, 'Beta', 'Project info');
    const labels = ['Created', 'Last updated', 'Recordings', 'Summaries', 'Open to-dos', 'Total duration', '2 min'];
    for (final label in labels) {
      expect(find.text(label), findsOneWidget);
    }
    await tap(tester, find.text('Close'));
    await action(tester, 'Beta', 'Rename');
    await tester.enterText(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)), 'Delta');
    await tap(tester, find.text('OK'));
    await action(tester, 'Delta', 'Archive project');
    expect(project('Delta'), findsNothing);
    expect(container.read(sectionProvider), selected);
    final repo = container.read(repoProvider);
    expect((await repo.project('b'))!.archived, isTrue);
    expect((await repo.recording('r'))!.projectId, 'b');
    await move(tester, 'Gamma', 'Alpha', PointerDeviceKind.mouse);
    await tap(tester, find.byTooltip('Archived projects'));
    await tap(tester, find.byTooltip('Unarchive project'));
    expect((await repo.project('b'))!.archived, isFalse);
    expectOrder(tester, ['Gamma', 'Delta', 'Alpha']);
    expect(container.read(sectionProvider), selected);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('opening settings from the sidebar and archiving the current project returns home', (tester) async {
    await showShell(tester);
    await action(tester, 'Gamma', 'Project settings');
    expect(container.read(sectionProvider), const Section(SectionKind.project, 'c'));
    expect(tester.widget<ProjectSettingsPage>(find.byType(ProjectSettingsPage)).projectId, 'c');
    await action(tester, 'Gamma', 'Archive project');
    expect(project('Gamma'), findsNothing);
    expect(find.byType(ProjectSettingsPage), findsNothing);
    expect(container.read(sectionProvider), const Section(SectionKind.home));
    expect(find.byType(HomePage), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('saving a draft description keeps a rename made in the sidebar', (tester) async {
    await showShell(tester);
    await action(tester, 'Alpha', 'Project settings');
    await tap(tester, find.text('Project info'));
    final fields = find.descendant(of: find.byType(ProjectSettingsPage), matching: find.byType(TextField));
    await tester.enterText(fields.last, 'A draft description');
    await action(tester, 'Alpha', 'Rename');
    await tester.enterText(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)), 'Delta');
    await tap(tester, find.text('OK'));
    expect(project('Delta'), findsOneWidget);
    await tap(tester, find.text('Save'));
    final saved = await container.read(repoProvider).project('a');
    expect(saved!.name, 'Delta');
    expect(saved.description, 'A draft description');
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('archiving from compact settings after widening closes the settings page', (tester) async {
    await showShell(tester, phone: true);
    await tap(tester, find.byTooltip('Project actions').first);
    await tap(tester, find.text('Project settings'));
    tester.view.physicalSize = const Size(1440, 900);
    await tester.pumpAndSettle();
    await tap(tester, find.text('Project info'));
    await tester.ensureVisible(find.text('Archive project'));
    await tap(tester, find.text('Archive project'));
    expect((await container.read(repoProvider).project('a'))!.archived, isTrue);
    expect(find.byType(ProjectSettingsPage), findsNothing);
    expect(find.byType(HomePage), findsOneWidget);
    expect(project('Alpha'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });

  testWidgets('phone cards support touch reordering and actions, sharing the desktop order', (tester) async {
    await showShell(tester, phone: true);
    await sort(tester, 'Created (newest first)');
    expectOrder(tester, ['Gamma', 'Beta', 'Alpha']);
    await move(tester, 'Alpha', 'Gamma', PointerDeviceKind.touch);
    expectOrder(tester, ['Alpha', 'Gamma', 'Beta']);
    await tap(tester, find.byTooltip('Project actions').first);
    await tap(tester, find.text('Project info'));
    expect(find.text('Last updated'), findsOneWidget);
    await tap(tester, find.text('Close'));
    tester.view.physicalSize = const Size(1440, 900);
    await tester.pumpAndSettle();
    expect(find.byType(Sidebar), findsOneWidget);
    expectOrder(tester, ['Alpha', 'Gamma', 'Beta']);
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
  });
}

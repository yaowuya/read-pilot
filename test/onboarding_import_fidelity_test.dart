import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:read_pilot/application/app_controller.dart';
import 'package:read_pilot/data/app_repository.dart';
import 'package:read_pilot/services/source_engine.dart';
import 'package:read_pilot/ui/screens/import_screen.dart';
import 'package:read_pilot/ui/screens/welcome_screen.dart';
import 'package:sembast/sembast_memory.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Database database;
  late AppController app;
  setUp(() async {
    database = await databaseFactoryMemory.openDatabase(
      'first-run-${DateTime.now().microsecondsSinceEpoch}',
    );
    app = AppController(AppRepository(database), SourceEngine());
    await app.initialize(deferLibraryChoice: true);
  });
  tearDown(() async {
    app.dispose();
    await database.close();
  });
  for (final withExamples in [false, true]) {
    testWidgets('first-run choice persists: examples=$withExamples', (
      tester,
    ) async {
      expect(app.needsLibraryChoice, isTrue);
      expect(app.books, isEmpty);
      await tester.pumpWidget(
        MaterialApp(home: WelcomeScreen(onChoose: app.chooseInitialLibrary)),
      );
      final action = find.byKey(
        Key(withExamples ? 'welcome-skip' : 'welcome-start'),
      );
      await tester.ensureVisible(action);
      await tester.tap(action);
      await tester.pumpAndSettle();
      expect(app.needsLibraryChoice, isFalse);
      expect(app.books, hasLength(withExamples ? 3 : 0));
      final reopened = AppController(AppRepository(database), SourceEngine());
      addTearDown(reopened.dispose);
      await tester.runAsync(
        () => reopened.initialize(deferLibraryChoice: true),
      );
      expect(reopened.needsLibraryChoice, isFalse);
      expect(reopened.books.map((b) => b.id), app.books.map((b) => b.id));
      await reopened.chooseInitialLibrary(withExamples: !withExamples);
      expect(reopened.books, hasLength(withExamples ? 3 : 0));
      expect(tester.takeException(), isNull);
    });
  }
  test(
    'concurrent opposite startup choices cannot seed a chosen empty shelf',
    () async {
      final repo = AppRepository(database);
      final samples = await app.loadCatalog();
      await Future.wait([
        repo.chooseInitialLibrary([]),
        repo.chooseInitialLibrary(samples),
      ]);
      expect(await repo.hasLibraryChoice(), isTrue);
      expect(await repo.books(), isEmpty);
    },
  );
  testWidgets(
    'file cancellation and sample preview do not write until confirmed',
    (tester) async {
      final root = GlobalKey<NavigatorState>();
      var added = 0;
      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: root,
          home: const Scaffold(body: Text('首页')),
        ),
      );
      root.currentState!.push(
        MaterialPageRoute<void>(
          builder: (_) => ImportScreen(
            controller: app,
            onPickFiles: () async => false,
            onSampleAdded: () => added++,
            onSources: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('import-pick-files')));
      await tester.pumpAndSettle();
      expect(find.text('导入书籍'), findsOneWidget);
      final pick = find.byKey(const Key('import-sample'));
      await tester.ensureVisible(pick);
      await tester.tap(pick);
      await tester.pumpAndSettle();
      expect(app.books, isEmpty);
      expect(find.text('导入预览'), findsOneWidget);
      await tester.tap(find.byTooltip('关闭'));
      await tester.pumpAndSettle();
      expect(added, 0);
      expect(app.books, isEmpty);
      await tester.tap(pick);
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('import-confirm-sample')));
      await tester.pumpAndSettle();
      expect(app.books, hasLength(1));
      expect(app.books.single.chapters.first.isCached, isTrue);
      expect(added, 1);
      expect(find.text('首页'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
